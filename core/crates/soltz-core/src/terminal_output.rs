use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

/// Cap on startup output held for a local shell whose terminal never acknowledges
/// (a plugin driving a session headlessly); on overflow the gate opens itself.
const MAX_BUFFERED: usize = 1024 * 1024;
const MAX_BATCH: usize = 256 * 1024;
const FLUSH_WINDOW: Duration = Duration::from_millis(8);

/// Where a session's output goes: the frontend's `Channel` in the app, a
/// recorder in the tests.
pub trait OutputSink: Send + Sync {
    fn id(&self) -> u32;
    fn output(&self, data: Vec<u8>);
    fn closed(&self, clean_exit: bool);
}

enum Delivery {
    Output(Arc<dyn OutputSink>, Vec<u8>),
    Closed(Arc<dyn OutputSink>, bool),
}

struct State {
    sink: Option<Arc<dyn OutputSink>>,
    gated: bool,
    pending: Vec<u8>,
    held_close: Option<bool>,
    flush_scheduled: bool,
    last_send: Option<Instant>,
    /// FIFO queue of ready batches delivered without holding `state`'s mutex across FFI callbacks.
    queue: VecDeque<Delivery>,
    delivering: bool,
}

/// Raw output then a JSON bool close on one channel, so the close never overtakes
/// output. Gated (local shells) until the terminal acks; bursts coalesce per window.
pub(crate) struct OutputStream {
    window: Duration,
    state: Mutex<State>,
}

impl OutputStream {
    fn new(gated: bool, window: Duration) -> Self {
        Self {
            window,
            state: Mutex::new(State {
                sink: None,
                gated,
                pending: Vec::new(),
                held_close: None,
                flush_scheduled: false,
                last_send: None,
                queue: VecDeque::new(),
                delivering: false,
            }),
        }
    }

    pub(crate) fn output(self: &Arc<Self>, data: &[u8]) {
        let should_drain = {
            let mut state = self.state.lock().unwrap();
            if state.gated {
                state.pending.extend_from_slice(data);
                if state.pending.len() >= MAX_BUFFERED {
                    Self::open_locked(&mut state);
                } else {
                    return;
                }
            } else {
                if state.sink.is_none() {
                    return;
                }
                state.pending.extend_from_slice(data);
                if state.pending.len() >= MAX_BATCH {
                    Self::enqueue_flush(&mut state);
                } else if !state.flush_scheduled {
                    let since = state.last_send.map(|t| t.elapsed());
                    match since {
                        Some(since) if since < self.window => {
                            state.flush_scheduled = true;
                            let stream = Arc::clone(self);
                            let delay = self.window - since;
                            crate::async_runtime::spawn(async move {
                                tokio::time::sleep(delay).await;
                                let should_drain = {
                                    let mut state = stream.state.lock().unwrap();
                                    state.flush_scheduled = false;
                                    Self::enqueue_flush(&mut state);
                                    Self::claim_drain(&mut state)
                                };
                                if should_drain {
                                    stream.drain_delivery();
                                }
                            });
                            return;
                        }
                        _ => Self::enqueue_flush(&mut state),
                    }
                } else {
                    return;
                }
            }
            Self::claim_drain(&mut state)
        };
        if should_drain {
            self.drain_delivery();
        }
    }

    pub(crate) fn closed(&self, clean_exit: bool) {
        let should_drain = {
            let mut state = self.state.lock().unwrap();
            if state.gated {
                state.held_close = Some(clean_exit);
                return;
            }
            Self::enqueue_finish(&mut state, clean_exit);
            Self::claim_drain(&mut state)
        };
        if should_drain {
            self.drain_delivery();
        }
    }

    fn release(&self) {
        let should_drain = {
            let mut state = self.state.lock().unwrap();
            Self::open_locked(&mut state);
            Self::claim_drain(&mut state)
        };
        if should_drain {
            self.drain_delivery();
        }
    }

    fn attach(&self, sink: Box<dyn OutputSink>) {
        let mut state = self.state.lock().unwrap();
        state.sink = Some(Arc::from(sink));
        state.last_send = None;
    }

    fn detach(&self, sink_id: u32) -> bool {
        let mut state = self.state.lock().unwrap();
        if state.sink.as_ref().map(|s| s.id()) != Some(sink_id) {
            return false;
        }
        state.sink = None;
        state.pending.clear();
        true
    }

    fn open_locked(state: &mut State) {
        if !state.gated {
            return;
        }
        state.gated = false;
        match state.held_close.take() {
            Some(clean_exit) => Self::enqueue_finish(state, clean_exit),
            None => Self::enqueue_flush(state),
        }
    }

    fn enqueue_finish(state: &mut State, clean_exit: bool) {
        Self::enqueue_flush(state);
        if let Some(sink) = state.sink.as_ref().map(Arc::clone) {
            state.queue.push_back(Delivery::Closed(sink, clean_exit));
        }
    }

    fn enqueue_flush(state: &mut State) {
        if state.pending.is_empty() {
            return;
        }
        let data = std::mem::take(&mut state.pending);
        if let Some(sink) = state.sink.as_ref().map(Arc::clone) {
            state.queue.push_back(Delivery::Output(sink, data));
            state.last_send = Some(Instant::now());
        }
    }

