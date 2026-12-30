//! The real commands behind a local web server, so that a browser can run the pages without a window of the system.
//! For tests and for looking at the pages: `cargo run --example bridge -- <folder with notes or ->  <data folder> <port>`.
//! It is not a part of the app.

use std::{
    fs,
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    thread,
};

use noter_desktop::{
    desk::{Desk, FolderPicker},
    policy, with_commands,
};
use tauri::{
    WebviewWindowBuilder,
    http::{HeaderMap, HeaderName, HeaderValue},
    ipc::{CallbackFn, InvokeBody, InvokeResponseBody},
    test::{INVOKE_KEY, get_ipc_response, mock_builder},
    webview::InvokeRequest,
};
use tiny_http::{Header, Request, Response, Server};

/// Answers the dialogs: there is nobody to click them.
struct Fixed {
    folder: PathBuf,
}

impl FolderPicker for Fixed {
    fn existing(&self) -> Option<PathBuf> {
        Some(self.folder.clone())
    }
    fn new_folder(&self, name: &str) -> Option<PathBuf> {
        Some(self.folder.join(name))
    }
}

type Failed = Box<dyn std::error::Error>;

fn main() -> Result<(), Failed> {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let [notes, data, port] = arguments.as_slice() else { return Err("notes, data and port are needed".into()) };
    let (data, port): (PathBuf, u16) = (data.into(), port.parse()?);
    let pages = Path::new(env!("CARGO_MANIFEST_DIR")).join("../dist");
    let changes = Arc::new(AtomicU64::new(0));
    let nonce = policy::nonce();
    let content_policy = policy::content_policy(&nonce, "'self'");

    let noted = changes.clone();
    let first = (notes != "-").then(|| PathBuf::from(notes));
    let picked = first.clone().unwrap_or_else(|| data.join("new"));
    fs::create_dir_all(&picked)?;
    let desk =
        Desk::new(data.join("index"), &data.join("config"), nonce, Box::new(Fixed { folder: picked }), move || {
            noted.fetch_add(1, Ordering::SeqCst);
        });
    desk.open_first(first);

    let app = with_commands(mock_builder()).manage(desk).build(tauri::generate_context!())?;
    let window = WebviewWindowBuilder::new(&app, "main", Default::default()).build()?;
    let server = Arc::new(Server::http(("127.0.0.1", port)).map_err(|error| error.to_string())?);
    println!("http://127.0.0.1:{port}");

    // A command can take a while, and the others must not wait for it.
    let workers: Vec<_> = (0..4)
        .map(|_| {
            let (server, window, changes) = (server.clone(), window.clone(), changes.clone());
            let (pages, content_policy) = (pages.clone(), content_policy.clone());
            thread::spawn(move || {
                while let Ok(mut request) = server.recv() {
                    let url = request.url().split('?').next().unwrap_or_default().to_owned();
                    let answer = if let Some(command) = url.strip_prefix("/ipc/") {
                        call(&window, command, &mut request)
                    } else if url == "/changes" {
                        Ok(Response::from_string(changes.load(Ordering::SeqCst).to_string()))
                    } else {
                        page(&pages, &url, &content_policy)
                    };
                    let answer =
                        answer.unwrap_or_else(|error| Response::from_string(error.to_string()).with_status_code(500));
                    if let Err(error) = request.respond(answer) {
                        eprintln!("bridge: {error}");
                    }
                }
            })
        })
        .collect();
    for worker in workers {
        worker.join().map_err(|_| "a worker stopped")?;
    }
    drop(app);
    Ok(())
}

type Answer = Result<Response<std::io::Cursor<Vec<u8>>>, Failed>;

/// Goes through the same reading of arguments and the same permissions as in the app.
fn call(window: &tauri::WebviewWindow<tauri::test::MockRuntime>, command: &str, request: &mut Request) -> Answer {
    let raw = request.headers().iter().any(|h| h.field.equiv("content-type") && h.value == "application/octet-stream");
    let mut headers = HeaderMap::new();
    for header in request.headers().iter().filter(|header| header.field.equiv("name")) {
        headers.insert(HeaderName::from_static("name"), HeaderValue::from_str(header.value.as_str())?);
    }
    let mut body = Vec::new();
    request.as_reader().read_to_end(&mut body)?;
    let body = if raw { InvokeBody::Raw(body) } else { InvokeBody::Json(serde_json::from_slice(&body)?) };
    let own = if cfg!(windows) { "http://tauri.localhost" } else { "tauri://localhost" };
    let asked = InvokeRequest {
        cmd: command.to_owned(),
        callback: CallbackFn(0),
        error: CallbackFn(1),
        url: own.parse()?,
        body,
        headers,
        invoke_key: INVOKE_KEY.to_owned(),
    };
    Ok(match get_ipc_response(window, asked) {
        Ok(InvokeResponseBody::Json(text)) => Response::from_string(text).with_header(kind("application/json")?),
        Ok(InvokeResponseBody::Raw(bytes)) => Response::from_data(bytes).with_header(kind("application/octet-stream")?),
        // 422 is an answer of a command; 500 would be a fault of this program.
        Err(failure) => Response::from_string(failure.to_string()).with_status_code(422),
    })
}

fn page(pages: &Path, url: &str, content_policy: &str) -> Answer {
    let name = if url == "/" { "index.html" } else { url.trim_start_matches('/') };
    if name.split('/').any(|part| part == "..") {
        return Ok(Response::from_string("").with_status_code(404));
    }
    let Ok(bytes) = fs::read(pages.join(name)) else { return Ok(Response::from_string("").with_status_code(404)) };
    let media = match name.rsplit_once('.').map(|(_, extension)| extension) {
        Some("html") => "text/html",
        Some("js") => "text/javascript",
        Some("css") => "text/css",
        Some("svg") => "image/svg+xml",
        _ => "application/octet-stream",
    };
    let header = Header::from_bytes("content-security-policy", content_policy).map_err(|()| "header")?;
    Ok(Response::from_data(bytes).with_header(kind(media)?).with_header(header))
}

fn kind(media: &str) -> Result<Header, Failed> {
    Header::from_bytes("content-type", media).map_err(|()| "header".into())
}
