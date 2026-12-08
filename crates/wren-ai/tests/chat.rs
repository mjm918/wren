//! The chat client against a local mock server.

mod common;

use std::time::{Duration, Instant};

use common::*;
use futures::StreamExt;
use serde_json::{json, Value};
use wiremock::matchers::{body_partial_json, header, method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};
use wren_ai::{describe_destination, AiClient, AiError, ChatMessage, Header, ModelInfo, Service};

const SSE: &str = "text/event-stream";

fn hello() -> Vec<ChatMessage> {
    vec![
        ChatMessage::system("Be brief."),
        ChatMessage::user("Say hello"),
    ]
}

/// A mock server whose chat endpoint answers every call with `body`.
async fn chat_server(body: impl Into<String>, mime: &str) -> MockServer {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .respond_with(ResponseTemplate::new(200).set_body_raw(body.into(), mime))
        .mount(&server)
        .await;
    server
}

async fn stream_text(server: &MockServer) -> wren_ai::Result<(String, Option<String>)> {
    let client = ai(&format!("{}/v1", server.uri()));
    collect_text(client.chat_stream(hello())).await
}

async fn last_request_json(server: &MockServer) -> Value {
    let requests = server.received_requests().await.expect("recording is on");
    requests
        .last()
        .expect("a request")
        .body_json()
        .expect("json body")
}

// ---------------------------------------------------------------------------
// Settings
// ---------------------------------------------------------------------------

#[test]
fn bad_settings_are_refused_without_any_network() {
    let mut config = ai_config("not a url");
    assert!(matches!(
        AiClient::new(config.clone()),
        Err(AiError::InvalidConfig { .. })
    ));
    config.base_url = "ftp://example.com/v1".to_string();
    assert!(matches!(
        AiClient::new(config.clone()),
        Err(AiError::InvalidConfig { .. })
    ));
    config.base_url = "http://localhost:1/v1".to_string();
    config.extra_headers = vec![Header {
        name: "bad name".to_string(),
        value: "x".to_string(),
    }];
    assert!(matches!(
        AiClient::new(config),
        Err(AiError::InvalidConfig { .. })
    ));
}

#[test]
fn keys_never_show_in_debug_output() {
    let mut config = ai_config("https://api.example.com/v1");
    config.extra_headers = vec![Header {
        name: "X-Team-Token".to_string(),
        value: "team-secret-value".to_string(),
    }];
    let client = AiClient::new(config.clone()).unwrap();
    let printed = format!("{config:?} {client:?} {:?}", config.extra_headers);
    assert!(!printed.contains(KEY), "{printed}");
    assert!(!printed.contains("team-secret-value"), "{printed}");
    assert!(printed.contains("api.example.com"));
    assert!(printed.contains(MODEL));
}

#[test]
fn destination_says_local_or_not() {
    let local = describe_destination(&ai_config("http://localhost:11434/v1"));
    assert!(local.is_local);
    assert_eq!(local.host, "localhost");
    for address in [
        "http://127.0.0.1:1234/v1",
        "http://192.168.1.20:8080/v1",
        "http://10.0.0.5/v1",
        "http://172.16.4.4/v1",
        "http://[::1]:8080/v1",
        "http://studio.local:1234/v1",
    ] {
        assert!(
            describe_destination(&ai_config(address)).is_local,
            "{address}"
        );
    }
    for address in [
        "https://api.openai.com/v1",
        "https://openrouter.ai/api/v1",
        "http://8.8.8.8/v1",
        "http://172.32.0.1/v1",
        "https://localhost.example.com/v1",
        "not a url",
    ] {
        assert!(
            !describe_destination(&ai_config(address)).is_local,
            "{address}"
        );
    }
    let cloud = describe_destination(&ai_config("https://api.openai.com:443/v1"));
    assert_eq!(cloud.host, "api.openai.com");
}

// ---------------------------------------------------------------------------
// Models
// ---------------------------------------------------------------------------

#[tokio::test]
async fn list_models_reads_the_openai_shape() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/v1/models"))
        .and(header("authorization", format!("Bearer {KEY}").as_str()))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "object": "list",
            "data": [
                {"id": "gpt-x", "object": "model", "created": 1, "owned_by": "openai"},
                {"id": "llama3.2:3b", "object": "model"},
                {"object": "model"}
            ]
        })))
        .expect(1)
        .mount(&server)
        .await;
    let models = ai(&format!("{}/v1", server.uri()))
        .list_models()
        .await
        .unwrap();
    assert_eq!(
        models,
        vec![
            ModelInfo {
                id: "gpt-x".to_string(),
                owned_by: Some("openai".to_string())
            },
            ModelInfo {
                id: "llama3.2:3b".to_string(),
                owned_by: None
            },
        ]
    );
}

#[tokio::test]
async fn list_models_reads_other_shapes() {
    for body in [
        json!({"models": [{"name": "a"}, {"model": "b"}]}),
        json!([{"id": "a"}, "b"]),
    ] {
        let server = MockServer::start().await;
        Mock::given(method("GET"))
            .and(path("/models"))
            .respond_with(ResponseTemplate::new(200).set_body_json(body))
            .mount(&server)
            .await;
        // Also proves a trailing slash in the address is fine.
        let models = ai(&format!("{}/", server.uri()))
            .list_models()
            .await
            .unwrap();
        let ids: Vec<&str> = models.iter().map(|m| m.id.as_str()).collect();
        assert_eq!(ids, ["a", "b"]);
    }
}

