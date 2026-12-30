//! Devices that sync through a server in memory, which can fail, lie and lose answers. The real server and HTTP are
//! tested in `core/server/tests`.

use std::{
    collections::{BTreeMap, HashMap},
    fs,
    sync::{
        LazyLock,
        atomic::{AtomicUsize, Ordering},
    },
};

use noter_sync_protocol::{
    Blob, Hash, KeyRecord, ObjectId, PairingId, PairingToken, PublicKey, SignedRecord, VaultId, VaultState,
};
use tempfile::TempDir;

use super::{
    server::{Answer, SyncServer},
    snapshot::{FileEntry, Files, write_head, write_pages},
    *,
};
use crate::{NoterError, SaveOutcome, VersionReason};

#[derive(Default, Clone)]
struct Kept {
    vault: Option<VaultId>,
    records: Vec<SignedRecord>,
    members: Vec<PublicKey>,
    seq: u64,
    head: Option<Blob>,
    objects: BTreeMap<ObjectId, Vec<u8>>,
    mail: HashMap<(PairingId, MailSide), Vec<u8>>,
    pairings: HashMap<PairingId, Hash>,
}

#[derive(Default)]
struct Memory {
    kept: Mutex<Kept>,
    calls: AtomicUsize,
    uploads: AtomicUsize,
    /// The call that fails, and whether it is carried out before its answer is lost.
    fault: Mutex<Option<(usize, bool)>>,
}

static SERVERS: LazyLock<Mutex<HashMap<String, Arc<Memory>>>> = LazyLock::new(Mutex::default);

struct AsDevice {
    server: Arc<Memory>,
    auth: PublicKey,
}

fn connect(address: &str, me: Arc<Identity>) -> std::result::Result<Arc<dyn SyncServer>, SyncProblem> {
    let server = Arc::clone(SERVERS.lock().unwrap().get(address).unwrap());
    Ok(Arc::new(AsDevice { server, auth: me.keys.auth }))
}

impl AsDevice {
    fn call<T>(&self, work: impl FnOnce(&mut Kept) -> Answer<T>) -> Answer<T> {
        let number = self.server.calls.fetch_add(1, Ordering::SeqCst);
        let fault = self.server.fault.lock().unwrap().filter(|(at, _)| *at == number);
        let lost = || ServerError::Offline("test".into());
        match fault {
            Some((_, false)) => Err(lost()),
            Some((_, true)) => work(&mut self.server.kept.lock().unwrap()).and_then(|_| Err(lost())),
            None => work(&mut self.server.kept.lock().unwrap()),
        }
    }

    fn member<T>(&self, vault: VaultId, work: impl FnOnce(&mut Kept) -> Answer<T>) -> Answer<T> {
        self.call(|kept| {
            if kept.vault != Some(vault) {
                return Err(ServerError::Refused(ErrorCode::VaultMissing));
            }
            if !kept.members.contains(&self.auth) {
                return Err(ServerError::Refused(ErrorCode::NotMember));
            }
            work(kept)
        })
    }
}

fn overtaken<T>() -> Answer<T> {
    Err(ServerError::Refused(ErrorCode::Overtaken))
}

fn auths(record: &SignedRecord) -> Vec<PublicKey> {
    let record: KeyRecord = serde_json::from_slice(&record.record.0).unwrap();
    record.members.iter().map(|member| member.keys.auth).collect()
}

impl SyncServer for AsDevice {
    fn create_vault(&self, password: &str, vault: VaultId, record: &SignedRecord) -> Answer<()> {
        self.call(|kept| {
            if password != "password" {
                return Err(ServerError::Refused(ErrorCode::SignupRefused));
            }
            let (records, members) = (vec![record.clone()], auths(record));
            *kept = Kept { vault: Some(vault), records, members, ..Kept::default() };
            Ok(())
        })
    }

    fn find_vaults(&self) -> Answer<Vec<VaultId>> {
        self.call(|kept| Ok(kept.vault.filter(|_| kept.members.contains(&self.auth)).into_iter().collect()))
    }

    fn state(&self, vault: VaultId, after: u32) -> Answer<VaultState> {
        self.member(vault, |kept| {
            let records = kept.records.iter().skip(after as usize).cloned().collect();
            Ok(VaultState { epoch: kept.records.len() as u32, seq: kept.seq, head: kept.head.clone(), records })
        })
    }

    fn append_record(&self, vault: VaultId, seq: u64, signed: &SignedRecord) -> Answer<()> {
        self.member(vault, |kept| {
            let record: KeyRecord = serde_json::from_slice(&signed.record.0).unwrap();
            if kept.seq != seq || record.epoch as usize != kept.records.len() + 1 {
                return overtaken();
            }
            kept.members = auths(signed);
            kept.records.push(signed.clone());
            Ok(())
        })
    }

    fn put_head(&self, vault: VaultId, epoch: u32, seq: u64, head: &Blob) -> Answer<()> {
        self.member(vault, |kept| {
            if kept.seq + 1 != seq || epoch as usize != kept.records.len() {
                return overtaken();
            }
            (kept.seq, kept.head) = (seq, Some(head.clone()));
            Ok(())
        })
    }

    fn missing(&self, vault: VaultId, ids: &[ObjectId]) -> Answer<Vec<ObjectId>> {
        self.member(vault, |kept| Ok(ids.iter().filter(|id| !kept.objects.contains_key(id)).copied().collect()))
    }

