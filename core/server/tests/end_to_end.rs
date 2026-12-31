//! Devices with the real core, HTTP client and server binary, on this computer.

#![allow(clippy::unwrap_used, reason = "a failed step should fail the test")]

use std::{
    collections::BTreeMap,
    fs,
    io::{BufRead, BufReader, Read, Write},
    net::TcpStream,
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
};

use noter_core::{Noter, NoterError, SkipReason, SyncOutcome, SyncProblem, SyncReport};
use tempfile::TempDir;

const PASSWORD: &str = "a long sign-up password";

struct Server {
    process: Child,
    address: String,
    data: PathBuf,
}

impl Server {
    fn start(data: &Path, listen: &str, quota_mb: u32) -> Self {
        let mut process = Command::new(env!("CARGO_BIN_EXE_noter-sync-server"))
            .env("NOTER_SYNC_DATA", data)
            .env("NOTER_SYNC_LISTEN", listen)
            .env("NOTER_SYNC_PASSWORD", PASSWORD)
            .env("NOTER_SYNC_QUOTA_MB", quota_mb.to_string())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let mut line = String::new();
        BufReader::new(process.stdout.take().unwrap()).read_line(&mut line).unwrap();
        let address = line.split_whitespace().find(|word| word.starts_with("http://")).unwrap();
        Self { address: address.trim_end_matches('.').to_owned(), process, data: data.to_owned() }
    }

    fn host(&self) -> &str {
        self.address.strip_prefix("http://").unwrap()
    }

    fn stop(&mut self) {
        self.process.kill().unwrap();
        self.process.wait().unwrap();
    }

    fn restart(&mut self) {
        let (host, data) = (self.host().to_owned(), self.data.clone());
        self.stop();
        *self = Self::start(&data, &host, 100);
    }

    fn objects(&self) -> Vec<PathBuf> {
        let mut found = Vec::new();
        let mut folders = vec![self.data.join("objects")];
        while let Some(folder) = folders.pop() {
            for entry in fs::read_dir(folder).unwrap() {
                let path = entry.unwrap().path();
                if path.is_dir() { folders.push(path) } else { found.push(path) }
            }
        }
        found.sort();
        found
    }

    /// One request as it is on the wire. Returns the answer with its headers.
    fn raw(&self, request: &str, body: &[u8]) -> String {
        let mut stream = TcpStream::connect(self.host()).unwrap();
        let head = format!("{request}\r\nHost: x\r\nConnection: close\r\nContent-Length: {}\r\n\r\n", body.len());
        stream.write_all(head.as_bytes()).unwrap();
        // The server may answer and close before it has read a body that is too large.
        let _ = stream.write_all(body);
        let mut answer = Vec::new();
        let _ = stream.read_to_end(&mut answer);
        String::from_utf8_lossy(&answer).into_owned()
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.process.kill();
        let _ = self.process.wait();
    }
}

struct Device {
    folder: TempDir,
    _data: TempDir,
    noter: Noter,
}

impl Device {
    fn new() -> Self {
        let (folder, data) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        let path = |dir: &TempDir| dir.path().to_str().unwrap().to_owned();
        let noter = Noter::open(path(&folder), path(&data)).unwrap();
        Self { folder, _data: data, noter }
    }

    fn pair(&self) -> Self {
        let other = Self::new();
        let code = self.noter.sync_pairing_code().unwrap().code;
        let number = other.noter.sync_join(code, "iPhone".into()).unwrap();
        assert_eq!(other.noter.sync_finish_join().unwrap(), None);
        assert_eq!(self.noter.sync_pairing_request().unwrap().unwrap().check_number, number);
        self.noter.sync_approve_pairing().unwrap();
        other.noter.sync_finish_join().unwrap().unwrap();
        other
    }

    fn write(&self, path: &str, content: impl AsRef<[u8]>) {
        let full = self.folder.path().join(path);
        fs::create_dir_all(full.parent().unwrap()).unwrap();
        fs::write(full, content).unwrap();
    }

    fn files(&self) -> BTreeMap<String, Vec<u8>> {
        let mut found = BTreeMap::new();
        let mut folders = vec![self.folder.path().to_owned()];
        while let Some(folder) = folders.pop() {
            for entry in fs::read_dir(folder).unwrap() {
                let path = entry.unwrap().path();
                let name = path.strip_prefix(self.folder.path()).unwrap().to_str().unwrap().replace('\\', "/");
                if name.starts_with('.') {
                    continue;
                }
                if path.is_dir() { folders.push(path) } else { drop(found.insert(name, fs::read(path).unwrap())) }
            }
        }
        found
    }

    fn sync(&self) -> SyncReport {
        match self.noter.sync_now(false).unwrap() {
            SyncOutcome::Synced { report } => report,
            other => panic!("{other:?}"),
        }
    }

