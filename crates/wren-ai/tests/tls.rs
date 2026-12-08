//! TLS wiring, checked without leaving this computer.
//!
//! A local server shows a certificate that nobody trusts (self-signed). Every
//! client must start its TLS stack, look at the certificate and refuse it.
//! This proves that `https://` and `wss://` are wired up (no missing crypto
//! provider, no panic) and that an untrusted server is not accepted.

mod common;

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;

use common::*;
use tokio::io::AsyncWriteExt;
use tokio::net::TcpListener;
use wren_ai::{AiError, ChatMessage, Service, SttRealtimeOptions};

struct TlsServer {
    base: String,
    /// How many clients accepted the certificate. Must stay at zero.
    accepted: Arc<AtomicUsize>,
}

async fn self_signed_server() -> TlsServer {
    let names = vec!["localhost".to_string(), "127.0.0.1".to_string()];
    let certified = rcgen::generate_simple_self_signed(names).unwrap();
    let cert = certified.cert.der().clone();
    let key = rustls::pki_types::PrivateKeyDer::Pkcs8(certified.signing_key.serialize_der().into());
    let provider = Arc::new(rustls::crypto::aws_lc_rs::default_provider());
    let config = rustls::ServerConfig::builder_with_provider(provider)
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(vec![cert], key)
        .unwrap();
    let acceptor = tokio_rustls::TlsAcceptor::from(Arc::new(config));
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let accepted = Arc::new(AtomicUsize::new(0));
    let counter = accepted.clone();
    tokio::spawn(async move {
        while let Ok((socket, _)) = listener.accept().await {
            let acceptor = acceptor.clone();
            let counter = counter.clone();
            tokio::spawn(async move {
                // The handshake only succeeds if the client trusts us.
                if let Ok(mut tls) = acceptor.accept(socket).await {
                    counter.fetch_add(1, Ordering::SeqCst);
                    let _ = tls
                        .write_all(b"HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\n{}")
                        .await;
                }
            });
        }
    });
    TlsServer {
        base: format!("https://127.0.0.1:{port}"),
        accepted,
    }
}

fn assert_refused(error: &AiError, service: Service) {
    match error {
        AiError::Unreachable {
            service: from,
            detail,
        } => {
            assert_eq!(*from, service);
            assert!(
                detail.to_lowercase().contains("certificate"),
                "the reason must be the certificate: {detail}"
            );
        }
        other => panic!("an untrusted certificate must be refused, got {other:?}"),
    }
}

#[tokio::test]
async fn chat_over_https_refuses_an_untrusted_certificate() {
    let server = self_signed_server().await;
    let client = ai(&format!("{}/v1", server.base));
    let messages = vec![ChatMessage::user("hi")];
    assert_refused(
        &client.chat(messages.clone()).await.unwrap_err(),
        Service::Ai,
    );
    assert_refused(
        &collect(client.chat_stream(messages)).await.unwrap_err(),
        Service::Ai,
    );
    assert_refused(&client.list_models().await.unwrap_err(), Service::Ai);
    assert_eq!(server.accepted.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn voice_over_https_refuses_an_untrusted_certificate() {
    let server = self_signed_server().await;
    let client = voice(&server.base);
    assert_refused(&client.list_voices().await.unwrap_err(), Service::Voice);
    let stream_error = collect(client.text_to_speech_stream("hi"))
        .await
        .unwrap_err();
    assert_refused(&stream_error, Service::Voice);
    let info = client.test_connection().await.unwrap();
    assert!(!info.ok);
    assert_eq!(server.accepted.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn live_speech_over_wss_refuses_an_untrusted_certificate() {
    let server = self_signed_server().await;
    let client = voice(&server.base);
    let error = client.tts_realtime().await.err().expect("must be refused");
    assert_refused(&error, Service::Voice);
    let error = client
        .stt_realtime(SttRealtimeOptions::default())
        .await
        .err()
        .expect("must be refused");
    assert_refused(&error, Service::Voice);
    assert_eq!(server.accepted.load(Ordering::SeqCst), 0);
}
