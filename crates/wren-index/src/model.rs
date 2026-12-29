//! The real model: which files it is, how they get onto the disk, and how
//! they turn text into meaning numbers.
//!
//! - **Pinned.** A [`ModelSpec`] names one exact revision of a model and
//!   the size and SHA-256 of each file. A file that does not match is
//!   never used.
//! - **Private.** The download is a plain GET of the pinned files. No
//!   account, no token, no cookies, nothing about the user or the device.
//!   After the download the model never touches the network.
//! - **Pure Rust.** The model runs on `tract` (MIT/Apache-2.0). There is
//!   no ready-made C++ library to fetch or bundle, so it builds the same
//!   way on macOS (Apple silicon and Intel), Windows and Linux.

use std::{
    collections::HashSet,
    fs::{self, File, OpenOptions, TryLockError},
    io::{self, BufReader, Read, Write},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{self, RecvTimeoutError},
        Arc, Mutex,
    },
    thread,
    time::{Duration, Instant},
};

use sha2::{Digest, Sha256};
use tokenizers::{Tokenizer, TruncationParams};
use tract_onnx::prelude::*;

use crate::{
    embed::{EmbedFor, Embedder},
    error::{IndexError, Result},
};

/// Where models are downloaded from when the app does not say.
pub const DEFAULT_MODEL_HOST: &str = "https://huggingface.co";

/// What the download says it is. Nothing about the app, the user or the
/// device.
const USER_AGENT: &str = "model-fetch/1";

/// The download asks for this many bytes at a time. A stuck connection
/// then fails after [`REQUEST_TIMEOUT`] and the next try goes on from
/// where it stopped.
const DOWNLOAD_STEP: u64 = 8 * 1024 * 1024;
/// One step may take this long. That is 23 KB a second: a line slower
/// than that fails, and the next try goes on from the bytes it got.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(360);
/// A download that gets no byte for this long is given up (the Wi-Fi went
/// away, the server hangs). The next try goes on from the bytes that came.
const STALL: Duration = Duration::from_secs(20);
/// While it waits for bytes, a download looks at its stop flag this often.
const STOP_CHECK: Duration = Duration::from_millis(100);

/// The lock file of a model folder. Whoever holds its lock is the one
/// download that may write into the folder. It is empty and stays there.
const LOCK_FILE: &str = ".download.lock";
/// How often a download that waits for another one looks again.
const LOCK_WAIT: Duration = Duration::from_millis(200);

/// The folders this process is downloading into right now.
static BUSY: Mutex<Option<HashSet<PathBuf>>> = Mutex::new(None);

/// Texts given to the model in one go. Small steps were fastest in our
/// measurements, and keep memory flat.
const BATCH: usize = 8;

/// One file of a model.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ModelFile {
    /// Path inside the model's repo, and inside the model folder on disk.
    pub path: &'static str,
    /// Size in bytes.
    pub bytes: u64,
    /// SHA-256 of the file, 64 hex digits, lower case.
    pub sha256: &'static str,
}

/// One exact model: where it comes from and what its files must be.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ModelSpec {
    /// Short name, for people.
    pub name: &'static str,
    /// The repo on the model host: `owner/name`.
    pub repo: &'static str,
    /// The exact commit of the repo. Never a branch name: a branch can
    /// change, a commit cannot.
    pub revision: &'static str,
    /// The licence of the model. Only MIT and Apache-2.0 are used.
    pub licence: &'static str,
    /// The network itself, in ONNX format.
    pub network: ModelFile,
    /// The file that says how text is cut into word pieces.
    pub tokenizer: ModelFile,
    /// How many numbers one vector has.
    pub dims: usize,
    /// How many word pieces the model reads. Longer text is cut off.
    pub max_tokens: usize,
    /// The number of the "nothing here" word piece, for filling up shorter
    /// texts in a batch.
    pub pad_id: i64,
    /// Put in front of every stored text. Some models want one.
    pub passage_prefix: &'static str,
    /// Put in front of every question. Some models want one.
    pub query_prefix: &'static str,
}

