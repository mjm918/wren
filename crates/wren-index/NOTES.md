# wren-index: what was measured, and why it is built this way

All numbers are from one Apple M1 (8 cores, 16 GB), December 2026. The
machine was busy with other builds the whole time, so speeds are given as
ranges. They are a floor, not a best case.

## What was chosen

| Part | Choice | Why |
|---|---|---|
| File and encryption | SQLite + SQLCipher 4.19 (through `rusqlite`, feature `bundled-sqlcipher`) | One file, every page encrypted (AES-256) and checked (HMAC-SHA512). Audited, widely used. Links together with the chat library's SQLite. |
| Word search | SQLite FTS5, `unicode61`, BM25 | In SQLite already. Chinese is handled by putting a zero-width space between touching words (rules from `unicode-segmentation`). |
| Vectors | `sqlite-vec` 0.1.9 functions over a plain table, one byte a number, exact search | Simple, no approximate index (those are alpha). Fast enough for 100,000 pieces. |
| Model | `paraphrase-multilingual-MiniLM-L12-v2` (Apache-2.0), 384 numbers | Best in our English/Malay/Chinese test. |
| Model runtime | `tract` (pure Rust) | Builds the same way on all six targets. See "Why not ONNX Runtime". |
| Merge | Reciprocal rank fusion over three lists | Needs no score tuning. See `src/search.rs`. |

## A1. Encryption next to the chat library

A throwaway program with our SQLCipher setup AND the exact `matrix-sdk`
line of `wren-core`, built with the app's own `Cargo.lock`:

| Check | Result |
|---|---|
| Builds and links as one SQLite (macOS, CommonCrypto) | yes |
| The same with the bundled OpenSSL instead (what Windows and Linux use), built on this Mac | yes: OpenSSL 4.1.0, all checks below pass too |
| SQLite inside SQLCipher | 3.53.4 (plain bundled SQLite would be 3.54.1) |
| FTS5 and its `trigram` tokenizer | there |
| `sqlite-vec` loads in the encrypted file | yes (v0.1.9) |
| Chat library stores (state, crypto, event cache, media) open, write, read, reopen | yes |
| Readable text in the index file, `-wal`, `-shm`, open and closed | none found |
| Right key | reads everything |
| Wrong key, or no key | "file is not a database", nothing changed |

The chat library's own files stay as they were (its own encryption of
values). Only the index is a SQLCipher file.

Two more checks with the finished crate:

