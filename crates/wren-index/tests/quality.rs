//! How good the search is, on a small made-up team: 150 messages and doc
//! paragraphs in English, Malay and Chinese (`tests/data/pieces.tsv`), 30
//! questions, 10 in each language and some that ask in one language for an
//! answer in another (`questions.tsv`), and 15 look-ups of exact words
//! like a ticket number (`keywords.tsv`).
//!
//! The tests with words only run offline, always. The tests with the real
//! model are `#[ignore]`: they need the model files (479 MB). Run them
//! with
//!
//! ```text
//! WREN_INDEX_MODEL_DIR=/some/folder cargo test --release -- --ignored --nocapture
//! ```
//!
//! The folder is filled by the test if the model is not in it yet (that
//! is the only time a test uses the network).

use std::path::Path;

use wren_index::{Index, Piece, PieceKind, Query};

const KEY: [u8; 32] = [5; 32];

struct Question {
    id: String,
    lang: String,
    text: String,
    answers: Vec<String>,
}

fn data(name: &str) -> String {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("tests/data")
        .join(name);
    std::fs::read_to_string(path).unwrap()
}

/// The 150 pieces. Messages live in rooms; doc paragraphs carry their
/// heading path as context.
fn pieces() -> Vec<Piece> {
    data("pieces.tsv")
        .lines()
        .enumerate()
        .map(|(i, line)| {
            let cols: Vec<&str> = line.split('\t').collect();
            let (id, kind, source, author, text) = (cols[0], cols[1], cols[2], cols[3], cols[5]);
            let is_doc = kind == "doc";
            Piece {
                id: id.into(),
                kind: if is_doc {
                    PieceKind::Doc
                } else {
                    PieceKind::Message
                },
                source_id: if is_doc {
                    source.split(" › ").next().unwrap().to_string()
                } else {
                    source.into()
                },
                source_title: source.into(),
                anchor: id.into(),
                author_id: format!("@{author}:wren.test"),
                author_name: author.into(),
                time_ms: 1_767_225_600_000 + i as i64 * 3_600_000,
                text: text.into(),
                context: if is_doc { source.into() } else { String::new() },
            }
        })
        .collect()
}

fn questions(name: &str) -> Vec<Question> {
    data(name)
        .lines()
        .map(|line| {
            let cols: Vec<&str> = line.split('\t').collect();
            Question {
                id: cols[0].into(),
                lang: cols[1].into(),
                text: cols[2].into(),
                answers: cols[3].split(',').map(str::to_string).collect(),
            }
        })
        .collect()
}

#[derive(Default)]
struct Score {
    recall_at_5: f64,
    mrr: f64,
    missed: Vec<String>,
}

/// Asks every question and scores the answers.
///
/// - recall@5: of the right pieces of a question, the share that is in
///   the first 5 results. Averaged over the questions.
/// - MRR: 1 / the place of the first right piece (0 when it is not in the
///   first 20). Averaged over the questions.
/// - missed: questions with no right piece in the first 5.
fn score(index: &Index, questions: &[&Question]) -> Score {
    let mut total = Score::default();
    for question in questions {
        let mut query = Query::new(question.text.clone());
        query.limit = 20;
        let found = index.search(&query).unwrap();
        let ids: Vec<&str> = found.hits.iter().map(|h| h.piece.id.as_str()).collect();
        let in_top_5 = question
            .answers
            .iter()
            .filter(|a| ids.iter().take(5).any(|id| id == a))
            .count();
        total.recall_at_5 += in_top_5 as f64 / question.answers.len() as f64;
        if in_top_5 == 0 {
            total.missed.push(question.id.clone());
        }
        if let Some(place) = ids
            .iter()
            .position(|id| question.answers.iter().any(|a| a == id))
        {
            total.mrr += 1.0 / (place + 1) as f64;
        }
    }
    total.recall_at_5 /= questions.len() as f64;
    total.mrr /= questions.len() as f64;
    total
}

fn filled_index(dir: &Path) -> Index {
    let index = Index::open(dir, &KEY).unwrap();
    assert_eq!(index.upsert(&pieces()).unwrap(), 150);
    index
}

fn print_row(label: &str, score: &Score) {
    println!(
        "  {label:<34} recall@5 {:.3}   MRR {:.3}   missed: {}",
        score.recall_at_5,
        score.mrr,
        if score.missed.is_empty() {
            "none".to_string()
        } else {
            score.missed.join(" ")
        }
    );
}

#[test]
fn exact_words_are_found_without_a_model() {
    let dir = tempfile::tempdir().unwrap();
    let index = filled_index(dir.path());
    let keywords = questions("keywords.tsv");
    let all: Vec<&Question> = keywords.iter().collect();
    let result = score(&index, &all);
    print_row("15 exact look-ups, words only", &result);
    // Every look-up finds its piece in the first 5, most as the very first.
    assert!(result.missed.is_empty(), "{:?}", result.missed);
    assert!((result.recall_at_5 - 1.0).abs() < 1e-9);
    assert!(result.mrr >= 0.95, "{}", result.mrr);
}

