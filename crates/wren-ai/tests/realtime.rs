//! Live speech over WebSocket against a tiny local WebSocket server.

mod common;

use std::time::Duration;

use base64::engine::general_purpose::STANDARD as BASE64;
use base64::Engine;
use common::*;
use futures::{SinkExt, StreamExt};
use serde_json::{json, Value};
use tokio_tungstenite::tungstenite::protocol::frame::coding::CloseCode;
use tokio_tungstenite::tungstenite::protocol::CloseFrame;
use tokio_tungstenite::tungstenite::Message;
use wren_ai::{AiError, Service, SttRealtimeEvent, SttRealtimeOptions, VoiceClient, Word};

async fn say(socket: &mut ServerSocket, value: Value) {
    socket
        .send(Message::text(value.to_string()))
        .await
        .expect("send");
}

/// Reads client messages until the client closes or goes away. Returns the
/// JSON messages and whether the connection really ended.
async fn read_until_closed(socket: &mut ServerSocket) -> (Vec<Value>, bool) {
    let mut messages = Vec::new();
    let reading = async {
        loop {
            match socket.next().await {
                Some(Ok(Message::Text(text))) => {
                    messages.push(serde_json::from_str(text.as_str()).expect("json"));
                }
                Some(Ok(Message::Close(_))) | Some(Err(_)) | None => break,
                Some(Ok(_)) => {}
            }
        }
    };
    let closed = tokio::time::timeout(Duration::from_secs(5), reading)
        .await
        .is_ok();
    (messages, closed)
}

// ---------------------------------------------------------------------------
// Text to speech
// ---------------------------------------------------------------------------

#[tokio::test]
async fn tts_realtime_speaks_text_that_arrives_in_pieces() {
    let (base, server) = ws_server(|mut socket, handshake| async move {
        let mut received: Vec<Value> = Vec::new();
        while let Some(Ok(message)) = socket.next().await {
            let Message::Text(text) = message else { continue };
            let value: Value = serde_json::from_str(text.as_str()).unwrap();
            let said = value["text"].as_str().unwrap().to_string();
            received.push(value);
            if said.is_empty() {
                // End of input: last audio, then the final marker.
                say(&mut socket, json!({"audio": BASE64.encode("<end>"), "isFinal": null})).await;
                say(&mut socket, json!({"isFinal": true})).await;
                break;
            }
            if !said.trim().is_empty() {
                say(
                    &mut socket,
                    json!({
                        "audio": BASE64.encode(format!("<{}>", said.trim())),
                        "isFinal": null,
                        "normalizedAlignment": {"chars": ["a"], "charStartTimesMs": [0], "charDurationsMs": [5]},
                        "alignment": null
                    }),
                )
                .await;
            }
        }
        (handshake, received)
    })
    .await;

    let session = voice(&base).tts_realtime().await.unwrap();
    let audio = session.audio();
    // Text straight from a model: cut anywhere, even inside words.
    for piece in ["Hello wor", "ld. How are", " you", "?"] {
        session.send_text(piece).await.unwrap();
    }
    session.finish().await.unwrap();
    let chunks = collect(audio).await.unwrap();
    let heard: Vec<String> = chunks
        .iter()
        .map(|c| String::from_utf8_lossy(c).into_owned())
        .collect();
    assert_eq!(
        heard,
        ["<Hello>", "<world. How>", "<are>", "<you?>", "<end>"]
    );

    let (handshake, received) = server.await.unwrap();
    assert_eq!(handshake.path, "/v1/text-to-speech/voice-123/stream-input");
    assert_eq!(
        handshake.query_value("model_id").as_deref(),
        Some("eleven_flash_v2_5")
    );
    assert_eq!(
        handshake.query_value("output_format").as_deref(),
        Some("mp3_44100_128")
    );
    assert_eq!(handshake.api_key.as_deref(), Some(VOICE_KEY));
    // The protocol: one space to open, whole words that end with a space, and
    // an empty text to close.
    assert_eq!(
        received,
        [
            json!({"text": " "}),
            json!({"text": "Hello "}),
            json!({"text": "world. How "}),
            json!({"text": "are "}),
            json!({"text": "you? "}),
            json!({"text": ""}),
        ]
    );

    // A finished session takes no more text.
    let error = session.send_text("more").await.unwrap_err();
    assert!(matches!(error, AiError::InvalidInput { .. }), "{error:?}");
    // The audio can be taken only once.
    let again = collect_all(session.audio()).await;
    assert!(matches!(again[0], Err(AiError::InvalidInput { .. })));
}

