//! The voice client (ElevenLabs HTTP API) against a local mock server.

mod common;

use std::time::Duration;

use common::*;
use futures::StreamExt;
use serde_json::{json, Value};
use wiremock::matchers::{any, header, method, path, query_param, query_param_is_missing};
use wiremock::{Mock, MockServer, Request, ResponseTemplate};
use wren_ai::{
    AiError, Service, VoiceClient, VoiceConfig, VoiceInfo, Word, DEFAULT_STT_MODEL,
    DEFAULT_TTS_MODEL, DEFAULT_VOICE_BASE_URL, DEFAULT_VOICE_ID,
};

const MP3: &[u8] = b"ID3\x04\x00fake-mp3-bytes\xff\xfb\x90\x00";

// ---------------------------------------------------------------------------
// Settings
// ---------------------------------------------------------------------------

#[test]
fn voice_settings_are_checked_and_defaults_are_filled_in() {
    let empty_key = VoiceConfig {
        api_key: "  ".to_string(),
        ..VoiceConfig::default()
    };
    assert!(matches!(
        VoiceClient::new(empty_key),
        Err(AiError::InvalidConfig { .. })
    ));
    for bad in ["not a url", "ftp://example.com", "wss://api.elevenlabs.io"] {
        let config = VoiceConfig {
            api_key: VOICE_KEY.to_string(),
            base_url: Some(bad.to_string()),
            ..VoiceConfig::default()
        };
        assert!(
            matches!(VoiceClient::new(config), Err(AiError::InvalidConfig { .. })),
            "{bad}"
        );
    }

    assert_eq!(DEFAULT_VOICE_BASE_URL, "https://api.elevenlabs.io");
    assert_eq!(DEFAULT_TTS_MODEL, "eleven_flash_v2_5");
    assert_eq!(DEFAULT_STT_MODEL, "scribe_v2");
    let config = VoiceConfig {
        api_key: VOICE_KEY.to_string(),
        ..VoiceConfig::default()
    };
    let client = VoiceClient::new(config.clone()).unwrap();
    let printed = format!("{config:?} {client:?}");
    assert!(!printed.contains(VOICE_KEY), "{printed}");
    assert!(printed.contains("api.elevenlabs.io"), "{printed}");
    assert!(printed.contains(DEFAULT_VOICE_ID), "{printed}");
    assert!(printed.contains("eleven_flash_v2_5"), "{printed}");
    assert!(printed.contains("scribe_v2"), "{printed}");
}

// ---------------------------------------------------------------------------
// Voices
// ---------------------------------------------------------------------------

#[tokio::test]
async fn list_voices_reads_every_page() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/v2/voices"))
        .and(header("xi-api-key", VOICE_KEY))
        .and(query_param("page_size", "100"))
        .and(query_param_is_missing("next_page_token"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "voices": [
                {
                    "voice_id": "JBFqnCBsd6RMkjVDRZzb", "name": "George", "category": "premade",
                    "preview_url": "https://storage.example/george.mp3",
                    "labels": {"accent": "british"}, "settings": null, "is_owner": false
                },
                {"voice_id": "v2", "name": "", "category": null, "preview_url": null},
                {"name": "no id, skipped"}
            ],
            "has_more": true, "total_count": 3, "next_page_token": "page-2"
        })))
        .expect(1)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/v2/voices"))
        .and(query_param("next_page_token", "page-2"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "voices": [{"voice_id": "v3", "name": "My clone", "category": "cloned"}],
            "has_more": false, "total_count": 3, "next_page_token": null
        })))
        .expect(1)
        .mount(&server)
        .await;

    let voices = voice(&server.uri()).list_voices().await.unwrap();
    assert_eq!(
        voices,
        [
            VoiceInfo {
                id: "JBFqnCBsd6RMkjVDRZzb".to_string(),
                name: "George".to_string(),
                category: Some("premade".to_string()),
                preview_url: Some("https://storage.example/george.mp3".to_string()),
            },
            VoiceInfo {
                id: "v2".to_string(),
                name: "v2".to_string(),
                category: None,
                preview_url: None,
            },
            VoiceInfo {
                id: "v3".to_string(),
                name: "My clone".to_string(),
                category: Some("cloned".to_string()),
                preview_url: None,
            },
        ]
    );
}