- A stand-in for `app/rust` (all five crates the app uses, plus this one,
  starting from a copy of the app's `Cargo.lock`) builds, links and runs
  on macOS. One `libsqlite3-sys` 0.39.1 serves the chat library and the
  index. 75 packages are added to the lock; no package the app has
  changes its version.
- In a fresh Ubuntu 22.04 container (arm64, glibc 2.35, gcc 11.4, perl
  5.34) the crate builds with the bundled OpenSSL and all 83 offline tests
  pass. The test program needs only libc, libm and libgcc at run time.

## A2. The model on this computer

Texts: 1 to 3 test messages put together, 24.5 words and about 150
characters on average. The file is `onnx/model.onnx` (32-bit floats).

| Runtime | Threads | Pieces a second | 100,000 pieces | One question | Memory | Download |
|---|---|---|---|---|---|---|
| **tract, floats (what we ship)** | 1 | 84-96 | 17-20 min | 6 ms | 0.8-1.3 GB | 479 MB |
| tract, floats | 4 | 117-147 | 11-14 min | 7 ms | 0.8-1.3 GB | 479 MB |
| tract, 8-bit file | 1-4 | 23-36 | 46-73 min | 6-9 ms | 0.2-0.6 GB | 127 MB |
| ONNX Runtime, floats | 1 | 34-36 | 47-49 min | 6.5 ms | 1.4 GB | 479 MB |
| ONNX Runtime, floats | 8 | 81-108 | 15-21 min | 5.4 ms | 1.1 GB | 479 MB |
| ONNX Runtime, 8-bit file | 1 | 76-84 | 20-22 min | 3.2 ms | 0.7 GB | 127 MB |
| ONNX Runtime, 8-bit file | 4 | 158-265 | 6-11 min | 3 ms | 0.8 GB | 127 MB |
| ONNX Runtime with Apple's CoreML | - | 22-35 | 48-76 min | 61 ms | 3.9 GB | 479 MB |

- First load: 0.7-2.4 s (reads and checks 479 MB).
- Sorting texts by length before batching made everything about twice as
  fast. The crate does it.
- tract with the small 8-bit file is too slow and gave one wrong answer in
  three spot checks, so we ship the float file.
- Through the finished crate (`cargo test --release --test quality --
  --ignored`), with the machine at a load of about 7 on 8 cores: 69 pieces
  a second on 1 thread (100,000 in 24 min), 98 on 4 threads (17 min), one
  question 7-8 ms, load and check 1.3-1.8 s. With the machine very busy
  (load 150-200) it fell to 24 a second, which is still 70 min in the
  background.

Targets: 100,000 messages well under an hour (yes: 11-24 min on a machine
that is not swamped), one question under 50 ms (yes: 6-10 ms).

The table rows were measured side by side with a small test program, the
machine at a load of 8-30. The machine was never idle, so a quiet M1
should do better than all of these.

### Why not ONNX Runtime

It is the fastest with the small 8-bit file (smaller download, less
memory). But the Rust crate (`ort`, used by `fastembed`) downloads a
ready-made C++ library at build time, and that library:

- does not exist for Intel Macs (`x86_64-apple-darwin`), and our Mac app
  is built for both Apple silicon and Intel;
- on Linux needs glibc 2.38 and a newer libstdc++ than Ubuntu 22.04 has
  (it uses `__isoc23_strtol` and `basic_string::_M_replace_cold`), and our
  Linux release is built on Ubuntu 22.04.

`fastembed` also could not be used as planned for two more reasons: its
own downloader takes the newest files of a repo (not a pinned revision)
and reads `HF_TOKEN`; and its tokenizer (`tokenizers` 1.0) pulls in
`colored`, which is MPL-2.0.

The model sits behind the `Embedder` trait, so an ONNX Runtime backend
can be added later for the systems where it builds.

## A3. Search quality in English, Malay and Chinese

Test set in `tests/data`: 150 messages and doc paragraphs, 30 questions
(10 in each language, some ask in one language for an answer in another),
15 look-ups of exact words (a ticket number, a name).

recall@5 = share of the right pieces that are in the first 5 results.
MRR = 1 / place of the first right piece. Both averaged.

| 30 questions | recall@5 | MRR |
|---|---|---|
| Words, FTS5 as it comes | 0.400 | 0.386 |
| Words, FTS5 trigram | 0.533 | 0.546 |
| Words, our way (through the crate) | 0.567 | 0.586 |
| Meaning only, `multilingual-e5-small` (MIT) | 0.683 | 0.646 |
| Meaning only, `paraphrase-multilingual-MiniLM-L12-v2` (Apache-2.0) | 0.883 | 0.763 |
| Merged, equal weights | 0.783 | 0.714 |
| **Merged, our weights (through the crate, real model)** | **0.883** | **0.746** |

| Merged, through the crate | English | Malay | Chinese |
|---|---|---|---|
| recall@5 | 0.85 | 0.80 | 1.00 |

| 15 exact look-ups | recall@5 | MRR |
|---|---|---|
| Words, our way | 1.000 | 1.000 |
| Meaning only, MiniLM | 0.933 | 0.735 |
| **Merged, our weights** | **1.000** | **1.000** |

So meaning finds the questions, words find the exact things, and the
merge keeps the best of both.

Two-character Chinese words (回声, 备份, 年会, 发布, 报销): FTS5 as it comes
finds 1 of 5 (it sees a run of Chinese as one word). The trigram tokenizer
cannot ask for two characters at all. Our way finds all 5, and only the
right pieces.

Other things tried:

- Stemming (FTS5 `porter`): no change. Left out.
- Putting the message before in front of every message: worse for MiniLM
  (recall 0.867, look-ups 0.600). So only very short messages get context
  (`message_context`).
- 8-bit model file under ONNX Runtime: same recall as floats.
- Vectors stored as one byte a number: same recall as floats (0.883).

How close is "close" (cosine, real model): the middle right answer is at
0.55, 9 of 10 are above 0.38, the lowest at 0.21. For questions about
nothing in the set (a cake recipe, football) the best piece was at
0.18-0.29. `MIN_MEANING_SCORE` is 0.30.

## A4. Size and speed with many pieces

### The finished crate, 100,000 pieces

`cargo test --release --test index hundred_thousand -- --ignored
--nocapture`. Made-up messages of 20-60 words (every tenth is Chinese), 200
rooms, 50 people, fake model with vectors of the real size (384).

| What | Number |
|---|---|
| Storing the pieces (words searchable) | 4 s (25,000 a second) |
| File, words only | 95 MB |
| File, with vectors | 156 MB (134 MB after `compact`) |
| So for every 10,000 pieces | 13-16 MB |

Real chat messages are shorter than 40 words, so real files are smaller:
the vectors (about 5 MB per 10,000) stay, the text part shrinks.

| Search, 20 hits, words and meaning | First time | After that |
|---|---|---|
| 3 words, whole index | 150-280 ms | 57-67 ms |
| 8 words, whole index | 75-105 ms | 70-98 ms |
| One rare word, whole index | 51-68 ms | 50-66 ms |
| Two Chinese characters, whole index | 54-72 ms | 54-60 ms |
| 3 words, inside one room | 12-14 ms | 7-11 ms |
| 3 words, inside one week | 25-41 ms | 25-30 ms |
| 3 words, by one person | 19-25 ms | 19-24 ms |
| 3 words, words only (no model) | 10-17 ms | 9-14 ms |
| 8 words, words only (no model) | 29-46 ms | 27-31 ms |

Almost all of the whole-index time is the walk over the vectors (about
50 ms for 105,000 of them). Add 6-10 ms for the model to read the
question.

| Other | Time |
|---|---|
| Deleting one message | 6-13 ms |
| Leaving a room with 500 messages spread over the file | 0.7-0.9 s |
| `compact` (rewrite of the 156 MB file) | 1.1 s |

### Layouts compared (how the vectors are stored)

Made-up pieces in a SQLCipher file, each layout alone. Search = the 50
nearest, exact.

Size on disk for every 10,000 pieces:

| What | MB per 10,000 |
|---|---|
| Vectors as floats (`vec0` table) | 15.8 |
| **Vectors one byte a number (ours)** | **4.4** |
| Word index alone | 5.5 |

Search by meaning, whole index, in ms (first number: nothing in memory
yet; second: vectors already in the page cache):

| Layout | 10,000 | 100,000 | 500,000 |
|---|---|---|---|
| Floats, `vec0` | 25 / 4 | 255 / 42 | - |
| One byte, `vec0` | 9 / 4 | 91 / 40 | 606 / 223 |
| **One byte, plain table (ours)** | 10 / 5 | 103-122 / 47-63 | 603 / 233 |
| One bit, plain table | - | 20 / 9 | 97 / 45 |

Word search alone at 500,000: about 200 ms for "any of 6 words, 2 of them
common", under 1 ms for "all of 3 rarer words".

### Past 100,000

100,000 pieces is fine. At 500,000 a search of everything takes 230-600
ms, over the 150 ms we want (inside one chat it stays at 13-17 ms). The
next step, when someone gets there: also keep each vector as 384 bits,
find the 500 nearest by bits (45-97 ms at 500,000), then sort those by
the byte vectors. `sqlite-vec` has the functions for it
(`vec_quantize_binary`, `vec_distance_hamming`). Not built: not needed
for 100,000.

## Building on each system

| System | SQLCipher gets its crypto from | Needs at build time |
|---|---|---|
| macOS (both chips), iOS | CommonCrypto (in the system) | nothing new |
| Linux | OpenSSL's libcrypto, built from source and linked in | Perl, make, a C compiler (on GitHub's Ubuntu runners already) |
| Windows | the same | Strawberry Perl (on GitHub's runner; point `OPENSSL_SRC_PERL` at it when the step runs in bash), nmake (comes with MSVC). NASM is optional but wanted: without it OpenSSL's AES is plain C and several times slower |

Nothing has to be bundled with the app: everything is linked in.

What was run: macOS on Apple silicon (everything), Linux arm64 in an
Ubuntu 22.04 container (build and offline tests). What was not: Windows,
Linux x64, and a real run on an Intel Mac (only `cargo check` for it).

On Windows, two things to watch the first time:

- A build step that runs in `bash` finds Git's own Perl first, and
  OpenSSL's build does not work with that one. Set
  `OPENSSL_SRC_PERL=C:/Strawberry/perl/bin/perl.exe` for that step.
- OpenSSL's build makes long paths. If it fails with "path too long"
  under Flutter's deep build folder, point `CARGO_TARGET_DIR` at a short
  folder such as `C:\t`.

Adding the crate swaps the SQLite of the whole app from plain 3.54.1 to
the one inside SQLCipher (3.53.4). The chat library uses it with no key,
as before, and its files stay readable by both.

Added size of the app's Rust library (release, thin LTO, stripped, Apple
silicon): +0.5 MB for the index without the model code, +30 MB with it
(`tract` and the tokenizer). Linux and Windows add OpenSSL's libcrypto on
top (a few MB, not measured).