#[test]
fn two_character_chinese_words_are_found() {
    let dir = tempfile::tempdir().unwrap();
    let index = filled_index(dir.path());
    let all = pieces();
    for word in ["回声", "备份", "年会", "发布", "报销"] {
        let mut query = Query::new(word);
        query.limit = 50;
        let found = index.search(&query).unwrap();
        let mut got: Vec<&str> = found.hits.iter().map(|h| h.piece.id.as_str()).collect();
        got.sort();
        // Exactly the pieces whose text (or doc heading) has the word.
        let mut want: Vec<&str> = all
            .iter()
            .filter(|p| {
                p.text.contains(word) || (p.kind == PieceKind::Doc && p.context.contains(word))
            })
            .map(|p| p.id.as_str())
            .collect();
        want.sort();
        assert!(!want.is_empty(), "{word}");
        assert_eq!(got, want, "{word}");
    }
}

#[test]
fn questions_find_something_by_words_alone() {
    let dir = tempfile::tempdir().unwrap();
    let index = filled_index(dir.path());
    let asked = questions("questions.tsv");
    println!("30 questions, words only (no model):");
    let all: Vec<&Question> = asked.iter().collect();
    let result = score(&index, &all);
    print_row("all", &result);
    for lang in ["en", "ms", "zh"] {
        let part: Vec<&Question> = asked.iter().filter(|q| q.lang == lang).collect();
        print_row(lang, &score(&index, &part));
    }
    // Words alone find a bit more than half. The rest needs the model:
    // the question uses other words, or another language, than the answer.
    assert!(result.recall_at_5 >= 0.5, "{}", result.recall_at_5);
}

#[cfg(feature = "model")]
mod with_the_real_model {
    use std::{
        path::PathBuf,
        sync::{atomic::AtomicBool, Arc, OnceLock},
        time::Instant,
    };

    use wren_index::{
        download_model, model_is_downloaded, EmbedFor, Embedder, LocalModel, ModelOptions, MINILM,
    };

    use super::*;

    /// The folder with the model. Downloads it first if needed: once,
    /// also when the tests run side by side.
    fn model_dir() -> PathBuf {
        static DIR: OnceLock<PathBuf> = OnceLock::new();
        DIR.get_or_init(|| {
            let dir = std::env::var_os("WREN_INDEX_MODEL_DIR")
                .map(PathBuf::from)
                .unwrap_or_else(|| std::env::temp_dir().join("wren-index-test-model"));
            if !model_is_downloaded(&MINILM, &dir) {
                println!("downloading {} into {dir:?}", MINILM.name);
                let mut last = 0;
                download_model(&MINILM, &dir, &AtomicBool::new(false), &mut |p| {
                    let percent = p.done_bytes * 100 / p.total_bytes;
                    if percent >= last + 10 {
                        last = percent;
                        println!("  {percent}%");
                    }
                })
                .unwrap();
            }
            dir
        })
        .clone()
    }

    fn model(threads: usize) -> Arc<LocalModel> {
        Arc::new(LocalModel::new(
            MINILM,
            model_dir(),
            ModelOptions { threads },
        ))
    }

    fn cosine(a: &[f32], b: &[f32]) -> f32 {
        a.iter().zip(b).map(|(x, y)| x * y).sum()
    }

    /// The numbers behind the choice of model and of the merge weights.
    #[test]
    #[ignore = "needs the model files (479 MB), see the top of this file"]
    fn questions_in_three_languages_find_their_answers() {
        let dir = tempfile::tempdir().unwrap();
        let index = filled_index(dir.path());
        let asked = questions("questions.tsv");
        let keywords = questions("keywords.tsv");
        let all: Vec<&Question> = asked.iter().collect();
        let keys: Vec<&Question> = keywords.iter().collect();

        println!("words only:");
        print_row("30 questions", &score(&index, &all));
        print_row("15 exact look-ups", &score(&index, &keys));

        let model = model(1);
        let started = Instant::now();
        model.load().unwrap();
        println!("model loaded and checked in {:?}", started.elapsed());
        index.set_embedder(Some(model.clone())).unwrap();
        let started = Instant::now();
        let progress = index
            .embed_waiting(&AtomicBool::new(false), &mut |_| {})
            .unwrap();
        let secs = started.elapsed().as_secs_f64();
        println!(
            "meaning numbers for {} pieces in {secs:.1} s ({:.0} pieces a second, 1 thread)",
            progress.done_now,
            progress.done_now as f64 / secs
        );
        assert_eq!((progress.embedded, progress.waiting), (150, 0));

        println!("words and meaning, merged (what the app gets):");
        let merged = score(&index, &all);
        print_row("30 questions", &merged);
        for lang in ["en", "ms", "zh"] {
            let part: Vec<&Question> = asked.iter().filter(|q| q.lang == lang).collect();
            print_row(&format!("  {lang}"), &score(&index, &part));
        }
        let merged_keys = score(&index, &keys);
        print_row("15 exact look-ups", &merged_keys);

        // Measured: 0.883 and 1.000. A little room for other CPUs.
        assert!(merged.recall_at_5 >= 0.85, "{}", merged.recall_at_5);
        assert!(merged.mrr >= 0.70, "{}", merged.mrr);
        assert!(merged_keys.missed.is_empty(), "{:?}", merged_keys.missed);

        let started = Instant::now();
        for question in &asked {
            index.search(&Query::new(question.text.clone())).unwrap();
        }
        println!(
            "one search (model reads the question + words + meaning + merge): {:.1} ms",
            started.elapsed().as_secs_f64() * 1000.0 / asked.len() as f64
        );
    }