#[tokio::test]
async fn list_models_reports_a_page_that_is_not_json() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/v1/models"))
        .respond_with(ResponseTemplate::new(200).set_body_raw("<html>hello</html>", "text/html"))
        .mount(&server)
        .await;
    let error = ai(&format!("{}/v1", server.uri()))
        .list_models()
        .await
        .unwrap_err();
    assert!(matches!(error, AiError::BadResponse { .. }), "{error:?}");
    assert_eq!(
        error.to_string(),
        "The AI server sent an answer we could not read."
    );
}

// ---------------------------------------------------------------------------
// Chat without streaming
// ---------------------------------------------------------------------------

#[tokio::test]
async fn chat_sends_the_right_request_and_reads_the_answer() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .respond_with(ResponseTemplate::new(200).set_body_json(completion("Hello there")))
        .expect(1)
        .mount(&server)
        .await;
    let mut config = ai_config(&format!("{}/v1", server.uri()));
    config.temperature = Some(0.5);
    config.max_tokens = Some(64);
    let client = AiClient::new(config).unwrap();
    let messages = vec![
        ChatMessage::system("Be brief."),
        ChatMessage::user("Say hello"),
        ChatMessage::assistant("Hello"),
        ChatMessage::user("Again"),
    ];
    assert_eq!(client.chat(messages).await.unwrap(), "Hello there");

    let body = last_request_json(&server).await;
    assert_eq!(body["model"], MODEL);
    assert_eq!(body["temperature"], 0.5);
    assert_eq!(body["max_tokens"], 64);
    assert!(body.get("stream").is_none(), "{body}");
    assert_eq!(
        body["messages"],
        json!([
            {"role": "system", "content": "Be brief."},
            {"role": "user", "content": "Say hello"},
            {"role": "assistant", "content": "Hello"},
            {"role": "user", "content": "Again"}
        ])
    );
}

#[tokio::test]
async fn unset_options_are_not_sent() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .respond_with(ResponseTemplate::new(200).set_body_json(completion("ok")))
        .mount(&server)
        .await;
    ai(&format!("{}/v1", server.uri()))
        .chat(hello())
        .await
        .unwrap();
    let body = last_request_json(&server).await;
    let keys: Vec<&String> = body.as_object().unwrap().keys().collect();
    assert_eq!(keys, ["messages", "model"], "only what was set: {body}");
}

#[tokio::test]
async fn key_is_sent_when_set_and_left_out_when_not() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .respond_with(ResponseTemplate::new(200).set_body_json(completion("ok")))
        .mount(&server)
        .await;
    let base = format!("{}/v1", server.uri());

    ai(&base).chat(hello()).await.unwrap();
    for empty in [None, Some(String::new()), Some("   ".to_string())] {
        let mut config = ai_config(&base);
        config.api_key = empty;
        AiClient::new(config).unwrap().chat(hello()).await.unwrap();
    }

    let requests = server.received_requests().await.unwrap();
    assert_eq!(requests.len(), 4);
    assert_eq!(
        requests[0].headers.get("authorization").unwrap(),
        &format!("Bearer {KEY}")
    );
    for request in &requests[1..] {
        assert!(
            request.headers.get("authorization").is_none(),
            "no key means no Authorization header"
        );
    }
}

#[tokio::test]
async fn extra_headers_are_sent_on_every_call() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .respond_with(ResponseTemplate::new(200).set_body_raw(sse(&["ok"]), SSE))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/v1/models"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"data": []})))
        .mount(&server)
        .await;
    let mut config = ai_config(&format!("{}/v1", server.uri()));
    config.extra_headers = vec![
        Header {
            name: "HTTP-Referer".to_string(),
            value: "https://wren.example".to_string(),
        },
        Header {
            name: "X-Title".to_string(),
            value: "Wren".to_string(),
        },
    ];
    let client = AiClient::new(config).unwrap();
    client.list_models().await.unwrap();
    collect_text(client.chat_stream(hello())).await.unwrap();

    let requests = server.received_requests().await.unwrap();
    assert_eq!(requests.len(), 2);
    for request in &requests {
        assert_eq!(
            request.headers.get("http-referer").unwrap(),
            "https://wren.example"
        );
        assert_eq!(request.headers.get("x-title").unwrap(), "Wren");
        assert_eq!(
            request.headers.get("authorization").unwrap(),
            &format!("Bearer {KEY}")
        );
    }
}

#[tokio::test]
async fn query_in_the_address_is_kept() {
    // Azure-style addresses carry an api-version.
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/openai/chat/completions"))
        .and(wiremock::matchers::query_param("api-version", "2024-10-21"))
        .respond_with(ResponseTemplate::new(200).set_body_json(completion("ok")))
        .expect(1)
        .mount(&server)
        .await;
    let client = ai(&format!("{}/openai?api-version=2024-10-21", server.uri()));
    assert_eq!(client.chat(hello()).await.unwrap(), "ok");
}