    fn problem(&self) -> SyncProblem {
        problem(self.noter.sync_now(false))
    }
}

fn problem<T: std::fmt::Debug>(result: Result<T, NoterError>) -> SyncProblem {
    match result {
        Err(NoterError::Sync { problem }) => problem,
        other => panic!("expected a problem, got {other:?}"),
    }
}

fn setup(quota_mb: u32) -> (TempDir, Server, Device, String) {
    let data = tempfile::tempdir().unwrap();
    let server = Server::start(data.path(), "127.0.0.1:0", quota_mb);
    let device = Device::new();
    let wrong = device.noter.sync_create(server.address.clone(), "wrong".into(), "Mac".into());
    assert_eq!(problem(wrong), SyncProblem::SignupRefused);
    let created = device.noter.sync_create(server.address.clone(), PASSWORD.into(), "Mac".into()).unwrap();
    (data, server, device, created.recovery_words)
}

#[test]
fn two_devices_and_a_recovered_one_share_notes_through_the_server() {
    let (_data, mut server, a, words) = setup(100);
    let big: Vec<u8> = (0..10_000_000u32).map(|n| (n / 9 % 253) as u8).collect();
    a.write("Projects/Zażółć.md", "1\n\n2\n\n3\n");
    a.write("attachments/call.m4a", &big);
    a.sync();
    let b = a.pair();
    b.sync();
    assert!(a.files() == b.files());
    a.write("Projects/Zażółć.md", "A\n\n2\n\n3\n");
    b.write("Projects/Zażółć.md", "1\n\n2\n\nB\n");
    a.sync();
    server.restart();
    assert_eq!(b.sync().conflicts, 0);
    a.sync();
    assert_eq!(a.files()["Projects/Zażółć.md"], "A\n\n2\n\nB\n".as_bytes());
    b.write("Projects/Zażółć.md", "B\n");
    a.write("Projects/Zażółć.md", "C\n");
    b.sync();
    assert_eq!(a.sync().conflicts, 1);
    a.noter.sync_resolve_with_text("Projects/Zażółć.md".into(), "both versions of the text\n".into()).unwrap();
    a.sync();
    b.sync();
    assert!(a.files() == b.files());

    let c = Device::new();
    let unknown = "legal winner thank year wave sausage worth useful legal winner thank year wave sausage worth useful legal winner thank year wave sausage worth title";
    let result = c.noter.sync_recover(server.address.clone(), unknown.into(), "New".into());
    assert_eq!(problem(result), SyncProblem::UnknownWords);
    c.noter.sync_recover(server.address.clone(), words, "New".into()).unwrap();
    c.sync();
    assert!(c.files() == a.files());

    let phone = c.noter.sync_devices().unwrap().into_iter().find(|device| device.name == "iPhone").unwrap();
    c.noter.sync_remove_device(phone.id).unwrap();
    assert_eq!(b.problem(), SyncProblem::NotMember);
    a.write("after.md", "after");
    a.sync();
    c.sync();
    assert_eq!((c.files()["after.md"].as_slice(), b.files().contains_key("after.md")), (b"after".as_slice(), false));

    // Nothing readable is on the disk of the server. The words are long: four letters can appear in ten megabytes of encrypted bytes by chance.
    for file in server.objects().into_iter().chain(fs::read_dir(&server.data).unwrap().map(|e| e.unwrap().path())) {
        let Ok(data) = fs::read(&file) else { continue };
        for word in ["both versions", "after.md", "Projects", "iPhone", "call.m4a"] {
            assert!(!data.windows(word.len()).any(|part| part == word.as_bytes()), "{word} in {}", file.display());
        }
    }
    a.noter.sync_delete_server_copy().unwrap();
    assert!(server.objects().is_empty());
    assert_eq!(c.problem(), SyncProblem::RemoteMissing);
    assert_eq!(c.files()["after.md"], b"after");
}

