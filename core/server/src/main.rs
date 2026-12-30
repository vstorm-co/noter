//! The server for Noter's encrypted sync. It keeps ciphertext, decides which of two devices was first, and knows no key.
//! Settings come from the environment; see `docs/encrypted-sync.md`.

mod api;
mod store;

use std::{env, path::PathBuf, sync::Arc};

use tokio::signal;

/// Short passwords can be guessed over the network.
const MIN_PASSWORD: usize = 16;

fn setting(name: &str, default: &str) -> String {
    env::var(name).unwrap_or_else(|_| default.to_owned())
}

fn app() -> Result<api::App, String> {
    let password = env::var("NOTER_SYNC_PASSWORD").unwrap_or_default();
    if password.len() < MIN_PASSWORD {
        return Err(format!("set NOTER_SYNC_PASSWORD to at least {MIN_PASSWORD} characters; new vaults need it"));
    }
    let quota = setting("NOTER_SYNC_QUOTA_MB", "10240");
    let quota: u32 = quota.parse().map_err(|_| "NOTER_SYNC_QUOTA_MB has to be a number of megabytes".to_owned())?;
    let folder = PathBuf::from(setting("NOTER_SYNC_DATA", "noter-sync-data"));
    let store = store::Store::open(&folder, u64::from(quota) * 1024 * 1024)
        .map_err(|error| format!("cannot use {}: {error:?}", folder.display()))?;
    Ok(api::App { store: Arc::new(store), signup_password: password.into() })
}

async fn stopped() {
    #[cfg(unix)]
    if let Ok(mut terminate) = signal::unix::signal(signal::unix::SignalKind::terminate()) {
        tokio::select! {
            _ = terminate.recv() => {}
            _ = signal::ctrl_c() => {}
        }
        return;
    }
    if signal::ctrl_c().await.is_err() {
        std::future::pending::<()>().await;
    }
}

async fn run() -> Result<(), String> {
    let app = app()?;
    let listen = setting("NOTER_SYNC_LISTEN", "127.0.0.1:8480");
    let listener =
        tokio::net::TcpListener::bind(&listen).await.map_err(|error| format!("cannot listen on {listen}: {error}"))?;
    let address = listener.local_addr().map_err(|error| error.to_string())?;
    println!("noter-sync-server on http://{address}. It needs HTTPS in front of it.");
    axum::serve(listener, api::router(app)).with_graceful_shutdown(stopped()).await.map_err(|error| error.to_string())
}

#[tokio::main]
async fn main() -> std::process::ExitCode {
    match run().await {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("error: {error}");
            std::process::ExitCode::FAILURE
        }
    }
}