    fn put_object(&self, vault: VaultId, id: ObjectId, sealed: &[u8]) -> Answer<()> {
        self.server.uploads.fetch_add(1, Ordering::SeqCst);
        self.member(vault, |kept| {
            kept.objects.entry(id).or_insert_with(|| sealed.to_vec());
            Ok(())
        })
    }

    fn get_object(&self, vault: VaultId, id: ObjectId) -> Answer<Vec<u8>> {
        self.member(vault, |kept| kept.objects.get(&id).cloned().ok_or(ServerError::Refused(ErrorCode::ObjectMissing)))
    }

    fn idle_objects(&self, vault: VaultId) -> Answer<Vec<ObjectId>> {
        self.member(vault, |kept| Ok(kept.objects.keys().copied().collect()))
    }

    fn delete_objects(&self, vault: VaultId, seq: u64, ids: &[ObjectId]) -> Answer<()> {
        self.member(vault, |kept| {
            if kept.seq != seq {
                return overtaken();
            }
            kept.objects.retain(|id, _| !ids.contains(id));
            Ok(())
        })
    }

    fn delete_vault(&self, vault: VaultId) -> Answer<()> {
        self.member(vault, |kept| {
            *kept = Kept::default();
            Ok(())
        })
    }

    fn open_pairing(&self, vault: VaultId, id: PairingId, token_hash: Hash) -> Answer<i64> {
        self.member(vault, |kept| {
            kept.pairings.insert(id, token_hash);
            Ok(i64::MAX)
        })
    }

    fn put_mail(&self, id: PairingId, token: PairingToken, side: MailSide, message: &[u8]) -> Answer<()> {
        self.call(|kept| {
            if kept.pairings.get(&id) != Some(&sha256(&token.0)) {
                return Err(ServerError::Refused(ErrorCode::PairingMissing));
            }
            if kept.mail.contains_key(&(id, side)) {
                return Err(ServerError::Refused(ErrorCode::PairingUsed));
            }
            kept.mail.insert((id, side), message.to_vec());
            Ok(())
        })
    }

    fn get_mail(&self, id: PairingId, _: PairingToken, side: MailSide) -> Answer<Option<Vec<u8>>> {
        self.call(|kept| Ok(kept.mail.get(&(id, side)).cloned()))
    }
}

struct Device {
    folder: TempDir,
    data: TempDir,
    noter: Noter,
    server: Arc<Memory>,
    address: String,
}

fn new_server() -> (String, Arc<Memory>) {
    static NEXT: AtomicUsize = AtomicUsize::new(0);
    let address = format!("http://localhost/{}", NEXT.fetch_add(1, Ordering::SeqCst));
    let server = Arc::new(Memory::default());
    SERVERS.lock().unwrap().insert(address.clone(), Arc::clone(&server));
    (address, server)
}

fn open(folder: &TempDir, data: &TempDir) -> Noter {
    let path = |dir: &TempDir| dir.path().to_str().unwrap().to_owned();
    let mut noter = Noter::open(path(folder), path(data)).unwrap();
    noter.sync.connect = connect;
    noter
}

impl Device {
    fn new(server: &(String, Arc<Memory>), files: &[(&str, &str)]) -> Self {
        let (folder, data) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        let noter = open(&folder, &data);
        let device = Self { folder, data, noter, server: Arc::clone(&server.1), address: server.0.clone() };
        for (path, text) in files {
            device.write(path, text);
        }
        device
    }

    /// The first device of a vault, after its first sync.
    fn first(files: &[(&str, &str)]) -> (Self, SyncCreated) {
        let device = Self::new(&new_server(), files);
        let created = device.noter.sync_create(device.address.clone(), "password".into(), "Mac".into()).unwrap();
        device.sync();
        (device, created)
    }

    fn pair(&self, files: &[(&str, &str)]) -> Self {
        let other = Self::new(&(self.address.clone(), Arc::clone(&self.server)), files);
        let code = self.noter.sync_pairing_code().unwrap().code;
        assert_eq!(self.noter.sync_pairing_request().unwrap(), None);
        let number = other.noter.sync_join(code, "iPhone".into()).unwrap();
        assert_eq!(other.noter.sync_finish_join().unwrap(), None);
        let request = self.noter.sync_pairing_request().unwrap().unwrap();
        assert_eq!((request.name.as_str(), request.check_number), ("iPhone", number));
        self.noter.sync_approve_pairing().unwrap();
        assert!(other.noter.sync_finish_join().unwrap().is_some());
        other.sync();
        self.sync();
        other
    }

    fn write(&self, path: &str, content: impl AsRef<[u8]>) {
        let full = self.folder.path().join(path);
        fs::create_dir_all(full.parent().unwrap()).unwrap();
        fs::write(full, content).unwrap();
    }

    fn remove(&self, path: &str) {
        fs::remove_file(self.folder.path().join(path)).unwrap();
    }

    fn read(&self, path: &str) -> String {
        fs::read_to_string(self.folder.path().join(path)).unwrap()
    }

    fn files(&self) -> BTreeMap<String, Vec<u8>> {
        let files = self.noter.vault.files().unwrap();
        files.into_iter().map(|e| (e.path.clone(), fs::read(self.folder.path().join(e.path)).unwrap())).collect()
    }

    fn try_sync(&self) -> Result<SyncReport> {
        match self.noter.sync_now(false)? {
            SyncOutcome::Synced { report } => Ok(report),
            other => panic!("{other:?}"),
        }
    }

    fn sync(&self) -> SyncReport {
        self.try_sync().unwrap()
    }