#[tokio::test]
async fn list_voices_stops_if_the_server_never_stops_paging() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/v2/voices"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "voices": [{"voice_id": "v", "name": "V"}], "has_more": true, "next_page_token": "again"
        })))
        .mount(&server)
        .await;
    let voices = voice(&server.uri()).list_voices().await.unwrap();
    assert_eq!(voices.len(), 20);
    assert_eq!(server.received_requests().await.unwrap().len(), 20);
}

// ---------------------------------------------------------------------------
// Speech to text
// ---------------------------------------------------------------------------

struct FormPart {
    name: String,
    file_name: Option<String>,
    content_type: Option<String>,
    data: Vec<u8>,
}

/// Reads the multipart body the mock server received.
async fn form_parts(request: &Request) -> Vec<FormPart> {
    let content_type = request
        .headers
        .get("content-type")
        .unwrap()
        .to_str()
        .unwrap();
    assert!(
        content_type.starts_with("multipart/form-data; boundary="),
        "{content_type}"
    );
    let boundary = multer::parse_boundary(content_type).unwrap();
    let body = bytes::Bytes::from(request.body.clone());
    let stream = futures::stream::once(async move { Ok::<_, std::convert::Infallible>(body) });
    let mut multipart = multer::Multipart::new(stream, boundary);
    let mut parts = Vec::new();
    while let Some(field) = multipart.next_field().await.unwrap() {
        parts.push(FormPart {
            name: field.name().unwrap_or_default().to_string(),
            file_name: field.file_name().map(str::to_string),
            content_type: field.content_type().map(|m| m.to_string()),
            data: field.bytes().await.unwrap().to_vec(),
        });
    }
    parts
}

fn text_of<'a>(parts: &'a [FormPart], name: &str) -> Option<&'a str> {
    parts
        .iter()
        .find(|p| p.name == name)
        .map(|p| std::str::from_utf8(&p.data).unwrap())
}

fn scribe_answer() -> Value {
    json!({
        "language_code": "en",
        "language_probability": 0.98,
        "text": "Hello there. Hi!",
        "words": [
            {"text": "Hello", "start": 0.119, "end": 0.459, "type": "word", "speaker_id": "speaker_0", "logprob": -0.1},
            {"text": " ", "start": 0.459, "end": 0.5, "type": "spacing", "speaker_id": "speaker_0"},
            {"text": "there.", "start": 0.5, "end": 0.9996, "type": "word", "speaker_id": "speaker_0",
             "characters": [{"text": "t", "start": 0.5, "end": 0.6}]},
            {"text": " ", "start": 0.9996, "end": 1.2, "type": "spacing", "speaker_id": "speaker_1"},
            {"text": "(laughs)", "start": 1.2, "end": 1.5, "type": "audio_event", "speaker_id": null},
            {"text": "Hi!", "start": 61.25, "end": 61.5, "type": "word", "speaker_id": "speaker_1"}
        ],
        "transcription_id": "abc"
    })
}

async fn scribe_server() -> MockServer {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/v1/speech-to-text"))
        .and(header("xi-api-key", VOICE_KEY))
        .respond_with(ResponseTemplate::new(200).set_body_json(scribe_answer()))
        .mount(&server)
        .await;
    server
}

