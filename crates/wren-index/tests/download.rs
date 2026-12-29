//! Tests of the model download, against a tiny web server on this
//! computer. Nothing here touches the internet.

#![cfg(feature = "model")]

use std::{
    collections::HashMap,
    fs,
    io::{Read, Write},
    net::{TcpListener, TcpStream},
    path::Path,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc, Mutex,
    },
    thread,
};

use sha2::{Digest, Sha256};
use wren_index::{
    download_model_from, download_model_from_within, model_is_downloaded, remove_model,
    DownloadProgress, Embedder, Index, IndexError, LocalModel, ModelFile, ModelOptions, ModelSpec,
    Piece, Query,
};

const REPO: &str = "some-team/some-model";
const REVISION: &str = "0123456789abcdef0123456789abcdef01234567";
const SMALL: &str = "tokenizer.json";
const BIG: &str = "onnx/model.onnx";

/// One request the server got.
#[derive(Clone, Debug)]
struct Seen {
    path: String,
    /// The first byte asked for, when the request had a `Range`.
    range_start: Option<u64>,
    /// All header lines, lower case.
    headers: Vec<String>,
}

struct Server {
    host: String,
    seen: Arc<Mutex<Vec<Seen>>>,
}

impl Server {
    fn seen(&self) -> Vec<Seen> {
        self.seen.lock().unwrap().clone()
    }
}

/// Starts a web server that gives out `files` (path to bytes). With
/// `ranges == false` it ignores `Range` and always sends the whole file.
fn serve(files: HashMap<String, Vec<u8>>, ranges: bool) -> Server {
    serve_with(files, ranges, None)
}

/// Like [`serve`]. With `hang_after`, every answer stops after that many
/// bytes of the file and then says nothing more, with the line left open:
/// what a download sees when the Wi-Fi goes away.
fn serve_with(
    files: HashMap<String, Vec<u8>>,
    ranges: bool,
    hang_after: Option<Arc<Mutex<Option<usize>>>>,
) -> Server {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let host = format!("http://{}", listener.local_addr().unwrap());
    let seen = Arc::new(Mutex::new(Vec::new()));
    let log = seen.clone();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(stream) = stream else { break };
            let files = files.clone();
            let log = log.clone();
            let hang_after = hang_after.as_ref().and_then(|h| *h.lock().unwrap());
            thread::spawn(move || answer(stream, &files, ranges, &log, hang_after));
        }
    });
    Server { host, seen }
}

fn answer(
    mut stream: TcpStream,
    files: &HashMap<String, Vec<u8>>,
    ranges: bool,
    log: &Mutex<Vec<Seen>>,
    hang_after: Option<usize>,
) {
    let mut request = Vec::new();
    let mut byte = [0u8; 1];
    while !request.ends_with(b"\r\n\r\n") {
        if stream.read(&mut byte).unwrap_or(0) == 0 {
            return;
        }
        request.push(byte[0]);
    }
    let request = String::from_utf8_lossy(&request).to_string();
    let mut lines = request.lines();
    let path = lines
        .next()
        .and_then(|l| l.split(' ').nth(1))
        .unwrap_or("/")
        .to_string();
    let headers: Vec<String> = lines
        .filter(|l| !l.is_empty())
        .map(str::to_lowercase)
        .collect();
    let range: Option<(u64, u64)> = headers
        .iter()
        .find_map(|h| h.strip_prefix("range: bytes="))
        .and_then(|r| {
            let (a, b) = r.split_once('-')?;
            Some((a.parse().ok()?, b.parse().ok()?))
        });
    log.lock().unwrap().push(Seen {
        path: path.clone(),
        range_start: range.map(|r| r.0),
        headers,
    });

    let Some(body) = files.get(&path) else {
        let _ = stream
            .write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        return;
    };
    let (head, body) = match range {
        Some((first, last)) if ranges => {
            let last = (last as usize).min(body.len() - 1);
            let part = &body[first as usize..=last];
            (
                format!(
                    "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {first}-{last}/{}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len(),
                    part.len()
                ),
                part,
            )
        }
        _ => (
            format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                body.len()
            ),
            &body[..],
        ),
    };
    let _ = stream.write_all(head.as_bytes());
    match hang_after {
        Some(bytes) if bytes < body.len() => {
            let _ = stream.write_all(&body[..bytes]);
            let _ = stream.flush();
            // Keep the line open and say nothing, for longer than any test.
            thread::sleep(std::time::Duration::from_secs(600));
        }
        _ => {
            let _ = stream.write_all(body);
        }
    }
}

