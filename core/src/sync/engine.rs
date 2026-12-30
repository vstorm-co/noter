//! One sync: fetch, decide for each file, change the folder, upload, and move the head. Every step can be interrupted;
//! the next sync starts from what is in the folder and on the server.

use std::{
    collections::{BTreeMap, BTreeSet, HashMap, HashSet},
    io::{Seek, SeekFrom, Write},
    sync::Arc,
};

use noter_sync_protocol::{ErrorCode, Hash, ObjectId};
use sha2::{Digest, Sha256};

use super::{
    crypto::{CHUNK, Identity, ObjectKind},
    keyring::Keyring,
    local::{Content, Merged, base_of, hash_file, read_piece},
    plan::{Local, Step, step},
    problem::SyncProblem,
    server::{ServerError, SyncServer},
    snapshot::{FileEntry, Files, Head, ObjectRef, read_head, read_page, write_head, write_pages},
    store::{Base, Store, Waiting},
};
use crate::{
    Noter,
    error::{NoterError, Result},
    text::now_ms,
    vault::{MAX_NOTE_BYTES, is_note},
};

const ATTEMPTS: usize = 5;
/// Files that travel at the same time. Each holds up to two pieces of 4 MiB in memory.
const PARALLEL: usize = 6;
/// A file written this recently may change again without a new time.
const SETTLED_MS: i64 = 2000;
const CLEAN_EVERY_MS: i64 = 24 * 60 * 60 * 1000;

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SkipReason {
    /// The name is not allowed in a vault, for example because it has a backslash.
    NameNotAllowed,
    /// Another file here has the same name, or one that differs only in upper and lower case.
    NameTaken,
    CannotRead,
    CannotWrite,
    /// Its data on the server is damaged or missing.
    Damaged,
    /// It is still being written.
    Changing,
}

/// A file that was left alone on both sides. The next sync tries again.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SkippedFile {
    pub path: String,
    pub reason: SkipReason,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, uniffi::Record)]
pub struct SyncReport {
    /// Files that this sync changed, added or removed in the folder.
    pub changed: Vec<String>,
    pub sent: u32,
    /// Notes that wait on the conflict screen.
    pub conflicts: u32,
    pub skipped: Vec<SkippedFile>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum SyncOutcome {
    Synced {
        report: SyncReport,
    },
    /// Most of the files are gone from the folder. Nothing was changed or sent. Sync again with
    /// `allow_many_deletions` once the user has confirmed that they deleted them.
    ManyDeletions {
        count: u32,
    },
}

/// A device, its server and what it knows of the vault.
pub struct Client {
    pub me: Arc<Identity>,
    pub server: Arc<dyn SyncServer>,
    pub ring: Keyring,
    pub head: Option<Head>,
}

impl Client {
    /// Brings the list of devices and the head up to date. Both only move forward.
    pub fn fetch(&mut self) -> Result<()> {
        let state = self.server.state(self.ring.vault, self.ring.epoch())?;
        if state.epoch < self.ring.epoch() {
            return Err(SyncProblem::RolledBack.into());
        }
        self.ring.extend(state.records, &self.me)?;
        if state.epoch != self.ring.epoch() {
            return Err(SyncProblem::Damaged { what: "the list of devices".to_owned() }.into());
        }
        self.head = read_head(&self.ring, state.seq, state.head.as_ref(), self.head.as_ref())?;
        Ok(())
    }

    fn object(&self, kind: ObjectKind, object: &ObjectRef) -> Result<Vec<u8>> {
        let missing = || SyncProblem::Damaged { what: format!("the key of object {}", object.id) };
        let keys = self.ring.keys(object.epoch).ok_or_else(missing)?;
        let sealed = self.server.get_object(self.ring.vault, object.id)?;
        Ok(keys.open_object(&self.ring.vault, object.epoch, kind, &object.id, &sealed)?.to_vec())
    }