    fn problem(&self) -> SyncProblem {
        match self.noter.sync_now(false) {
            Err(NoterError::Sync { problem }) => problem,
            other => panic!("expected a problem, got {other:?}"),
        }
    }

    /// Makes one server call of the next sync fail.
    fn fail(&self, after: usize, carried_out: bool) {
        let now = self.server.calls.load(Ordering::SeqCst);
        *self.server.fault.lock().unwrap() = Some((now + after, carried_out));
    }

    fn kept(&self) -> MutexGuard<'_, Kept> {
        self.server.kept.lock().unwrap()
    }

    fn versions(&self, path: &str) -> Vec<String> {
        let versions = self.noter.versions(path.into()).unwrap();
        versions.iter().map(|v| self.noter.lock().history.text(path, v.id).unwrap()).collect()
    }
}

fn settle(a: &Device, b: &Device) {
    for device in [a, b, a, b] {
        device.sync();
    }
    assert_eq!(a.files(), b.files());
}

#[test]
fn it_is_off_until_turned_on() {
    let device = Device::new(&new_server(), &[("a.md", "one")]);
    assert_eq!(device.noter.sync_status().unwrap().state, SyncState::Off);
    assert_eq!(device.problem(), SyncProblem::Off);
    assert!(!device.data.path().join("sync.db").exists());
    assert_eq!(device.server.calls.load(Ordering::SeqCst), 0);
    let wrong = device.noter.sync_create(device.address.clone(), "guess".into(), "Mac".into());
    assert!(matches!(wrong, Err(NoterError::Sync { problem: SyncProblem::SignupRefused })));
    assert_eq!(device.noter.sync_status().unwrap().state, SyncState::Off);
}

#[test]
fn changes_to_different_notes_go_both_ways() {
    let (a, _) = Device::first(&[("Plan.md", "plan\n"), ("Projects/Ideas.md", "ideas\n"), ("empty.md", "")]);
    let b = a.pair(&[]);
    assert_eq!(a.files(), b.files());
    a.write("Plan.md", "plan A\n");
    b.write("Projects/Ideas.md", "ideas B\n");
    b.write("New.md", "new\n");
    let report = a.sync();
    assert_eq!((report.sent, report.changed.len()), (1, 0));
    let report = b.sync();
    assert_eq!((report.sent, report.changed), (2, vec!["Plan.md".to_owned()]));
    settle(&a, &b);
    assert_eq!(a.read("Projects/Ideas.md"), "ideas B\n");
    assert_eq!(b.read("Plan.md"), "plan A\n");
    // What was replaced is in the history, and the index knows the new text.
    assert_eq!(b.versions("Plan.md"), ["plan\n"]);
    assert_eq!(b.noter.search("plan A".into(), 5).unwrap()[0].path, "Plan.md");
    let heads = a.kept().seq;
    settle(&a, &b);
    assert_eq!(a.kept().seq, heads, "a sync without changes writes nothing");
}

#[test]
fn edits_to_different_places_of_one_note_merge() {
    let note =
        |date: &str, first: &str, last: &str| format!("---\nupdated: {date}\n---\n{first}\n\nmiddle\n\n{last}\n");
    let (a, _) = Device::first(&[("a.md", &note("2026-12-01", "one", "two"))]);
    let b = a.pair(&[]);
    a.write("a.md", note("2026-12-29", "ONE", "two"));
    b.write("a.md", note("2026-12-30", "one", "TWO"));
    a.sync();
    let report = b.sync();
    assert_eq!((report.conflicts, report.sent), (0, 1));
    settle(&a, &b);
    assert_eq!(a.read("a.md"), note("2026-12-30", "ONE", "TWO"));
    assert_eq!(b.versions("a.md"), [note("2026-12-30", "one", "TWO"), note("2026-12-01", "one", "two")]);
    let reasons: Vec<_> = b.noter.versions("a.md".into()).unwrap().into_iter().map(|v| v.reason).collect();
    assert_eq!(reasons, [VersionReason::BeforeMerge, VersionReason::OutsideChange]);
}

#[test]
fn edits_to_one_place_wait_for_the_user_and_hold_up_nothing_else() {
    let (a, _) = Device::first(&[("a.md", "old\n"), ("b.md", "b\n")]);
    let b = a.pair(&[]);
    for (keep, expected) in [(Side::Ours, "from B 0\n"), (Side::Theirs, "from A 1\n")] {
        let n = expected.as_bytes()[7] - b'0';
        a.write("a.md", format!("from A {n}\n"));
        b.write("a.md", format!("from B {n}\n"));
        b.write("b.md", format!("b {n}\n"));
        a.sync();
        let report = b.sync();
        assert_eq!((report.conflicts, report.sent), (1, 1));
        assert_eq!(b.read("a.md"), format!("from B {n}\n"), "the folder keeps the version from here");
        a.sync();
        assert_eq!((a.read("a.md"), a.read("b.md")), (format!("from A {n}\n"), format!("b {n}\n")));
        assert_eq!(b.sync().conflicts, 1, "it stays until it is answered");
        assert_eq!(b.noter.sync_status().unwrap().conflicts, 1);
        let conflict = b.noter.sync_conflicts().unwrap().remove(0);
        assert_eq!((conflict.ours, conflict.theirs), (Some(format!("from B {n}\n")), Some(format!("from A {n}\n"))));
        assert!(!conflict.chunks.is_empty());
        b.noter.sync_resolve_with_side("a.md".into(), keep).unwrap();
        assert!(b.noter.sync_conflicts().unwrap().is_empty());
        settle(&a, &b);
        assert_eq!(a.read("a.md"), expected);
        for text in [format!("from A {n}\n"), format!("from B {n}\n")] {
            assert!(b.read("a.md") == text || b.versions("a.md").contains(&text), "{text} is lost");
        }
    }
    a.write("a.md", "A\n");
    b.write("a.md", "B\n");
    a.sync();
    b.sync();
    b.noter.sync_resolve_with_text("a.md".into(), "both\n".into()).unwrap();
    settle(&a, &b);
    assert_eq!(a.read("a.md"), "both\n");
    assert!(b.noter.sync_resolve_with_text("a.md".into(), "x".into()).is_err(), "nothing waits any more");
}