#[tokio::test]
async fn chat_reads_answers_with_extra_fields_and_part_lists() {
    let body = json!({
        "id": "x",
        "provider": "SomeGateway",
        "choices": [{
            "index": 0,
            "message": {
                "role": "assistant",
                "content": [{"type": "text", "text": "Hel"}, {"type": "text", "text": "lo"}],
                "reasoning": "thinking...",
                "refusal": null
            },
            "finish_reason": "stop",
            "native_finish_reason": "stop"
        }],
        "system_fingerprint": null
    });
    let server = chat_server(body.to_string(), "application/json").await;
    let client = ai(&format!("{}/v1", server.uri()));
    assert_eq!(client.chat(hello()).await.unwrap(), "Hello");
}

#[tokio::test]
async fn chat_refuses_empty_input_and_empty_answers() {
    let server = chat_server(completion("").to_string(), "application/json").await;
    let client = ai(&format!("{}/v1", server.uri()));
    let error = client.chat(hello()).await.unwrap_err();
    assert!(matches!(error, AiError::BadResponse { .. }), "{error:?}");

    let error = client.chat(Vec::new()).await.unwrap_err();
    assert!(matches!(error, AiError::InvalidInput { .. }), "{error:?}");

    let mut config = ai_config(&format!("{}/v1", server.uri()));
    config.model = "  ".to_string();
    let error = AiClient::new(config)
        .unwrap()
        .chat(hello())
        .await
        .unwrap_err();
    assert!(matches!(error, AiError::InvalidConfig { .. }), "{error:?}");
    // Only the first call reached the server.
    assert_eq!(server.received_requests().await.unwrap().len(), 1);
}

#[tokio::test]
async fn an_error_inside_an_ok_answer_is_an_error() {
    let body = json!({"error": {"message": "Provider returned error", "code": 429}});
    let server = chat_server(body.to_string(), "application/json").await;
    let error = ai(&format!("{}/v1", server.uri()))
        .chat(hello())
        .await
        .unwrap_err();
    assert!(
        matches!(error, AiError::TooManyRequests { .. }),
        "{error:?}"
    );

    let body = json!({"error": "model is loading"});
    let server = chat_server(body.to_string(), "application/json").await;
    let error = ai(&format!("{}/v1", server.uri()))
        .chat(hello())
        .await
        .unwrap_err();
    match &error {
        AiError::ServerSaid { message, .. } => assert_eq!(message, "model is loading"),
        other => panic!("unexpected: {other:?}"),
    }
    assert_eq!(
        error.to_string(),
        "The AI server reported a problem: model is loading"
    );
}

#[tokio::test]
async fn max_tokens_and_temperature_fall_back_when_a_model_refuses_them() {
    let server = MockServer::start().await;
    // Newer OpenAI models refuse `max_tokens`...
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .and(body_partial_json(json!({"max_tokens": 50})))
        .respond_with(ResponseTemplate::new(400).set_body_json(json!({"error": {
            "message": "Unsupported parameter: 'max_tokens' is not supported with this model. Use 'max_completion_tokens' instead.",
            "type": "invalid_request_error", "param": "max_tokens", "code": "unsupported_parameter"
        }})))
        .with_priority(1)
        .mount(&server)
        .await;
    // ...and some refuse a custom temperature.
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .and(body_partial_json(json!({"temperature": 0.25})))
        .respond_with(ResponseTemplate::new(400).set_body_json(json!({"error": {
            "message": "Unsupported value: 'temperature' does not support 0.25 with this model.",
            "type": "invalid_request_error", "param": "temperature", "code": "unsupported_value"
        }})))
        .with_priority(2)
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .respond_with(ResponseTemplate::new(200).set_body_json(completion("ok")))
        .with_priority(3)
        .mount(&server)
        .await;

    let mut config = ai_config(&format!("{}/v1", server.uri()));
    config.max_tokens = Some(50);
    config.temperature = Some(0.25);
    let client = AiClient::new(config).unwrap();
    assert_eq!(client.chat(hello()).await.unwrap(), "ok");

    let requests = server.received_requests().await.unwrap();
    assert_eq!(requests.len(), 3, "two refusals, then success");
    let last: Value = requests[2].body_json().unwrap();
    assert_eq!(last["max_completion_tokens"], 50);
    assert!(last.get("max_tokens").is_none());
    assert!(last.get("temperature").is_none());

    // The client remembers: the next call is right the first time, and so is
    // a streamed one.
    assert_eq!(client.chat(hello()).await.unwrap(), "ok");
    assert_eq!(server.received_requests().await.unwrap().len(), 4);
}

#[tokio::test]
async fn a_refusal_that_is_not_about_our_options_is_not_retried() {
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .respond_with(ResponseTemplate::new(400).set_body_json(
            json!({"error": {"message": "This model's maximum context length is 4096 tokens."}}),
        ))
        .mount(&server)
        .await;
    let mut config = ai_config(&format!("{}/v1", server.uri()));
    config.max_tokens = Some(50);
    config.temperature = Some(0.25);
    let error = AiClient::new(config)
        .unwrap()
        .chat(hello())
        .await
        .unwrap_err();
    assert!(
        matches!(error, AiError::Rejected { status: 400, .. }),
        "{error:?}"
    );
    assert_eq!(server.received_requests().await.unwrap().len(), 1);
}

