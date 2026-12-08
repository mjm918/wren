//! Speed on a big doc. Run with:
//!
//! ```sh
//! cargo test --release --test perf -- --ignored --nocapture
//! ```

mod common;

use std::time::{Duration, Instant};

use common::*;
use serde_json::json;
use wren_docs::CoDoc;

const LINE: &str =
    "We keep three plans, and the names are plain so no one has to guess what they get.";

/// A doc of `n` blocks: mostly paragraphs, some headings, to-dos and
/// nested lists, some bold and links.
fn big_doc(n: usize) -> Model {
    let mut blocks = Vec::new();
    let mut i = 0;
    while i < n {
        let id = format!("b{i:05}");
        let mut b = match i % 10 {
            0 => {
                let mut h = Block::new(
                    &id,
                    "heading",
                    Some(vec![Run {
                        text: format!("Part {i}"),
                        attrs: Attrs::new(),
                    }]),
                );
                h.data.insert("level".into(), json!(2));
                h
            }
            3 => {
                let mut t = Block::new(
                    &id,
                    "todo_list",
                    Some(vec![Run {
                        text: format!("Task {i}: check it"),
                        attrs: Attrs::new(),
                    }]),
                );
                t.data.insert("checked".into(), json!(i % 20 == 3));
                t
            }
            5 => Block::new(
                &id,
                "paragraph",
                Some(vec![
                    Run {
                        text: "Bold start ".into(),
                        attrs: json!({"bold": true}).as_object().unwrap().clone(),
                    },
                    Run {
                        text: LINE.into(),
                        attrs: Attrs::new(),
                    },
                    Run {
                        text: " a link".into(),
                        attrs: json!({"href": "https://wren.example"})
                            .as_object()
                            .unwrap()
                            .clone(),
                    },
                ]),
            ),
            _ => Block::para(&id, &format!("{i}: {LINE}")),
        };
        if i % 10 == 7 && i + 1 < n {
            // A list item with one child.
            b.ty = "bulleted_list".into();
            i += 1;
            b.children.push(Block::new(
                &format!("b{i:05}"),
                "bulleted_list",
                Some(vec![Run {
                    text: format!("Inner {i}"),
                    attrs: Attrs::new(),
                }]),
            ));
        }
        blocks.push(b);
        i += 1;
    }
    Model::new(blocks)
}

fn ms(d: Duration) -> String {
    format!("{:.2} ms", d.as_secs_f64() * 1000.0)
}

/// CPU time this thread has used. Unlike the wall clock, it does not grow
/// while the thread waits for a busy CPU.
fn cpu() -> Duration {
    let mut t = libc::timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    unsafe { libc::clock_gettime(libc::CLOCK_THREAD_CPUTIME_ID, &mut t) };
    Duration::new(t.tv_sec as u64, t.tv_nsec as u32)
}

/// Runs `f` and gives its result, its wall time and its CPU time.
fn timed<T>(f: impl FnOnce() -> T) -> (T, Duration, Duration) {
    let (w, c) = (Instant::now(), cpu());
    let out = f();
    (out, w.elapsed(), cpu() - c)
}

fn stats(v: &mut [Duration]) -> String {
    v.sort();
    format!(
        "median {}, min {}, max {}",
        ms(v[v.len() / 2]),
        ms(v[0]),
        ms(v[v.len() - 1])
    )
}

#[test]
#[ignore]
fn big_doc_one_char_change() {
    let mut model = big_doc(2000);
    model.page.id = "page".into();
    let blocks = model.all().len();
    let json = model.json();

    let mut a = CoDoc::new(1);
    let (first, load_wall, load_cpu) = timed(|| a.set_document(&json).unwrap().unwrap());
    let mut b = CoDoc::from_updates(2, std::slice::from_ref(&first)).unwrap();

    // One char typed in a different block each time.
    let rounds = 60;
    let (mut edit_wall, mut edit_cpu, mut imp_wall, mut imp_cpu, mut sizes) =
        (vec![], vec![], vec![], vec![], vec![]);
    let ids: Vec<String> = model
        .all()
        .iter()
        .filter(|b| b.text.is_some())
        .map(|b| b.id.clone())
        .collect();
    for r in 0..rounds {
        let id = &ids[(r * 37 + 1000) % ids.len()];
        let runs = model.find_mut(id).unwrap().text.as_mut().unwrap();
        let last = runs.len() - 1;
        let half = runs[last].text.len() / 2;
        let pos = (0..=half)
            .rev()
            .find(|p| runs[last].text.is_char_boundary(*p))
            .unwrap();
        runs[last].text.insert(pos, 'x');
        let json = model.json();
        let (bytes, w, c) = timed(|| a.set_document(&json).unwrap().expect("one char changed"));
        edit_wall.push(w);
        edit_cpu.push(c);
        sizes.push(bytes.len());
        let (changes, w, c) = timed(|| b.import(&bytes).unwrap());
        imp_wall.push(w);
        imp_cpu.push(c);
        assert_eq!(changes.len(), 1);
    }
    assert_eq!(a.document(), b.document());

    let json = model.json();
    let (same, same_wall, same_cpu) = timed(|| a.set_document(&json).unwrap());
    assert!(same.is_none());
    let (doc_json, doc_wall, doc_cpu) = timed(|| a.document());
    let (snap, snap_wall, snap_cpu) = timed(|| a.snapshot().unwrap());
    let (c, open_wall, open_cpu) =
        timed(|| CoDoc::from_updates(3, std::slice::from_ref(&snap)).unwrap());
    assert_eq!(c.document(), a.document());

    sizes.sort();
    println!("blocks: {blocks}, JSON: {} KB", json.len() / 1024);
    println!(
        "first set_document (all blocks new): wall {}, cpu {}",
        ms(load_wall),
        ms(load_cpu)
    );
    println!("set_document, one char ({rounds} rounds):");
    println!("    wall {}", stats(&mut edit_wall));
    println!("    cpu  {}", stats(&mut edit_cpu));
    println!("import of that update on another peer:");
    println!("    wall {}", stats(&mut imp_wall));
    println!("    cpu  {}", stats(&mut imp_cpu));
    println!(
        "update size for one char: {} bytes (median)",
        sizes[sizes.len() / 2]
    );
    println!(
        "set_document, nothing changed: wall {}, cpu {}",
        ms(same_wall),
        ms(same_cpu)
    );
    println!(
        "document(): wall {}, cpu {} ({} KB)",
        ms(doc_wall),
        ms(doc_cpu),
        doc_json.len() / 1024
    );
    println!(
        "snapshot: {} KB, made in {} cpu ({} wall), opened in {} cpu ({} wall)",
        snap.len() / 1024,
        ms(snap_cpu),
        ms(snap_wall),
        ms(open_cpu),
        ms(open_wall)
    );
    println!("first update (whole doc): {} KB", first.len() / 1024);
    edit_cpu.sort();
    assert!(edit_cpu[edit_cpu.len() / 2] < Duration::from_millis(20));
}