#[test]
fn a_deletion_goes_to_the_trash_and_an_edit_wins_over_it() {
    let (a, _) = Device::first(&[("gone.md", "gone"), ("mine.md", "1"), ("theirs.md", "1"), ("p.png", "picture")]);
    let b = a.pair(&[]);
    for path in ["gone.md", "mine.md", "p.png"] {
        a.remove(path);
    }
    a.write("theirs.md", "2");
    b.write("mine.md", "2");
    b.remove("theirs.md");
    settle(&a, &b);
    let names: Vec<_> = a.files().into_keys().collect();
    assert_eq!(names, ["mine.md", "theirs.md"]);
    assert_eq!((a.read("mine.md"), b.read("theirs.md")), ("2".into(), "2".into()));
    let trash = b.noter.trash().unwrap();
    let mut paths: Vec<_> = trash.iter().map(|item| item.original_path.as_str()).collect();
    paths.sort_unstable();
    assert_eq!(paths, ["gone.md", "p.png"]);
    // Bringing it back brings it back everywhere.
    let id = trash.iter().find(|item| item.original_path == "gone.md").unwrap().id.clone();
    b.noter.restore_from_trash(id).unwrap();
    settle(&a, &b);
    assert_eq!(a.read("gone.md"), "gone");
}

#[test]
fn a_renamed_note_keeps_its_history_on_the_other_device() {
    let (a, _) = Device::first(&[("Old.md", "1\n"), ("Links.md", "[[Old]]\n")]);
    let b = a.pair(&[]);
    b.noter.save("Old.md".into(), "1\n".into(), "2\n".into()).unwrap();
    settle(&a, &b);
    a.noter.rename_note("Old.md".into(), "Folder".into(), "New".into()).unwrap();
    settle(&a, &b);
    assert_eq!((b.read("Folder/New.md"), b.read("Links.md")), ("2\n".into(), "[[New]]\n".into()));
    assert_eq!(b.versions("Folder/New.md"), ["1\n"]);
    assert!(b.noter.trash().unwrap().is_empty());
}

#[test]
fn files_that_are_not_text_keep_both_versions() {
    let (a, _) = Device::first(&[("attachments/p.png", "old")]);
    let b = a.pair(&[]);
    a.write("attachments/p.png", b"\xff from A");
    b.write("attachments/p.png", b"\xff from B");
    a.sync();
    b.sync();
    settle(&a, &b);
    let files = a.files();
    assert_eq!(files["attachments/p.png"], b"\xff from B");
    assert_eq!(files["attachments/p (other device).png"], b"\xff from A");
    // A one-sided change replaces the picture, and the old one goes to the trash because the history keeps only text.
    a.write("attachments/p.png", b"\xff newer");
    settle(&a, &b);
    let trash = b.noter.trash().unwrap();
    let kept = b.folder.path().join(".noter/trash").join(&trash[0].id).join("content");
    assert_eq!((trash.len(), fs::read(kept).unwrap()), (1, b"\xff from B".to_vec()));
    // A note that is not UTF-8 travels as it is.
    a.write("odd.md", b"\xff\xfe");
    settle(&a, &b);
    assert_eq!(b.files()["odd.md"], b"\xff\xfe");
}

#[test]
fn a_large_file_travels_in_pieces_and_continues_after_an_interruption() {
    let big: Vec<u8> = (0..crypto::CHUNK * 2 + 5000).map(|n| (n / 7 % 251) as u8).collect();
    let (a, _) = Device::first(&[]);
    let b = a.pair(&[]);
    a.write("call.m4a", &big);
    // state, missing, two pieces, and then the line breaks.
    a.fail(3, false);
    assert!(matches!(a.problem(), SyncProblem::Offline { .. }));
    let before = a.server.uploads.load(Ordering::SeqCst);
    a.sync();
    assert_eq!(a.server.uploads.load(Ordering::SeqCst) - before, 2 + 1, "two pieces that were missing, and a page");
    b.fail(3, false);
    assert!(b.try_sync().is_err());
    assert!(!b.folder.path().join("call.m4a").exists(), "no half of a file");
    b.sync();
    assert!(b.files()["call.m4a"] == big);
    let hidden =
        fs::read_dir(b.folder.path()).unwrap().filter(|e| e.as_ref().unwrap().file_name() != "call.m4a").count();
    assert_eq!(hidden, 0, "no temporary file is left");
}

