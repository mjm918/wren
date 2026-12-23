//! Smart search: the language model that finds by meaning. One background
//! thread gets the model, hands it to the index, and makes the meaning
//! numbers of every piece. It gives the memory back when it has been idle.
//!
//! Stopping never waits long. The thread is told to end and is given a
//! moment; if it is in the middle of something that cannot be interrupted
//! (loading the model), it is let go and ends by itself. A thread that was
//! let go can never touch a later run: every run has its own stop flag.

use std::{
    path::PathBuf,
    sync::{
        atomic::{AtomicBool, AtomicI64, AtomicU64, Ordering},
        Arc, Condvar, Mutex, MutexGuard, Weak,
    },
    thread::JoinHandle,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use wren_index::{
    download_model_from, model_is_downloaded, remove_model, Embedder, Index, IndexError,
    LocalModel, ModelOptions, DEFAULT_MODEL_HOST, MINILM,
};

use super::types::{SmartStatus, SmartStep};

/// The model leaves memory (about 1 GB) when nothing used it this long.
const UNLOAD_AFTER: Duration = Duration::from_secs(180);
/// After this many pieces got their numbers in one go, the index file is
/// made small again.
const COMPACT_AFTER: u64 = 5_000;
/// After a download broke off, the next try waits this long, then twice as
/// long, and so on up to [`MAX_RETRY_WAIT`]. What came so far is kept.
const FIRST_RETRY_WAIT: Duration = Duration::from_secs(5);
const MAX_RETRY_WAIT: Duration = Duration::from_secs(300);
/// A download whose file is not the pinned one is tried this often.
const MAX_BAD_FILES: u32 = 3;

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or_default()
}