/// `sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2`,
/// Apache-2.0, 50+ languages, 384 numbers a vector.
///
/// Picked by test (see `NOTES.md`): with English, Malay and Chinese
/// questions it found 88% of the right pieces in the top 5 by meaning
/// alone, against 68% for `multilingual-e5-small`, and it was much better
/// when question and answer are in different languages.
///
/// Download: 479 MB. Memory while loaded: about 0.8-1.3 GB.
pub const MINILM: ModelSpec = ModelSpec {
    name: "paraphrase-multilingual-MiniLM-L12-v2",
    repo: "sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2",
    revision: "e8f8c211226b894fcb81acc59f3b34ba3efd5f42",
    licence: "Apache-2.0",
    network: ModelFile {
        path: "onnx/model.onnx",
        bytes: 470_301_610,
        sha256: "10f7a088420252b26caf819236ca2c9d2987afd0fc06fec7553b542a5655a05a",
    },
    tokenizer: ModelFile {
        path: "tokenizer.json",
        bytes: 9_081_518,
        sha256: "2c3387be76557bd40970cec13153b3bbf80407865484b209e655e5e4729076b8",
    },
    dims: 384,
    max_tokens: 128,
    pad_id: 1,
    passage_prefix: "",
    query_prefix: "",
};

impl ModelSpec {
    /// The name the index stores for this model: name, revision and file.
    /// Any change to it makes the index build its meaning numbers again.
    pub fn id(&self) -> String {
        let revision = self.revision.get(..12).unwrap_or(self.revision);
        format!("{}@{}/{}", self.name, revision, self.network.path)
    }

    /// Both files, the small one first.
    pub fn files(&self) -> [ModelFile; 2] {
        [self.tokenizer, self.network]
    }

    /// Bytes of the whole download.
    pub fn download_bytes(&self) -> u64 {
        self.files().iter().map(|f| f.bytes).sum()
    }
}

/// How far a download is.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DownloadProgress {
    /// Bytes on disk so far, over all files.
    pub done_bytes: u64,
    /// Bytes of the whole download.
    pub total_bytes: u64,
    /// The file being worked on.
    pub file: String,
}

/// True when all files of the model are in `dir` with the right size.
///
/// Fast: it does not read the files. The real check (SHA-256) happens when
/// the model is loaded.
pub fn model_is_downloaded(spec: &ModelSpec, dir: impl AsRef<Path>) -> bool {
    spec.files()
        .iter()
        .all(|file| fs::metadata(dir.as_ref().join(file.path)).is_ok_and(|m| m.len() == file.bytes))
}

/// Deletes the model's files from `dir`, also half-downloaded ones. The
/// small empty lock file of the folder stays: another program may hold
/// it. Stop your own download first; one that still runs ends with an
/// error.
pub fn remove_model(spec: &ModelSpec, dir: impl AsRef<Path>) -> Result<()> {
    for file in spec.files() {
        for path in [dir.as_ref().join(file.path), part_path(dir.as_ref(), &file)] {
            match fs::remove_file(path) {
                Ok(()) => {}
                Err(e) if e.kind() == io::ErrorKind::NotFound => {}
                Err(e) => return Err(e.into()),
            }
        }
    }
    Ok(())
}

/// Downloads the model into `dir` from [`DEFAULT_MODEL_HOST`]. See
/// [`download_model_from`].
pub fn download_model(
    spec: &ModelSpec,
    dir: impl AsRef<Path>,
    stop: &AtomicBool,
    on_progress: &mut dyn FnMut(DownloadProgress),
) -> Result<()> {
    download_model_from(DEFAULT_MODEL_HOST, spec, dir, stop, on_progress)
}