/// Every server call of a busy sync fails once, before or after it was carried out. The next sync has to end as if
/// nothing had happened, without a lost line, a second copy or a false alarm.
#[test]
fn a_sync_can_stop_at_any_call() {
    let mut steps = 0;
    for carried_out in [false, true] {
        for at in 0.. {
            let (a, _) =
                Device::first(&[("both.md", "1\n\n2\n\n3\n"), ("del.md", "x"), ("same.md", "s"), ("p.png", "p")]);
            let b = a.pair(&[]);
            a.write("both.md", "A\n\n2\n\n3\n");
            a.write("p.png", "from A");
            a.write("a.md", "a");
            a.remove("del.md");
            a.sync();
            b.write("both.md", "1\n\n2\n\nB\n");
            b.write("p.png", "from B");
            b.write("b.md", "b");
            b.remove("same.md");
            b.fail(at, carried_out);
            let calls = b.server.calls.load(Ordering::SeqCst);
            let result = b.try_sync();
            let reached = b.server.calls.load(Ordering::SeqCst) > calls + at;
            assert!(reached != result.is_ok(), "call {at}: {result:?}");
            *b.server.fault.lock().unwrap() = None;
            settle(&a, &b);
            let files: Vec<_> =
                a.files().into_iter().map(|(path, text)| (path, String::from_utf8(text).unwrap())).collect();
            let expected = [
                ("a.md", "a"),
                ("b.md", "b"),
                ("both.md", "A\n\n2\n\nB\n"),
                ("p (other device).png", "from A"),
                ("p.png", "from B"),
            ];
            assert_eq!(
                files,
                expected.map(|(path, text)| (path.to_owned(), text.to_owned())),
                "call {at} {carried_out}"
            );
            if !reached {
                steps += at;
                break;
            }
        }
    }
    assert!(steps > 20, "only {steps} interruptions were tried");
}

#[test]
fn an_interrupted_merge_is_not_repeated_on_top_of_itself() {
    let (a, _) = Device::first(&[("a.md", "1\n\n2\n\n3\n")]);
    let b = a.pair(&[]);
    a.write("a.md", "A\n\n2\n\n3\n");
    a.sync();
    // As if the app had stopped after writing the merged note and before remembering it.
    b.write("a.md", "A\n\n2\n\nB\n");
    settle(&a, &b);
    assert_eq!(a.read("a.md"), "A\n\n2\n\nB\n");
}

#[test]
fn devices_that_sync_at_the_same_time_lose_nothing() {
    let (a, _) = Device::first(&[]);
    let b = a.pair(&[]);
    std::thread::scope(|scope| {
        for (name, device) in [("a", &a), ("b", &b)] {
            scope.spawn(move || {
                for n in 0..15 {
                    device.write(&format!("{name}{n}.md"), n.to_string());
                    match device.noter.sync_now(false) {
                        Ok(_) | Err(NoterError::Sync { problem: SyncProblem::Busy }) => {}
                        Err(error) => panic!("{error}"),
                    }
                }
            });
        }
    });
    settle(&a, &b);
    assert_eq!(a.files().len(), 30);
}

#[test]
fn a_note_written_during_a_sync_is_not_replaced() {
    let (a, _) = Device::first(&[("a.md", "1")]);
    let old = sha256(b"1");
    a.write("a.md", "written meanwhile");
    assert!(!a.noter.receive_file("a.md", Some(old), local::Content::Text("2".into())).unwrap());
    assert!(!a.noter.receive_deletion("a.md", old).unwrap());
    assert!(!a.noter.receive_rename("a.md", "b.md", old).unwrap());
    assert!(a.noter.receive_file("a.md", None, local::Content::Text("2".into())).is_err());
    assert_eq!(a.files().into_iter().collect::<Vec<_>>(), [("a.md".to_owned(), b"written meanwhile".to_vec())]);
}

#[test]
fn writing_in_the_editor_continues_over_a_sync() {
    let (a, _) = Device::first(&[("a.md", "1\n\n2\n")]);
    let b = a.pair(&[]);
    a.write("a.md", "A\n\n2\n");
    a.sync();
    b.sync();
    let outcome = b.noter.save("a.md".into(), "1\n\n2\n".into(), "1\n\nB\n".into()).unwrap();
    assert_eq!(outcome, SaveOutcome::Merged { text: "A\n\nB\n".into() });
}

#[test]
fn an_empty_folder_is_not_taken_for_deleted_notes() {
    let files: Vec<_> = (0..10).map(|n| (format!("{n}.md"), "x")).collect();
    let files: Vec<_> = files.iter().map(|(path, text)| (path.as_str(), *text)).collect();
    let (a, _) = Device::first(&files);
    let b = a.pair(&[]);
    files.iter().for_each(|(path, _)| a.remove(path));
    let seq = a.kept().seq;
    assert_eq!(a.noter.sync_now(false).unwrap(), SyncOutcome::ManyDeletions { count: 10 });
    assert_eq!(a.kept().seq, seq);
    assert_eq!(b.sync().changed.len(), 0);
    assert!(matches!(a.noter.sync_now(true).unwrap(), SyncOutcome::Synced { .. }));
    b.sync();
    assert_eq!((b.files().len(), b.noter.trash().unwrap().len()), (0, 10));
}

#[test]
fn joining_a_folder_with_notes_adds_both_together() {
    let (a, _) = Device::first(&[("same.md", "s"), ("a.md", "a"), ("lines.md", "1\n2\n"), ("clash.md", "A\n")]);
    let b = a.pair(&[("same.md", "s"), ("b.md", "b"), ("lines.md", "1\n2\n3\n"), ("clash.md", "B\n")]);
    assert_eq!((b.read("a.md"), a.read("b.md"), a.read("lines.md")), ("a".into(), "b".into(), "1\n2\n3\n".into()));
    let conflict = b.noter.sync_conflicts().unwrap().remove(0);
    assert_eq!(
        (conflict.path.as_str(), b.read("clash.md").as_str(), a.read("clash.md").as_str()),
        ("clash.md", "B\n", "A\n")
    );
}