    fn put(&self, kind: ObjectKind, data: &[u8]) -> Result<ObjectRef> {
        let epoch = self.ring.epoch();
        let (id, sealed) = self.ring.current_keys()?.seal_object(&self.ring.vault, epoch, kind, data)?;
        self.server.put_object(self.ring.vault, id, &sealed)?;
        Ok(ObjectRef { epoch, id })
    }
}

/// Runs `work` for all items at once. A panic in one of them continues here.
fn at_once<T: Sync, R: Send>(items: &[T], work: impl Fn(&T) -> R + Sync) -> Vec<R> {
    std::thread::scope(|scope| {
        let running: Vec<_> = items.iter().map(|item| scope.spawn(|| work(item))).collect();
        running.into_iter().map(|one| one.join().unwrap_or_else(|panic| std::panic::resume_unwind(panic))).collect()
    })
}

enum Round {
    Synced,
    ManyDeletions(u32),
    /// Another device was faster. What was received stays.
    Overtaken,
}

pub fn sync(noter: &Noter, store: &mut Store, client: &mut Client, allow_many_deletions: bool) -> Result<SyncOutcome> {
    let mut report = SyncReport::default();
    for _ in 0..ATTEMPTS {
        client.fetch()?;
        // Before anything else: from now on this device refuses anything older.
        store.keep_records(&client.ring)?;
        if let Some(head) = &client.head {
            store.set_last_head(head)?;
        }
        let wire = Wire { noter, client };
        let mut work = Work { wire, store, report: &mut report, skipped: BTreeMap::new() };
        let round = work.round(allow_many_deletions);
        let skipped = std::mem::take(&mut work.skipped);
        match round {
            Ok(Round::Synced) => {
                store.set_last_sync_ms(now_ms())?;
                report.changed.sort();
                report.changed.dedup();
                report.skipped = skipped.into_iter().map(|(path, reason)| SkippedFile { path, reason }).collect();
                return Ok(SyncOutcome::Synced { report });
            }
            Ok(Round::ManyDeletions(count)) => return Ok(SyncOutcome::ManyDeletions { count }),
            Ok(Round::Overtaken) => {}
            Err(error) => {
                // A snapshot that was replaced meanwhile may have lost its objects already.
                let read = client.head.as_ref().map(|head| head.seq);
                if !matches!(&error, NoterError::Sync { problem: SyncProblem::Damaged { .. } }) {
                    return Err(error);
                }
                client.fetch()?;
                if client.head.as_ref().map(|head| head.seq) == read {
                    return Err(error);
                }
            }
        }
    }
    Err(SyncProblem::Busy.into())
}

/// What the parts that run at the same time share.
#[derive(Clone, Copy)]
struct Wire<'a> {
    noter: &'a Noter,
    client: &'a Client,
}