#[tokio::test]
async fn speech_to_text_uploads_the_file_the_documented_way() {
    let server = scribe_server().await;
    let dir = tempfile::tempdir().unwrap();
    let audio_path = dir.path().join("question.wav");
    let audio: Vec<u8> = (0..=255u8).cycle().take(70_000).collect();
    std::fs::write(&audio_path, &audio).unwrap();

    let transcript = voice(&server.uri())
        .speech_to_text(audio_path.to_str().unwrap(), Some(" en ".to_string()))
        .await
        .unwrap();

    // What came back: real words only, times in milliseconds, speakers kept.
    assert_eq!(transcript.text, "Hello there. Hi!");
    assert_eq!(transcript.language.as_deref(), Some("en"));
    let word = |text: &str, start_ms, end_ms, speaker: Option<&str>| Word {
        text: text.to_string(),
        start_ms,
        end_ms,
        speaker: speaker.map(str::to_string),
    };
    assert_eq!(
        transcript.words,
        [
            word("Hello", 119, 459, Some("speaker_0")),
            word("there.", 500, 1000, Some("speaker_0")),
            word("(laughs)", 1200, 1500, None),
            word("Hi!", 61250, 61500, Some("speaker_1")),
        ]
    );

    // What was sent: one multipart form with the model, the flags and the file.
    let requests = server.received_requests().await.unwrap();
    assert_eq!(requests.len(), 1);
    let parts = form_parts(&requests[0]).await;
    assert_eq!(text_of(&parts, "model_id"), Some("scribe_v2"));
    assert_eq!(text_of(&parts, "diarize"), Some("true"));
    assert_eq!(text_of(&parts, "timestamps_granularity"), Some("word"));
    assert_eq!(text_of(&parts, "tag_audio_events"), Some("false"));
    assert_eq!(text_of(&parts, "language_code"), Some("en"));
    let file = parts
        .iter()
        .find(|p| p.name == "file")
        .expect("a file part");
    assert_eq!(file.file_name.as_deref(), Some("question.wav"));
    assert!(
        file.content_type.as_deref().unwrap().starts_with("audio/"),
        "{:?}",
        file.content_type
    );
    assert_eq!(file.data, audio, "the whole file arrives, byte for byte");
    let names: Vec<&str> = parts.iter().map(|p| p.name.as_str()).collect();
    assert_eq!(
        names,
        [
            "model_id",
            "diarize",
            "timestamps_granularity",
            "tag_audio_events",
            "language_code",
            "file"
        ]
    );
}

#[tokio::test]
async fn speech_to_text_bytes_uploads_memory_audio_and_uses_the_chosen_model() {
    let server = scribe_server().await;
    let mut config = voice_config(&server.uri());
    config.stt_model = Some("scribe_v3".to_string());
    let client = VoiceClient::new(config).unwrap();
    let transcript = client
        .speech_to_text_bytes(b"OggS-fake".to_vec(), "note.webm", None)
        .await
        .unwrap();
    assert_eq!(transcript.words.len(), 4);

    let requests = server.received_requests().await.unwrap();
    let parts = form_parts(&requests[0]).await;
    assert_eq!(text_of(&parts, "model_id"), Some("scribe_v3"));
    assert_eq!(
        text_of(&parts, "language_code"),
        None,
        "no language means: detect it"
    );
    let file = parts.iter().find(|p| p.name == "file").unwrap();
    assert_eq!(file.file_name.as_deref(), Some("note.webm"));
    assert_eq!(file.content_type.as_deref(), Some("video/webm"));
    assert_eq!(file.data, b"OggS-fake");

    // A file name is always sent, even if the caller has none.
    client
        .speech_to_text_bytes(vec![1, 2, 3], "  ", Some(String::new()))
        .await
        .unwrap();
    let requests = server.received_requests().await.unwrap();
    let parts = form_parts(&requests[1]).await;
    let file = parts.iter().find(|p| p.name == "file").unwrap();
    assert_eq!(file.file_name.as_deref(), Some("audio"));
    assert_eq!(
        file.content_type.as_deref(),
        Some("application/octet-stream")
    );
    assert_eq!(text_of(&parts, "language_code"), None);
}