    fn claim_drain(state: &mut State) -> bool {
        if state.delivering || state.queue.is_empty() {
            return false;
        }
        state.delivering = true;
        true
    }

    /// Invokes sink callbacks in strict FIFO order without holding `self.state`'s mutex.
    fn drain_delivery(&self) {
        loop {
            let next = {
                let mut state = self.state.lock().unwrap();
                match state.queue.pop_front() {
                    Some(item) => item,
                    None => {
                        state.delivering = false;
                        return;
                    }
                }
            };
            match next {
                Delivery::Output(sink, data) => sink.output(data),
                Delivery::Closed(sink, clean_exit) => sink.closed(clean_exit),
            }
        }
    }
}

/// Output streams by session id. Entries outlive a transport (an SSH reconnect
/// reuses its id) and go when the frontend detaches or the local shell is closed.
pub struct TerminalOutputs {
    window: Duration,
    streams: Mutex<HashMap<String, Arc<OutputStream>>>,
}

impl Default for TerminalOutputs {
    fn default() -> Self {
        Self::with_window(FLUSH_WINDOW)
    }
}

impl TerminalOutputs {
    fn with_window(window: Duration) -> Self {
        Self {
            window,
            streams: Mutex::new(HashMap::new()),
        }
    }

    fn entry(&self, session_id: &str, gated: bool) -> Arc<OutputStream> {
        let mut streams = self.streams.lock().unwrap();
        Arc::clone(
            streams
                .entry(session_id.to_string())
                .or_insert_with(|| Arc::new(OutputStream::new(gated, self.window))),
        )
    }

    pub(crate) fn get(&self, session_id: &str) -> Option<Arc<OutputStream>> {
        self.streams.lock().unwrap().get(session_id).cloned()
    }

    /// A local shell is starting: hold its output until `release`.
    pub fn gate(&self, session_id: &str) {
        self.entry(session_id, true);
    }

    pub fn release(&self, session_id: &str) {
        self.entry(session_id, true).release();
    }

    pub fn attach(&self, session_id: &str, gated: bool, sink: Box<dyn OutputSink>) {
        self.entry(session_id, gated).attach(sink);
    }

    /// Ignored unless `sink_id` is still the attached sink, so a detach that
    /// lands after a re-attach cannot cut the new subscriber off.
    pub fn detach(&self, session_id: &str, sink_id: u32) {
        let mut streams = self.streams.lock().unwrap();
        if streams.get(session_id).is_some_and(|s| s.detach(sink_id)) {
            streams.remove(session_id);
        }
    }

    pub fn remove(&self, session_id: &str) {
        self.streams.lock().unwrap().remove(session_id);
    }

    pub fn output(&self, session_id: &str, data: &[u8]) {
        if let Some(stream) = self.get(session_id) {
            stream.output(data);
        }
    }

    pub fn closed(&self, session_id: &str, clean_exit: bool) {
        if let Some(stream) = self.get(session_id) {
            stream.closed(clean_exit);
        }
    }
}

/// The app a session reports to.
pub trait SessionApp: Clone + Send + Sync + 'static {
    fn terminal_outputs(&self) -> &TerminalOutputs;
    fn emit<S: serde::Serialize + Clone>(&self, event: &str, payload: S);
}

pub fn emit_output(app: &impl SessionApp, session_id: &str, data: &[u8]) {
    app.terminal_outputs().output(session_id, data);
}

