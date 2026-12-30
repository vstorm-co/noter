//! Vaults on disk: facts in SQLite, objects as files. The database decides what exists; a file without a row is only
//! left over from a crash and is overwritten when it comes again.

use std::{
    fs,
    io::Write,
    path::{Path, PathBuf},
    sync::{Mutex, MutexGuard, PoisonError},
    time::{SystemTime, UNIX_EPOCH},
};

use noter_sync_protocol::{
    Blob, ErrorCode, Hash, KeyRecord, MAX_MEMBERS, ObjectId, PairingId, PairingToken, PublicKey, SignedRecord, VaultId,
    VaultState, sha256,
};
use rusqlite::{Connection, OptionalExtension, Transaction, TransactionBehavior, params};

const PAIRING_MS: i64 = 10 * 60 * 1000;
/// Objects used within this time are never deleted: a device may be in the middle of a sync that needs them.
const KEEP_MS: i64 = 7 * 24 * 60 * 60 * 1000;

/// A refusal has a code for the client. A failure of the disk or the database is only logged.
#[derive(Debug)]
pub enum Failure {
    Refused(ErrorCode),
    Broken(String),
}

pub type Outcome<T> = Result<T, Failure>;

impl From<ErrorCode> for Failure {
    fn from(code: ErrorCode) -> Self {
        Self::Refused(code)
    }
}

impl From<rusqlite::Error> for Failure {
    fn from(error: rusqlite::Error) -> Self {
        Self::Broken(format!("database: {error}"))
    }
}

impl From<std::io::Error> for Failure {
    fn from(error: std::io::Error) -> Self {
        Self::Broken(format!("disk: {error}"))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mail {
    Request,
    Response,
}

pub struct Store {
    folder: PathBuf,
    quota: u64,
    db: Mutex<Connection>,
}

pub fn now_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |since| since.as_millis() as i64)
}

fn to_json(record: &SignedRecord) -> Outcome<String> {
    serde_json::to_string(record).map_err(|error| Failure::Broken(error.to_string()))
}

/// The public part of a record. Devices check much more; this is what the server itself relies on.
fn read_record(signed: &SignedRecord, vault: &VaultId, epoch: u32) -> Outcome<KeyRecord> {
    let record: KeyRecord = serde_json::from_slice(&signed.record.0).map_err(|_| ErrorCode::BadRequest)?;
    if record.vault != *vault || record.members.is_empty() || record.members.len() > MAX_MEMBERS {
        return Err(ErrorCode::BadRequest.into());
    }
    if record.epoch != epoch {
        return Err(ErrorCode::Overtaken.into());
    }
    Ok(record)
}

fn set_members(tx: &Transaction<'_>, record: &KeyRecord) -> Outcome<()> {
    tx.execute("DELETE FROM members WHERE vault = ?1", [record.vault.0.as_slice()])?;
    for member in &record.members {
        tx.execute("INSERT INTO members VALUES (?1, ?2)", [record.vault.0.as_slice(), &member.keys.auth.0])?;
    }
    Ok(())
}