impl Wire<'_> {
    /// The content of a file, checked against its hash. Large files go to a hidden file next to their place.
    fn download(&self, entry: &FileEntry) -> Result<Content> {
        let damaged = || SyncProblem::Damaged { what: entry.path.clone() };
        let mut hasher = Sha256::new();
        let mut length = 0;
        let short = is_note(&entry.path) && entry.size <= MAX_NOTE_BYTES;
        let mut text = Vec::new();
        let mut file = if short { None } else { Some(self.noter.vault.incoming(&entry.path)?) };
        for chunk in &entry.chunks {
            let data = self.client.object(ObjectKind::File, chunk)?;
            hasher.update(&data);
            length += data.len() as u64;
            if length > entry.size {
                return Err(damaged().into());
            }
            match &mut file {
                Some(file) => file.write_all(&data)?,
                None => text.extend(data),
            }
        }
        if length != entry.size || Hash(hasher.finalize().into()) != entry.hash {
            return Err(damaged().into());
        }
        if let Some(file) = file {
            return Ok(Content::File(file));
        }
        match String::from_utf8(text) {
            Ok(text) => Ok(Content::Text(text)),
            Err(error) => {
                let mut file = self.noter.vault.incoming(&entry.path)?;
                file.write_all(error.as_bytes())?;
                Ok(Content::File(file))
            }
        }
    }

    fn put_page(&self, page: &[u8], had: &HashSet<ObjectId>) -> Result<ObjectRef> {
        let epoch = self.client.ring.epoch();
        let id = self.client.ring.current_keys()?.object_id(ObjectKind::Page, page);
        if had.contains(&id) { Ok(ObjectRef { epoch, id }) } else { self.client.put(ObjectKind::Page, page) }
    }

    /// Uploads a file and returns its entry, or None when it changed while it was read. `NotFound` means that it was
    /// deleted. A file of several pieces is read twice: first to learn which pieces the server still needs.
    fn upload(&self, path: &str, on_server: Option<&FileEntry>) -> Result<Option<(FileEntry, Option<String>)>> {
        let keys = self.client.ring.current_keys()?;
        let epoch = self.client.ring.epoch();
        let mut file = self.noter.vault.open_file(path)?;
        let short = is_note(path) && file.metadata()?.len() <= MAX_NOTE_BYTES;
        let (mut hasher, mut size, mut whole, mut ids, mut piece) =
            (Sha256::new(), 0, Vec::new(), Vec::new(), Vec::new());
        loop {
            read_piece(&mut file, &mut piece)?;
            if piece.is_empty() {
                break;
            }
            hasher.update(&piece);
            size += piece.len() as u64;
            ids.push(keys.object_id(ObjectKind::File, &piece));
            if short {
                whole.extend_from_slice(&piece);
            }
            if piece.len() < CHUNK {
                break;
            }
        }
        let hash = Hash(hasher.finalize().into());
        let text = if short { String::from_utf8(whole).ok() } else { None };
        if let Some(entry) = on_server.filter(|entry| entry.hash == hash) {
            return Ok(Some((entry.clone(), text)));
        }
        let mut wanted: HashSet<ObjectId> = if ids.len() < 2 {
            ids.iter().copied().collect()
        } else {
            let mut missing = HashSet::new();
            for group in ids.chunks(1000) {
                missing.extend(self.client.server.missing(self.client.ring.vault, group)?);
            }
            missing
        };
        if !wanted.is_empty() {
            file.seek(SeekFrom::Start(0))?;
        }
        for id in &ids {
            if wanted.is_empty() {
                break;
            }
            read_piece(&mut file, &mut piece)?;
            if keys.object_id(ObjectKind::File, &piece) != *id {
                return Ok(None);
            }
            if wanted.remove(id) {
                self.client.put(ObjectKind::File, &piece)?;
            }
        }
        let chunks = ids.into_iter().map(|id| ObjectRef { epoch, id }).collect();
        Ok(Some((FileEntry { path: path.to_owned(), size, hash, chunks }, text)))
    }
}

struct Work<'a> {
    wire: Wire<'a>,
    store: &'a mut Store,
    report: &'a mut SyncReport,
    skipped: BTreeMap<String, SkipReason>,
}