    /// Where to put `MIN_MEANING_SCORE`: how close right answers are, and
    /// how close the best piece is for a question about nothing we have.
    #[test]
    #[ignore = "needs the model files (479 MB), see the top of this file"]
    fn how_close_right_and_wrong_answers_are() {
        let model = model(1);
        let all = pieces();
        let texts: Vec<String> = all
            .iter()
            .map(|p| {
                if p.context.is_empty() {
                    p.text.clone()
                } else {
                    format!("{}\n{}", p.context, p.text)
                }
            })
            .collect();
        let vectors = model.embed(&texts, EmbedFor::Passage).unwrap();
        assert_eq!(vectors.len(), 150);
        assert!(vectors.iter().all(|v| v.len() == 384));
        // Every vector has length 1.
        assert!(vectors.iter().all(|v| (cosine(v, v) - 1.0).abs() < 1e-3));

        let mut right = Vec::new();
        for question in questions("questions.tsv") {
            let q = &model
                .embed(std::slice::from_ref(&question.text), EmbedFor::Query)
                .unwrap()[0];
            for answer in &question.answers {
                let at = all.iter().position(|p| &p.id == answer).unwrap();
                right.push((cosine(q, &vectors[at]), question.id.clone()));
            }
        }
        right.sort_by(|a, b| a.0.total_cmp(&b.0));
        println!(
            "right answers: lowest {:.3} ({}), 10% under {:.3}, middle {:.3}",
            right[0].0,
            right[0].1,
            right[right.len() / 10].0,
            right[right.len() / 2].0
        );

        for nonsense in [
            "xyzzy plugh",
            "recipe for chocolate lava cake",
            "who won the football world cup in 1998",
            "resipi kek coklat",
            "怎么种番茄",
        ] {
            let q = &model
                .embed(&[nonsense.to_string()], EmbedFor::Query)
                .unwrap()[0];
            let best = vectors.iter().map(|v| cosine(q, v)).fold(-1f32, f32::max);
            println!("nothing to find for {nonsense:?}: best piece is at {best:.3}");
        }
        assert!(right[right.len() / 10].0 as f64 > wren_index::MIN_MEANING_SCORE);
    }

    /// Speed and memory, for the numbers in NOTES.md.
    #[test]
    #[ignore = "needs the model files (479 MB), see the top of this file"]
    fn speed_of_the_real_model() {
        let all = pieces();
        // 1,000 chat-sized texts: one to three test messages put together.
        let mut seed = 0x9E37_79B9_7F4A_7C15u64;
        let mut next = move |n: usize| {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            (seed % n as u64) as usize
        };
        let texts: Vec<String> = (0..1_000)
            .map(|_| {
                (0..1 + next(3))
                    .map(|_| all[next(all.len())].text.as_str())
                    .collect::<Vec<_>>()
                    .join(" ")
            })
            .collect();
        let words: usize = texts.iter().map(|t| t.split_whitespace().count()).sum();
        println!(
            "1,000 texts, {:.1} words each on average",
            words as f64 / texts.len() as f64
        );
        for threads in [1, 4] {
            let model = model(threads);
            let started = Instant::now();
            model.load().unwrap();
            let load = started.elapsed();
            let started = Instant::now();
            // The same step size as `Index::embed_waiting`.
            for step in texts.chunks(64) {
                model.embed(step, EmbedFor::Passage).unwrap();
            }
            let secs = started.elapsed().as_secs_f64();
            let mut times: Vec<f64> = [
                "when do we launch version 2.0?",
                "berapa hari cuti sakit setahun?",
                "安卓版什么时候上线？",
            ]
            .iter()
            .cycle()
            .take(30)
            .map(|q| {
                let started = Instant::now();
                model.embed(&[q.to_string()], EmbedFor::Query).unwrap();
                started.elapsed().as_secs_f64() * 1000.0
            })
            .collect();
            times.sort_by(f64::total_cmp);
            println!(
                "{threads} thread(s): load {load:?}, {:.0} pieces a second \
                 (100,000 pieces = {:.0} min), one question: middle {:.1} ms, slowest {:.1} ms",
                texts.len() as f64 / secs,
                100_000.0 / (texts.len() as f64 / secs) / 60.0,
                times[15],
                times[29]
            );
            model.unload();
            assert!(!model.is_loaded());
        }
    }
}