impl Store {
    pub fn open(folder: &Path, quota: u64) -> Outcome<Self> {
        fs::create_dir_all(folder.join("objects"))?;
        let db = Connection::open(folder.join("vaults.db"))?;
        db.pragma_update(None, "journal_mode", "WAL")?;
        db.pragma_update(None, "synchronous", "FULL")?;
        db.pragma_update(None, "foreign_keys", true)?;
        db.busy_timeout(std::time::Duration::from_secs(10))?;
        db.execute_batch(
            "CREATE TABLE IF NOT EXISTS vaults(id BLOB PRIMARY KEY, epoch INTEGER NOT NULL, seq INTEGER NOT NULL,
                 head BLOB, used INTEGER NOT NULL);
             CREATE TABLE IF NOT EXISTS records(vault BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
                 epoch INTEGER NOT NULL, record TEXT NOT NULL, PRIMARY KEY(vault, epoch));
             CREATE TABLE IF NOT EXISTS members(vault BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
                 auth BLOB NOT NULL, PRIMARY KEY(vault, auth));
             CREATE INDEX IF NOT EXISTS members_auth ON members(auth);
             CREATE TABLE IF NOT EXISTS objects(vault BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE,
                 id BLOB NOT NULL, size INTEGER NOT NULL, used_ms INTEGER NOT NULL, PRIMARY KEY(vault, id));
             CREATE TABLE IF NOT EXISTS pairings(id BLOB PRIMARY KEY,
                 vault BLOB NOT NULL REFERENCES vaults(id) ON DELETE CASCADE, token BLOB NOT NULL,
                 expires_ms INTEGER NOT NULL, request BLOB, response BLOB);",
        )?;
        Ok(Self { folder: folder.to_owned(), quota, db: Mutex::new(db) })
    }

    fn db(&self) -> MutexGuard<'_, Connection> {
        self.db.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn object_file(&self, vault: &VaultId, id: &ObjectId) -> PathBuf {
        let name = id.to_string();
        self.folder.join("objects").join(vault.to_string()).join(&name[..2]).join(name)
    }

    pub fn require_member(&self, vault: &VaultId, auth: &PublicKey) -> Outcome<()> {
        let db = self.db();
        let known = db.query_row("SELECT 1 FROM vaults WHERE id = ?1", [vault.0.as_slice()], |_| Ok(())).optional()?;
        known.ok_or(ErrorCode::VaultMissing)?;
        let member =
            db.query_row("SELECT 1 FROM members WHERE vault = ?1 AND auth = ?2", [vault.0.as_slice(), &auth.0], |_| {
                Ok(())
            })
            .optional()?;
        Ok(member.ok_or(ErrorCode::NotMember)?)
    }

    pub fn vaults_of(&self, auth: &PublicKey) -> Outcome<Vec<VaultId>> {
        let db = self.db();
        let mut query = db.prepare("SELECT vault FROM members WHERE auth = ?1 ORDER BY vault")?;
        let rows = query.query_map([auth.0.as_slice()], |r| Ok(VaultId(r.get(0)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// `auth` signed the request and has to be in the record. The same request twice succeeds twice.
    pub fn create_vault(&self, auth: &PublicKey, vault: &VaultId, signed: &SignedRecord) -> Outcome<()> {
        let record = read_record(signed, vault, 1)?;
        if !record.members.iter().any(|member| member.keys.auth == *auth) {
            return Err(ErrorCode::BadRequest.into());
        }
        let text = to_json(signed)?;
        let mut db = self.db();
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let first =
            tx.query_row("SELECT record FROM records WHERE vault = ?1 AND epoch = 1", [vault.0.as_slice()], |r| {
                r.get::<_, String>(0)
            });
        if let Some(first) = first.optional()? {
            return if first == text { Ok(()) } else { Err(ErrorCode::Overtaken.into()) };
        }
        tx.execute("INSERT INTO vaults VALUES (?1, 1, 0, NULL, 0)", [vault.0.as_slice()])?;
        tx.execute("INSERT INTO records VALUES (?1, 1, ?2)", params![vault.0.as_slice(), text])?;
        set_members(&tx, &record)?;
        Ok(tx.commit()?)
    }

    pub fn state(&self, vault: &VaultId, after: u32) -> Outcome<VaultState> {
        let mut db = self.db();
        // One view of the vault, although another process could write.
        let tx = db.transaction()?;
        let (epoch, seq, head): (u32, i64, Option<Vec<u8>>) =
            tx.query_row("SELECT epoch, seq, head FROM vaults WHERE id = ?1", [vault.0.as_slice()], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?))
            })?;
        let mut query = tx.prepare("SELECT record FROM records WHERE vault = ?1 AND epoch > ?2 ORDER BY epoch")?;
        let texts = query.query_map(params![vault.0.as_slice(), after], |r| r.get::<_, String>(0))?;
        let mut records = Vec::new();
        for text in texts {
            records.push(serde_json::from_str(&text?).map_err(|error| Failure::Broken(error.to_string()))?);
        }
        Ok(VaultState { epoch, seq: seq as u64, head: head.map(Blob), records })
    }

    pub fn append_record(&self, vault: &VaultId, seq: u64, signed: &SignedRecord) -> Outcome<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let epoch: u32 = tx.query_row("SELECT epoch FROM vaults WHERE id = ?1", [vault.0.as_slice()], |r| r.get(0))?;
        let record = read_record(signed, vault, epoch + 1)?;
        let moved = tx.execute(
            "UPDATE vaults SET epoch = epoch + 1 WHERE id = ?1 AND epoch = ?2 AND seq = ?3",
            params![vault.0.as_slice(), epoch, seq as i64],
        )?;
        if moved != 1 {
            return Err(ErrorCode::Overtaken.into());
        }
        tx.execute(
            "INSERT INTO records VALUES (?1, ?2, ?3)",
            params![vault.0.as_slice(), epoch + 1, to_json(signed)?],
        )?;
        set_members(&tx, &record)?;
        Ok(tx.commit()?)
    }

    /// Compare and swap: only one of two devices that write the same number succeeds.
    pub fn put_head(&self, vault: &VaultId, epoch: u32, seq: u64, head: &Blob) -> Outcome<()> {
        let before = seq.checked_sub(1).ok_or(ErrorCode::BadRequest)?;
        let moved = self.db().execute(
            "UPDATE vaults SET seq = ?3, head = ?4 WHERE id = ?1 AND epoch = ?2 AND seq = ?5",
            params![vault.0.as_slice(), epoch, seq as i64, head.0, before as i64],
        )?;
        if moved == 1 { Ok(()) } else { Err(ErrorCode::Overtaken.into()) }
    }

    pub fn missing(&self, vault: &VaultId, ids: &[ObjectId]) -> Outcome<Vec<ObjectId>> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let mut missing = Vec::new();
        for id in ids {
            let found = tx.execute(
                "UPDATE objects SET used_ms = ?3 WHERE vault = ?1 AND id = ?2",
                params![vault.0.as_slice(), id.0.as_slice(), now_ms()],
            )?;
            if found == 0 {
                missing.push(*id);
            }
        }
        tx.commit()?;
        Ok(missing)
    }

    /// Objects never change: the first upload of an id stays.
    pub fn put_object(&self, vault: &VaultId, id: &ObjectId, sealed: &[u8]) -> Outcome<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let key = params![vault.0.as_slice(), id.0.as_slice(), now_ms()];
        if tx.execute("UPDATE objects SET used_ms = ?3 WHERE vault = ?1 AND id = ?2", key)? == 1 {
            return Ok(tx.commit()?);
        }
        let size = sealed.len() as i64;
        let room = tx.execute(
            "UPDATE vaults SET used = used + ?2 WHERE id = ?1 AND used + ?2 <= ?3",
            params![vault.0.as_slice(), size, self.quota as i64],
        )?;
        if room != 1 {
            return Err(ErrorCode::Full.into());
        }
        let file = self.object_file(vault, id);
        let folder = file.parent().ok_or_else(|| Failure::Broken("an object without a folder".to_owned()))?;
        fs::create_dir_all(folder)?;
        let mut incoming = tempfile::NamedTempFile::new_in(folder)?;
        incoming.write_all(sealed)?;
        incoming.as_file().sync_all()?;
        incoming.persist(&file).map_err(|error| error.error)?;
        // The name has to survive a power cut before the database says that the object is there.
        #[cfg(unix)]
        fs::File::open(folder)?.sync_all()?;
        tx.execute(
            "INSERT INTO objects VALUES (?1, ?2, ?3, ?4)",
            params![vault.0.as_slice(), id.0.as_slice(), size, now_ms()],
        )?;
        Ok(tx.commit()?)
    }

    pub fn get_object(&self, vault: &VaultId, id: &ObjectId) -> Outcome<Vec<u8>> {
        match fs::read(self.object_file(vault, id)) {
            Ok(sealed) => Ok(sealed),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Err(ErrorCode::ObjectMissing.into()),
            Err(error) => Err(error.into()),
        }
    }

    pub fn idle(&self, vault: &VaultId) -> Outcome<Vec<ObjectId>> {
        let db = self.db();
        let mut query = db.prepare("SELECT id FROM objects WHERE vault = ?1 AND used_ms < ?2")?;
        let rows = query.query_map(params![vault.0.as_slice(), now_ms() - KEEP_MS], |r| Ok(ObjectId(r.get(0)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn delete_objects(&self, vault: &VaultId, seq: u64, ids: &[ObjectId]) -> Outcome<()> {
        let mut gone = Vec::new();
        let mut db = self.db();
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let now: i64 = tx.query_row("SELECT seq FROM vaults WHERE id = ?1", [vault.0.as_slice()], |r| r.get(0))?;
        if now as u64 != seq {
            return Err(ErrorCode::Overtaken.into());
        }
        for id in ids {
            let size: Option<i64> = tx
                .query_row(
                    "DELETE FROM objects WHERE vault = ?1 AND id = ?2 AND used_ms < ?3 RETURNING size",
                    params![vault.0.as_slice(), id.0.as_slice(), now_ms() - KEEP_MS],
                    |r| r.get(0),
                )
                .optional()?;
            if let Some(size) = size {
                tx.execute("UPDATE vaults SET used = used - ?2 WHERE id = ?1", params![vault.0.as_slice(), size])?;
                gone.push(self.object_file(vault, id));
            }
        }
        tx.commit()?;
        // Still under the lock, so that nobody uploads one of them again in between.
        for file in gone {
            remove(fs::remove_file(file))?;
        }
        Ok(())
    }

    pub fn delete_vault(&self, vault: &VaultId) -> Outcome<()> {
        let db = self.db();
        db.execute("DELETE FROM vaults WHERE id = ?1", [vault.0.as_slice()])?;
        remove(fs::remove_dir_all(self.folder.join("objects").join(vault.to_string())))
    }

    pub fn open_pairing(&self, vault: &VaultId, id: &PairingId, token: &Hash) -> Outcome<i64> {
        let (now, db) = (now_ms(), self.db());
        // One open pairing for a vault: a new code makes the one before it useless.
        db.execute("DELETE FROM pairings WHERE expires_ms < ?1 OR vault = ?2", params![now, vault.0.as_slice()])?;
        db.execute(
            "INSERT INTO pairings VALUES (?1, ?2, ?3, ?4, NULL, NULL)",
            params![id.0.as_slice(), vault.0.as_slice(), token.0.as_slice(), now + PAIRING_MS],
        )?;
        Ok(now + PAIRING_MS)
    }

    fn mail(db: &Connection, id: &PairingId, token: &PairingToken, side: Mail) -> Outcome<Option<Vec<u8>>> {
        let sql = "SELECT token, expires_ms, CASE WHEN ?2 THEN request ELSE response END FROM pairings WHERE id = ?1";
        let row: Option<([u8; 32], i64, Option<Vec<u8>>)> = db
            .query_row(sql, params![id.0.as_slice(), side == Mail::Request], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .optional()?;
        let (known, expires, message) = row.ok_or(ErrorCode::PairingMissing)?;
        // Hashes of 256 random bits: how long the comparison takes tells nothing that helps to find the token.
        if known != sha256(&token.0).0 || expires < now_ms() {
            return Err(ErrorCode::PairingMissing.into());
        }
        Ok(message)
    }

    pub fn get_mail(&self, id: &PairingId, token: &PairingToken, side: Mail) -> Outcome<Vec<u8>> {
        Ok(Self::mail(&self.db(), id, token, side)?.ok_or(ErrorCode::PairingWaiting)?)
    }

    pub fn put_mail(&self, id: &PairingId, token: &PairingToken, side: Mail, message: &[u8]) -> Outcome<()> {
        let db = self.db();
        if let Some(found) = Self::mail(&db, id, token, side)? {
            return if found == message { Ok(()) } else { Err(ErrorCode::PairingUsed.into()) };
        }
        let sql = match side {
            Mail::Request => "UPDATE pairings SET request = ?2 WHERE id = ?1",
            Mail::Response => "UPDATE pairings SET response = ?2 WHERE id = ?1",
        };
        db.execute(sql, params![id.0.as_slice(), message])?;
        Ok(())
    }
}

fn remove(result: std::io::Result<()>) -> Outcome<()> {
    match result {
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(error.into()),
        _ => Ok(()),
    }
}

#[cfg(test)]
mod tests {
    use noter_sync_protocol::{Member, MemberId, MemberKeys, MemberKind, SignatureBytes};

    use super::*;

    const VAULT: VaultId = VaultId([1; 16]);

    fn record(epoch: u32, auths: &[u8]) -> SignedRecord {
        let member = |auth: &u8| Member {
            kind: MemberKind::Device,
            keys: MemberKeys { sign: PublicKey([0; 32]), auth: PublicKey([*auth; 32]), kem: PublicKey([0; 32]) },
            added_ms: 0,
            name: Blob(vec![]),
            wrapped_key: Blob(vec![]),
        };
        let record = KeyRecord {
            version: 1,
            vault: VAULT,
            epoch,
            previous: None,
            head: None,
            made_ms: 0,
            author: MemberId([0; 16]),
            members: auths.iter().map(member).collect(),
            older_key: None,
        };
        SignedRecord {
            record: Blob(serde_json::to_vec(&record).unwrap()),
            signature: SignatureBytes([0; 64]),
            recovery_signature: None,
        }
    }

    fn store(quota: u64) -> (tempfile::TempDir, Store) {
        let folder = tempfile::tempdir().unwrap();
        let store = Store::open(folder.path(), quota).unwrap();
        store.create_vault(&PublicKey([1; 32]), &VAULT, &record(1, &[1])).unwrap();
        (folder, store)
    }

    fn refused<T: std::fmt::Debug>(result: Outcome<T>) -> ErrorCode {
        match result {
            Err(Failure::Refused(code)) => code,
            other => panic!("expected a refusal, got {other:?}"),
        }
    }

    #[test]
    fn of_two_heads_with_one_number_one_wins() {
        let (_folder, store) = store(1000);
        let results: Vec<_> = std::thread::scope(|scope| {
            let running: Vec<_> = (0..8)
                .map(|n| {
                    scope.spawn({
                        let store = &store;
                        move || store.put_head(&VAULT, 1, 1, &Blob(vec![n]))
                    })
                })
                .collect();
            running.into_iter().map(|one| one.join().unwrap()).collect()
        });
        assert_eq!(results.iter().filter(|result| result.is_ok()).count(), 1);
        assert_eq!(store.state(&VAULT, 0).unwrap().seq, 1);
        assert_eq!(refused(store.put_head(&VAULT, 1, 3, &Blob(vec![]))), ErrorCode::Overtaken);
        assert_eq!(refused(store.put_head(&VAULT, 2, 2, &Blob(vec![]))), ErrorCode::Overtaken);
    }

    #[test]
    fn a_new_record_changes_who_may_ask() {
        let (_folder, store) = store(1000);
        assert_eq!(refused(store.require_member(&VAULT, &PublicKey([2; 32]))), ErrorCode::NotMember);
        assert_eq!(refused(store.append_record(&VAULT, 7, &record(2, &[2]))), ErrorCode::Overtaken);
        assert_eq!(refused(store.append_record(&VAULT, 0, &record(3, &[2]))), ErrorCode::Overtaken);
        store.append_record(&VAULT, 0, &record(2, &[2])).unwrap();
        store.require_member(&VAULT, &PublicKey([2; 32])).unwrap();
        assert_eq!(refused(store.require_member(&VAULT, &PublicKey([1; 32]))), ErrorCode::NotMember);
        assert_eq!(refused(store.require_member(&VaultId([9; 16]), &PublicKey([1; 32]))), ErrorCode::VaultMissing);
        assert_eq!(store.vaults_of(&PublicKey([2; 32])).unwrap(), [VAULT]);
        assert_eq!(store.state(&VAULT, 1).unwrap().records.len(), 1);
        // A key that is not in the first record, and a vault that exists.
        assert_eq!(refused(store.create_vault(&PublicKey([5; 32]), &VAULT, &record(1, &[1]))), ErrorCode::BadRequest);
        assert_eq!(refused(store.create_vault(&PublicKey([5; 32]), &VAULT, &record(1, &[5]))), ErrorCode::Overtaken);
    }

    #[test]
    fn objects_count_once_and_stop_at_the_quota() {
        let (_folder, store) = store(10);
        let (a, b) = (ObjectId([1; 32]), ObjectId([2; 32]));
        store.put_object(&VAULT, &a, b"123456").unwrap();
        store.put_object(&VAULT, &a, b"other!").unwrap();
        assert_eq!(store.get_object(&VAULT, &a).unwrap(), b"123456");
        assert_eq!(refused(store.put_object(&VAULT, &b, b"123456")), ErrorCode::Full);
        assert_eq!(refused(store.get_object(&VAULT, &b)), ErrorCode::ObjectMissing);
        assert_eq!(store.missing(&VAULT, &[a, b]).unwrap(), [b]);
        store.put_object(&VAULT, &b, b"1234").unwrap();
    }

    #[test]
    fn only_objects_idle_for_a_week_are_deleted_and_free_room() {
        let (_folder, store) = store(10);
        let (a, b) = (ObjectId([1; 32]), ObjectId([2; 32]));
        store.put_object(&VAULT, &a, b"12345").unwrap();
        store.put_object(&VAULT, &b, b"12345").unwrap();
        assert!(store.idle(&VAULT).unwrap().is_empty());
        store.delete_objects(&VAULT, 0, &[a, b]).unwrap();
        store.db().execute("UPDATE objects SET used_ms = 0", []).unwrap();
        // Asking about an object means that somebody is about to use it.
        store.missing(&VAULT, &[b]).unwrap();
        assert_eq!(store.idle(&VAULT).unwrap(), [a]);
        assert_eq!(refused(store.delete_objects(&VAULT, 1, &[a, b])), ErrorCode::Overtaken);
        store.delete_objects(&VAULT, 0, &[a, b]).unwrap();
        assert!(store.get_object(&VAULT, &a).is_err());
        assert_eq!(store.get_object(&VAULT, &b).unwrap(), b"12345");
        store.put_object(&VAULT, &a, b"54321").unwrap();
    }

    #[test]
    fn a_mailbox_side_is_written_once_and_expires() {
        let (_folder, store) = store(10);
        let (id, token) = (PairingId([1; 16]), PairingToken([7; 32]));
        store.open_pairing(&VAULT, &id, &sha256(&token.0)).unwrap();
        assert_eq!(refused(store.get_mail(&id, &token, Mail::Request)), ErrorCode::PairingWaiting);
        assert_eq!(refused(store.get_mail(&id, &PairingToken([8; 32]), Mail::Request)), ErrorCode::PairingMissing);
        store.put_mail(&id, &token, Mail::Request, b"a").unwrap();
        store.put_mail(&id, &token, Mail::Request, b"a").unwrap();
        assert_eq!(refused(store.put_mail(&id, &token, Mail::Request, b"b")), ErrorCode::PairingUsed);
        assert_eq!(store.get_mail(&id, &token, Mail::Request).unwrap(), b"a");
        store.db().execute("UPDATE pairings SET expires_ms = 0", []).unwrap();
        assert_eq!(refused(store.get_mail(&id, &token, Mail::Request)), ErrorCode::PairingMissing);
        // A new code closes the one before.
        store.open_pairing(&VAULT, &PairingId([2; 16]), &sha256(&token.0)).unwrap();
        store.open_pairing(&VAULT, &PairingId([3; 16]), &sha256(&token.0)).unwrap();
        assert_eq!(refused(store.get_mail(&PairingId([2; 16]), &token, Mail::Request)), ErrorCode::PairingMissing);
    }

    #[test]
    fn a_deleted_vault_leaves_nothing() {
        let (folder, store) = store(10);
        store.put_object(&VAULT, &ObjectId([1; 32]), b"1").unwrap();
        store.delete_vault(&VAULT).unwrap();
        assert_eq!(refused(store.require_member(&VAULT, &PublicKey([1; 32]))), ErrorCode::VaultMissing);
        assert_eq!(fs::read_dir(folder.path().join("objects")).unwrap().count(), 0);
        store.create_vault(&PublicKey([1; 32]), &VAULT, &record(1, &[1])).unwrap();
        store.put_object(&VAULT, &ObjectId([1; 32]), b"1234567890").unwrap();
    }
}