#[tokio::test]
async fn speech_to_text_reads_sparse_and_multichannel_answers() {
    for (answer, text, words) in [
        (json!({"text": " Just text. "}), "Just text.", 0),
        (json!({"text": "", "words": []}), "", 0),
        (json!({}), "", 0),
        (
            json!({"transcripts": [
                {"language_code": "en", "text": "Left side.", "channel_index": 0,
                 "words": [{"text": "Left", "start": 2.0, "end": 2.5, "type": "word"}]},
                {"language_code": "en", "text": "Right side.", "channel_index": 1,
                 "words": [{"text": "Right", "start": 1.0, "end": 1.5, "type": "word"}]}
            ]}),
            "Left side.\nRight side.",
            2,
        ),
    ] {
        let server = MockServer::start().await;
        Mock::given(method("POST"))
            .and(path("/v1/speech-to-text"))
            .respond_with(ResponseTemplate::new(200).set_body_json(answer))
            .mount(&server)
            .await;
        let transcript = voice(&server.uri())
            .speech_to_text_bytes(vec![1], "a.mp3", None)
            .await
            .unwrap();
        assert_eq!(transcript.text, text);
        assert_eq!(transcript.words.len(), words);
        if words == 2 {
            assert_eq!(transcript.words[0].text, "Right", "words are in time order");
        }
    }
}

#[tokio::test]
async fn speech_to_text_reports_file_and_input_problems_without_any_network() {
    let server = scribe_server().await;
    let client = voice(&server.uri());
    let error = client
        .speech_to_text("/no/such/dir/audio.wav", None)
        .await
        .unwrap_err();
    match &error {
        AiError::File { path, .. } => assert_eq!(path, "/no/such/dir/audio.wav"),
        other => panic!("unexpected: {other:?}"),
    }
    assert_eq!(
        error.to_string(),
        "There was a problem with the file /no/such/dir/audio.wav."
    );

    let error = client
        .speech_to_text_bytes(Vec::new(), "a.wav", None)
        .await
        .unwrap_err();
    assert!(matches!(error, AiError::InvalidInput { .. }));
    assert!(server.received_requests().await.unwrap().is_empty());
}

#[tokio::test]
async fn speech_to_text_reports_an_answer_that_is_not_json() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .respond_with(ResponseTemplate::new(200).set_body_string("<html>oops</html>"))
        .mount(&server)
        .await;
    let error = voice(&server.uri())
        .speech_to_text_bytes(vec![1], "a.mp3", None)
        .await
        .unwrap_err();
    assert!(
        matches!(
            error,
            AiError::BadResponse {
                service: Service::Voice,
                ..
            }
        ),
        "{error:?}"
    );
    assert_eq!(
        error.to_string(),
        "The voice service sent an answer we could not read."
    );
}

// ---------------------------------------------------------------------------
// Text to speech
// ---------------------------------------------------------------------------

async fn speech_server() -> MockServer {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(header("xi-api-key", VOICE_KEY))
        .respond_with(ResponseTemplate::new(200).set_body_raw(MP3, "audio/mpeg"))
        .mount(&server)
        .await;
    server
}

#[tokio::test]
async fn text_to_speech_calls_the_documented_endpoint_and_saves_the_file() {
    let server = speech_server().await;
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("answer.mp3");
    let out = out.to_str().unwrap();

    let file = voice(&server.uri())
        .text_to_speech("The launch is on Monday.", out)
        .await
        .unwrap();
    assert_eq!(file.path, out);
    assert_eq!(file.mime, "audio/mpeg");
    assert_eq!(file.bytes, MP3.len() as u64);
    assert_eq!(std::fs::read(out).unwrap(), MP3);

    let requests = server.received_requests().await.unwrap();
    assert_eq!(requests.len(), 1);
    let request = &requests[0];
    assert_eq!(request.method.as_str(), "POST");
    assert_eq!(request.url.path(), "/v1/text-to-speech/voice-123");
    assert_eq!(request.url.query(), Some("output_format=mp3_44100_128"));
    assert_eq!(
        request.headers.get("content-type").unwrap(),
        "application/json"
    );
    assert_eq!(
        request.body_json::<Value>().unwrap(),
        json!({"text": "The launch is on Monday.", "model_id": "eleven_flash_v2_5"})
    );
}