#[tokio::test]
async fn tts_realtime_flush_asks_for_audio_now() {
    let (base, server) = ws_server(|mut socket, _| async move {
        let mut received: Vec<Value> = Vec::new();
        while let Some(Ok(Message::Text(text))) = socket.next().await {
            let value: Value = serde_json::from_str(text.as_str()).unwrap();
            if value["flush"] == true {
                say(&mut socket, json!({"audio": BASE64.encode("flushed")})).await;
            }
            let end = value["text"] == "";
            received.push(value);
            if end {
                say(&mut socket, json!({"isFinal": true})).await;
                break;
            }
        }
        received
    })
    .await;
    let session = voice(&base).tts_realtime().await.unwrap();
    let mut audio = session.audio();
    session.send_text("Half a sent").await.unwrap();
    session.flush().await.unwrap();
    // Audio comes back while the session is still open.
    let first = tokio::time::timeout(Duration::from_secs(3), audio.next())
        .await
        .unwrap();
    assert_eq!(first.unwrap().unwrap(), b"flushed");
    session.finish().await.unwrap();
    assert!(audio.next().await.is_none());
    assert_eq!(
        server.await.unwrap(),
        [
            json!({"text": " "}),
            json!({"text": "Half a "}),
            json!({"text": "sent ", "flush": true}),
            json!({"text": ""}),
        ]
    );
}

#[tokio::test]
async fn tts_realtime_keeps_reading_after_finish_even_if_the_session_is_dropped() {
    let (base, _server) = ws_server(|mut socket, _| async move {
        let _ = read_until_empty_text(&mut socket).await;
        for part in ["one", "two", "three"] {
            tokio::time::sleep(Duration::from_millis(30)).await;
            say(&mut socket, json!({"audio": BASE64.encode(part)})).await;
        }
        say(&mut socket, json!({"audio": null, "isFinal": true})).await;
    })
    .await;
    let session = voice(&base).tts_realtime().await.unwrap();
    let audio = session.audio();
    session.send_text("All of it.").await.unwrap();
    session.finish().await.unwrap();
    drop(session);
    let chunks = collect(audio).await.unwrap();
    assert_eq!(chunks.concat(), b"onetwothree");
}

async fn read_until_empty_text(socket: &mut ServerSocket) -> Vec<Value> {
    let mut received = Vec::new();
    while let Some(Ok(Message::Text(text))) = socket.next().await {
        let value: Value = serde_json::from_str(text.as_str()).unwrap();
        let end = value["text"] == "";
        received.push(value);
        if end {
            break;
        }
    }
    received
}