fn leak(text: String) -> &'static str {
    Box::leak(text.into_boxed_str())
}

fn sha256(bytes: &[u8]) -> &'static str {
    leak(
        Sha256::digest(bytes)
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect(),
    )
}

/// Bytes that look random, always the same for the same seed.
fn noise(len: usize, mut seed: u64) -> Vec<u8> {
    (0..len)
        .map(|_| {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            seed as u8
        })
        .collect()
}

/// A made-up model: a small file and a 3 MB file. Gives the spec and what
/// the server must hand out.
fn made_up_model() -> (ModelSpec, HashMap<String, Vec<u8>>) {
    let small = noise(5_000, 1);
    let big = noise(3 * 1024 * 1024 + 123, 2);
    let spec = ModelSpec {
        name: "made-up",
        repo: REPO,
        revision: REVISION,
        licence: "MIT",
        network: ModelFile {
            path: BIG,
            bytes: big.len() as u64,
            sha256: sha256(&big),
        },
        tokenizer: ModelFile {
            path: SMALL,
            bytes: small.len() as u64,
            sha256: sha256(&small),
        },
        dims: 8,
        max_tokens: 16,
        pad_id: 0,
        passage_prefix: "",
        query_prefix: "",
    };
    let mut files = HashMap::new();
    files.insert(format!("/{REPO}/resolve/{REVISION}/{SMALL}"), small);
    files.insert(format!("/{REPO}/resolve/{REVISION}/{BIG}"), big);
    (spec, files)
}

fn download(
    server: &Server,
    spec: &ModelSpec,
    dir: &Path,
    stop: &AtomicBool,
    on_progress: &mut dyn FnMut(DownloadProgress),
) -> wren_index::Result<()> {
    download_model_from(&server.host, spec, dir, stop, on_progress)
}

#[test]
fn a_model_is_downloaded_checked_and_not_fetched_twice() {
    let (spec, files) = made_up_model();
    let server = serve(files.clone(), true);
    let dir = tempfile::tempdir().unwrap();
    let dir = dir.path().join("models/made-up");
    assert!(!model_is_downloaded(&spec, &dir));

    let mut reports: Vec<DownloadProgress> = Vec::new();
    download(&server, &spec, &dir, &AtomicBool::new(false), &mut |p| {
        reports.push(p)
    })
    .unwrap();

    // The files are there, byte for byte, and nothing else.
    assert!(model_is_downloaded(&spec, &dir));
    for file in spec.files() {
        let want = &files[&format!("/{REPO}/resolve/{REVISION}/{}", file.path)];
        assert_eq!(&fs::read(dir.join(file.path)).unwrap(), want);
        assert!(!dir.join(format!("{}.part", file.path)).exists());
    }

    // Progress only goes up, and ends at the full size.
    let total = spec.download_bytes();
    assert!(reports.len() >= 5, "{}", reports.len());
    assert!(reports
        .windows(2)
        .all(|w| w[0].done_bytes <= w[1].done_bytes));
    assert!(reports.iter().all(|p| p.total_bytes == total));
    assert_eq!(reports.last().unwrap().done_bytes, total);
    assert_eq!(reports.last().unwrap().file, BIG);

    // What the server saw: only the two pinned files, asked for with no
    // token, no cookie and no name of the app or the user.
    let seen = server.seen();
    assert_eq!(seen.len(), 2);
    assert_eq!(seen[0].path, format!("/{REPO}/resolve/{REVISION}/{SMALL}"));
    assert_eq!(seen[1].path, format!("/{REPO}/resolve/{REVISION}/{BIG}"));
    for request in &seen {
        for header in &request.headers {
            let name = header.split(':').next().unwrap();
            assert!(
                [
                    "host",
                    "user-agent",
                    "accept",
                    "range",
                    "accept-encoding",
                    "connection"
                ]
                .contains(&name),
                "unexpected header: {header}"
            );
            assert!(!header.contains("wren"), "{header}");
        }
        assert!(request
            .headers
            .contains(&"user-agent: model-fetch/1".to_string()));
    }

    // A second call finds the files right and asks the server nothing.
    download(&server, &spec, &dir, &AtomicBool::new(false), &mut |_| {}).unwrap();
    assert_eq!(server.seen().len(), 2);
}