#[tokio::test]
async fn text_to_speech_uses_the_chosen_voice_and_model_and_a_proxy_path() {
    let server = speech_server().await;
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("a.mp3");
    let config = VoiceConfig {
        api_key: format!("  {VOICE_KEY}\n"),
        // A team proxy in front of the API, with a path, a slash and a query.
        base_url: Some(format!("{}/eleven/?debug=1#frag", server.uri())),
        // A voice id can never change the path.
        voice_id: Some("we/ird?id".to_string()),
        tts_model: Some("eleven_multilingual_v2".to_string()),
        stt_model: None,
    };
    VoiceClient::new(config)
        .unwrap()
        .text_to_speech("Hallo", out.to_str().unwrap())
        .await
        .unwrap();
    let requests = server.received_requests().await.unwrap();
    assert_eq!(
        requests[0].url.path(),
        "/eleven/v1/text-to-speech/we%2Fird%3Fid"
    );
    assert_eq!(requests[0].url.query(), Some("output_format=mp3_44100_128"));
    assert_eq!(
        requests[0].body_json::<Value>().unwrap()["model_id"],
        "eleven_multilingual_v2"
    );
}

#[tokio::test]
async fn text_to_speech_leaves_no_file_behind_when_it_fails() {
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("answer.mp3");
    let out_path = out.to_str().unwrap();

    // The service says no.
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .respond_with(ResponseTemplate::new(401).set_body_json(
            json!({"detail": {"status": "invalid_api_key", "message": "Invalid API key"}}),
        ))
        .mount(&server)
        .await;
    let client = voice(&server.uri());
    let error = client.text_to_speech("Hello", out_path).await.unwrap_err();
    assert!(matches!(
        error,
        AiError::WrongKey {
            service: Service::Voice,
            status: 401,
            ..
        }
    ));
    assert_eq!(
        error.to_string(),
        "The voice service said the key is wrong."
    );
    assert!(!out.exists());

    // The service sends an empty body.
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .respond_with(ResponseTemplate::new(200).set_body_raw(Vec::<u8>::new(), "audio/mpeg"))
        .mount(&server)
        .await;
    let error = voice(&server.uri())
        .text_to_speech("Hello", out_path)
        .await
        .unwrap_err();
    assert!(matches!(error, AiError::BadResponse { .. }), "{error:?}");
    assert!(!out.exists());

    // The connection breaks in the middle of the audio.
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let (mut socket, _) = listener.accept().await.unwrap();
        let mut buffer = [0u8; 8192];
        let _ = socket.read(&mut buffer).await;
        socket
            .write_all(b"HTTP/1.1 200 OK\r\ncontent-type: audio/mpeg\r\ncontent-length: 1000\r\n\r\nonly-a-bit")
            .await
            .unwrap();
        socket.flush().await.unwrap();
        tokio::time::sleep(Duration::from_millis(100)).await;
    });
    let error = voice(&format!("http://{addr}"))
        .text_to_speech("Hello", out_path)
        .await
        .unwrap_err();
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
    assert!(!out.exists(), "half an audio file must not stay on disk");

    // The folder does not exist.
    let server = speech_server().await;
    let error = voice(&server.uri())
        .text_to_speech("Hello", "/no/such/dir/answer.mp3")
        .await
        .unwrap_err();
    assert!(matches!(error, AiError::File { .. }), "{error:?}");
}

#[tokio::test]
async fn empty_text_is_refused_before_any_request() {
    let server = speech_server().await;
    let client = voice(&server.uri());
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("a.mp3");
    let error = client
        .text_to_speech(" \n", out.to_str().unwrap())
        .await
        .unwrap_err();
    assert!(matches!(error, AiError::InvalidInput { .. }));
    assert_eq!(error.to_string(), "There is no text to speak.");
    assert!(!out.exists());
    let items = collect_all(client.text_to_speech_stream("")).await;
    assert_eq!(items.len(), 1);
    assert!(matches!(items[0], Err(AiError::InvalidInput { .. })));
    assert!(server.received_requests().await.unwrap().is_empty());
}

#[tokio::test]
async fn text_to_speech_stream_calls_the_stream_endpoint() {
    let server = speech_server().await;
    let chunks = collect(voice(&server.uri()).text_to_speech_stream("Hello there"))
        .await
        .unwrap();
    assert_eq!(chunks.concat(), MP3);
    let requests = server.received_requests().await.unwrap();
    assert_eq!(
        requests[0].url.path(),
        "/v1/text-to-speech/voice-123/stream"
    );
    assert_eq!(requests[0].url.query(), Some("output_format=mp3_44100_128"));
    assert_eq!(
        requests[0].body_json::<Value>().unwrap(),
        json!({"text": "Hello there", "model_id": "eleven_flash_v2_5"})
    );
}