## Running the tests

```text
cargo test                      # all offline, fake embedder, a few seconds
WREN_INDEX_MODEL_DIR=/some/folder \
  cargo test --release --test quality -- --ignored --nocapture
```

The second line needs the model (479 MB). It downloads it into the folder
when it is not there yet. It prints the tables above.

```text
cargo test --release --test index hundred_thousand -- --ignored --nocapture
```

Stores 100,000 made-up pieces and prints size and speed (about 2 min).

`cargo test --no-default-features` builds and tests the index without the
model code and the downloader.

## Messages that are edited or deleted

Chat history is read in any order: newest first while catching up, oldest
last, and edits come as events of their own. So the index keeps, for each
message, which edit it shows (`rev`, `rev_id` on the piece) and a list of
ids that were deleted (`gone`, each with its room). That is file layout
version 3; a file of an older version is built again.

An edit can be read before the message it changes, and only the message
says who may edit it. Until then the index shows the first edit it read and
keeps the newest edit of every person apart (`early`). When the message
comes, the edit by its writer is taken and the rest is dropped. This table
is made in older files too, without building them again.

- `Index::upsert_messages` takes first versions and edits in any order
  and ends with the same text: the newest edit by the writer of the
  message wins, an edit by someone else is ignored, and the time and place
  of the message stay those of the first version.