#[test]
fn a_stopped_download_goes_on_where_it_was() {
    let (spec, files) = made_up_model();
    let server = serve(files.clone(), true);
    let dir = tempfile::tempdir().unwrap();

    // Stop once the big file has passed its first megabyte.
    let stop = AtomicBool::new(false);
    let error = download(&server, &spec, dir.path(), &stop, &mut |p| {
        if p.file == BIG && p.done_bytes > spec.tokenizer.bytes + 1024 * 1024 {
            stop.store(true, Ordering::Relaxed);
        }
    })
    .unwrap_err();
    assert_eq!(error, IndexError::Cancelled);
    assert!(!model_is_downloaded(&spec, dir.path()));

    // What came so far is kept.
    let part = dir.path().join(format!("{BIG}.part"));
    let kept = fs::metadata(&part).unwrap().len();
    assert!(kept >= 1024 * 1024 && kept < spec.network.bytes, "{kept}");
    assert!(!dir.path().join(BIG).exists());

    // The next call asks only for the rest.
    let mut first_report = None;
    download(
        &server,
        &spec,
        dir.path(),
        &AtomicBool::new(false),
        &mut |p| {
            first_report.get_or_insert(p);
        },
    )
    .unwrap();
    let seen = server.seen();
    let last = seen.last().unwrap();
    assert!(last.path.ends_with(BIG));
    assert_eq!(last.range_start, Some(kept));
    // The small file was not asked for again.
    assert_eq!(seen.iter().filter(|s| s.path.ends_with(SMALL)).count(), 1);
    assert_eq!(
        fs::read(dir.path().join(BIG)).unwrap(),
        files[&format!("/{REPO}/resolve/{REVISION}/{BIG}")]
    );
    assert!(!part.exists());
    assert_eq!(first_report.unwrap().done_bytes, spec.tokenizer.bytes);
}