/// Whatever is wrong with the server, the folder has to stay as it is.
fn unharmed(device: &Device, spoil: impl FnOnce(&mut Kept)) -> SyncProblem {
    let (files, before) = (device.files(), device.kept().clone());
    spoil(&mut device.kept());
    let problem = device.problem();
    assert_eq!(device.files(), files);
    assert!(device.noter.trash().unwrap().is_empty());
    *device.kept() = before;
    problem
}

#[test]
fn an_older_different_or_missing_vault_changes_nothing_here() {
    let (a, created) = Device::first(&[("a.md", "1"), ("b.md", "1")]);
    let old = a.kept().clone();
    let b = a.pair(&[]);
    let paired = a.kept().clone();
    a.write("a.md", "2");
    a.sync();
    b.sync();
    assert_eq!(
        unharmed(&b, |kept| *kept =
            Kept { records: kept.records.clone(), members: kept.members.clone(), ..old.clone() }),
        SyncProblem::RolledBack
    );
    assert_eq!(unharmed(&a, |kept| *kept = old.clone()), SyncProblem::RolledBack);
    assert_eq!(unharmed(&b, |kept| *kept = paired.clone()), SyncProblem::RolledBack);
    assert_eq!(unharmed(&b, |kept| (kept.seq, kept.head) = (0, None)), SyncProblem::RolledBack);
    assert_eq!(unharmed(&b, |kept| kept.vault = None), SyncProblem::RemoteMissing);
    assert_eq!(unharmed(&b, |kept| kept.seq += 1), SyncProblem::Damaged { what: "the newest snapshot".into() });
    assert!(matches!(unharmed(&b, |kept| kept.head = Some(Blob(vec![1; 200]))), SyncProblem::Damaged { .. }));
    assert!(matches!(unharmed(&b, |kept| kept.records.clear()), SyncProblem::RolledBack));
    // The server shows A and B different lines of changes and joins them later.
    let fork = a.kept().clone();
    a.write("a.md", "A");
    a.sync();
    let line_of_a = std::mem::replace(&mut *a.kept(), fork);
    b.write("b.md", "B");
    b.sync();
    b.write("b.md", "B again");
    b.sync();
    assert_eq!(unharmed(&a, |_| {}), SyncProblem::RolledBack);
    assert_eq!(unharmed(&b, |kept| *kept = line_of_a), SyncProblem::RolledBack);
    // Even a new device sees that heads are missing, when a change of members came after them.
    let c = Device::new(&(a.address.clone(), Arc::clone(&a.server)), &[]);
    *c.kept() = Kept { seq: 0, head: None, ..paired };
    let result = c.noter.sync_recover(c.address.clone(), created.recovery_words, "New".into());
    assert!(matches!(result, Err(NoterError::Sync { problem: SyncProblem::RolledBack })));
}

#[test]
fn damaged_data_is_named_and_everything_else_goes_on() {
    let (a, _) = Device::first(&[("a.md", "1"), ("b.md", "1")]);
    let b = a.pair(&[]);
    let before = a.kept().objects.clone();
    a.write("a.md", "2 of a");
    a.write("b.md", "2 of b");
    a.sync();
    let new: Vec<ObjectId> = a.kept().objects.keys().filter(|id| !before.contains_key(id)).copied().collect();
    assert_eq!(new.len(), 3, "two notes and a page");
    let good = a.kept().objects.clone();
    let mut problems = Vec::new();
    for id in &new {
        for spoil in 0..3 {
            match spoil {
                0 => a.kept().objects.get_mut(id).unwrap()[50] ^= 1,
                1 => drop(a.kept().objects.remove(id)),
                // Another object of the same vault in its place.
                _ => drop(a.kept().objects.insert(*id, before.values().next().unwrap().clone())),
            }
            let files = b.files();
            match b.try_sync() {
                Err(error) => {
                    assert!(matches!(error, NoterError::Sync { problem: SyncProblem::Damaged { .. } }), "{error}");
                    assert_eq!(b.files(), files);
                    problems.push("page");
                }
                Ok(report) => {
                    assert_eq!(report.skipped.len(), 1);
                    assert_eq!(report.skipped[0].reason, SkipReason::Damaged);
                    assert_eq!(b.read(&report.skipped[0].path), "1");
                    assert_eq!(b.files().values().filter(|text| text.starts_with(b"2 of")).count(), 1);
                    problems.push("note");
                }
            }
            a.kept().objects = good.clone();
            // Back to where B was, for the next kind of damage.
            for path in ["a.md", "b.md"] {
                b.write(path, "1");
            }
            let mut store = Store::open(b.data.path()).unwrap();
            let base = store::Base { hash: sha256(b"1"), text: Some("1".into()) };
            store.agree(&["a.md", "b.md"].map(|path| (path.to_owned(), Some(base.clone())))).unwrap();
            store.keep_pages(&[]).unwrap();
        }
    }
    problems.sort_unstable();
    assert_eq!(problems, [["note"; 6].as_slice(), &["page"; 3]].concat());
    settle(&a, &b);
    assert_eq!(b.read("a.md"), "2 of a");
}