// ---------------------------------------------------------------------------
// Errors by status code
// ---------------------------------------------------------------------------

#[tokio::test]
async fn http_errors_map_to_the_right_kind_for_chat_stream_and_models() {
    let openai_error = json!({"error": {
        "message": "Incorrect API key provided: sk-test-key-1234567890.",
        "type": "invalid_request_error", "param": null, "code": "invalid_api_key"
    }})
    .to_string();
    type Check = fn(&AiError) -> bool;
    let cases: Vec<(u16, String, &str, Check, &str)> = vec![
        (401, openai_error, "application/json",
            |e| matches!(e, AiError::WrongKey { service: Service::Ai, status: 401, .. }),
            "The AI server said the key is wrong."),
        (401, "Unauthorized".into(), "text/plain",
            |e| matches!(e, AiError::WrongKey { status: 401, .. }),
            "The AI server said the key is wrong."),
        (403, r#"{"error":{"message":"Country not supported"}}"#.into(), "application/json",
            |e| matches!(e, AiError::NotAllowed { status: 403, .. }),
            "The AI server said this key is not allowed to do that."),
        (404, r#"{"error":{"message":"model \"nope\" not found","type":"not_found_error"}}"#.into(), "application/json",
            |e| matches!(e, AiError::NotFound { status: 404, .. }),
            "The AI server could not find that. Check the address and the model name."),
        (404, "404 page not found".into(), "text/plain",
            |e| matches!(e, AiError::NotFound { status: 404, .. }),
            "The AI server could not find that. Check the address and the model name."),
        (429, r#"{"error":{"message":"Rate limit reached","type":"rate_limit_error"}}"#.into(), "application/json",
            |e| matches!(e, AiError::TooManyRequests { status: 429, .. }),
            "The AI server is getting too many requests. Wait a bit and try again."),
        (429, r#"{"error":{"message":"You exceeded your current quota","type":"insufficient_quota","code":"insufficient_quota"}}"#.into(), "application/json",
            |e| matches!(e, AiError::OutOfCredit { status: 429, .. }),
            "The account for the AI server has no credit left."),
        (402, r#"{"error":{"message":"Insufficient credits","code":402}}"#.into(), "application/json",
            |e| matches!(e, AiError::OutOfCredit { status: 402, .. }),
            "The account for the AI server has no credit left."),
        (500, r#"{"error":{"message":"boom"}}"#.into(), "application/json",
            |e| matches!(e, AiError::ServerDown { status: 500, .. }),
            "The AI server had a problem. Try again in a bit."),
        (502, "<html><body>Bad Gateway</body></html>".into(), "text/html",
            |e| matches!(e, AiError::ServerDown { status: 502, .. }),
            "The AI server had a problem. Try again in a bit."),
        (503, String::new(), "text/plain",
            |e| matches!(e, AiError::ServerDown { status: 503, .. }),
            "The AI server had a problem. Try again in a bit."),
        (504, "upstream timed out".into(), "text/plain",
            |e| matches!(e, AiError::TimedOut { .. }),
            "The AI server took too long to answer."),
        (400, r#"{"error":{"message":"messages is too long"}}"#.into(), "application/json",
            |e| matches!(e, AiError::Rejected { status: 400, .. }),
            "The AI server did not accept the request."),
        (422, r#"{"detail":[{"loc":["body"],"msg":"field required"}]}"#.into(), "application/json",
            |e| matches!(e, AiError::Rejected { status: 422, .. }),
            "The AI server did not accept the request."),
    ];

    for (status, body, mime, check, sentence) in cases {
        let server = MockServer::start().await;
        Mock::given(wiremock::matchers::any())
            .respond_with(ResponseTemplate::new(status).set_body_raw(body.clone(), mime))
            .mount(&server)
            .await;
        let client = ai(&format!("{}/v1", server.uri()));

        let from_chat = client.chat(hello()).await.unwrap_err();
        let from_stream = collect_text(client.chat_stream(hello())).await.unwrap_err();
        let from_models = client.list_models().await.unwrap_err();
        for error in [&from_chat, &from_stream, &from_models] {
            assert!(check(error), "HTTP {status} {mime} gave {error:?}");
            assert_eq!(error.to_string(), sentence, "HTTP {status}");
            // The raw body is kept for logs, with the key scrubbed.
            let detail = error.log_detail();
            assert!(!detail.contains(KEY), "{detail}");
            if !body.is_empty() && status != 504 {
                assert_eq!(error.status(), Some(status));
            }
            if body.contains("Incorrect API key") {
                assert!(
                    detail.contains("Incorrect API key provided: ***."),
                    "{detail}"
                );
            } else if !body.is_empty() {
                assert!(detail.contains(body.trim()), "{detail}");
            }
        }
        // One try each: errors are never retried behind the caller's back.
        assert_eq!(
            server.received_requests().await.unwrap().len(),
            3,
            "HTTP {status}"
        );
    }
}

