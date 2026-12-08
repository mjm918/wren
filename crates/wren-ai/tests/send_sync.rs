//! The app runs this crate behind an FFI bridge on a multi-thread runtime, so
//! every client, session and future must be able to move between threads.
//! This file only needs to compile.

mod common;

use common::*;
use wren_ai::{
    voice_turn, AiClient, AiError, AiStream, ChatChunk, SttRealtime, SttRealtimeOptions,
    TtsRealtime, VoiceClient, VoiceTurnEvent,
};

fn assert_send<T: Send>(_: T) {}
fn assert_send_sync<T: Send + Sync>() {}
fn assert_static_send<T: Send + 'static>(_: T) {}

#[allow(dead_code)]
fn session_futures_are_send(tts: &TtsRealtime, stt: &SttRealtime) {
    assert_send(tts.send_text("x"));
    assert_send(tts.flush());
    assert_send(tts.finish());
    assert_static_send(tts.audio());
    assert_send(stt.send_audio(Vec::new()));
    assert_send(stt.commit());
    assert_static_send(stt.events());
}

#[tokio::test]
async fn clients_sessions_and_futures_can_cross_threads() {
    assert_send_sync::<AiClient>();
    assert_send_sync::<VoiceClient>();
    assert_send_sync::<TtsRealtime>();
    assert_send_sync::<SttRealtime>();
    assert_send_sync::<AiError>();
    assert_send::<Option<AiStream<ChatChunk>>>(None);
    assert_send::<Option<AiStream<VoiceTurnEvent>>>(None);

    let ai = ai("http://127.0.0.1:9/v1");
    let voice = voice("http://127.0.0.1:9");
    assert_send(ai.list_models());
    assert_send(ai.chat(Vec::new()));
    assert_static_send(ai.chat_stream(Vec::new()));
    assert_send(ai.test_connection());
    assert_static_send(ai.summarize(Vec::new(), Default::default()));
    assert_send(ai.smart_replies(Vec::new(), "me", 3));
    assert_send(ai.translate("x", "English"));
    assert_send(ai.extract_tasks(Vec::new()));
    assert_static_send(ai.answer_about("x", Vec::new(), Vec::new()));
    assert_static_send(ai.compose("x", None, None));
    assert_send(ai.meeting_notes(Vec::new()));

    assert_send(voice.list_voices());
    assert_send(voice.speech_to_text("x", None));
    assert_send(voice.speech_to_text_bytes(Vec::new(), "x", None));
    assert_send(voice.text_to_speech("x", "y"));
    assert_static_send(voice.text_to_speech_stream("x"));
    assert_send(voice.test_connection());
    assert_send(voice.tts_realtime());
    assert_send(voice.stt_realtime(SttRealtimeOptions::default()));
    assert_static_send(voice_turn(&ai, &voice, "x", Vec::new(), Vec::new()));

    // The whole thing really runs on another thread.
    let moved = tokio::spawn(async move { ai.chat(Vec::new()).await.is_err() });
    assert!(moved.await.unwrap());
}
