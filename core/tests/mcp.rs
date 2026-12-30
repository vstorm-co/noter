//! The server for agents as a client sees it: a program that answers lines of JSON.

#![allow(clippy::unwrap_used, reason = "a failed step should fail the test")]

use std::{
    fs,
    io::{BufRead, BufReader, Write},
    path::Path,
    process::{Child, ChildStdin, ChildStdout, Command, Stdio},
};

use serde_json::{Value, json};
use tempfile::TempDir;

struct Client {
    vault: TempDir,
    _data: TempDir,
    server: Child,
    input: Option<ChildStdin>,
    output: BufReader<ChildStdout>,
}

impl Client {
    fn new(files: &[(&str, &str)], options: &[&str]) -> Self {
        let (vault, data) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        for (path, text) in files {
            let full = vault.path().join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, text).unwrap();
        }
        let mut server = Command::new(env!("CARGO_BIN_EXE_noter-mcp"))
            .args(options)
            .arg(vault.path())
            .env("NOTER_DATA", data.path())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let (input, output) = (server.stdin.take(), BufReader::new(server.stdout.take().unwrap()));
        Self { vault, _data: data, server, input, output }
    }

    fn send(&mut self, line: &str) {
        writeln!(self.input.as_mut().unwrap(), "{line}").unwrap();
    }

    fn receive(&mut self) -> Value {
        let mut line = String::new();
        self.output.read_line(&mut line).unwrap();
        serde_json::from_str(&line).unwrap()
    }

    fn ask(&mut self, method: &str, params: Value) -> Value {
        self.send(&json!({"jsonrpc": "2.0", "id": 7, "method": method, "params": params}).to_string());
        let reply = self.receive();
        assert_eq!(reply["id"], 7);
        reply
    }

    /// The text of the answer and whether the tool failed.
    fn call(&mut self, tool: &str, arguments: Value) -> (String, bool) {
        let result = self.ask("tools/call", json!({"name": tool, "arguments": arguments}))["result"].take();
        (result["content"][0]["text"].as_str().unwrap().to_owned(), result["isError"].as_bool().unwrap())
    }

    fn done(&mut self, tool: &str, arguments: Value) -> String {
        let (text, failed) = self.call(tool, arguments);
        assert!(!failed, "{text}");
        text
    }

    fn disk(&self, path: &str) -> String {
        fs::read_to_string(self.vault.path().join(path)).unwrap()
    }
}

impl Drop for Client {
    fn drop(&mut self) {
        // Closing its input is how a client ends the server.
        self.input.take();
        self.server.wait().unwrap();
    }
}

fn meta(version: &str) -> Value {
    json!({"_meta": {
        "io.modelcontextprotocol/protocolVersion": version, "io.modelcontextprotocol/clientCapabilities": {},
    }})
}