#[tokio::test]
async fn retryable_errors_are_marked() {
    let dead = ai(&format!("{}/v1", dead_address().await));
    let error = dead.chat(hello()).await.unwrap_err();
    assert!(
        matches!(
            error,
            AiError::Unreachable {
                service: Service::Ai,
                ..
            }
        ),
        "{error:?}"
    );
    assert_eq!(error.to_string(), "Could not reach the AI server.");
    assert!(error.is_retryable());
    assert_eq!(error.status(), None);

    let error = collect_text(dead.chat_stream(hello())).await.unwrap_err();
    assert!(matches!(error, AiError::Unreachable { .. }), "{error:?}");
    let error = dead.list_models().await.unwrap_err();
    assert!(matches!(error, AiError::Unreachable { .. }), "{error:?}");

    let wrong_key = AiError::WrongKey {
        service: Service::Ai,
        status: 401,
        body: String::new(),
    };
    assert!(!wrong_key.is_retryable());
}

// ---------------------------------------------------------------------------
// Streaming: the normal case
// ---------------------------------------------------------------------------

#[tokio::test]
async fn stream_gives_deltas_then_one_done_chunk() {
    let server = chat_server(sse(&["Hel", "lo", " there"]), SSE).await;
    let client = ai(&format!("{}/v1", server.uri()));
    let chunks = collect(client.chat_stream(hello())).await.unwrap();
    let deltas: Vec<&str> = chunks.iter().map(|c| c.delta.as_str()).collect();
    assert_eq!(deltas, ["Hel", "lo", " there", ""]);
    assert!(chunks[..3]
        .iter()
        .all(|c| !c.done && c.finish_reason.is_none()));
    assert!(chunks[3].done);
    assert_eq!(chunks[3].finish_reason.as_deref(), Some("stop"));

    let body = last_request_json(&server).await;
    assert_eq!(body["stream"], true);
    assert_eq!(body["model"], MODEL);
    let requests = server.received_requests().await.unwrap();
    assert_eq!(
        requests[0].headers.get("accept").unwrap(),
        "text/event-stream"
    );
}

#[tokio::test]
async fn stream_copes_with_keep_alive_comments_and_crlf() {
    let body = format!(
        ": OPENROUTER PROCESSING\n\n: keep-alive\n\n{}: ping\n\n{}{}{}",
        delta("Hi"),
        delta(" you"),
        finish("stop"),
        DONE
    );
    let server = chat_server(body.clone(), SSE).await;
    assert_eq!(stream_text(&server).await.unwrap().0, "Hi you");

    // Same stream with Windows line ends.
    let server = chat_server(body.replace('\n', "\r\n"), SSE).await;
    assert_eq!(stream_text(&server).await.unwrap().0, "Hi you");
}

#[tokio::test]
async fn stream_copes_with_missing_done_and_missing_finish_reason() {
    // The server just closes the connection.
    let body = format!("{}{}", delta("Hi"), delta(" you"));
    let server = chat_server(body, SSE).await;
    let (text, reason) = stream_text(&server).await.unwrap();
    assert_eq!(text, "Hi you");
    assert_eq!(reason, None);

    // No blank line after the last event, and no space after "data:".
    let event = json!({"choices": [{"delta": {"content": "Hi"}, "finish_reason": "length"}]});
    let server = chat_server(format!("data:{event}\n\ndata:[DONE]"), SSE).await;
    let (text, reason) = stream_text(&server).await.unwrap();
    assert_eq!(text, "Hi");
    assert_eq!(reason.as_deref(), Some("length"));
}

#[tokio::test]
async fn stream_copes_with_empty_choices_and_unknown_fields() {
    let role_only =
        json!({"choices": [{"index": 0, "delta": {"role": "assistant", "content": ""}}]});
    let reasoning = json!({"choices": [{"index": 0, "delta": {
        "content": null, "reasoning": "Let me think", "reasoning_content": "Let me think",
        "reasoning_details": [{"type": "reasoning.text", "text": "Let me think"}]
    }, "logprobs": null}], "provider": "X", "x_new_field": {"a": [1, 2]}});
    let tool = json!({"choices": [{"index": 0, "delta": {"tool_calls": [{"index": 0, "function": {"name": "f"}}]}}]});
    let usage = json!({"choices": [], "usage": {"prompt_tokens": 3, "completion_tokens": 2, "total_tokens": 5}});
    let filter = json!({"choices": [], "prompt_filter_results": [{"prompt_index": 0}]});
    let body = format!(
        "data: {filter}\n\ndata: {role_only}\n\ndata: {reasoning}\n\n{}data: {tool}\n\n{}{}data: {usage}\n\n{}",
        delta("An"),
        delta("swer"),
        finish("stop"),
        DONE
    );
    let server = chat_server(body, SSE).await;
    let (text, reason) = stream_text(&server).await.unwrap();
    assert_eq!(text, "Answer", "reasoning text is not part of the answer");
    assert_eq!(reason.as_deref(), Some("stop"));
}

#[tokio::test]
async fn stream_skips_events_that_are_not_json() {
    let body = format!(
        "{}data: this is not json\n\nevent: ping\ndata: {{}}\n\n{}{}{}",
        delta("Hi"),
        delta(" you"),
        finish("stop"),
        DONE
    );
    let server = chat_server(body, SSE).await;
    assert_eq!(stream_text(&server).await.unwrap().0, "Hi you");
}

#[tokio::test]
async fn stream_with_only_usage_ends_cleanly() {
    let body = format!("data: {}\n\n{DONE}", json!({"choices": []}));
    let server = chat_server(body, SSE).await;
    let (text, reason) = stream_text(&server).await.unwrap();
    assert_eq!(text, "");
    assert_eq!(reason, None);
}