- `Index::delete_for_good` removes a message and remembers its id, so a
  copy that is read later (an older page of history) does not come back.
  Deleting an edit that a message shows gives back the id of that message:
  the caller reads the first version again.
- Leaving a room (`delete_source`) and `clear` forget those ids too.

## Two downloads of the model at once

`download_model` lets one caller at a time work in a folder: a list in
memory for this program, and a lock file (`.download.lock`) for other
programs. A second caller waits (it reports the bytes on disk as progress
and can be stopped), then finds the files there and checks them.

## A download that hangs, and stopping one

The line can go dead in the middle of a file: no error, just no more bytes.
The download gives up when no byte came for 20 seconds ("the server stopped
answering"). What came so far stays on the disk, and the next call goes on
from there.

A stop is seen within about a tenth of a second, also while the server says
nothing and while a finished file is being checked. For that the reading
from the network is done by a helper thread, and the caller's thread writes
the file and looks at the stop flag.

## A search never waits for the model

`search` finds by meaning only when the model is in memory. When it is not
(first search, or it was unloaded after being idle), the search answers by
words at once and loads the model on a thread of its own; the next search
has it. `context_for` (the texts for an AI answer) does wait for the model:
there the best pieces matter more than a second.

## Known limits

- A piece longer than about 1,300 words: word search reads all of it, the
  model only its first 16 parts.
- Thai, Japanese kana and Korean were not tested. Word borders come from
  the Unicode rules, which are weak for Thai.
- The model needs about 1 GB of memory while loaded. Unload it when idle.
- One question embeds in 6-10 ms. The first search after an unload does
  not wait for the 1-2 s load: it finds by words only (see above).
- The text of a piece is in the file twice (once to give back, once inside
  the word index). It is about a fifth of the file. FTS5's "external
  content" tables could remove the copy later.
- Leaving many rooms one after the other is slow (100 rooms with 50,000
  messages: 70 s), because every room is its own safe write. It runs in
  the background and searching goes on, but storing waits for each one.
- The file does not shrink by itself after deletes. `Index::compact` does
  that.