/// Downloads the model's files into `dir` (made if missing).
///
/// - **Blocks** until done: run it on a background thread. Do not call it
///   from inside async code; use a plain thread or `spawn_blocking`.
/// - **Progress:** `on_progress` is called about once every megabyte.
/// - **Cancel:** set `stop` to `true`. The call ends with
///   [`IndexError::Cancelled`] within a fraction of a second, also when
///   the connection hangs.
/// - **A dead line:** when no byte comes for 20 seconds the call fails
///   with [`IndexError::Download`]. Call it again to go on.
/// - **Resume:** what was downloaded stays on disk (as `<file>.part`).
///   The next call goes on from there, also after a crash or a lost
///   connection.
/// - **Checked:** every finished file is compared with the size and
///   SHA-256 in `spec`. A wrong file is deleted and the call fails with
///   [`IndexError::ModelCheckFailed`]. Files that are already there and
///   right are not downloaded again.
/// - **One at a time:** only one download writes into a folder. A second
///   call for the same folder, from this program or from another one,
///   waits until the first has ended, reports how far that one is, and
///   then finds the files there (or goes on where the first one stopped).
///   Setting `stop` also ends the wait.
///
/// `host` is the start of the address, like `https://huggingface.co` or a
/// mirror the team runs itself. The address of a file is
/// `<host>/<repo>/resolve/<revision>/<path>`. With an `https://` host,
/// plain `http://` is refused, also after a redirect.
///
/// The request carries no token, no cookie and no name of the app.
pub fn download_model_from(
    host: &str,
    spec: &ModelSpec,
    dir: impl AsRef<Path>,
    stop: &AtomicBool,
    on_progress: &mut dyn FnMut(DownloadProgress),
) -> Result<()> {
    download_model_from_within(host, spec, dir, stop, on_progress, STALL)
}

/// [`download_model_from`] with its own wait for a line that went dead.
/// For tests, so they need not wait the usual 20 seconds.
#[doc(hidden)]
pub fn download_model_from_within(
    host: &str,
    spec: &ModelSpec,
    dir: impl AsRef<Path>,
    stop: &AtomicBool,
    on_progress: &mut dyn FnMut(DownloadProgress),
    stall: Duration,
) -> Result<()> {
    let dir = dir.as_ref();
    let host = host.trim_end_matches('/');
    fs::create_dir_all(dir)?;
    // What the caller is told never goes down, also when this call first
    // watched another download and then looks at the files itself.
    let mut highest = 0;
    let on_progress = &mut |mut progress: DownloadProgress| {
        highest = progress.done_bytes.max(highest);
        progress.done_bytes = highest;
        on_progress(progress);
    };
    let _turn = Turn::wait(spec, dir, stop, on_progress)?;
    let client = reqwest::blocking::Client::builder()
        .user_agent(USER_AGENT)
        .connect_timeout(Duration::from_secs(30))
        .timeout(REQUEST_TIMEOUT)
        .https_only(host.starts_with("https://"))
        .build()
        .map_err(|e| IndexError::Download(e.to_string()))?;

    let total_bytes = spec.download_bytes();
    let mut done_before = 0;
    for file in spec.files() {
        let target = dir.join(file.path);
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent)?;
        }
        let mut report = |done_in_file: u64| {
            on_progress(DownloadProgress {
                done_bytes: done_before + done_in_file,
                total_bytes,
                file: file.path.to_string(),
            });
        };

        // Already there and right? Then there is nothing to do.
        if fs::metadata(&target).is_ok_and(|m| m.len() == file.bytes) {
            if sha256_of_file(&target)? == file.sha256 {
                report(file.bytes);
                done_before += file.bytes;
                continue;
            }
            fs::remove_file(&target)?;
        }

        let part = part_path(dir, &file);
        let url = format!(
            "{host}/{}/resolve/{}/{}",
            spec.repo, spec.revision, file.path
        );
        fetch(&client, &url, &part, file.bytes, stop, stall, &mut report)?;

        // Checking a big file takes a second or two: a stop ends that too.
        if sha256_unless_stopped(&part, stop)? != file.sha256 {
            fs::remove_file(&part)?;
            return Err(IndexError::ModelCheckFailed(file.path.to_string()));
        }
        if stop.load(Ordering::Relaxed) {
            return Err(IndexError::Cancelled);
        }
        fs::rename(&part, &target)?;
        report(file.bytes);
        done_before += file.bytes;
    }
    Ok(())
}