pub fn emit_closed(app: &impl SessionApp, session_id: &str, clean_exit: bool) {
    app.terminal_outputs().closed(session_id, clean_exit);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Debug, PartialEq)]
    enum Msg {
        Bytes(Vec<u8>),
        Closed(bool),
    }

    #[derive(Clone, Default)]
    struct Recorder(Arc<Mutex<Vec<Msg>>>, u32);

    impl Recorder {
        fn with_id(id: u32) -> Self {
            Self(Arc::default(), id)
        }
        fn take(&self) -> Vec<Msg> {
            std::mem::take(&mut *self.0.lock().unwrap())
        }
    }

    impl OutputSink for Recorder {
        fn id(&self) -> u32 {
            self.1
        }
        fn output(&self, data: Vec<u8>) {
            self.0.lock().unwrap().push(Msg::Bytes(data));
        }
        fn closed(&self, clean_exit: bool) {
            self.0.lock().unwrap().push(Msg::Closed(clean_exit));
        }
    }

    const SLOW: Duration = Duration::from_secs(3600);

    fn attached(outputs: &TerminalOutputs, gated: bool) -> Recorder {
        let sink = Recorder::default();
        outputs.attach("s", gated, Box::new(sink.clone()));
        sink
    }

    #[test]
    fn a_gated_stream_holds_output_until_released_then_replays_it() {
        let outputs = TerminalOutputs::with_window(SLOW);
        outputs.gate("s");
        outputs.output("s", b"Microsoft Windows [Version");
        let sink = attached(&outputs, true);
        outputs.output("s", b" 10.0]\r\nC:\\>");
        assert_eq!(sink.take(), vec![], "nothing before the terminal acks");

        outputs.release("s");
        assert_eq!(
            sink.take(),
            vec![Msg::Bytes(
                b"Microsoft Windows [Version 10.0]\r\nC:\\>".to_vec()
            )],
        );
    }

    #[test]
    fn a_close_during_the_gate_lands_after_the_replayed_output() {
        let outputs = TerminalOutputs::with_window(SLOW);
        let sink = attached(&outputs, true);
        outputs.output("s", b"'sh' is not recognized\r\n");
        outputs.closed("s", false);
        assert_eq!(sink.take(), vec![]);

        outputs.release("s");
        assert_eq!(
            sink.take(),
            vec![
                Msg::Bytes(b"'sh' is not recognized\r\n".to_vec()),
                Msg::Closed(false),
            ],
        );
    }

    #[test]
    fn attaching_a_local_shell_before_its_spawn_still_gates_it() {
        let outputs = TerminalOutputs::with_window(SLOW);
        let sink = attached(&outputs, true);
        outputs.gate("s");
        outputs.output("s", b"banner");
        assert_eq!(sink.take(), vec![]);
        outputs.release("s");
        assert_eq!(sink.take(), vec![Msg::Bytes(b"banner".to_vec())]);
    }

    #[test]
    fn a_release_before_the_spawn_leaves_the_stream_live() {
        let outputs = TerminalOutputs::with_window(SLOW);
        let sink = attached(&outputs, true);
        outputs.release("s");
        outputs.gate("s");
        outputs.output("s", b"ls\r\n");
        outputs.closed("s", true);
        assert_eq!(
            sink.take(),
            vec![Msg::Bytes(b"ls\r\n".to_vec()), Msg::Closed(true)],
        );
    }

    #[test]
    fn the_gate_opens_itself_when_the_buffer_fills() {
        let outputs = TerminalOutputs::with_window(SLOW);
        let sink = attached(&outputs, true);
        outputs.output("s", &vec![b'x'; MAX_BUFFERED]);
        assert_eq!(sink.take(), vec![Msg::Bytes(vec![b'x'; MAX_BUFFERED])]);
    }

    #[test]
    fn release_is_idempotent() {
        let outputs = TerminalOutputs::with_window(SLOW);
        let sink = attached(&outputs, true);
        outputs.output("s", b"prompt> ");
        outputs.release("s");
        sink.take();
        outputs.release("s");
        assert_eq!(sink.take(), vec![], "no second replay");
    }

    #[test]
    fn output_for_a_session_nobody_attached_is_dropped() {
        let outputs = TerminalOutputs::with_window(SLOW);
        outputs.output("s", b"lost");
        let sink = attached(&outputs, false);
        outputs.closed("s", true);
        assert_eq!(sink.take(), vec![Msg::Closed(true)]);
    }

    #[test]
    fn a_burst_is_coalesced_and_flushed_before_the_close() {
        let outputs = TerminalOutputs::with_window(SLOW);
        let sink = attached(&outputs, false);
        outputs.output("s", b"a");
        outputs.output("s", b"b");
        outputs.output("s", b"c");
        assert_eq!(
            sink.take(),
            vec![Msg::Bytes(b"a".to_vec())],
            "first chunk goes at once"
        );

        outputs.closed("s", true);
        assert_eq!(
            sink.take(),
            vec![Msg::Bytes(b"bc".to_vec()), Msg::Closed(true)],
        );
    }

    #[test]
    fn a_full_batch_is_sent_without_waiting_for_the_window() {
        let outputs = TerminalOutputs::with_window(SLOW);
        let sink = attached(&outputs, false);
        outputs.output("s", b"a");
        outputs.output("s", &vec![b'x'; MAX_BATCH]);
        assert_eq!(
            sink.take(),
            vec![Msg::Bytes(b"a".to_vec()), Msg::Bytes(vec![b'x'; MAX_BATCH])],
        );
    }

    #[test]
    fn the_rest_of_a_burst_is_flushed_when_the_window_ends() {
        let outputs = TerminalOutputs::with_window(Duration::from_millis(20));
        let sink = attached(&outputs, false);
        outputs.output("s", b"a");
        outputs.output("s", b"b");
        std::thread::sleep(Duration::from_millis(500));
        assert_eq!(
            sink.take(),
            vec![Msg::Bytes(b"a".to_vec()), Msg::Bytes(b"b".to_vec())],
        );
    }

    #[test]
    fn a_stale_detach_keeps_the_newer_subscriber() {
        let outputs = TerminalOutputs::with_window(SLOW);
        outputs.attach("s", false, Box::new(Recorder::with_id(1)));
        let newer = Recorder::with_id(2);
        outputs.attach("s", false, Box::new(newer.clone()));
        outputs.detach("s", 1);
        outputs.output("s", b"still here");
        assert_eq!(newer.take(), vec![Msg::Bytes(b"still here".to_vec())]);

        outputs.detach("s", 2);
        assert!(outputs.get("s").is_none());
    }
}
