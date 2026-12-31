//! Commands as a page calls them: with JSON, through the permissions of the window.

use std::{
    fs,
    path::{Path, PathBuf},
};

use noter_desktop::{
    desk::{Desk, FolderPicker},
    with_commands,
};
use serde_json::{Value, json};
use tauri::{
    WebviewWindow, WebviewWindowBuilder,
    ipc::{CallbackFn, InvokeBody, InvokeResponseBody},
    test::{INVOKE_KEY, MockRuntime, get_ipc_response, mock_builder},
    webview::InvokeRequest,
};

struct Fixed(PathBuf);

impl FolderPicker for Fixed {
    fn existing(&self) -> Option<PathBuf> {
        Some(self.0.clone())
    }
    fn new_folder(&self, name: &str) -> Option<PathBuf> {
        Some(self.0.join(name))
    }
}

struct App {
    window: WebviewWindow<MockRuntime>,
    root: tempfile::TempDir,
}

impl App {
    /// `label` decides which permissions the window has.
    fn new(label: &str) -> Self {
        let root = tempfile::tempdir().unwrap();
        fs::create_dir(root.path().join("notes")).unwrap();
        Self { window: start(root.path(), label), root }
    }

    fn write(&self, path: &str, text: &str) {
        fs::write(self.root.path().join("notes").join(path), text).unwrap();
    }

    fn read(&self, path: &str) -> String {
        fs::read_to_string(self.root.path().join("notes").join(path)).unwrap()
    }

    fn call(&self, command: &str, arguments: Value) -> Result<Value, Value> {
        call(&self.window, command, InvokeBody::Json(arguments)).map(|body| match body {
            InvokeResponseBody::Json(text) => serde_json::from_str(&text).unwrap(),
            InvokeResponseBody::Raw(bytes) => json!(bytes),
        })
    }
}

fn start(root: &Path, label: &str) -> WebviewWindow<MockRuntime> {
    let picker = Box::new(Fixed(root.join("notes")));
    let desk = Desk::new(root.join("data"), &root.join("config"), "nonce".into(), picker, || {});
    let app = with_commands(mock_builder()).manage(desk).build(tauri::generate_context!()).unwrap();
    WebviewWindowBuilder::new(&app, label, Default::default()).build().unwrap()
}

fn call(window: &WebviewWindow<MockRuntime>, command: &str, body: InvokeBody) -> Result<InvokeResponseBody, Value> {
    let own = if cfg!(windows) { "http://tauri.localhost" } else { "tauri://localhost" };
    let request = InvokeRequest {
        cmd: command.into(),
        callback: CallbackFn(0),
        error: CallbackFn(1),
        url: own.parse().unwrap(),
        body,
        headers: Default::default(),
        invoke_key: INVOKE_KEY.into(),
    };
    get_ipc_response(window, request)
}

#[test]
fn a_save_never_replaces_a_text_it_did_not_see() {
    let app = App::new("main");
    app.write("a.md", "one\ntwo\n");
    app.call("choose_vault", json!({})).unwrap();
    let save = |base: &str, text: &str| app.call("save_note", json!({ "path": "a.md", "base": base, "text": text }));

    assert_eq!(save("one\ntwo\n", "ONE\ntwo\n").unwrap()["kind"], "saved");
    app.write("a.md", "ONE\ntwo\nthree\n");
    let merged = save("ONE\ntwo\n", "one more\ntwo\n").unwrap();
    assert_eq!((merged["kind"].as_str(), merged["text"].as_str()), (Some("merged"), Some("one more\ntwo\nthree\n")));

    app.write("a.md", "theirs\ntwo\nthree\n");
    let conflict = save("one more\ntwo\nthree\n", "ours\ntwo\nthree\n").unwrap();
    assert_eq!(
        (conflict["kind"].as_str(), conflict["onDisk"].as_str()),
        (Some("conflict"), Some("theirs\ntwo\nthree\n"))
    );
    assert_eq!(app.read("a.md"), "theirs\ntwo\nthree\n");
}