/// The right to write into one model folder. Given back when dropped, and
/// by the system when the program dies.
struct Turn {
    dir: PathBuf,
    /// Holds the lock on the folder's lock file against other programs.
    _lock: Option<File>,
}

impl Turn {
    /// Waits until no other download writes into `dir`, in this program
    /// or in another one. While it waits it reports how far the other
    /// download is.
    fn wait(
        spec: &ModelSpec,
        dir: &Path,
        stop: &AtomicBool,
        on_progress: &mut dyn FnMut(DownloadProgress),
    ) -> Result<Turn> {
        // The same folder under two names is still one folder.
        let name = fs::canonicalize(dir).unwrap_or_else(|_| dir.to_path_buf());
        let mut pause = || -> Result<()> {
            if stop.load(Ordering::Relaxed) {
                return Err(IndexError::Cancelled);
            }
            on_progress(on_disk(spec, dir));
            thread::sleep(LOCK_WAIT);
            Ok(())
        };

        // First the other threads of this program.
        loop {
            let mut busy = BUSY.lock().unwrap_or_else(|p| p.into_inner());
            if busy.get_or_insert_with(HashSet::new).insert(name.clone()) {
                break;
            }
            drop(busy);
            pause()?;
        }
        let mut turn = Turn {
            dir: name,
            _lock: None,
        };

        // Then other programs, through a lock on a file in the folder.
        let file = OpenOptions::new()
            .create(true)
            .append(true)
            .open(dir.join(LOCK_FILE))?;
        loop {
            match file.try_lock() {
                Ok(()) => {
                    turn._lock = Some(file);
                    break;
                }
                Err(TryLockError::WouldBlock) => pause()?,
                // A disk that cannot lock files (some network drives). Go
                // on with the guard inside this program only.
                Err(TryLockError::Error(_)) => break,
            }
        }
        Ok(turn)
    }
}

impl Drop for Turn {
    fn drop(&mut self) {
        if let Some(busy) = BUSY.lock().unwrap_or_else(|p| p.into_inner()).as_mut() {
            busy.remove(&self.dir);
        }
    }
}

/// How much of the model is in the folder right now, whole files and
/// half ones.
fn on_disk(spec: &ModelSpec, dir: &Path) -> DownloadProgress {
    let size = |path: PathBuf| fs::metadata(path).map(|m| m.len()).unwrap_or(0);
    let mut done_bytes = 0;
    let mut current = spec.tokenizer.path;
    for file in spec.files() {
        let whole = size(dir.join(file.path)) == file.bytes;
        done_bytes += if whole {
            file.bytes
        } else {
            size(part_path(dir, &file)).min(file.bytes)
        };
        current = file.path;
        if !whole {
            break;
        }
    }
    DownloadProgress {
        done_bytes,
        total_bytes: spec.download_bytes(),
        file: current.to_string(),
    }
}

/// Where the half-downloaded copy of a file lives.
fn part_path(dir: &Path, file: &ModelFile) -> PathBuf {
    dir.join(format!("{}.part", file.path))
}

/// What the thread that talks to the server tells the one that writes.
enum Came {
    /// The server does not do ranges and sends the whole file from its
    /// first byte: what is on disk so far is thrown away.
    FromTheStart,
    Bytes(Vec<u8>),
    /// The whole file came.
    End,
    Failed(IndexError),
}

