//! Starts the guest link service. Settings come from the environment:
//!
//! - `WREN_CALL_URL`     the call server as browsers reach it, like `wss://team.example.com/livekit`
//! - `WREN_CALL_API`     the call server as this service reaches it (default `http://calls:7880`)
//! - `WREN_CALL_CONFIG`  the call server's own config file, for its key (default `/etc/livekit.yaml`)
//! - `WREN_WEB`          the folder with the web page (default `/web`)
//! - `WREN_LISTEN`       where to listen (default `0.0.0.0:8020`)

use std::{collections::BTreeMap, process::ExitCode};

use serde::Deserialize;
use wren_guests::{router, App, Config};

#[derive(Deserialize)]
struct CallConfig {
    keys: BTreeMap<String, String>,
}

fn setting(name: &str, or: &str) -> String {
    std::env::var(name).ok().filter(|v| !v.is_empty()).unwrap_or_else(|| or.to_owned())
}

fn read_config() -> Result<Config, String> {
    let call_url = setting("WREN_CALL_URL", "");
    if !call_url.starts_with("wss://") && !call_url.starts_with("ws://") {
        return Err("WREN_CALL_URL must be the call server's address, like wss://team.example.com/livekit".into());
    }
    let path = setting("WREN_CALL_CONFIG", "/etc/livekit.yaml");
    let text = std::fs::read_to_string(&path).map_err(|e| format!("cannot read the call server's config at {path}: {e}"))?;
    // The parser's own message could show a part of the file, so it is left out.
    let calls: CallConfig = serde_norway::from_str(&text).map_err(|_| format!("cannot find the call server's key in {path}"))?;
    let (api_key, api_secret) = calls.keys.into_iter().next().ok_or_else(|| format!("there is no key in {path}"))?;
    Ok(Config { call_url, call_api: setting("WREN_CALL_API", "http://calls:7880"), api_key, api_secret, web: setting("WREN_WEB", "/web").into() })
}

#[tokio::main]
async fn main() -> ExitCode {
    let config = match read_config() {
        Ok(c) => c,
        Err(e) => {
            eprintln!("{e}");
            return ExitCode::FAILURE;
        }
    };
    let app = App::new(config);
    let listen = setting("WREN_LISTEN", "0.0.0.0:8020");
    let listener = match tokio::net::TcpListener::bind(&listen).await {
        Ok(l) => l,
        Err(e) => {
            eprintln!("cannot listen on {listen}: {e}");
            return ExitCode::FAILURE;
        }
    };
    println!("guest links are ready on {listen}");
    tokio::spawn(app.clone().keep_tidy());
    tokio::select! {
        r = axum::serve(listener, router(app).into_make_service_with_connect_info::<std::net::SocketAddr>()) => if r.is_err() { return ExitCode::FAILURE },
        // Stop at once: questions that are held open would keep us here.
        () = stop() => {}
    }
    ExitCode::SUCCESS
}

async fn stop() {
    #[cfg(unix)]
    {
        use tokio::signal::unix::{signal, SignalKind};
        if let Ok(mut term) = signal(SignalKind::terminate()) {
            tokio::select! { _ = term.recv() => {}, _ = tokio::signal::ctrl_c() => {} }
            return;
        }
    }
    let _ = tokio::signal::ctrl_c().await;
}