#[tokio::test]
async fn text_to_speech_stream_gives_audio_as_it_arrives_and_stops_when_dropped() {
    let pieces: Vec<Vec<u8>> = vec![b"first-".to_vec(), b"second-".to_vec(), b"third".to_vec()];
    let (base, server) = serve_chunks("audio/mpeg", pieces, true).await;
    let mut stream = voice(&base).text_to_speech_stream("Hello there");
    let mut got = Vec::new();
    while got.len() < b"first-second-third".len() {
        let chunk = tokio::time::timeout(Duration::from_secs(3), stream.next())
            .await
            .expect("audio must not wait for the end of the answer")
            .unwrap()
            .unwrap();
        got.extend(chunk);
    }
    assert_eq!(got, b"first-second-third");

    drop(stream);
    let report = server.await.unwrap();
    assert!(report.client_closed, "dropping the stream must hang up");
    assert!(report.request.starts_with(
        "POST /v1/text-to-speech/voice-123/stream?output_format=mp3_44100_128 HTTP/1.1"
    ));
    assert!(report
        .request
        .to_lowercase()
        .contains(&format!("xi-api-key: {VOICE_KEY}")));
}

// ---------------------------------------------------------------------------
// Errors by status code
// ---------------------------------------------------------------------------

#[tokio::test]
async fn voice_http_errors_map_to_the_right_kind() {
    type Check = fn(&AiError) -> bool;
    let detail = |status: &str, message: &str| {
        json!({"detail": {"status": status, "message": message}}).to_string()
    };
    let cases: Vec<(u16, String, Check, &str)> = vec![
        (401, detail("invalid_api_key", "Invalid API key: xi-test-key-0987654321"),
            |e| matches!(e, AiError::WrongKey { service: Service::Voice, status: 401, .. }),
            "The voice service said the key is wrong."),
        (401, detail("quota_exceeded", "This request exceeds your quota."),
            |e| matches!(e, AiError::OutOfCredit { status: 401, .. }),
            "The account for the voice service has no credit left."),
        (401, detail("missing_permissions", "The API key is missing the permission text_to_speech"),
            |e| matches!(e, AiError::NotAllowed { status: 401, .. }),
            "The voice service said this key is not allowed to do that."),
        (402, detail("payment_required", "Upgrade your plan"),
            |e| matches!(e, AiError::OutOfCredit { status: 402, .. }),
            "The account for the voice service has no credit left."),
        (403, detail("only_for_creator+", "Not on your plan"),
            |e| matches!(e, AiError::NotAllowed { status: 403, .. }),
            "The voice service said this key is not allowed to do that."),
        (404, detail("voice_not_found", "A voice with that id was not found."),
            |e| matches!(e, AiError::NotFound { status: 404, .. }),
            "The voice service could not find that. Check the voice."),
        (422, json!({"detail": [{"loc": ["body", "text"], "msg": "field required", "type": "value_error.missing"}]}).to_string(),
            |e| matches!(e, AiError::Rejected { status: 422, .. }),
            "The voice service did not accept the request."),
        (429, detail("too_many_concurrent_requests", "Too many requests at once."),
            |e| matches!(e, AiError::TooManyRequests { status: 429, .. }),
            "The voice service is getting too many requests. Wait a bit and try again."),
        (429, detail("system_busy", "We are busy"),
            |e| matches!(e, AiError::TooManyRequests { status: 429, .. }),
            "The voice service is getting too many requests. Wait a bit and try again."),
        (500, "Internal Server Error".to_string(),
            |e| matches!(e, AiError::ServerDown { status: 500, .. }),
            "The voice service had a problem. Try again in a bit."),
        (503, String::new(),
            |e| matches!(e, AiError::ServerDown { status: 503, .. }),
            "The voice service had a problem. Try again in a bit."),
    ];
    let dir = tempfile::tempdir().unwrap();
    let out = dir.path().join("a.mp3");
    for (status, body, check, sentence) in cases {
        let server = MockServer::start().await;
        Mock::given(any())
            .respond_with(ResponseTemplate::new(status).set_body_string(body.clone()))
            .mount(&server)
            .await;
        let client = voice(&server.uri());
        let errors = [
            client.list_voices().await.unwrap_err(),
            client
                .speech_to_text_bytes(vec![1], "a.wav", None)
                .await
                .unwrap_err(),
            client
                .text_to_speech("Hi", out.to_str().unwrap())
                .await
                .unwrap_err(),
            collect(client.text_to_speech_stream("Hi"))
                .await
                .unwrap_err(),
        ];
        for error in &errors {
            assert!(check(error), "HTTP {status} {body} gave {error:?}");
            assert_eq!(error.to_string(), sentence);
            assert_eq!(error.status(), Some(status));
            let detail = error.log_detail();
            assert!(
                !detail.contains(VOICE_KEY),
                "the key must never be in an error: {detail}"
            );
            if body.contains("Invalid API key") {
                assert!(detail.contains("Invalid API key: ***"), "{detail}");
            }
        }
        assert_eq!(
            server.received_requests().await.unwrap().len(),
            4,
            "no hidden retries"
        );
    }

    let dead = voice(&dead_address().await);
    let error = dead.list_voices().await.unwrap_err();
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
    assert_eq!(error.to_string(), "Could not reach the voice service.");
    assert!(error.is_retryable());
}