/// Gets one file in steps, adding to what `part` already holds.
///
/// A read from the network cannot be interrupted. So a helper thread does
/// the reading and hands the bytes over, and this thread writes them and
/// keeps an eye on the stop flag and on the clock. When this thread gives
/// up, the helper ends by itself as soon as its read comes back, at the
/// latest after [`REQUEST_TIMEOUT`]. It holds no file and no lock.
fn fetch(
    client: &reqwest::blocking::Client,
    url: &str,
    part: &Path,
    size: u64,
    stop: &AtomicBool,
    stall: Duration,
    report: &mut dyn FnMut(u64),
) -> Result<()> {
    let mut have = fs::metadata(part).map(|m| m.len()).unwrap_or(0);
    if have > size {
        // Not ours, or from another revision. Start over.
        fs::remove_file(part)?;
        have = 0;
    }
    let mut out = OpenOptions::new().create(true).append(true).open(part)?;
    let mut last_report = have;
    report(have);
    if have >= size {
        return Ok(());
    }

    // A small queue: the helper never runs far ahead of the disk.
    let (tx, rx) = mpsc::sync_channel::<Came>(8);
    {
        let (client, url) = (client.clone(), url.to_owned());
        thread::Builder::new()
            .name("model-fetch".into())
            .spawn(move || {
                if let Err(error) = read_from_server(&client, &url, have, size, &tx) {
                    let _ = tx.send(Came::Failed(error));
                }
            })?;
    }

    let mut last_byte = Instant::now();
    loop {
        if stop.load(Ordering::Relaxed) {
            out.flush()?;
            return Err(IndexError::Cancelled);
        }
        match rx.recv_timeout(STOP_CHECK) {
            Ok(Came::FromTheStart) => {
                out.set_len(0)?;
                have = 0;
                last_report = 0;
                last_byte = Instant::now();
            }
            Ok(Came::Bytes(bytes)) => {
                out.write_all(&bytes)?;
                have += bytes.len() as u64;
                last_byte = Instant::now();
                if have - last_report >= 1024 * 1024 {
                    last_report = have;
                    report(have);
                }
            }
            Ok(Came::End) => break,
            Ok(Came::Failed(error)) => {
                out.flush()?;
                return Err(error);
            }
            Err(RecvTimeoutError::Timeout) => {
                if last_byte.elapsed() >= stall {
                    out.flush()?;
                    return Err(IndexError::Download(
                        "the server stopped answering".to_string(),
                    ));
                }
            }
            Err(RecvTimeoutError::Disconnected) => {
                out.flush()?;
                return Err(IndexError::Download("the download broke off".to_string()));
            }
        }
    }
    out.flush()?;
    out.sync_all()?;
    Ok(())
}

/// The helper of [`fetch`]: asks the server for the file from byte `have`
/// on, a step at a time, and hands over what comes. Ends when the other
/// side stopped listening.
fn read_from_server(
    client: &reqwest::blocking::Client,
    url: &str,
    mut have: u64,
    size: u64,
    tx: &mpsc::SyncSender<Came>,
) -> Result<()> {
    let gone = || IndexError::Cancelled;
    while have < size {
        let last = (have + DOWNLOAD_STEP).min(size) - 1;
        let mut response = client
            .get(url)
            .header(reqwest::header::RANGE, format!("bytes={have}-{last}"))
            .send()
            .map_err(|e| IndexError::Download(describe(&e)))?;
        let status = response.status();
        let whole = status == reqwest::StatusCode::OK;
        if whole {
            // The server does not do ranges and sends the whole file. An
            // answer that says it is shorter is not the file: a Wi-Fi with
            // a sign-in page answers like that. What is here is kept.
            if response.content_length().is_some_and(|len| len != size) {
                return Err(IndexError::Download(
                    "the server sent something else than the file".into(),
                ));
            }
            tx.send(Came::FromTheStart).map_err(|_| gone())?;
            have = 0;
        } else if status != reqwest::StatusCode::PARTIAL_CONTENT {
            return Err(IndexError::Download(format!("the server said {status}")));
        }
        let before = have;
        let mut buffer = vec![0u8; 64 * 1024];
        loop {
            let read = response
                .read(&mut buffer)
                .map_err(|e| IndexError::Download(e.to_string()))?;
            if read == 0 {
                break;
            }
            if have + read as u64 > size {
                return Err(IndexError::Download(
                    "the server sent more than the file should have".into(),
                ));
            }
            tx.send(Came::Bytes(buffer[..read].to_vec()))
                .map_err(|_| gone())?;
            have += read as u64;
        }
        if whole && have < size {
            // It ended too early. Asking again would bring the whole file
            // from its first byte once more, so this try is over: the
            // caller waits before the next one. The part is of no use.
            tx.send(Came::FromTheStart).map_err(|_| gone())?;
            return Err(IndexError::Download(
                "the file ended before it was whole".into(),
            ));
        }
        if have == before {
            return Err(IndexError::Download("the server sent nothing".into()));
        }
    }
    tx.send(Came::End).map_err(|_| gone())
}