#[test]
fn a_server_that_stops_answering_does_not_hold_the_download() {
    let (spec, files) = made_up_model();
    // The big file stops after 1 MB and the line stays open.
    let hang = Arc::new(Mutex::new(Some(1024 * 1024)));
    let server = serve_with(files, true, Some(hang.clone()));
    let dir = tempfile::tempdir().unwrap();
    let part = dir.path().join(format!("{BIG}.part"));

    // 1. The person stops it (signs out, turns smart search off) while it
    //    hangs: the call comes back at once, not after the long timeout.
    let stop = Arc::new(AtomicBool::new(false));
    let (host, folder, flag) = (server.host.clone(), dir.path().to_path_buf(), stop.clone());
    let running =
        thread::spawn(move || download_model_from(&host, &spec, &folder, &flag, &mut |_| {}));
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(20);
    while fs::metadata(&part).map(|m| m.len()).unwrap_or(0) < 1024 * 1024 {
        assert!(
            std::time::Instant::now() < deadline,
            "the download never got going"
        );
        thread::sleep(std::time::Duration::from_millis(20));
    }
    // It hangs now. Give it a moment to be sure, then stop it.
    thread::sleep(std::time::Duration::from_millis(300));
    assert!(!running.is_finished());
    let asked = std::time::Instant::now();
    stop.store(true, Ordering::Relaxed);
    let result = running.join().unwrap();
    assert!(matches!(result, Err(IndexError::Cancelled)), "{result:?}");
    assert!(
        asked.elapsed() < std::time::Duration::from_secs(1),
        "stopping took {:?}",
        asked.elapsed()
    );
    assert_eq!(fs::metadata(&part).unwrap().len(), 1024 * 1024);

    // 2. Nobody stops it: it gives up by itself when no byte came for the
    //    time it was told to wait, and keeps what it has.
    let started = std::time::Instant::now();
    let result = download_model_from_within(
        &server.host,
        &spec,
        dir.path(),
        &AtomicBool::new(false),
        &mut |_| {},
        std::time::Duration::from_millis(700),
    );
    assert!(matches!(result, Err(IndexError::Download(_))), "{result:?}");
    assert!(
        started.elapsed() < std::time::Duration::from_secs(5),
        "giving up took {:?}",
        started.elapsed()
    );
    // It asked for the rest only: the first megabyte was kept, and one more
    // came before the line went quiet again.
    assert_eq!(fs::metadata(&part).unwrap().len(), 2 * 1024 * 1024);

    // 3. The line is back: the next try goes on from there and ends well.
    *hang.lock().unwrap() = None;
    download_model_from(
        &server.host,
        &spec,
        dir.path(),
        &AtomicBool::new(false),
        &mut |_| {},
    )
    .unwrap();
    assert!(model_is_downloaded(&spec, dir.path()));
    let starts: Vec<u64> = server
        .seen()
        .iter()
        .filter(|s| s.path.ends_with(BIG))
        .filter_map(|s| s.range_start)
        .collect();
    assert_eq!(starts, [0, 1024 * 1024, 2 * 1024 * 1024]);
}

#[test]
fn two_downloads_into_one_folder_both_end_well() {
    let (spec, files) = made_up_model();
    let server = serve(files.clone(), true);
    let dir = tempfile::tempdir().unwrap();
    let dir = dir.path().join("models/made-up");

    // Four callers start at the same moment, like a double click on "turn
    // on" or two windows of the app.
    let callers = 4;
    let start = std::sync::Barrier::new(callers);
    let results: Vec<(wren_index::Result<()>, Vec<DownloadProgress>)> = thread::scope(|scope| {
        let handles: Vec<_> = (0..callers)
            .map(|_| {
                scope.spawn(|| {
                    let mut reports = Vec::new();
                    start.wait();
                    let result =
                        download(&server, &spec, &dir, &AtomicBool::new(false), &mut |p| {
                            reports.push(p)
                        });
                    (result, reports)
                })
            })
            .collect();
        handles.into_iter().map(|h| h.join().unwrap()).collect()
    });

    // Every caller ends well, and its last report is the full size.
    let total = spec.download_bytes();
    for (result, reports) in &results {
        assert_eq!(result, &Ok(()));
        assert!(reports
            .windows(2)
            .all(|w| w[0].done_bytes <= w[1].done_bytes));
        assert_eq!(reports.last().unwrap().done_bytes, total);
    }
    // The files are the pinned ones, with no half file left.
    assert!(model_is_downloaded(&spec, &dir));
    for file in spec.files() {
        let want = &files[&format!("/{REPO}/resolve/{REVISION}/{}", file.path)];
        assert_eq!(&fs::read(dir.join(file.path)).unwrap(), want);
        assert!(!dir.join(format!("{}.part", file.path)).exists());
    }
    // Only one of them asked the server: each file once.
    assert_eq!(server.seen().len(), 2);

    // The folder is free again: one more call ends at once.
    download(&server, &spec, &dir, &AtomicBool::new(false), &mut |_| {}).unwrap();
    assert_eq!(server.seen().len(), 2);
}