#[test]
fn nothing_outside_of_the_folder_is_read_or_written() {
    let app = App::new("main");
    fs::write(app.root.path().join("secret.md"), "secret").unwrap();
    fs::write(app.root.path().join("secret.png"), "secret").unwrap();
    app.write("a.md", "![x](../secret.png) ![y](a.md)");
    app.call("choose_vault", json!({})).unwrap();
    for (command, arguments) in [
        ("read_note", json!({ "path": "../secret.md" })),
        ("save_note", json!({ "path": "../secret.md", "base": "secret", "text": "x" })),
        ("delete_note", json!({ "path": "../secret.md" })),
        ("rename_note", json!({ "path": "a.md", "folder": "..", "title": "b" })),
        ("create_folder", json!({ "path": "../new" })),
        ("set_pinned", json!({ "path": "../secret.md", "pinned": true })),
        ("reveal", json!({ "path": "../secret.md" })),
        ("open_file", json!({ "path": "../secret.png" })),
        ("picture", json!({ "from": "a.md", "target": "../secret.png", "wiki": false })),
        // A note is not a picture, whatever the link says.
        ("picture", json!({ "from": "a.md", "target": "a.md", "wiki": false })),
        ("open_link", json!({ "url": "file:///etc/passwd" })),
        ("open_link", json!({ "url": "javascript:alert(1)" })),
    ] {
        let answer = app.call(command, arguments.clone());
        assert!(answer.as_ref().is_err_and(|failure| failure["kind"].is_string()), "{command} {arguments}: {answer:?}");
    }
    assert_eq!(fs::read_to_string(app.root.path().join("secret.md")).unwrap(), "secret");
    assert!(!app.root.path().join("new").exists());
}

#[test]
fn a_command_before_a_folder_is_open_says_so() {
    let app = App::new("main");
    assert_eq!(app.call("overview", json!({ "until": "2026-12-30" })).unwrap_err(), json!({ "kind": "noFolder" }));
}

#[test]
fn a_new_folder_never_replaces_one_that_is_there() {
    let app = App::new("main");
    let made = app.call("create_vault", json!({ "name": "Mine" })).unwrap();
    assert!(made.as_str().is_some_and(|path| path.ends_with("Mine")));
    app.write("Mine/a.md", "kept");
    assert_eq!(app.call("create_vault", json!({ "name": "Mine" })).unwrap_err()["kind"], "folderNotCreated");
    assert_eq!(app.read("Mine/a.md"), "kept");
}

#[test]
fn settings_and_the_folder_are_there_after_a_restart() {
    let app = App::new("main");
    app.call("choose_vault", json!({})).unwrap();
    let mut settings = app.call("launch", json!({})).unwrap()["settings"].take();
    settings["language"] = json!("pl");
    settings["textSize"] = json!(19);
    // A page cannot point the app at another folder.
    settings["vault"] = json!("/");
    app.call("save_settings", json!({ "settings": settings })).unwrap();

    let window = start(app.root.path(), "main");
    let InvokeResponseBody::Json(text) = call(&window, "launch", InvokeBody::Json(json!({}))).unwrap() else {
        panic!()
    };
    let launch: Value = serde_json::from_str(&text).unwrap();
    assert_eq!((&launch["settings"]["language"], &launch["settings"]["textSize"]), (&json!("pl"), &json!(19.0)));
    assert!(launch["folder"].as_str().is_some_and(|folder| folder.ends_with("notes")), "{launch}");
    assert_eq!(launch["problem"], Value::Null);
}

#[test]
fn a_folder_that_is_gone_is_reported_once() {
    let app = App::new("main");
    app.call("choose_vault", json!({})).unwrap();
    fs::remove_dir_all(app.root.path().join("notes")).unwrap();
    let window = start(app.root.path(), "main");
    let launch = || match call(&window, "launch", InvokeBody::Json(json!({}))).unwrap() {
        InvokeResponseBody::Json(text) => serde_json::from_str::<Value>(&text).unwrap(),
        InvokeResponseBody::Raw(_) => panic!(),
    };
    let first = launch();
    assert_eq!((&first["folder"], &first["problem"]["kind"]), (&Value::Null, &json!("notFound")));
}

#[test]
fn the_capture_window_can_only_add() {
    let app = App::new("capture");
    app.call("launch", json!({})).unwrap();
    for command in ["choose_vault", "delete_note", "delete_forever", "overview", "save_settings", "open_link"] {
        let refused = app.call(command, json!({})).unwrap_err();
        assert!(refused.as_str().is_some_and(|text| text.contains("not allowed")), "{command}: {refused}");
    }
}