/// A download error in a few words, without the long address.
fn describe(error: &reqwest::Error) -> String {
    if error.is_timeout() {
        return "the server took too long".to_string();
    }
    if error.is_connect() {
        return "could not connect to the server".to_string();
    }
    let mut text = error.to_string();
    if let Some(url) = error.url() {
        text = text.replace(url.as_str(), "the model address");
    }
    text
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn sha256_of_file(path: &Path) -> Result<String> {
    sha256_unless_stopped(path, &AtomicBool::new(false))
}

/// The SHA-256 of a file. Ends with [`IndexError::Cancelled`] when `stop`
/// is set on the way.
fn sha256_unless_stopped(path: &Path, stop: &AtomicBool) -> Result<String> {
    let mut file = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0u8; 1024 * 1024];
    loop {
        if stop.load(Ordering::Relaxed) {
            return Err(IndexError::Cancelled);
        }
        let read = file.read(&mut buffer)?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
    }
    Ok(hex(&hasher.finalize()))
}

/// Reads a file and makes its SHA-256 on the way, so the bytes that were
/// checked are the very bytes that were used.
struct CheckedReader<R> {
    inner: R,
    hasher: Sha256,
    bytes: u64,
}

impl<R: Read> Read for CheckedReader<R> {
    fn read(&mut self, buffer: &mut [u8]) -> io::Result<usize> {
        let read = self.inner.read(buffer)?;
        self.hasher.update(&buffer[..read]);
        self.bytes += read as u64;
        Ok(read)
    }
}

/// Settings for [`LocalModel`].
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ModelOptions {
    /// How many CPU threads the model may use. 1 is the polite default
    /// for work in the background (about 90 pieces a second on an Apple
    /// M1). 4 gave about 120-150. This setting is shared by every
    /// `LocalModel` in the process: the last one loaded wins.
    pub threads: usize,
}

impl Default for ModelOptions {
    fn default() -> Self {
        ModelOptions { threads: 1 }
    }
}

/// A model in memory.
struct Loaded {
    tokenizer: Tokenizer,
    plan: Arc<TypedRunnableModel>,
    /// True when the network wants a third input (BERT's "token types").
    with_types: bool,
}

/// The real [`Embedder`]: a model from a folder on disk, run on the CPU.
///
/// Making one is free. The files are read and checked on first use (about
/// 1-2 seconds), or when you call [`load`](LocalModel::load). While loaded
/// it holds about 0.8-1.3 GB of memory, so call
/// [`unload`](LocalModel::unload) when the background work is done and
/// search has not been used for a while. It loads again by itself.
///
/// Safe to use from several threads at once.
pub struct LocalModel {
    spec: ModelSpec,
    dir: PathBuf,
    options: ModelOptions,
    loaded: Mutex<Option<Arc<Loaded>>>,
}

impl std::fmt::Debug for LocalModel {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("LocalModel")
            .field("model", &self.spec.id())
            .field("dir", &self.dir)
            .finish()
    }
}

impl LocalModel {
    /// A model whose files are (or will be) in `dir`, the folder given to
    /// [`download_model`]. Reads nothing yet.
    pub fn new(spec: ModelSpec, dir: impl Into<PathBuf>, options: ModelOptions) -> LocalModel {
        LocalModel {
            spec,
            dir: dir.into(),
            options,
            loaded: Mutex::new(None),
        }
    }

    /// The model this is.
    pub fn spec(&self) -> &ModelSpec {
        &self.spec
    }

    /// Reads the files into memory now, and checks them.
    ///
    /// - [`IndexError::ModelMissing`]: a file is not there. Download it.
    /// - [`IndexError::ModelCheckFailed`]: a file is not the pinned one.
    ///   It is not used. Remove it and download again.
    pub fn load(&self) -> Result<()> {
        self.loaded().map(|_| ())
    }