#[tokio::test]
async fn tts_realtime_stops_when_the_stream_or_the_session_is_dropped() {
    // Dropping the audio stream hangs up.
    let (base, server) = ws_server(|mut socket, _| async move {
        say(&mut socket, json!({"audio": BASE64.encode("some")})).await;
        read_until_closed(&mut socket).await
    })
    .await;
    let session = voice(&base).tts_realtime().await.unwrap();
    let mut audio = session.audio();
    session.send_text("A long story ").await.unwrap();
    assert_eq!(audio.next().await.unwrap().unwrap(), b"some");
    drop(audio);
    let (messages, closed) = server.await.unwrap();
    assert!(closed, "dropping the audio stream must close the socket");
    assert_eq!(messages[0], json!({"text": " "}));
    // The session notices on its next use.
    tokio::time::sleep(Duration::from_millis(50)).await;
    let error = session.send_text("more words ").await.unwrap_err();
    assert!(
        matches!(
            error,
            AiError::ConnectionLost {
                service: Service::Voice,
                ..
            }
        ),
        "{error:?}"
    );

    // Dropping the session without finishing hangs up too.
    let (base, server) =
        ws_server(|mut socket, _| async move { read_until_closed(&mut socket).await }).await;
    let session = voice(&base).tts_realtime().await.unwrap();
    let mut audio = session.audio();
    session.send_text("Never mind ").await.unwrap();
    drop(session);
    assert!(
        server.await.unwrap().1,
        "dropping the session must close the socket"
    );
    assert!(audio.next().await.is_none());

    // And so does close().
    let (base, server) =
        ws_server(|mut socket, _| async move { read_until_closed(&mut socket).await }).await;
    let session = voice(&base).tts_realtime().await.unwrap();
    session.close();
    assert!(server.await.unwrap().1);
}

#[tokio::test]
async fn tts_realtime_reports_problems() {
    // An error message inside the socket.
    let (base, _server) = ws_server(|mut socket, _| async move {
        say(&mut socket, json!({"audio": BASE64.encode("ok")})).await;
        say(
            &mut socket,
            json!({"message": "A voice with voice_id voice-123 does not exist.", "error": "voice_not_found", "code": 1008}),
        )
        .await;
        say(&mut socket, json!({"audio": BASE64.encode("never")})).await;
        tokio::time::sleep(Duration::from_millis(200)).await;
    })
    .await;
    let session = voice(&base).tts_realtime().await.unwrap();
    let items = collect_all(session.audio()).await;
    assert_eq!(items.len(), 2, "audio, the error, then the end");
    assert_eq!(items[0].as_ref().unwrap(), b"ok");
    let error = items[1].as_ref().unwrap_err();
    assert!(
        matches!(
            error,
            AiError::NotFound {
                service: Service::Voice,
                ..
            }
        ),
        "{error:?}"
    );

    // The server closes with a policy error and a reason.
    let (base, _server) = ws_server(|mut socket, _| async move {
        let frame = CloseFrame {
            code: CloseCode::Policy,
            reason: format!("Invalid API key {VOICE_KEY}").into(),
        };
        socket.send(Message::Close(Some(frame))).await.ok();
        tokio::time::sleep(Duration::from_millis(200)).await;
    })
    .await;
    let session = voice(&base).tts_realtime().await.unwrap();
    let items = collect_all(session.audio()).await;
    assert_eq!(items.len(), 1);
    let error = items[0].as_ref().unwrap_err();
    assert!(matches!(error, AiError::WrongKey { .. }), "{error:?}");
    assert!(
        !error.log_detail().contains(VOICE_KEY),
        "{}",
        error.log_detail()
    );

    // Audio that is not base64.
    let (base, _server) = ws_server(|mut socket, _| async move {
        say(&mut socket, json!({"audio": "@@not base64@@"})).await;
        say(&mut socket, json!({"isFinal": true})).await;
    })
    .await;
    let session = voice(&base).tts_realtime().await.unwrap();
    let items = collect_all(session.audio()).await;
    assert!(
        matches!(items[0], Err(AiError::BadResponse { .. })),
        "{:?}",
        items[0]
    );

    // A normal close without a final marker just ends the stream.
    let (base, _server) = ws_server(|mut socket, _| async move {
        say(&mut socket, json!({"audio": BASE64.encode("ok")})).await;
        socket.close(None).await.ok();
    })
    .await;
    let session = voice(&base).tts_realtime().await.unwrap();
    let items = collect(session.audio()).await.unwrap();
    assert_eq!(items, [b"ok".to_vec()]);
}