#[test]
fn a_download_that_waits_for_another_one_can_be_stopped() {
    let (spec, files) = made_up_model();
    let server = serve(files, true);
    let dir = tempfile::tempdir().unwrap();

    // The first download is held inside its first report, so it keeps the
    // folder until we let it go.
    let (in_report, entered) = std::sync::mpsc::channel::<()>();
    let (let_go, released) = std::sync::mpsc::channel::<()>();
    thread::scope(|scope| {
        let (server, spec, dir) = (&server, &spec, dir.path());
        let first = scope.spawn(move || {
            let mut held = false;
            download(server, spec, dir, &AtomicBool::new(false), &mut |_| {
                if !held {
                    held = true;
                    in_report.send(()).unwrap();
                    released.recv().unwrap();
                }
            })
        });
        entered.recv().unwrap();

        // The second one waits. It says how far the first one is, and
        // ends as "stopped" when asked to.
        let stop = AtomicBool::new(false);
        let mut waits = 0;
        let error = download(server, spec, dir, &stop, &mut |p| {
            assert_eq!(p.total_bytes, spec.download_bytes());
            waits += 1;
            stop.store(true, Ordering::Relaxed);
        })
        .unwrap_err();
        assert_eq!(error, IndexError::Cancelled);
        assert_eq!(waits, 1);

        // The first one was not disturbed.
        let_go.send(()).unwrap();
        first.join().unwrap().unwrap();
    });
    assert!(model_is_downloaded(&spec, dir.path()));
}

#[test]
fn a_download_waits_for_another_program_that_holds_the_folder() {
    let (spec, files) = made_up_model();
    let server = serve(files, true);
    let dir = tempfile::tempdir().unwrap();

    // Another program that downloads into this folder holds the lock on
    // its lock file. Here the test plays that program.
    let other = fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(dir.path().join(".download.lock"))
        .unwrap();
    other.lock().unwrap();

    let waited = AtomicBool::new(false);
    thread::scope(|scope| {
        let ours = scope.spawn(|| {
            download(
                &server,
                &spec,
                dir.path(),
                &AtomicBool::new(false),
                &mut |_| {
                    waited.store(true, Ordering::Relaxed);
                },
            )
        });
        // It waits: it reports, but asks the server nothing and writes
        // nothing.
        while !waited.load(Ordering::Relaxed) {
            thread::sleep(std::time::Duration::from_millis(20));
        }
        thread::sleep(std::time::Duration::from_millis(300));
        assert!(server.seen().is_empty());
        assert!(!dir.path().join(format!("{SMALL}.part")).exists());
        assert!(!ours.is_finished());

        // The other program is done: now it is our turn.
        other.unlock().unwrap();
        ours.join().unwrap().unwrap();
    });
    assert!(model_is_downloaded(&spec, dir.path()));
    assert_eq!(server.seen().len(), 2);
}

#[test]
fn a_file_with_the_wrong_content_is_refused_and_removed() {
    let (spec, mut files) = made_up_model();
    // Same size, other bytes: as if someone swapped the file on the way.
    let big_path = format!("/{REPO}/resolve/{REVISION}/{BIG}");
    files.insert(big_path, noise(spec.network.bytes as usize, 99));
    let server = serve(files, true);
    let dir = tempfile::tempdir().unwrap();

    let error = download(
        &server,
        &spec,
        dir.path(),
        &AtomicBool::new(false),
        &mut |_| {},
    )
    .unwrap_err();
    assert_eq!(error, IndexError::ModelCheckFailed(BIG.to_string()));
    assert!(!error.user_message().is_empty());
    // The bad file is gone, in both forms. The good small file stays.
    assert!(!dir.path().join(BIG).exists());
    assert!(!dir.path().join(format!("{BIG}.part")).exists());
    assert!(dir.path().join(SMALL).exists());
    assert!(!model_is_downloaded(&spec, dir.path()));
}

#[test]
fn a_damaged_file_on_disk_is_fetched_again() {
    let (spec, files) = made_up_model();
    let server = serve(files.clone(), true);
    let dir = tempfile::tempdir().unwrap();
    download(
        &server,
        &spec,
        dir.path(),
        &AtomicBool::new(false),
        &mut |_| {},
    )
    .unwrap();

    // Right size, wrong bytes.
    fs::write(
        dir.path().join(SMALL),
        noise(spec.tokenizer.bytes as usize, 42),
    )
    .unwrap();
    assert!(model_is_downloaded(&spec, dir.path())); // the fast check cannot see it
    download(
        &server,
        &spec,
        dir.path(),
        &AtomicBool::new(false),
        &mut |_| {},
    )
    .unwrap();
    assert_eq!(
        fs::read(dir.path().join(SMALL)).unwrap(),
        files[&format!("/{REPO}/resolve/{REVISION}/{SMALL}")]
    );
    // Only the damaged file was fetched again.
    assert_eq!(server.seen().len(), 3);
}