    /// Frees the memory. The next use loads the model again.
    pub fn unload(&self) {
        *self.loaded.lock().unwrap_or_else(|p| p.into_inner()) = None;
    }

    /// True while the model is in memory.
    pub fn is_loaded(&self) -> bool {
        self.loaded
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .is_some()
    }

    fn loaded(&self) -> Result<Arc<Loaded>> {
        let mut slot = self.loaded.lock().unwrap_or_else(|p| p.into_inner());
        if let Some(loaded) = slot.as_ref() {
            return Ok(loaded.clone());
        }
        let loaded = Arc::new(self.read_files()?);
        *slot = Some(loaded.clone());
        Ok(loaded)
    }

    fn open(&self, file: &ModelFile) -> Result<File> {
        File::open(self.dir.join(file.path)).map_err(|e| {
            if e.kind() == io::ErrorKind::NotFound {
                IndexError::ModelMissing(file.path.to_string())
            } else {
                e.into()
            }
        })
    }

    fn read_files(&self) -> Result<Loaded> {
        let model_error = |e: &dyn std::fmt::Display| IndexError::Model(e.to_string());

        // The tokenizer: read it all, check it, then use those bytes.
        let file = self.spec.tokenizer;
        let mut bytes = Vec::with_capacity(file.bytes as usize);
        self.open(&file)?.read_to_end(&mut bytes)?;
        if bytes.len() as u64 != file.bytes || hex(&Sha256::digest(&bytes)) != file.sha256 {
            return Err(IndexError::ModelCheckFailed(file.path.to_string()));
        }
        let mut tokenizer = Tokenizer::from_bytes(&bytes).map_err(|e| model_error(&e))?;
        // Longer text is cut off at what the model can read. Filling up
        // short texts is done by us, batch by batch.
        tokenizer
            .with_truncation(Some(TruncationParams {
                max_length: self.spec.max_tokens,
                ..TruncationParams::default()
            }))
            .map_err(|e| model_error(&e))?;
        tokenizer.with_padding(None);
        drop(bytes);

        // The network: 470 MB, so it is hashed while it is read, not
        // loaded twice. It is only used after the hash turned out right.
        let file = self.spec.network;
        let mut reader = CheckedReader {
            inner: BufReader::with_capacity(1024 * 1024, self.open(&file)?),
            hasher: Sha256::new(),
            bytes: 0,
        };
        let parsed = tract_onnx::onnx().model_for_read(&mut reader);
        io::copy(&mut reader, &mut io::sink())?;
        if reader.bytes != file.bytes || hex(&reader.hasher.finalize()) != file.sha256 {
            return Err(IndexError::ModelCheckFailed(file.path.to_string()));
        }
        let model = parsed.map_err(|e| model_error(&e))?;
        let with_types = model.input_outlets().map_err(|e| model_error(&e))?.len() == 3;
        let plan = model
            .into_optimized()
            .and_then(|m| m.into_runnable())
            .map_err(|e| model_error(&e))?;

        if self.options.threads > 1 {
            tract_linalg::multithread::set_default_executor(
                tract_linalg::multithread::Executor::multithread(self.options.threads),
            );
        }
        Ok(Loaded {
            tokenizer,
            plan,
            with_types,
        })
    }