// ---------------------------------------------------------------------------
// Test connection
// ---------------------------------------------------------------------------

#[tokio::test]
async fn voice_test_connection_checks_the_key_and_the_voice() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/v2/voices"))
        .and(header("xi-api-key", VOICE_KEY))
        .and(query_param("page_size", "1"))
        .and(query_param("voice_ids", "voice-123"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "voices": [{"voice_id": "voice-123", "name": "Mine"}], "has_more": false
        })))
        .expect(1)
        .mount(&server)
        .await;
    let info = voice(&server.uri()).test_connection().await.unwrap();
    assert!(info.ok && info.model_found, "{info:?}");
    assert_eq!(info.note, "Connected. The voice is ready.");
    assert!(info.latency_ms < 5_000);
}

#[tokio::test]
async fn voice_test_connection_explains_what_is_wrong() {
    let answers: Vec<(ResponseTemplate, bool, bool, &str)> = vec![
        (
            ResponseTemplate::new(200).set_body_json(json!({"voices": [], "has_more": false})),
            true,
            false,
            "Connected, but this account does not have the chosen voice.",
        ),
        (
            ResponseTemplate::new(200)
                .set_body_json(json!({"voices": [{"voice_id": "another", "name": "Other"}]})),
            true,
            false,
            "Connected, but this account does not have the chosen voice.",
        ),
        (
            ResponseTemplate::new(401).set_body_json(
                json!({"detail": {"status": "invalid_api_key", "message": "Invalid API key"}}),
            ),
            false,
            false,
            "The voice service said the key is wrong.",
        ),
        (
            ResponseTemplate::new(401).set_body_json(json!({"detail": {
                "status": "missing_permissions",
                "message": "The API key you used is missing the permission voices_read"
            }})),
            true,
            false,
            "The key works, but it is not allowed to list voices, so the voice could not be checked.",
        ),
        (
            ResponseTemplate::new(500),
            false,
            false,
            "The voice service had a problem. Try again in a bit.",
        ),
    ];
    for (answer, ok, found, note) in answers {
        let server = MockServer::start().await;
        Mock::given(method("GET"))
            .and(path("/v2/voices"))
            .respond_with(answer)
            .mount(&server)
            .await;
        let info = voice(&server.uri()).test_connection().await.unwrap();
        assert_eq!(
            (info.ok, info.model_found, info.note.as_str()),
            (ok, found, note)
        );
    }

    let info = voice(&dead_address().await)
        .test_connection()
        .await
        .unwrap();
    assert!(!info.ok);
    assert_eq!(info.note, "Could not reach the voice service.");
}