#[tokio::test]
async fn stream_that_holds_no_chat_data_is_an_error() {
    for (body, mime) in [
        (String::new(), SSE),
        (DONE.to_string(), SSE),
        (": just a comment\n\n".to_string(), SSE),
        ("<html>login page</html>".to_string(), "text/html"),
    ] {
        let server = chat_server(body.clone(), mime).await;
        let error = stream_text(&server).await.unwrap_err();
        assert!(
            matches!(error, AiError::BadResponse { .. }),
            "{body:?} gave {error:?}"
        );
    }
}

// ---------------------------------------------------------------------------
// Streaming: servers that ignore `stream`
// ---------------------------------------------------------------------------

#[tokio::test]
async fn stream_works_when_the_server_sends_one_json_body() {
    for mime in ["application/json", "text/event-stream", "text/plain"] {
        let server = chat_server(completion("All at once").to_string(), mime).await;
        let client = ai(&format!("{}/v1", server.uri()));
        let chunks = collect(client.chat_stream(hello())).await.unwrap();
        assert_eq!(chunks.len(), 2, "{mime}");
        assert_eq!(chunks[0].delta, "All at once");
        assert!(chunks[1].done);
        assert_eq!(chunks[1].finish_reason.as_deref(), Some("stop"));
    }

    // Pretty-printed, with a byte order mark and spaces in front.
    let pretty = format!(
        "\u{feff}\n  {}",
        serde_json::to_string_pretty(&completion("Pretty")).unwrap()
    );
    let server = chat_server(pretty, "application/json").await;
    assert_eq!(stream_text(&server).await.unwrap().0, "Pretty");
}

#[tokio::test]
async fn stream_reports_an_error_sent_as_one_json_body() {
    let body = json!({"error": {"message": "No endpoints found", "code": 404}});
    let server = chat_server(body.to_string(), "application/json").await;
    let error = stream_text(&server).await.unwrap_err();
    assert!(matches!(error, AiError::NotFound { .. }), "{error:?}");

    let server = chat_server("{ this is broken json", "application/json").await;
    let error = stream_text(&server).await.unwrap_err();
    assert!(matches!(error, AiError::BadResponse { .. }), "{error:?}");
}

// ---------------------------------------------------------------------------
// Streaming: errors inside the stream
// ---------------------------------------------------------------------------

#[tokio::test]
async fn stream_reports_an_error_event_after_some_text() {
    let error_event =
        json!({"error": {"message": "Rate limit exceeded: sk-test-key-1234567890", "code": 429}});
    let body = format!("{}data: {error_event}\n\n{}", delta("Part"), delta("never"));
    let server = chat_server(body, SSE).await;
    let client = ai(&format!("{}/v1", server.uri()));
    let items = collect_all(client.chat_stream(hello())).await;
    assert_eq!(items.len(), 2, "text, then the error, then nothing");
    assert_eq!(items[0].as_ref().unwrap().delta, "Part");
    let error = items[1].as_ref().unwrap_err();
    assert!(
        matches!(error, AiError::TooManyRequests { .. }),
        "{error:?}"
    );
    assert!(!error.log_detail().contains(KEY));
}

#[tokio::test]
async fn stream_reports_every_kind_of_error_event() {
    type Check = fn(&AiError) -> bool;
    let cases: Vec<(Value, Check)> = vec![
        (
            json!({"error": {"message": "Overloaded", "type": "overloaded_error"}}),
            |e| matches!(e, AiError::ServerSaid { message, .. } if message == "Overloaded"),
        ),
        (
            json!({"error": {"message": "x", "type": "rate_limit_error"}}),
            |e| matches!(e, AiError::TooManyRequests { .. }),
        ),
        (
            json!({"error": {"message": "x", "code": "insufficient_quota"}}),
            |e| matches!(e, AiError::OutOfCredit { .. }),
        ),
        (
            json!({"error": {"message": "x", "code": "invalid_api_key"}}),
            |e| matches!(e, AiError::WrongKey { .. }),
        ),
        (json!({"error": {"message": "x", "code": "502"}}), |e| {
            matches!(e, AiError::ServerDown { status: 502, .. })
        }),
        (
            json!({"error": "llama runner process has terminated"}),
            |e| matches!(e, AiError::ServerSaid { message, .. } if message.contains("llama runner")),
        ),
        (
            json!({"id": "x", "choices": [], "error": {"message": "Provider disconnected", "code": 500}}),
            |e| matches!(e, AiError::ServerDown { status: 500, .. }),
        ),
    ];
    for (event, check) in cases {
        // Sent both as a plain data event and as a named "error" event.
        for prefix in ["", "event: error\n"] {
            let body = format!("{prefix}data: {event}\n\n{DONE}");
            let server = chat_server(body, SSE).await;
            let error = stream_text(&server).await.unwrap_err();
            assert!(check(&error), "{event} gave {error:?}");
        }
    }
}

#[tokio::test]
async fn stream_ignores_a_null_error_field() {
    let event = json!({"error": null, "choices": [{"delta": {"content": "fine"}, "finish_reason": "stop"}]});
    let server = chat_server(format!("data: {event}\n\n{DONE}"), SSE).await;
    assert_eq!(stream_text(&server).await.unwrap().0, "fine");
}