#[test]
fn a_server_that_cannot_send_parts_still_works() {
    let (spec, files) = made_up_model();
    let server = serve(files, false);
    let dir = tempfile::tempdir().unwrap();
    // A half file from an earlier try must not end up in front of the
    // whole file the server now sends.
    fs::create_dir_all(dir.path().join("onnx")).unwrap();
    fs::write(dir.path().join(format!("{BIG}.part")), noise(1000, 7)).unwrap();

    download(
        &server,
        &spec,
        dir.path(),
        &AtomicBool::new(false),
        &mut |_| {},
    )
    .unwrap();
    assert!(model_is_downloaded(&spec, dir.path()));
}

/// A web server that answers every request with "200" and `body`, the way a
/// Wi-Fi with a sign-in page does. With `say_length == false` it does not
/// say how long the answer is. Counts the requests.
fn serve_always(body: Vec<u8>, say_length: bool) -> (String, Arc<std::sync::atomic::AtomicUsize>) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let host = format!("http://{}", listener.local_addr().unwrap());
    let asked = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let count = asked.clone();
    thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { break };
            let mut request = Vec::new();
            let mut byte = [0u8; 1];
            while !request.ends_with(b"\r\n\r\n") {
                if stream.read(&mut byte).unwrap_or(0) == 0 {
                    break;
                }
                request.push(byte[0]);
            }
            count.fetch_add(1, Ordering::SeqCst);
            let length = if say_length {
                format!("Content-Length: {}\r\n", body.len())
            } else {
                String::new()
            };
            let head = format!("HTTP/1.1 200 OK\r\n{length}Connection: close\r\n\r\n");
            let _ = stream.write_all(head.as_bytes());
            let _ = stream.write_all(&body);
        }
    });
    (host, asked)
}

#[test]
fn a_whole_file_answer_that_is_too_short_ends_the_try_after_one_request() {
    let (spec, _) = made_up_model();
    for say_length in [true, false] {
        let (host, asked) = serve_always(b"<html>Please sign in</html>".to_vec(), say_length);
        let dir = tempfile::tempdir().unwrap();
        let part = dir.path().join(format!("{SMALL}.part"));
        fs::write(&part, noise(1000, 7)).unwrap();
        // In a thread of its own: before the fix this never came back.
        let (tx, rx) = std::sync::mpsc::channel();
        let folder = dir.path().to_path_buf();
        let stop = Arc::new(AtomicBool::new(false));
        let halt = stop.clone();
        thread::spawn(move || {
            let _ = tx.send(download_model_from(
                &host,
                &spec,
                &folder,
                &halt,
                &mut |_| {},
            ));
        });
        let result = rx.recv_timeout(std::time::Duration::from_secs(10));
        stop.store(true, Ordering::SeqCst);
        let error = result.expect("the try ends by itself").unwrap_err();
        assert!(matches!(error, IndexError::Download(_)), "{error:?}");
        assert_eq!(asked.load(Ordering::SeqCst), 1, "says length: {say_length}");
        // Nothing of the wrong answer is taken for a part of the file.
        let kept = fs::read(&part).unwrap();
        if say_length {
            assert_eq!(kept, noise(1000, 7), "what was here is kept");
        } else {
            assert!(kept.is_empty());
        }
    }
}