    /// Runs one small batch through the network.
    fn run(&self, loaded: &Loaded, texts: &[&str]) -> Result<Vec<Vec<f32>>> {
        let model_error = |e: &dyn std::fmt::Display| IndexError::Model(e.to_string());

        let encoded = loaded
            .tokenizer
            .encode_batch(texts.to_vec(), true)
            .map_err(|e| model_error(&e))?;

        // All texts of a batch must have the same length: fill up the
        // short ones, and tell the network which places are filler.
        let batch = encoded.len();
        let longest = encoded
            .iter()
            .map(|e| e.get_ids().len())
            .max()
            .unwrap_or(0)
            .max(1);
        let mut ids: Vec<i64> = Vec::with_capacity(batch * longest);
        let mut mask: Vec<i64> = Vec::with_capacity(batch * longest);
        for one in &encoded {
            let n = one.get_ids().len();
            ids.extend(one.get_ids().iter().map(|id| *id as i64));
            ids.extend(std::iter::repeat_n(self.spec.pad_id, longest - n));
            mask.extend(std::iter::repeat_n(1i64, n));
            mask.extend(std::iter::repeat_n(0i64, longest - n));
        }
        let shape = (batch, longest);
        let ids: Tensor = tract_ndarray::Array2::from_shape_vec(shape, ids)
            .map_err(|e| model_error(&e))?
            .into();
        let mask_tensor: Tensor = tract_ndarray::Array2::from_shape_vec(shape, mask.clone())
            .map_err(|e| model_error(&e))?
            .into();
        let mut inputs: TVec<TValue> = tvec!(ids.into(), mask_tensor.into());
        if loaded.with_types {
            let types: Tensor = tract_ndarray::Array2::<i64>::zeros(shape).into();
            inputs.push(types.into());
        }
        let outputs = loaded.plan.run(inputs).map_err(|e| model_error(&e))?;
        let hidden = outputs[0]
            .to_plain_array_view::<f32>()
            .map_err(|e| model_error(&e))?;
        if hidden.ndim() != 3 || hidden.shape()[2] != self.spec.dims {
            return Err(IndexError::Model(
                "the network gave numbers of an unexpected shape".into(),
            ));
        }

        // The vector of a text is the average over its real word pieces
        // (not the filler), made one long ("mean pooling", as this model
        // was trained).
        let mut vectors = Vec::with_capacity(batch);
        for text in 0..batch {
            let mut vector = vec![0f32; self.spec.dims];
            let mut count = 0f32;
            for place in 0..longest {
                if mask[text * longest + place] == 1 {
                    count += 1.0;
                    for (k, sum) in vector.iter_mut().enumerate() {
                        *sum += hidden[[text, place, k]];
                    }
                }
            }
            let mut length = 0f32;
            for x in vector.iter_mut() {
                *x /= count.max(1.0);
                length += *x * *x;
            }
            let length = length.sqrt();
            if length > 0.0 {
                vector.iter_mut().for_each(|x| *x /= length);
            }
            vectors.push(vector);
        }
        Ok(vectors)
    }
}

impl Embedder for LocalModel {
    fn id(&self) -> String {
        self.spec.id()
    }

    fn dims(&self) -> usize {
        self.spec.dims
    }

    /// True while the model is in memory. False also while another thread
    /// is loading it right now.
    fn is_ready(&self) -> bool {
        match self.loaded.try_lock() {
            Ok(slot) => slot.is_some(),
            Err(std::sync::TryLockError::Poisoned(slot)) => slot.into_inner().is_some(),
            Err(std::sync::TryLockError::WouldBlock) => false,
        }
    }

    fn embed(&self, texts: &[String], what: EmbedFor) -> Result<Vec<Vec<f32>>> {
        if texts.is_empty() {
            return Ok(Vec::new());
        }
        let loaded = self.loaded()?;
        let prefix = match what {
            EmbedFor::Passage => self.spec.passage_prefix,
            EmbedFor::Query => self.spec.query_prefix,
        };
        let prefixed: Vec<String>;
        let texts: Vec<&str> = if prefix.is_empty() {
            texts.iter().map(String::as_str).collect()
        } else {
            prefixed = texts.iter().map(|t| format!("{prefix}{t}")).collect();
            prefixed.iter().map(String::as_str).collect()
        };

        // Texts of about the same length go into the same batch, so short
        // ones are not filled up to the length of a long one. This alone
        // made the work about twice as fast.
        let mut order: Vec<usize> = (0..texts.len()).collect();
        order.sort_by_key(|i| texts[*i].len());
        let mut vectors: Vec<Vec<f32>> = vec![Vec::new(); texts.len()];
        for step in order.chunks(BATCH) {
            let batch: Vec<&str> = step.iter().map(|i| texts[*i]).collect();
            for (i, vector) in step.iter().zip(self.run(&loaded, &batch)?) {
                vectors[*i] = vector;
            }
        }
        Ok(vectors)
    }
}