// ---------------------------------------------------------------------------
// Streaming: bytes cut in awkward places (raw server)
// ---------------------------------------------------------------------------

#[tokio::test]
async fn stream_copes_with_chunks_cut_mid_line_and_mid_character() {
    let text_pieces = ["Zażółć ", "gęślą jaźń. ", "日本語のテキスト ", "🙂🚀 done"];
    let mut body = String::from(": keep-alive\n\n");
    for piece in text_pieces {
        body.push_str(&delta(piece));
    }
    body.push_str(&finish("stop"));
    body.push_str(DONE);
    let bytes = body.into_bytes();
    let expected: String = text_pieces.concat();

    // Cut the same stream every N bytes. 1 and 3 cut inside multi-byte
    // characters, inside "data:" and inside the JSON.
    for size in [1usize, 3, 7, 64] {
        let pieces: Vec<Vec<u8>> = bytes.chunks(size).map(<[u8]>::to_vec).collect();
        assert!(
            size > 3 || pieces.iter().any(|p| std::str::from_utf8(p).is_err()),
            "the test must really cut inside a character"
        );
        let (base, server) = serve_chunks_fast(SSE, pieces).await;
        let client = ai(&format!("{base}/v1"));
        let (text, reason) = collect_text(client.chat_stream(hello())).await.unwrap();
        assert_eq!(text, expected, "chunk size {size}");
        assert_eq!(reason.as_deref(), Some("stop"));
        let report = server.await.unwrap();
        assert!(report
            .request
            .starts_with("POST /v1/chat/completions HTTP/1.1"));
        assert!(report.request.contains(&format!("Bearer {KEY}")));
    }
}

#[tokio::test]
async fn stream_copes_with_a_json_body_that_arrives_in_pieces() {
    let body = completion("Slow żółw 🐢 body").to_string().into_bytes();
    let pieces: Vec<Vec<u8>> = body.chunks(5).map(<[u8]>::to_vec).collect();
    let (base, _server) = serve_chunks_fast("application/json", pieces).await;
    let client = ai(&format!("{base}/v1"));
    let (text, _) = collect_text(client.chat_stream(hello())).await.unwrap();
    assert_eq!(text, "Slow żółw 🐢 body");
}

#[tokio::test]
async fn deltas_arrive_while_the_server_is_still_sending() {
    // Three pieces 25 ms apart, then the server keeps the connection open.
    let pieces = vec![
        delta("one").into_bytes(),
        delta("two").into_bytes(),
        delta("three").into_bytes(),
    ];
    let (base, server) = serve_chunks(SSE, pieces, true).await;
    let client = ai(&format!("{base}/v1"));
    let mut stream = client.chat_stream(hello());
    let started = Instant::now();
    for expected in ["one", "two", "three"] {
        let chunk = tokio::time::timeout(Duration::from_secs(3), stream.next())
            .await
            .expect("a delta must not wait for the end of the answer")
            .unwrap()
            .unwrap();
        assert_eq!(chunk.delta, expected);
    }
    assert!(started.elapsed() < Duration::from_secs(3));

    // Cancel: dropping the stream must close the connection.
    drop(stream);
    let report = server.await.unwrap();
    assert!(report.client_closed, "dropping the stream must hang up");
}

#[tokio::test]
async fn a_finished_answer_does_not_wait_for_a_server_that_never_closes() {
    // The model said "stop", but the server keeps the connection open and
    // never sends [DONE].
    let pieces = vec![delta("All done").into_bytes(), finish("stop").into_bytes()];
    let (base, server) = serve_chunks(SSE, pieces, true).await;
    let client = ai(&format!("{base}/v1"));
    let started = Instant::now();
    let (text, reason) = tokio::time::timeout(
        Duration::from_secs(4),
        collect_text(client.chat_stream(hello())),
    )
    .await
    .expect("the stream must end by itself")
    .unwrap();
    assert_eq!(text, "All done");
    assert_eq!(reason.as_deref(), Some("stop"));
    assert!(
        started.elapsed() >= Duration::from_secs(1),
        "it waits a moment for late events"
    );
    assert!(server.await.unwrap().client_closed, "and then hangs up");
}

#[tokio::test]
async fn dropping_a_stream_before_the_first_delta_hangs_up_too() {
    let (base, server) = serve_chunks(SSE, vec![b": waiting\n\n".to_vec()], true).await;
    let client = ai(&format!("{base}/v1"));
    let mut stream = client.chat_stream(hello());
    // Nothing useful arrives; give up after a moment, like a user pressing stop.
    let nothing = tokio::time::timeout(Duration::from_millis(300), stream.next()).await;
    assert!(nothing.is_err());
    drop(stream);
    assert!(server.await.unwrap().client_closed);
}