/// A member is trusted with the content of notes, but not with the rest of the disk.
#[test]
fn a_path_from_another_device_cannot_leave_the_folder() {
    let (a, _) = Device::first(&[("a.md", "1")]);
    let b = a.pair(&[]);
    let (_, mut client) = a.noter.sync.client().unwrap();
    client.fetch().unwrap();
    let keys = client.ring.current_keys().unwrap();
    let (vault, epoch) = (client.ring.vault, client.ring.epoch());
    let (id, sealed) = keys.seal_object(&vault, epoch, crypto::ObjectKind::File, b"evil").unwrap();
    client.server.put_object(vault, id, &sealed).unwrap();
    let paths = [
        "../evil.md",
        "/tmp/noter-evil.md",
        ".git/hooks/post-merge",
        ".noter/trash/x",
        "a/../../evil.md",
        "x\\y.md",
        "ok.md",
        "a.md/sub.md",
    ];
    let entry = |path: &str| FileEntry {
        path: path.into(),
        size: 4,
        hash: sha256(b"evil"),
        chunks: vec![snapshot::ObjectRef { epoch, id }],
    };
    let mut files: Files = paths.iter().map(|path| ((*path).to_owned(), entry(path))).collect();
    let one = client.ring.current_keys().unwrap().seal_object(&vault, epoch, crypto::ObjectKind::File, b"1").unwrap();
    client.server.put_object(vault, one.0, &one.1).unwrap();
    let chunks = vec![snapshot::ObjectRef { epoch, id: one.0 }];
    files.insert("a.md".into(), FileEntry { path: "a.md".into(), size: 1, hash: sha256(b"1"), chunks });
    let mut refs = Vec::new();
    for page in write_pages(&files).unwrap() {
        let (id, sealed) = keys.seal_object(&vault, epoch, crypto::ObjectKind::Page, &page).unwrap();
        client.server.put_object(vault, id, &sealed).unwrap();
        refs.push(snapshot::ObjectRef { epoch, id });
    }
    let (head, sealed) = write_head(&client.ring, &client.me, client.head.as_ref(), refs, 0).unwrap();
    client.server.put_head(vault, epoch, head.seq, &sealed).unwrap();
    let report = b.sync();
    assert_eq!(report.skipped.len(), 7);
    assert_eq!(b.files().into_keys().collect::<Vec<_>>(), ["a.md", "ok.md"]);
    assert!(!b.folder.path().parent().unwrap().join("evil.md").exists());
    assert!(!std::path::Path::new("/tmp/noter-evil.md").exists());
    assert!(!b.folder.path().join(".git").exists());
}

#[test]
fn a_removed_device_loses_access_and_the_others_go_on() {
    let (a, _) = Device::first(&[("a.md", "1")]);
    let b = a.pair(&[]);
    let list = a.noter.sync_devices().unwrap();
    assert_eq!(
        list.iter().map(|d| (d.name.as_str(), d.this_device)).collect::<Vec<_>>(),
        [("Mac", true), ("iPhone", false)]
    );
    assert!(a.noter.sync_remove_device(list[0].id.clone()).is_err(), "not this device");
    a.noter.sync_remove_device(list[1].id.clone()).unwrap();
    a.write("a.md", "secret");
    a.sync();
    assert_eq!(b.problem(), SyncProblem::NotMember);
    assert_eq!(b.read("a.md"), "1");
    // The server may be on its side and let it in. The list says that it is out, and it has no key.
    let (_, client) = b.noter.sync.client().unwrap();
    b.kept().members.push(client.me.keys.auth);
    assert_eq!(b.problem(), SyncProblem::NotMember);
    assert_eq!(a.noter.sync_devices().unwrap().len(), 1);
    // Another device can still be added, and reads what was written under the older key.
    let c = a.pair(&[]);
    assert_eq!(c.read("a.md"), "secret");
}

#[test]
fn recovery_words_bring_the_notes_to_a_new_device() {
    let (a, created) = Device::first(&[("a.md", "1"), ("p.png", "p")]);
    let place = (a.address.clone(), Arc::clone(&a.server));
    let recover = |words: &str| {
        let device = Device::new(&place, &[]);
        device.noter.sync_recover(place.0.clone(), words.into(), "New Mac".into()).map(|_| device)
    };
    let b = recover(&created.recovery_words).unwrap();
    b.sync();
    assert_eq!(a.files(), b.files());
    a.write("a.md", "2");
    settle(&a, &b);
    assert_eq!(b.noter.sync_devices().unwrap().len(), 2);
    // New words replace the old ones.
    let words = b.noter.sync_replace_recovery_words().unwrap();
    let result = recover(&created.recovery_words);
    assert!(matches!(result, Err(NoterError::Sync { problem: SyncProblem::UnknownWords })));
    let c = recover(&words).unwrap();
    c.sync();
    assert_eq!(c.read("a.md"), "2");
    a.sync();
    let typo = words.replacen(' ', " x", 1);
    assert!(matches!(recover(&typo), Err(NoterError::Sync { problem: SyncProblem::InvalidWords })));
}