#[test]
fn a_stopped_full_or_damaged_server_costs_no_notes() {
    let (_data, mut server, a, _) = setup(9);
    a.write("a.md", "1");
    a.sync();
    let b = a.pair();
    b.sync();
    // Copied while it runs, as somebody might who restores an old backup of the server.
    let backup = tempfile::tempdir().unwrap();
    server.stop();
    fs::copy(server.data.join("vaults.db"), backup.path().join("vaults.db")).unwrap();
    let wal = server.data.join("vaults.db-wal");
    if wal.exists() {
        fs::copy(wal, backup.path().join("vaults.db-wal")).unwrap();
    }
    a.write("a.md", "2");
    assert!(matches!(a.problem(), SyncProblem::Offline { .. }));
    let host = server.host().to_owned();
    server = Server::start(&server.data.clone(), &host, 9);
    let known = server.objects();
    a.sync();

    a.write("big.bin", vec![1; 5_000_000]);
    a.write("big2.bin", (0..6_000_000u32).map(|n| (n % 249) as u8).collect::<Vec<_>>());
    assert_eq!(a.problem(), SyncProblem::Full);
    fs::remove_file(a.folder.path().join("big2.bin")).unwrap();
    fs::remove_file(a.folder.path().join("big.bin")).unwrap();
    a.sync();

    // One of the new objects is the note, the other the list of files. The large ones belong to the upload that stopped.
    let small = |file: &PathBuf| fs::metadata(file).unwrap().len() < 10_000;
    let new: Vec<_> = server.objects().into_iter().filter(|file| !known.contains(file) && small(file)).collect();
    let mut outcomes = Vec::new();
    for file in new {
        let good = fs::read(&file).unwrap();
        let mut bad = good.clone();
        bad[100] ^= 1;
        fs::write(&file, bad).unwrap();
        let result = b.noter.sync_now(false);
        fs::write(&file, good).unwrap();
        match result {
            // The list of files was read before and is not fetched twice, so its damage does not matter any more.
            Ok(SyncOutcome::Synced { report }) if report.skipped.is_empty() => {
                assert_eq!(b.files()["a.md"], b"2");
                break;
            }
            Ok(SyncOutcome::Synced { report }) => outcomes.push(report.skipped[0].reason == SkipReason::Damaged),
            Err(NoterError::Sync { problem: SyncProblem::Damaged { .. } }) => outcomes.push(true),
            other => panic!("{other:?}"),
        }
        assert_eq!(b.files()["a.md"], b"1");
    }
    assert!(!outcomes.is_empty() && outcomes.iter().all(|damaged| *damaged));
    b.sync();
    assert_eq!(b.files()["a.md"], b"2");

    server.stop();
    for name in ["vaults.db-wal", "vaults.db-shm", "vaults.db"] {
        let _ = fs::remove_file(server.data.join(name));
        let _ = fs::copy(backup.path().join(name), server.data.join(name));
    }
    let _restored = Server::start(&server.data.clone(), &host, 9);
    for device in [&a, &b] {
        assert_eq!(device.problem(), SyncProblem::RolledBack);
        assert_eq!(device.files()["a.md"], b"2");
    }
}

#[test]
fn strangers_get_nothing() {
    let (_data, server, a, _) = setup(9);
    a.write("a.md", "1");
    a.sync();
    let object = server.objects().remove(0);
    let (id, vault) = (object.file_name().unwrap(), object.parent().unwrap().parent().unwrap().file_name().unwrap());
    let path = format!("/v1/vaults/{}/objects/{}", vault.to_str().unwrap(), id.to_str().unwrap());
    let forged = format!("Noter {}.0.{}", "0".repeat(64), "0".repeat(128));
    for request in [
        format!("GET {path} HTTP/1.1"),
        format!("GET {path} HTTP/1.1\r\nAuthorization: {forged}"),
        format!("GET {path} HTTP/1.1\r\nAuthorization: Bearer x"),
        format!("DELETE /v1/vaults/{} HTTP/1.1", vault.to_str().unwrap()),
        "GET /v1/vaults HTTP/1.1".to_owned(),
    ] {
        let answer = server.raw(&request, b"");
        assert!(answer.starts_with("HTTP/1.1 403"), "{request}: {answer}");
        assert!(answer.contains("not_member"));
    }
    let answer = server.raw("GET /v1/pairings/00000000000000000000000000000000/request HTTP/1.1", b"");
    assert!(answer.starts_with("HTTP/1.1 404"), "{answer}");
    assert!(server.raw("GET /health HTTP/1.1", b"").ends_with("ok"));
    let answer = server.raw(&format!("PUT {path} HTTP/1.1\r\nAuthorization: {forged}"), &vec![0; 6 * 1024 * 1024]);
    assert!(answer.is_empty() || answer.starts_with("HTTP/1.1 413"), "{answer}");
    assert_eq!(server.objects().len(), 2);
}

#[test]
fn a_weak_password_or_wrong_setting_stops_the_start() {
    let data = tempfile::tempdir().unwrap();
    for (name, value) in
        [("NOTER_SYNC_PASSWORD", "short"), ("NOTER_SYNC_QUOTA_MB", "many"), ("NOTER_SYNC_LISTEN", "nowhere")]
    {
        let mut command = Command::new(env!("CARGO_BIN_EXE_noter-sync-server"));
        command.env("NOTER_SYNC_DATA", data.path()).env("NOTER_SYNC_PASSWORD", PASSWORD).env(name, value);
        let output = command.output().unwrap();
        assert!(!output.status.success());
        assert!(String::from_utf8_lossy(&output.stderr).starts_with("error: "), "{name}");
    }
}