#[tokio::test]
async fn a_stream_that_breaks_half_way_gives_text_then_an_error() {
    // A chunked answer that is cut off without the final zero chunk.
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let (mut socket, _) = listener.accept().await.unwrap();
        let mut buffer = [0u8; 8192];
        let _ = socket.read(&mut buffer).await;
        let event = delta("Half");
        let answer = format!(
            "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\ntransfer-encoding: chunked\r\n\r\n{:x}\r\n{event}\r\n",
            event.len()
        );
        socket.write_all(answer.as_bytes()).await.unwrap();
        socket.flush().await.unwrap();
        tokio::time::sleep(Duration::from_millis(100)).await;
        // Close without ending the body.
    });
    let client = ai(&format!("http://{addr}/v1"));
    let items = collect_all(client.chat_stream(hello())).await;
    assert_eq!(items[0].as_ref().unwrap().delta, "Half");
    let error = items.last().unwrap().as_ref().unwrap_err();
    assert!(
        matches!(error, AiError::ConnectionLost { .. }),
        "a broken stream must not look like a finished answer: {error:?}"
    );
    assert_eq!(
        error.to_string(),
        "The connection to the AI server was lost."
    );
    assert!(error.is_retryable());
}

/// `serve_chunks` with almost no pause, for streams cut into many pieces.
async fn serve_chunks_fast(
    mime: &'static str,
    pieces: Vec<Vec<u8>>,
) -> (String, tokio::task::JoinHandle<RawReport>) {
    serve_chunks_paced(mime, pieces, Duration::from_millis(1), false).await
}

// ---------------------------------------------------------------------------
// Test connection
// ---------------------------------------------------------------------------

async fn connection_server(models: Value, chat: ResponseTemplate) -> MockServer {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/v1/models"))
        .respond_with(ResponseTemplate::new(200).set_body_json(models))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .respond_with(chat)
        .mount(&server)
        .await;
    server
}

#[tokio::test]
async fn test_connection_says_ok_when_the_model_answers() {
    let server = connection_server(
        json!({"data": [{"id": MODEL}, {"id": "other"}]}),
        ResponseTemplate::new(200).set_body_json(completion("OK")),
    )
    .await;
    let info = ai(&format!("{}/v1", server.uri()))
        .test_connection()
        .await
        .unwrap();
    assert!(info.ok);
    assert!(info.model_found);
    assert_eq!(info.note, format!("Connected. The model {MODEL} answered."));
    assert!(info.latency_ms < 5_000);

    // The check is a real, tiny chat: it proves key and model together.
    let requests = server.received_requests().await.unwrap();
    let chat: Value = requests.last().unwrap().body_json().unwrap();
    assert_eq!(chat["model"], MODEL);
    assert_eq!(chat["max_tokens"], 16);
    assert_eq!(chat["messages"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn test_connection_explains_what_is_wrong() {
    // Wrong key.
    let server = MockServer::start().await;
    Mock::given(wiremock::matchers::any())
        .respond_with(ResponseTemplate::new(401).set_body_string("bad key"))
        .mount(&server)
        .await;
    let info = ai(&format!("{}/v1", server.uri()))
        .test_connection()
        .await
        .unwrap();
    assert!(!info.ok);
    assert!(!info.model_found);
    assert_eq!(info.note, "The AI server said the key is wrong.");

    // The server works but does not have the model.
    let server = connection_server(
        json!({"data": [{"id": "other-model"}]}),
        ResponseTemplate::new(404)
            .set_body_json(json!({"error": {"message": "model 'test-model' not found"}})),
    )
    .await;
    let info = ai(&format!("{}/v1", server.uri()))
        .test_connection()
        .await
        .unwrap();
    assert!(!info.ok);
    assert!(!info.model_found);
    assert_eq!(
        info.note,
        format!("The server works, but it does not have the model {MODEL}.")
    );

    // Nothing is listening.
    let info = ai(&format!("{}/v1", dead_address().await))
        .test_connection()
        .await
        .unwrap();
    assert!(!info.ok);
    assert_eq!(info.note, "Could not reach the AI server.");

    // No model chosen yet: the model list is enough.
    let server = connection_server(
        json!({"data": [{"id": "a"}, {"id": "b"}]}),
        ResponseTemplate::new(500),
    )
    .await;
    let mut config = ai_config(&format!("{}/v1", server.uri()));
    config.model = String::new();
    let info = AiClient::new(config)
        .unwrap()
        .test_connection()
        .await
        .unwrap();
    assert!(info.ok);
    assert!(!info.model_found);
    assert_eq!(
        info.note,
        "Connected. The server offers 2 models. Pick one."
    );
}

#[tokio::test]
async fn test_connection_works_when_the_server_has_no_model_list() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/v1/models"))
        .respond_with(ResponseTemplate::new(404).set_body_string("not here"))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .respond_with(ResponseTemplate::new(200).set_body_json(completion("OK")))
        .mount(&server)
        .await;
    let info = ai(&format!("{}/v1", server.uri()))
        .test_connection()
        .await
        .unwrap();
    assert!(info.ok, "{info:?}");
    assert!(info.model_found);
}

#[tokio::test]
async fn test_connection_spots_a_missing_v1() {
    // The server lives under /v1 but the address was typed without it.
    let server = connection_server(
        json!({"data": [{"id": MODEL}]}),
        ResponseTemplate::new(200).set_body_json(completion("OK")),
    )
    .await;
    let info = ai(&server.uri()).test_connection().await.unwrap();
    assert!(!info.ok);
    assert_eq!(
        info.note,
        "The server answered, but the address looks incomplete. Add /v1 to the end of it."
    );
}