#[test]
fn a_missing_file_on_the_server_is_a_plain_error() {
    let (spec, mut files) = made_up_model();
    files.remove(&format!("/{REPO}/resolve/{REVISION}/{BIG}"));
    let server = serve(files, true);
    let dir = tempfile::tempdir().unwrap();
    let error = download(
        &server,
        &spec,
        dir.path(),
        &AtomicBool::new(false),
        &mut |_| {},
    )
    .unwrap_err();
    assert!(
        matches!(&error, IndexError::Download(why) if why.contains("404")),
        "{error:?}"
    );
    assert!(error.user_message().contains("did not finish"));

    // No server at all.
    let nowhere = Server {
        host: "http://127.0.0.1:9".into(),
        seen: Arc::default(),
    };
    let error = download(
        &nowhere,
        &spec,
        dir.path(),
        &AtomicBool::new(false),
        &mut |_| {},
    )
    .unwrap_err();
    assert!(matches!(error, IndexError::Download(_)), "{error:?}");
}

#[test]
fn remove_model_deletes_whole_and_half_files() {
    let (spec, files) = made_up_model();
    let server = serve(files, true);
    let dir = tempfile::tempdir().unwrap();
    download(
        &server,
        &spec,
        dir.path(),
        &AtomicBool::new(false),
        &mut |_| {},
    )
    .unwrap();
    fs::write(dir.path().join(format!("{BIG}.part")), b"half").unwrap();

    remove_model(&spec, dir.path()).unwrap();
    assert!(!model_is_downloaded(&spec, dir.path()));
    assert!(!dir.path().join(SMALL).exists());
    assert!(!dir.path().join(BIG).exists());
    assert!(!dir.path().join(format!("{BIG}.part")).exists());
    // Twice is fine.
    remove_model(&spec, dir.path()).unwrap();
}

#[test]
fn a_model_that_is_missing_or_changed_is_never_loaded() {
    let (spec, files) = made_up_model();
    let dir = tempfile::tempdir().unwrap();
    let model = LocalModel::new(spec, dir.path(), ModelOptions::default());
    assert!(!model.is_loaded());
    assert_eq!(model.dims(), 8);
    assert!(model.id().starts_with("made-up@0123456789ab/"));

    // Nothing on disk.
    assert_eq!(
        model.load().unwrap_err(),
        IndexError::ModelMissing(SMALL.to_string())
    );

    // The first file is there but not the pinned one.
    fs::write(
        dir.path().join(SMALL),
        noise(spec.tokenizer.bytes as usize, 42),
    )
    .unwrap();
    assert_eq!(
        model.load().unwrap_err(),
        IndexError::ModelCheckFailed(SMALL.to_string())
    );
    fs::write(dir.path().join(SMALL), b"short").unwrap();
    assert_eq!(
        model.load().unwrap_err(),
        IndexError::ModelCheckFailed(SMALL.to_string())
    );

    // The pinned bytes pass the check. (They are noise, not a real
    // tokenizer, so loading then fails as a broken model, not as a file
    // that failed its check.)
    let server = serve(files, true);
    download(
        &server,
        &spec,
        dir.path(),
        &AtomicBool::new(false),
        &mut |_| {},
    )
    .unwrap();
    assert!(matches!(model.load().unwrap_err(), IndexError::Model(_)));
    assert!(!model.is_loaded());
}

#[test]
fn search_falls_back_to_words_when_the_model_cannot_load() {
    let (spec, _) = made_up_model();
    let model_dir = tempfile::tempdir().unwrap();
    let dir = tempfile::tempdir().unwrap();
    let index = Index::open(dir.path(), &[1; 32]).unwrap();
    index
        .upsert(&[Piece {
            id: "$1".into(),
            source_id: "!room:wren.test".into(),
            text: "the launch is on friday".into(),
            ..Piece::default()
        }])
        .unwrap();
    index
        .set_embedder(Some(Arc::new(LocalModel::new(
            spec,
            model_dir.path(),
            ModelOptions::default(),
        ))))
        .unwrap();

    let found = index.search(&Query::new("launch")).unwrap();
    assert_eq!(found.hits.len(), 1);
    assert!(!found.used_meaning);
    // The background work says what is wrong, and loses nothing.
    let error = index
        .embed_waiting(&AtomicBool::new(false), &mut |_| {})
        .unwrap_err();
    assert!(matches!(error, IndexError::ModelMissing(_)));
    assert_eq!(index.stats().unwrap().waiting, 1);
}