#[tokio::test]
async fn realtime_reports_a_refused_or_failed_connection() {
    let body = r#"{"detail":{"status":"invalid_api_key","message":"Invalid API key"}}"#;
    let client = voice(&ws_refusing_server(401, body).await);
    let error = client.tts_realtime().await.err().expect("refused");
    assert!(
        matches!(
            error,
            AiError::WrongKey {
                service: Service::Voice,
                status: 401,
                ..
            }
        ),
        "{error:?}"
    );
    assert_eq!(
        error.to_string(),
        "The voice service said the key is wrong."
    );

    let client =
        voice(&ws_refusing_server(403, r#"{"detail":{"status":"unaccepted_terms"}}"#).await);
    let error = client
        .stt_realtime(SttRealtimeOptions::default())
        .await
        .err()
        .expect("refused");
    assert!(
        matches!(error, AiError::NotAllowed { status: 403, .. }),
        "{error:?}"
    );

    let client = voice(&ws_refusing_server(404, "nope").await);
    let error = client.tts_realtime().await.err().expect("refused");
    assert!(
        matches!(error, AiError::NotFound { status: 404, .. }),
        "{error:?}"
    );

    let dead: VoiceClient = voice(&dead_address().await);
    let error = dead.tts_realtime().await.err().expect("nothing listens");
    assert!(
        matches!(
            error,
            AiError::Unreachable {
                service: Service::Voice,
                ..
            }
        ),
        "{error:?}"
    );
    let error = dead
        .stt_realtime(SttRealtimeOptions::default())
        .await
        .err()
        .expect("nothing listens");
    assert!(matches!(error, AiError::Unreachable { .. }), "{error:?}");
    assert_eq!(error.to_string(), "Could not reach the voice service.");
}

// ---------------------------------------------------------------------------
// Speech to text
// ---------------------------------------------------------------------------

#[tokio::test]
async fn stt_realtime_sends_audio_and_gets_text_back() {
    let (base, server) = ws_server(|mut socket, handshake| async move {
        say(
            &mut socket,
            json!({"message_type": "session_started", "session_id": "sess-1", "config": {"sample_rate": 16000}}),
        )
        .await;
        let mut received: Vec<Value> = Vec::new();
        while let Some(Ok(message)) = socket.next().await {
            let Message::Text(text) = message else { break };
            let value: Value = serde_json::from_str(text.as_str()).unwrap();
            let commit = value["commit"] == true;
            received.push(value);
            if commit {
                say(&mut socket, json!({"message_type": "committed_transcript", "text": "Hello there."})).await;
                say(
                    &mut socket,
                    json!({
                        "message_type": "committed_transcript_with_timestamps",
                        "text": "Hello there.",
                        "language_code": "en",
                        "words": [
                            {"text": "Hello", "start": 0.0, "end": 0.4, "type": "word", "speaker_id": "speaker_0", "logprob": -0.1},
                            {"text": " ", "start": 0.4, "end": 0.5, "type": "spacing"},
                            {"text": "there.", "start": 0.5, "end": 0.9, "type": "word", "characters": []}
                        ]
                    }),
                )
                .await;
                socket.close(None).await.ok();
                break;
            }
            say(&mut socket, json!({"message_type": "partial_transcript", "text": "Hello"})).await;
        }
        (handshake, received)
    })
    .await;

    let opts = SttRealtimeOptions {
        sample_rate: 16_000,
        language: Some("en".to_string()),
        auto_commit: false,
        word_times: true,
    };
    let session = voice(&base).stt_realtime(opts).await.unwrap();
    let events = session.events();
    let pcm_one: Vec<u8> = (0..=255u8).collect();
    let pcm_two: Vec<u8> = vec![0, 1, 0, 255, 127, 128];
    session.send_audio(pcm_one.clone()).await.unwrap();
    session.send_audio(Vec::new()).await.unwrap(); // nothing to send, no message
    session.send_audio(pcm_two.clone()).await.unwrap();
    session.commit().await.unwrap();

    let events = collect(events).await.unwrap();
    assert_eq!(
        events,
        [
            SttRealtimeEvent::Started {
                session_id: "sess-1".to_string()
            },
            SttRealtimeEvent::Partial {
                text: "Hello".to_string()
            },
            SttRealtimeEvent::Partial {
                text: "Hello".to_string()
            },
            SttRealtimeEvent::Final {
                text: "Hello there.".to_string()
            },
            SttRealtimeEvent::FinalWords {
                text: "Hello there.".to_string(),
                language: Some("en".to_string()),
                words: vec![
                    Word {
                        text: "Hello".to_string(),
                        start_ms: 0,
                        end_ms: 400,
                        speaker: Some("speaker_0".to_string())
                    },
                    Word {
                        text: "there.".to_string(),
                        start_ms: 500,
                        end_ms: 900,
                        speaker: None
                    },
                ],
            },
        ]
    );

    let (handshake, received) = server.await.unwrap();
    assert_eq!(handshake.path, "/v1/speech-to-text/realtime");
    assert_eq!(handshake.api_key.as_deref(), Some(VOICE_KEY));
    assert_eq!(
        handshake.query_value("model_id").as_deref(),
        Some("scribe_v2_realtime")
    );
    assert_eq!(
        handshake.query_value("audio_format").as_deref(),
        Some("pcm_16000")
    );
    assert_eq!(
        handshake.query_value("commit_strategy").as_deref(),
        Some("manual")
    );
    assert_eq!(
        handshake.query_value("include_timestamps").as_deref(),
        Some("true")
    );
    assert_eq!(
        handshake.query_value("language_code").as_deref(),
        Some("en")
    );

    assert_eq!(received.len(), 3);
    for (message, pcm) in received.iter().zip([&pcm_one, &pcm_two]) {
        assert_eq!(message["message_type"], "input_audio_chunk");
        assert_eq!(message["commit"], false);
        assert_eq!(message["sample_rate"], 16_000);
        let audio = BASE64
            .decode(message["audio_base_64"].as_str().unwrap())
            .unwrap();
        assert_eq!(&audio, pcm);
    }
    // A manual commit is an empty chunk with commit set.
    assert_eq!(
        received[2],
        json!({"message_type": "input_audio_chunk", "audio_base_64": "", "commit": true, "sample_rate": 16_000})
    );
}

#[tokio::test]
async fn stt_realtime_defaults_let_the_service_find_the_pauses() {
    let (base, server) = ws_server(|mut socket, handshake| async move {
        socket.close(None).await.ok();
        handshake
    })
    .await;
    let mut config = voice_config(&base);
    config.stt_model = Some("scribe_v3".to_string());
    let session = VoiceClient::new(config)
        .unwrap()
        .stt_realtime(SttRealtimeOptions {
            sample_rate: 48_000,
            ..SttRealtimeOptions::default()
        })
        .await
        .unwrap();
    assert!(collect(session.events()).await.unwrap().is_empty());
    let handshake = server.await.unwrap();
    assert_eq!(
        handshake.query_value("commit_strategy").as_deref(),
        Some("vad")
    );
    assert_eq!(
        handshake.query_value("audio_format").as_deref(),
        Some("pcm_48000")
    );
    assert_eq!(
        handshake.query_value("model_id").as_deref(),
        Some("scribe_v3_live")
    );
    assert_eq!(handshake.query_value("include_timestamps"), None);
    assert_eq!(handshake.query_value("language_code"), None);
}

#[tokio::test]
async fn stt_realtime_checks_the_sample_rate_before_connecting() {
    let client = voice(&dead_address().await);
    for rate in [0, 11_025, 16_001, 96_000] {
        let opts = SttRealtimeOptions {
            sample_rate: rate,
            ..SttRealtimeOptions::default()
        };
        let error = client.stt_realtime(opts).await.err().expect("bad rate");
        assert!(
            matches!(error, AiError::InvalidInput { .. }),
            "{rate}: {error:?}"
        );
    }
}

#[tokio::test]
async fn stt_realtime_reports_problems_and_keeps_going_when_it_can() {
    let (base, _server) = ws_server(|mut socket, _| async move {
        say(
            &mut socket,
            json!({"message_type": "session_started", "session_id": "s"}),
        )
        .await;
        say(
            &mut socket,
            json!({"message_type": "input_error", "error": "Audio chunk is not valid PCM"}),
        )
        .await;
        say(
            &mut socket,
            json!({"message_type": "some_new_event", "data": 1}),
        )
        .await;
        say(
            &mut socket,
            json!({"message_type": "commit_throttled", "error": "Commit throttled"}),
        )
        .await;
        say(
            &mut socket,
            json!({"message_type": "partial_transcript", "text": "still here"}),
        )
        .await;
        say(
            &mut socket,
            json!({"message_type": "quota_exceeded", "error": "Quota exceeded"}),
        )
        .await;
        say(
            &mut socket,
            json!({"message_type": "partial_transcript", "text": "never seen"}),
        )
        .await;
        tokio::time::sleep(Duration::from_millis(200)).await;
    })
    .await;
    let session = voice(&base)
        .stt_realtime(SttRealtimeOptions::default())
        .await
        .unwrap();
    let items = collect_all(session.events()).await;
    assert_eq!(items.len(), 5, "{items:?}");
    assert!(matches!(items[0], Ok(SttRealtimeEvent::Started { .. })));
    match &items[1] {
        Err(AiError::ServerSaid {
            service: Service::Voice,
            message,
            ..
        }) => {
            assert_eq!(message, "Audio chunk is not valid PCM")
        }
        other => panic!("unexpected: {other:?}"),
    }
    assert!(
        matches!(items[2], Err(AiError::TooManyRequests { .. })),
        "{:?}",
        items[2]
    );
    assert_eq!(
        items[3],
        Ok(SttRealtimeEvent::Partial {
            text: "still here".to_string()
        })
    );
    // Out of credit ends the session.
    assert!(
        matches!(items[4], Err(AiError::OutOfCredit { .. })),
        "{:?}",
        items[4]
    );
}

#[tokio::test]
async fn stt_realtime_stops_when_the_stream_or_the_session_is_dropped() {
    let (base, server) = ws_server(|mut socket, _| async move {
        say(
            &mut socket,
            json!({"message_type": "session_started", "session_id": "s"}),
        )
        .await;
        read_until_closed(&mut socket).await
    })
    .await;
    let session = voice(&base)
        .stt_realtime(SttRealtimeOptions::default())
        .await
        .unwrap();
    let mut events = session.events();
    assert!(matches!(
        events.next().await,
        Some(Ok(SttRealtimeEvent::Started { .. }))
    ));
    session.send_audio(vec![1, 2, 3, 4]).await.unwrap();
    // Let the audio go out first: a cancel wins over anything still queued.
    tokio::time::sleep(Duration::from_millis(50)).await;
    drop(events);
    let (messages, closed) = server.await.unwrap();
    assert!(closed, "dropping the event stream must close the socket");
    assert_eq!(messages.len(), 1);

    let (base, server) =
        ws_server(|mut socket, _| async move { read_until_closed(&mut socket).await }).await;
    let session = voice(&base)
        .stt_realtime(SttRealtimeOptions::default())
        .await
        .unwrap();
    let mut events = session.events();
    drop(session);
    assert!(
        server.await.unwrap().1,
        "dropping the session must close the socket"
    );
    assert!(events.next().await.is_none());

    let (base, server) =
        ws_server(|mut socket, _| async move { read_until_closed(&mut socket).await }).await;
    let session = voice(&base)
        .stt_realtime(SttRealtimeOptions::default())
        .await
        .unwrap();
    session.close();
    assert!(server.await.unwrap().1);
}