/// How long to wait before download try number `failures + 1`.
fn retry_wait(failures: u32) -> Duration {
    let factor = 1u32 << failures.saturating_sub(1).min(16);
    FIRST_RETRY_WAIT.saturating_mul(factor).min(MAX_RETRY_WAIT)
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Phase {
    /// No thread runs.
    Stopped,
    Downloading,
    /// The model is with the index.
    Running,
    Failed(String),
}

struct State {
    phase: Phase,
    bytes_done: u64,
    bytes_total: u64,
    /// New pieces came in: there is work.
    work: bool,
    paused: bool,
    /// The person asked again: a download that waits for its next try
    /// goes on now.
    retry_now: bool,
}

/// One run of the background thread.
struct Run {
    /// Which run this is. A newer run, or a stop, ends this one.
    id: u64,
    /// Stop or pause: what the download and the index look at. Every run
    /// has its own, so a thread that was let go stays stopped for good.
    halt: Arc<AtomicBool>,
}

pub(crate) struct Smart {
    model_dir: PathBuf,
    /// Where the model is downloaded from.
    host: String,
    /// For tests: used in place of the real model.
    given: Option<Arc<dyn Embedder>>,
    state: Mutex<State>,
    wake: Condvar,
    /// The run that is wanted now. 0: none.
    run_id: AtomicU64,
    /// How many runs there were, to give every run a number of its own.
    runs: AtomicU64,
    /// The stop flag of that run.
    halt: Mutex<Arc<AtomicBool>>,
    thread: Mutex<Option<JoinHandle<()>>>,
    last_use_ms: AtomicI64,
    /// Called when something the status shows has changed.
    changed: Box<dyn Fn() + Send + Sync>,
}

/// What finds by meaning, and the real model behind it when it is one
/// (so it can be taken out of memory).
type Model = (Arc<dyn Embedder>, Option<Arc<LocalModel>>);

impl Smart {
    pub(crate) fn new(
        model_dir: PathBuf,
        given: Option<Arc<dyn Embedder>>,
        host: Option<String>,
        changed: Box<dyn Fn() + Send + Sync>,
    ) -> Smart {
        Smart {
            model_dir,
            host: host.unwrap_or_else(|| DEFAULT_MODEL_HOST.to_owned()),
            given,
            state: Mutex::new(State {
                phase: Phase::Stopped,
                bytes_done: 0,
                bytes_total: MINILM.download_bytes(),
                work: false,
                paused: false,
                retry_now: false,
            }),
            wake: Condvar::new(),
            run_id: AtomicU64::new(0),
            runs: AtomicU64::new(0),
            halt: Mutex::new(Arc::new(AtomicBool::new(true))),
            thread: Mutex::new(None),
            last_use_ms: AtomicI64::new(now_ms()),
            changed,
        }
    }

    fn state(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|p| p.into_inner())
    }

    fn halt(&self) -> Arc<AtomicBool> {
        self.halt.lock().unwrap_or_else(|p| p.into_inner()).clone()
    }

    /// True when this run should end: it was stopped, or a newer one runs.
    fn over(&self, run: &Run) -> bool {
        self.run_id.load(Ordering::SeqCst) != run.id
    }

    /// Sets what the status shows, unless this run is over: a thread that
    /// was let go must not write over the state of a later run.
    fn set_phase(&self, run: &Run, phase: Phase) {
        {
            let mut state = self.state();
            if self.over(run) {
                return;
            }
            state.phase = phase;
        }
        (self.changed)();
    }

    /// What the status shows. `done` and `waiting` come from the index.
    pub(crate) fn status(&self, wanted: bool, done: u64, waiting: u64) -> SmartStatus {
        let state = self.state();
        let mut status = SmartStatus {
            step: SmartStep::Off,
            bytes_done: state.bytes_done,
            bytes_total: state.bytes_total,
            done,
            waiting,
            problem: None,
        };
        if !wanted {
            status.bytes_done = 0;
            return status;
        }
        match &state.phase {
            Phase::Downloading => status.step = SmartStep::Downloading,
            Phase::Failed(problem) => {
                status.step = SmartStep::Failed;
                status.problem = Some(problem.clone());
            }
            Phase::Running | Phase::Stopped => {
                status.bytes_done = status.bytes_total;
                status.step = if waiting > 0 {
                    SmartStep::Working
                } else {
                    SmartStep::Ready
                };
            }
        }
        status
    }

    /// Starts the background thread for this index. When it already runs
    /// there is no second thread, so two calls never download twice; a
    /// download that waits for its next try goes on at once.
    pub(crate) fn start(self: &Arc<Self>, index: &Arc<Index>) {
        let mut thread = self.thread.lock().unwrap_or_else(|p| p.into_inner());
        let running = self.run_id.load(Ordering::SeqCst) != 0
            && thread.as_ref().is_some_and(|t| !t.is_finished());
        if running {
            self.state().retry_now = true;
            self.wake.notify_all();
            return;
        }
        let paused = {
            let mut state = self.state();
            state.work = true;
            state.retry_now = false;
            if matches!(state.phase, Phase::Failed(_)) {
                state.phase = Phase::Stopped;
            }
            state.paused
        };
        let run = Run {
            // Never 0, and never a number a thread that was let go holds.
            id: self.runs.fetch_add(1, Ordering::SeqCst) + 1,
            halt: Arc::new(AtomicBool::new(paused)),
        };
        *self.halt.lock().unwrap_or_else(|p| p.into_inner()) = run.halt.clone();
        self.run_id.store(run.id, Ordering::SeqCst);
        let me = self.clone();
        // Not a strong hold: while the model is still coming in, nothing
        // here keeps the index open.
        let index = Arc::downgrade(index);
        let spawned = std::thread::Builder::new()
            .name("wren-smart-search".into())
            .spawn(move || me.run(&run, index));
        match spawned {
            Ok(handle) => *thread = Some(handle),
            Err(error) => {
                drop(thread);
                self.run_id.store(0, Ordering::SeqCst);
                self.state().phase =
                    Phase::Failed(format!("Smart search could not start. ({error})"));
                (self.changed)();
            }
        }
    }

    /// Tells the thread to end. Gives back its handle. It ends within a
    /// moment, except while it loads the model into memory (a second or
    /// two): the caller may wait a little and then let it go.
    pub(crate) fn stop(&self) -> Option<JoinHandle<()>> {
        self.run_id.store(0, Ordering::SeqCst);
        self.halt().store(true, Ordering::SeqCst);
        // Take the lock so a thread that is about to wait sees the change.
        drop(self.state());
        self.wake.notify_all();
        self.thread.lock().unwrap_or_else(|p| p.into_inner()).take()
    }

    pub(crate) fn set_paused(&self, paused: bool) {
        self.state().paused = paused;
        let stopped = self.run_id.load(Ordering::SeqCst) == 0;
        self.halt().store(paused || stopped, Ordering::SeqCst);
        self.wake.notify_all();
    }

    /// New pieces are in the index.
    pub(crate) fn kick(&self) {
        self.state().work = true;
        self.wake.notify_all();
    }

    /// A search just used the model: keep it in memory a while longer.
    pub(crate) fn used(&self) {
        self.last_use_ms.store(now_ms(), Ordering::Relaxed);
    }

    /// Deletes the model from the disk. Stop the thread first.
    pub(crate) fn delete_model(&self) -> wren_index::Result<()> {
        {
            let mut state = self.state();
            state.bytes_done = 0;
            state.phase = Phase::Stopped;
        }
        if self.given.is_some() || !self.model_dir.exists() {
            return Ok(());
        }
        remove_model(&MINILM, &self.model_dir)
    }

    /// Waits while paused. False when the run is over.
    fn wait_while_paused(&self, run: &Run) -> bool {
        let mut state = self.state();
        while state.paused && !self.over(run) {
            state = self
                .wake
                .wait_timeout(state, Duration::from_secs(1))
                .unwrap_or_else(|p| p.into_inner())
                .0;
        }
        !self.over(run)
    }

    /// Waits before the next try of a download. Ends early when the
    /// person asks again. False when the run is over.
    fn wait_for_retry(&self, run: &Run, wait: Duration) -> bool {
        let until = std::time::Instant::now() + wait;
        let mut state = self.state();
        loop {
            if self.over(run) {
                return false;
            }
            if state.retry_now {
                state.retry_now = false;
                return true;
            }
            let left = until.saturating_duration_since(std::time::Instant::now());
            if left.is_zero() {
                return true;
            }
            state = self
                .wake
                .wait_timeout(state, left.min(Duration::from_secs(1)))
                .unwrap_or_else(|p| p.into_inner())
                .0;
        }
    }

    /// Gets the model: downloads it if it is not here yet. `None` when the
    /// thread should end; the phase then says why.
    fn model(&self, run: &Run) -> Option<Model> {
        if let Some(given) = &self.given {
            return Some((given.clone(), None));
        }
        let (mut failures, mut bad_files) = (0u32, 0u32);
        while !model_is_downloaded(&MINILM, &self.model_dir) {
            if !self.wait_while_paused(run) {
                return None;
            }
            self.set_phase(run, Phase::Downloading);
            let result = download_model_from(
                &self.host,
                &MINILM,
                &self.model_dir,
                &run.halt,
                &mut |progress| {
                    {
                        let mut state = self.state();
                        if self.over(run) {
                            return;
                        }
                        state.bytes_done = progress.done_bytes;
                        state.bytes_total = progress.total_bytes;
                    }
                    (self.changed)();
                },
            );
            match result {
                Ok(()) => {}
                // Paused or stopped. What is here stays; it goes on later.
                Err(IndexError::Cancelled) => {
                    if self.over(run) {
                        return None;
                    }
                }
                Err(error) => {
                    tracing::warn!(%error, "the smart search download failed");
                    self.set_phase(run, Phase::Failed(error.user_message()));
                    if matches!(error, IndexError::ModelCheckFailed(_)) {
                        bad_files += 1;
                        if bad_files >= MAX_BAD_FILES {
                            return None;
                        }
                    }
                    // The line dropped, or the server is away. Say so and
                    // try again in a while, from the bytes that came.
                    failures += 1;
                    if !self.wait_for_retry(run, retry_wait(failures)) {
                        return None;
                    }
                }
            }
        }
        let model = Arc::new(LocalModel::new(
            MINILM,
            self.model_dir.clone(),
            ModelOptions::default(),
        ));
        Some((model.clone(), Some(model)))
    }

    fn run(self: Arc<Self>, run: &Run, index: Weak<Index>) {
        let Some((embedder, local)) = self.model(run) else {
            return;
        };
        // From here on the index is needed. It may have been closed while
        // the model came in.
        let Some(index) = index.upgrade() else {
            return;
        };
        if self.over(run) {
            return;
        }
        if let Err(error) = index.set_embedder(Some(embedder)) {
            tracing::warn!(%error, "the index did not take the model");
            self.set_phase(run, Phase::Failed(error.user_message()));
            return;
        }
        {
            let mut state = self.state();
            if self.over(run) {
                return;
            }
            state.bytes_done = state.bytes_total;
            state.phase = Phase::Running;
        }
        (self.changed)();

        let mut since_compact = 0u64;
        loop {
            if !self.wait_while_paused(run) {
                return;
            }
            self.state().work = false;
            let result = index.embed_waiting(&run.halt, &mut |_| {
                self.used();
                (self.changed)();
            });
            match result {
                Ok(progress) => {
                    since_compact += progress.done_now;
                    if progress.waiting > 0 {
                        // Stopped or paused in the middle, or new pieces
                        // came in at the very end. Never spin.
                        if progress.done_now == 0 && !run.halt.load(Ordering::SeqCst) {
                            std::thread::sleep(Duration::from_secs(1));
                        }
                        continue;
                    }
                }
                Err(error) => {
                    tracing::warn!(%error, "making meaning numbers failed");
                    if self.over(run) {
                        return;
                    }
                    // A damaged download must come again in full.
                    if matches!(error, IndexError::ModelCheckFailed(_)) && self.given.is_none() {
                        let _ = remove_model(&MINILM, &self.model_dir);
                    }
                    let _ = index.set_embedder(None);
                    self.set_phase(run, Phase::Failed(error.user_message()));
                    return;
                }
            }
            (self.changed)();
            if since_compact >= COMPACT_AFTER {
                since_compact = 0;
                if let Err(error) = index.compact() {
                    tracing::debug!(%error, "could not make the index file small");
                }
            }

            // Nothing left. Wait for new pieces, and give the memory back
            // when nobody has used the model for a while.
            let mut state = self.state();
            while !state.work && !state.paused && !self.over(run) {
                let (next, timeout) = self
                    .wake
                    .wait_timeout(state, Duration::from_secs(20))
                    .unwrap_or_else(|p| p.into_inner());
                state = next;
                if !timeout.timed_out() || state.work {
                    continue;
                }
                let idle = now_ms() - self.last_use_ms.load(Ordering::Relaxed);
                if idle < UNLOAD_AFTER.as_millis() as i64 {
                    continue;
                }
                if let Some(model) = local.as_ref().filter(|m| m.is_loaded()) {
                    model.unload();
                    let _ = index.trim_memory();
                    tracing::debug!("smart search gave its memory back");
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_download_that_broke_off_is_tried_again_later_and_later() {
        assert_eq!(retry_wait(1), FIRST_RETRY_WAIT);
        assert_eq!(retry_wait(2), FIRST_RETRY_WAIT * 2);
        assert_eq!(retry_wait(3), FIRST_RETRY_WAIT * 4);
        assert_eq!(retry_wait(40), MAX_RETRY_WAIT);
    }
}