impl Work<'_> {
    fn round(&mut self, allow_many_deletions: bool) -> Result<Round> {
        let remote = self.remote_files()?;
        let local = self.local_files()?;
        let bases = self.store.base_hashes()?;

        let paths: BTreeSet<&String> = remote.keys().chain(local.keys()).chain(bases.keys()).collect();
        let mut steps: BTreeMap<Step, Vec<String>> = BTreeMap::new();
        for path in paths {
            let here = local.get(path).copied().unwrap_or(Local::Absent);
            let next = step(bases.get(path).copied(), here, remote.get(path).map(|entry| entry.hash));
            steps.entry(next).or_default().push(path.clone());
        }
        let mut take = |step| steps.remove(&step).unwrap_or_default();
        let (agreed, receive, merge, send) =
            (take(Step::Agree), take(Step::Receive), take(Step::Merge), take(Step::Send));

        let gone = send.iter().filter(|path| !local.contains_key(*path)).count();
        // A folder on a disk that is not connected looks like a folder whose notes were deleted.
        if !allow_many_deletions && gone > 5 && gone * 2 > bases.len() {
            return Ok(Round::ManyDeletions(gone as u32));
        }

        self.agree(&agreed, &remote, &bases)?;
        self.receive(receive, &remote, &local)?;
        let mut waiting = Vec::new();
        let mut send = send;
        for path in merge {
            self.merge(&path, &remote, &mut send, &mut waiting)?;
        }
        self.store.set_waiting(&waiting)?;
        self.report.conflicts = waiting.len() as u32;
        self.send(&send, remote)
    }

    fn remote_files(&mut self) -> Result<Files> {
        let (wire, mut files) = (self.wire, Files::new());
        let Some(head) = &self.wire.client.head else { return Ok(files) };
        let mut pages = Vec::new();
        for group in head.pages.chunks(PARALLEL) {
            let mut kept = Vec::new();
            for page in group {
                kept.push((page, self.store.page(&page.id)?));
            }
            let read = at_once(&kept, |(page, kept)| match kept {
                Some(data) => Ok(data.clone()),
                None => wire.client.object(ObjectKind::Page, page),
            });
            for (page, data) in group.iter().zip(read) {
                pages.push((page.id, data?));
            }
        }
        for (_, data) in &pages {
            read_page(data, &mut files)?;
        }
        self.store.keep_pages(&pages)?;
        Ok(files)
    }

    fn local_files(&mut self) -> Result<HashMap<String, Local>> {
        let known = self.store.known_hashes()?;
        let mut files = HashMap::new();
        let mut fresh = Vec::new();
        for entry in self.wire.noter.vault.files()? {
            if self.wire.noter.vault.resolve(&entry.path).is_err() {
                self.skipped.insert(entry.path, SkipReason::NameNotAllowed);
                continue;
            }
            if !entry.downloaded {
                files.insert(entry.path, Local::Unknown);
                continue;
            }
            if let Some((modified, size, hash)) = known.get(&entry.path)
                && (*modified, *size) == (entry.modified_ms, entry.size)
            {
                files.insert(entry.path, Local::File(*hash));
                continue;
            }
            let found = match hash_file(&self.wire.noter.vault, &entry.path) {
                Ok(hash) => {
                    if now_ms() - entry.modified_ms > SETTLED_MS {
                        fresh.push((entry.path.clone(), entry.modified_ms, entry.size, hash));
                    }
                    Local::File(hash)
                }
                // Deleted since it was listed, or its content went back to another sync service.
                Err(NoterError::NotFound { .. } | NoterError::NotDownloaded { .. }) => Local::Unknown,
                Err(_) => {
                    self.skipped.insert(entry.path.clone(), SkipReason::CannotRead);
                    Local::Unknown
                }
            };
            files.insert(entry.path, found);
        }
        self.store.keep_hashes(&fresh)?;
        Ok(files)
    }

    fn agree(&mut self, paths: &[String], remote: &Files, bases: &HashMap<String, Hash>) -> Result<()> {
        let mut agreed = Vec::new();
        for path in paths {
            match remote.get(path) {
                None => agreed.push((path.clone(), None)),
                Some(entry) if bases.get(path) == Some(&entry.hash) => {}
                Some(entry) => {
                    let text = if is_note(path) { self.wire.noter.vault.read(path).ok() } else { None };
                    // Changed since it was compared: the next round looks again.
                    if text.as_ref().is_none_or(|text| noter_sync_protocol::sha256(text.as_bytes()) == entry.hash) {
                        agreed.push((path.clone(), Some(Base { hash: entry.hash, text })));
                    }
                }
            }
        }
        self.store.agree(&agreed)
    }

    fn receive(&mut self, paths: Vec<String>, remote: &Files, local: &HashMap<String, Local>) -> Result<()> {
        let here = |path: &String| match local.get(path) {
            Some(Local::File(hash)) => Some(*hash),
            _ => None,
        };
        let (mut arriving, leaving): (Vec<String>, Vec<String>) =
            paths.into_iter().partition(|path| remote.contains_key(path));
        for path in leaving {
            let Some(hash) = here(&path) else { continue };
            let renamed =
                arriving.iter().position(|to| here(to).is_none() && remote.get(to).is_some_and(|e| e.hash == hash));
            let result = match renamed {
                Some(at) => {
                    let to = arriving.remove(at);
                    let text = self.store.base_text(&path)?;
                    let result = self.wire.noter.receive_rename(&path, &to, hash);
                    if matches!(result, Ok(true)) {
                        self.report.changed.push(to.clone());
                        self.store.agree(&[(to, Some(Base { hash, text }))])?;
                    }
                    result
                }
                None => self.wire.noter.receive_deletion(&path, hash),
            };
            if self.done(&path, result)? {
                self.store.agree(&[(path, None)])?;
            }
        }
        let wire = self.wire;
        for group in arriving.chunks(PARALLEL) {
            let entries: Vec<&FileEntry> = group.iter().filter_map(|path| remote.get(path)).collect();
            let contents = at_once(&entries, |entry| wire.download(entry));
            let mut agreed = Vec::new();
            for (entry, content) in entries.into_iter().zip(contents) {
                let content = match content {
                    Ok(content) => content,
                    Err(error) => {
                        self.done(&entry.path, Err(error))?;
                        continue;
                    }
                };
                let base = base_of(entry.hash, &content);
                let result = self.wire.noter.receive_file(&entry.path, here(&entry.path), content);
                if self.done(&entry.path, result)? {
                    agreed.push((entry.path.clone(), Some(base)));
                }
            }
            self.store.agree(&agreed)?;
        }
        Ok(())
    }

    /// Notes whether the folder changed. A problem with one file must not stop the others.
    fn done(&mut self, path: &str, result: Result<bool>) -> Result<bool> {
        let reason = match result {
            Ok(true) => {
                self.report.changed.push(path.to_owned());
                return Ok(true);
            }
            Ok(false) => SkipReason::Changing,
            Err(NoterError::InvalidPath { .. }) => SkipReason::NameNotAllowed,
            Err(NoterError::AlreadyExists { .. }) => SkipReason::NameTaken,
            Err(NoterError::NotFound { .. } | NoterError::NotDownloaded { .. } | NoterError::Io { .. }) => {
                SkipReason::CannotWrite
            }
            Err(NoterError::Sync { problem: SyncProblem::Damaged { .. } }) => SkipReason::Damaged,
            Err(error) => return Err(error),
        };
        self.skipped.insert(path.to_owned(), reason);
        Ok(false)
    }

    fn merge(&mut self, path: &str, remote: &Files, send: &mut Vec<String>, waiting: &mut Vec<Waiting>) -> Result<()> {
        let Some(entry) = remote.get(path) else { return Ok(()) };
        let content = match self.wire.download(entry) {
            Ok(content) => content,
            Err(error) => return self.done(path, Err(error)).map(drop),
        };
        let theirs = base_of(entry.hash, &content);
        let base = self.store.base_text(path)?;
        match self.wire.noter.merge_file(path, base.as_deref(), &content) {
            Ok(Merged::Clean) => {
                self.report.changed.push(path.to_owned());
                // From now on the version here is an edit of the one on the server.
                self.store.agree(&[(path.to_owned(), Some(theirs))])?;
                send.push(path.to_owned());
            }
            Ok(Merged::Conflict) => waiting.push(Waiting { path: path.to_owned(), theirs }),
            Ok(Merged::NotText) => match self.wire.noter.keep_copy(path, entry.hash, content) {
                Ok(copy) => {
                    self.report.changed.push(copy.clone());
                    self.store.agree(&[(path.to_owned(), Some(theirs))])?;
                    send.extend([path.to_owned(), copy]);
                }
                Err(error) => return self.done(path, Err(error)).map(drop),
            },
            Err(error) => return self.done(path, Err(error)).map(drop),
        }
        Ok(())
    }

    fn send(&mut self, paths: &[String], remote: Files) -> Result<Round> {
        let (wire, mut files) = (self.wire, remote.clone());
        let mut agreed = Vec::new();
        for group in paths.chunks(PARALLEL) {
            let read = at_once(group, |path| wire.upload(path, remote.get(path)));
            for (path, result) in group.iter().zip(read) {
                match result {
                    Ok(Some((entry, text))) => {
                        agreed.push((path.clone(), Some(Base { hash: entry.hash, text })));
                        files.insert(path.clone(), entry);
                    }
                    Ok(None) => {
                        self.skipped.insert(path.clone(), SkipReason::Changing);
                    }
                    Err(NoterError::NotFound { .. }) => {
                        agreed.push((path.clone(), None));
                        files.remove(path);
                    }
                    Err(NoterError::Io { .. } | NoterError::NotDownloaded { .. } | NoterError::InvalidPath { .. }) => {
                        self.skipped.insert(path.clone(), SkipReason::CannotRead);
                    }
                    Err(error) => return Err(error),
                }
            }
        }
        if files == remote {
            self.store.agree(&agreed)?;
            self.clean(&files)?;
            return Ok(Round::Synced);
        }

        let pages = write_pages(&files)?;
        let had: HashSet<ObjectId> =
            self.wire.client.head.iter().flat_map(|head| &head.pages).map(|page| page.id).collect();
        let mut refs = Vec::new();
        for group in pages.chunks(PARALLEL) {
            for page in at_once(group, |page| wire.put_page(page, &had)) {
                refs.push(page?);
            }
        }
        let kept: Vec<_> = refs.iter().map(|page| page.id).zip(pages).collect();
        let client = self.wire.client;
        let (head, sealed) = write_head(&client.ring, &client.me, client.head.as_ref(), refs, now_ms())?;
        match client.server.put_head(client.ring.vault, client.ring.epoch(), head.seq, &sealed) {
            Ok(()) => {}
            Err(ServerError::Refused(ErrorCode::Overtaken)) => return Ok(Round::Overtaken),
            Err(error) => return Err(error.into()),
        }
        self.store.set_last_head(&head)?;
        self.store.agree(&agreed)?;
        self.store.keep_pages(&kept)?;
        self.report.sent = agreed.len() as u32;
        Ok(Round::Synced)
    }

    /// Once a day, removes what no file uses any more. The server keeps everything used within a week, so an upload
    /// that is still going on loses nothing.
    fn clean(&mut self, files: &Files) -> Result<()> {
        let now = now_ms();
        let Some(head) = self.wire.client.head.as_ref().filter(|_| self.skipped.is_empty()) else { return Ok(()) };
        if (0..CLEAN_EVERY_MS).contains(&(now - self.store.last_cleaning_ms()?)) {
            return Ok(());
        }
        let used: HashSet<ObjectId> =
            files.values().flat_map(|entry| &entry.chunks).chain(&head.pages).map(|object| object.id).collect();
        let (server, vault) = (&self.wire.client.server, self.wire.client.ring.vault);
        let mut unused = server.idle_objects(vault)?;
        unused.retain(|id| !used.contains(id));
        for group in unused.chunks(1000) {
            match server.delete_objects(vault, head.seq, group) {
                Ok(()) => {}
                // Somebody changed the notes. Tomorrow is early enough.
                Err(ServerError::Refused(ErrorCode::Overtaken)) => return Ok(()),
                Err(error) => return Err(error.into()),
            }
        }
        self.store.set_last_cleaning_ms(now)
    }
}