#[test]
fn older_clients_open_with_a_handshake() {
    let mut client = Client::new(&[], &[]);
    let hello =
        client.ask("initialize", json!({"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {}}));
    assert_eq!(hello["result"]["protocolVersion"], "2025-06-18");
    assert_eq!(hello["result"]["serverInfo"]["name"], "noter");
    let unknown = client.ask("initialize", json!({"protocolVersion": "1900-01-01"}));
    assert_eq!(unknown["result"]["protocolVersion"], "2025-11-25");
    // A notification has no answer: the next line belongs to the next request.
    client.send(r#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#);
    assert_eq!(client.ask("ping", json!({}))["result"], json!({}));
    let tools = client.ask("tools/list", json!({}));
    assert_eq!(tools["result"]["tools"].as_array().unwrap().len(), 10);
}

#[test]
fn newer_clients_send_the_version_with_every_request() {
    let mut client = Client::new(&[("Plan.md", "tekst\n")], &[]);
    let about = client.ask("server/discover", meta("2026-07-28"))["result"].take();
    assert_eq!((&about["supportedVersions"][0], &about["resultType"]), (&json!("2026-07-28"), &json!("complete")));
    let tools = client.ask("tools/list", meta("2026-07-28"))["result"].take();
    assert!(tools["ttlMs"].is_number() && tools["cacheScope"].is_string() && tools["resultType"] == "complete");
    let mut params = meta("2026-07-28");
    (params["name"], params["arguments"]) = (json!("read_note"), json!({"path": "Plan.md"}));
    let read = client.ask("tools/call", params)["result"].take();
    assert_eq!((&read["content"][0]["text"], &read["resultType"]), (&json!("tekst\n"), &json!("complete")));

    let refused = client.ask("tools/list", meta("2030-01-01"));
    assert_eq!(
        (&refused["error"]["code"], &refused["error"]["data"]["requested"]),
        (&json!(-32022), &json!("2030-01-01"))
    );
    let incomplete =
        client.ask("tools/list", json!({"_meta": {"io.modelcontextprotocol/protocolVersion": "2026-07-28"}}));
    assert_eq!(incomplete["error"]["code"], -32602);
}

#[test]
fn broken_requests_do_not_stop_the_server() {
    let mut client = Client::new(&[], &[]);
    client.send("{nie json");
    assert_eq!(client.receive()["error"]["code"], -32700);
    client.send(r#"{"jsonrpc":"2.0","id":1}"#);
    assert_eq!(client.receive()["error"]["code"], -32600);
    assert_eq!(client.ask("resources/list", json!({}))["error"]["code"], -32601);
    assert_eq!(client.ask("tools/call", json!({"name": "delete_note"}))["error"]["code"], -32602);
    assert!(client.call("read_note", json!({"sciezka": "Plan.md"})).1);
    assert_eq!(client.ask("ping", json!({}))["result"], json!({}));
}

#[test]
fn an_agent_finds_reads_and_writes_notes() {
    let mut client =
        Client::new(&[("Projekty/Plan.md", "Budżet: 100\n"), ("Inne.md", "Zobacz [[Plan]] jutro.\n")], &[]);
    let found = client.done("search_notes", json!({"query": "budzet"}));
    assert!(found.contains("Projekty/Plan.md") && !found.contains("Inne.md"));
    assert!(client.done("linked_notes", json!({"path": "Projekty/Plan.md"})).contains("Zobacz Plan jutro."));
    let listed: Value = serde_json::from_str(&client.done("list_notes", json!({"folder": "Projekty"}))).unwrap();
    assert_eq!((&listed["total"], &listed["notes"][0]["path"]), (&json!(1), &json!("Projekty/Plan.md")));

    client.done("edit_note", json!({"path": "Projekty/Plan.md", "old_text": "100", "new_text": "200"}));
    client.done("append_to_note", json!({"path": "Projekty/Plan.md", "text": "Koniec"}));
    assert_eq!(client.disk("Projekty/Plan.md"), "Budżet: 200\n\nKoniec\n");
    // A file changed by another program is read again before the next answer.
    fs::write(client.vault.path().join("Inne.md"), "żyrafa").unwrap();
    assert!(client.done("search_notes", json!({"query": "zyrafa"})).contains("Inne.md"));

    assert_eq!(
        client.done("create_note", json!({"title": "Plan", "text": "Nowy", "folder": "Projekty"})),
        "Created Projekty/Plan 2.md"
    );
    assert_eq!(client.disk("Projekty/Plan 2.md"), "Nowy");
}

#[test]
fn an_edit_that_is_not_exact_changes_nothing() {
    let mut client = Client::new(&[("Plan.md", "raz raz\n")], &[]);
    for old in ["raz", "dwa", ""] {
        assert!(client.call("edit_note", json!({"path": "Plan.md", "old_text": old, "new_text": "trzy"})).1);
    }
    assert_eq!(client.disk("Plan.md"), "raz raz\n");
}

#[test]
fn agents_stay_inside_the_notes() {
    let mut client = Client::new(&[("skrypt.sh", "echo"), (".ukryte/Plan.md", "x")], &[]);
    let outside = client.vault.path().parent().unwrap().join("Obca.md");
    for path in ["skrypt.sh", ".ukryte/Plan.md", "../Obca.md", outside.to_str().unwrap()] {
        assert!(client.call("read_note", json!({"path": path})).1, "{path}");
        assert!(client.call("append_to_note", json!({"path": path, "text": "x"})).1, "{path}");
    }
    assert!(client.call("create_note", json!({"title": "Obca", "text": "x", "folder": ".."})).1);
    assert!(!Path::new(&outside).exists());
    assert_eq!(client.disk("skrypt.sh"), "echo");
}

#[test]
fn long_notes_come_in_parts() {
    let text: String = (1..=1500).map(|line| format!("wiersz {line}\n")).collect();
    let mut client = Client::new(&[("Plan.md", &text)], &[]);
    let first = client.done("read_note", json!({"path": "Plan.md"}));
    assert!(first.contains("wiersz 1000\n") && !first.contains("wiersz 1001\n") && first.ends_with("from_line 1001]"));
    let rest = client.done("read_note", json!({"path": "Plan.md", "from_line": 1001}));
    assert!(rest.starts_with("wiersz 1001\n") && rest.ends_with("wiersz 1500\n"));
}

#[test]
fn tasks_are_added_listed_and_completed() {
    let mut client = Client::new(&[], &[]);
    client.done("add_task", json!({"text": "Wysłać\nofertę", "due": "2026-12-30", "time": "9:30"}));
    let tasks: Value = serde_json::from_str(&client.done("list_tasks", json!({"until": "2026-12-31"}))).unwrap();
    assert_eq!(
        (&tasks[0]["text"], &tasks[0]["due"], &tasks[0]["time"]),
        (&json!("Wysłać ofertę"), &json!("2026-12-30"), &json!("09:30"))
    );
    let one = json!({"path": tasks[0]["path"], "line": tasks[0]["line"], "source": tasks[0]["source"]});
    client.done("complete_task", one.clone());
    assert!(client.disk("Tasks.md").starts_with("- [x] Wysłać ofertę"));
    assert!(client.call("complete_task", one).1);
    assert!(client.call("add_task", json!({"text": "Raz", "due": "jutro"})).1);
    assert!(client.call("add_task", json!({"text": "Raz", "time": "późno"})).1);
}

#[test]
fn read_only_offers_no_way_to_write() {
    let mut client = Client::new(&[("Plan.md", "x")], &["--read-only"]);
    let tools = client.ask("tools/list", json!({}))["result"]["tools"].take();
    assert!(tools.as_array().unwrap().iter().all(|tool| tool["annotations"]["readOnlyHint"] == true));
    let refused =
        client.ask("tools/call", json!({"name": "append_to_note", "arguments": {"path": "Plan.md", "text": "y"}}));
    assert_eq!(refused["error"]["code"], -32602);
    assert_eq!(client.disk("Plan.md"), "x");
}