#[test]
fn a_code_works_once_and_shows_who_used_it() {
    let (a, _) = Device::first(&[("a.md", "1")]);
    let place = (a.address.clone(), Arc::clone(&a.server));
    let (b, thief) = (Device::new(&place, &[]), Device::new(&place, &[]));
    let code = a.noter.sync_pairing_code().unwrap().code;
    let number = thief.noter.sync_join(code.clone(), "iPhone".into()).unwrap();
    let second = b.noter.sync_join(code.clone(), "iPhone".into());
    assert!(matches!(second, Err(NoterError::Sync { problem: SyncProblem::CodeUsed })));
    assert_eq!(a.noter.sync_pairing_request().unwrap().unwrap().check_number, number);
    a.noter.sync_cancel_pairing();
    assert!(matches!(a.noter.sync_approve_pairing(), Err(NoterError::Sync { problem: SyncProblem::NoPairing })));
    assert_eq!(thief.noter.sync_finish_join().unwrap(), None);
    assert_eq!(a.noter.sync_devices().unwrap().len(), 1);
    // The server exchanges the request after the user saw it.
    a.noter.sync_pairing_code().unwrap();
    assert!(a.noter.sync_approve_pairing().is_err(), "nothing was shown yet");
}

#[test]
fn an_approval_can_be_repeated_after_a_lost_answer() {
    for (at, carried_out) in [(0, false), (1, false), (1, true), (2, false), (2, true)] {
        let (a, _) = Device::first(&[("a.md", "1")]);
        let b = Device::new(&(a.address.clone(), Arc::clone(&a.server)), &[]);
        b.noter.sync_join(a.noter.sync_pairing_code().unwrap().code, "iPhone".into()).unwrap();
        a.noter.sync_pairing_request().unwrap().unwrap();
        a.fail(at, carried_out);
        assert!(a.noter.sync_approve_pairing().is_err());
        a.noter.sync_approve_pairing().unwrap();
        assert!(b.noter.sync_finish_join().unwrap().is_some());
        settle(&a, &b);
        assert_eq!(a.noter.sync_devices().unwrap().len(), 2, "call {at}");
    }
}

#[test]
fn the_secret_opens_only_its_own_device_after_a_restart() {
    let (a, created) = Device::first(&[("a.md", "1")]);
    let again = open(&a.folder, &a.data);
    assert_eq!(again.sync_status().unwrap().state, SyncState::Locked);
    assert!(matches!(again.sync_now(false), Err(NoterError::Sync { problem: SyncProblem::Locked })));
    let other = Device::first(&[]).1.secret;
    for wrong in [other, created.recovery_words.clone(), String::new()] {
        assert!(matches!(again.sync_unlock(wrong), Err(NoterError::Sync { problem: SyncProblem::WrongSecret })));
    }
    again.sync_unlock(created.secret.clone()).unwrap();
    again.sync_now(false).unwrap();
    assert_eq!(again.sync_status().unwrap().state, SyncState::On);
}

fn contains(data: &[u8], wanted: &[u8]) -> bool {
    data.windows(wanted.len()).any(|part| part == wanted)
}

#[test]
fn secrets_and_plain_text_stay_where_they_belong() {
    let (a, created) = Device::first(&[("Visible name.md", "Visible text")]);
    let b = a.pair(&[]);
    a.sync();
    let kept = a.kept().clone();
    let mut remote: Vec<u8> = kept.objects.values().flatten().copied().collect();
    remote.extend(kept.head.unwrap().0);
    remote.extend(kept.records.iter().flat_map(|signed| signed.record.0.clone()));
    remote.extend(kept.mail.into_values().flatten());
    for word in ["Visible", "iPhone", "Mac"] {
        assert!(!contains(&remote, word.as_bytes()), "{word}");
    }
    let secret = pairing::read_device_secret(&created.secret).unwrap();
    let words = pairing::read_words(&created.recovery_words).unwrap();
    let (_, client) = a.noter.sync.client().unwrap();
    let epoch_key = client.ring.current_keys().unwrap().root.clone();
    for device in [&a, &b] {
        for file in fs::read_dir(device.data.path()).unwrap() {
            let data = fs::read(file.unwrap().path()).unwrap();
            for key in [&secret, &words, &epoch_key] {
                assert!(!contains(&data, &key.0));
                assert!(!contains(&data, data_encoding::HEXLOWER.encode(&key.0).as_bytes()));
                assert!(!contains(&data, data_encoding::BASE64URL_NOPAD.encode(&key.0).as_bytes()));
            }
        }
    }
}

#[test]
fn cleaning_removes_only_what_no_file_uses() {
    let (a, _) = Device::first(&[("a.md", "1"), ("b.md", "1")]);
    let b = a.pair(&[]);
    a.write("a.md", "2");
    settle(&a, &b);
    let before = a.kept().objects.len();
    Store::open(a.data.path()).unwrap().set_last_cleaning_ms(0).unwrap();
    a.sync();
    let after = a.kept().objects.len();
    assert_eq!(after, 3, "two notes and one page, of {before} objects");
    a.kept().objects.iter().for_each(|(id, sealed)| assert!(!sealed.is_empty(), "{id}"));
    let c = a.pair(&[]);
    assert_eq!(c.files(), a.files());
    settle(&a, &b);
}

#[test]
fn turning_off_leaves_the_notes() {
    let (a, _) = Device::first(&[("a.md", "1")]);
    let b = a.pair(&[]);
    b.noter.sync_turn_off().unwrap();
    assert_eq!(b.noter.sync_status().unwrap().state, SyncState::Off);
    assert_eq!((b.read("a.md"), a.kept().seq), ("1".into(), 1));
    a.noter.sync_delete_server_copy().unwrap();
    assert_eq!(a.noter.sync_status().unwrap().state, SyncState::Off);
    assert_eq!((a.read("a.md"), a.kept().objects.len()), ("1".into(), 0));
    // The folder can start again.
    a.noter.sync_create(a.address.clone(), "password".into(), "Mac".into()).unwrap();
    a.sync();
}
