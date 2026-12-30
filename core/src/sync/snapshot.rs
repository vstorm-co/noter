//! What the notes looked like after one sync: a signed head, and pages that list the files.

use std::collections::BTreeMap;

use noter_sync_protocol::{
    Blob, Hash, HeadPin, MemberId, MemberKind, ObjectId, SignatureBytes, VaultId, context, sha256, sign, verify,
};
use serde::{Deserialize, Serialize};

use super::{
    crypto::{Identity, open, pad, seal, unpad},
    keyring::{Keyring, VERSION},
    problem::SyncProblem,
};

type Outcome<T> = Result<T, SyncProblem>;

const HEAD: &str = "noter-sync/1/head";
const HEAD_HEADER: usize = 5;

/// An object and the epoch whose key seals it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct ObjectRef {
    #[serde(rename = "e")]
    pub epoch: u32,
    #[serde(rename = "i")]
    pub id: ObjectId,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileEntry {
    pub path: String,
    pub size: u64,
    /// SHA-256 of the whole file.
    pub hash: Hash,
    pub chunks: Vec<ObjectRef>,
}

pub type Files = BTreeMap<String, FileEntry>;

/// The newest head written by one device, as far as the writer of a later head knew.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Seen {
    pub device: MemberId,
    pub seq: u64,
    pub hash: Hash,
    pub at_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct HeadBody {
    version: u32,
    vault: VaultId,
    epoch: u32,
    seq: u64,
    previous: Option<Hash>,
    author: MemberId,
    made_ms: i64,
    /// Heads before this one, the newest of each device.
    seen: Vec<Seen>,
    pages: Vec<ObjectRef>,
}

#[derive(Serialize, Deserialize)]
struct SignedHead {
    body: Blob,
    signature: SignatureBytes,
}

/// The newest head a device knows. A later head has to come from it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Head {
    pub seq: u64,
    pub hash: Hash,
    /// The newest head of each device, with this one.
    pub seen: Vec<Seen>,
    pub pages: Vec<ObjectRef>,
}

impl Head {
    pub fn pin(&self) -> HeadPin {
        HeadPin { seq: self.seq, hash: self.hash }
    }

    /// Whether whoever wrote this head knew everything that `known` had. A server that hides or splits changes cannot
    /// make a head for which this holds.
    fn continues(&self, known: &Head) -> bool {
        let covers = |old: &Seen| {
            let new = self.seen.iter().find(|seen| seen.device == old.device);
            new.is_some_and(|new| new.seq > old.seq || (new.seq == old.seq && new.hash == old.hash))
        };
        (self.seq > known.seq || (self.seq == known.seq && self.hash == known.hash)) && known.seen.iter().all(covers)
    }
}

fn damaged() -> SyncProblem {
    SyncProblem::Damaged { what: "the newest snapshot".to_owned() }
}

fn head_context(vault: &VaultId, epoch: u32, seq: u64) -> Vec<u8> {
    context(HEAD, &[&vault.0, &epoch.to_be_bytes(), &seq.to_be_bytes()])
}

/// A head after `previous`, signed by `me` and sealed: `version, epoch, nonce, ciphertext`.
pub fn write_head(
    ring: &Keyring,
    me: &Identity,
    previous: Option<&Head>,
    pages: Vec<ObjectRef>,
    now_ms: i64,
) -> Outcome<(Head, Blob)> {
    let (epoch, seq) = (ring.epoch(), previous.map_or(0, |head| head.seq) + 1);
    let body = HeadBody {
        version: VERSION,
        vault: ring.vault,
        epoch,
        seq,
        previous: previous.map(|head| head.hash),
        author: me.id(),
        made_ms: now_ms,
        seen: previous.map_or_else(Vec::new, |head| head.seen.clone()),
        pages,
    };
    let bytes = serde_json::to_vec(&body).map_err(|_| damaged())?;
    let head = known(&bytes, body);
    let signed = SignedHead { signature: sign(&me.sign, HEAD, &bytes), body: Blob(bytes) };
    let plain = pad(&serde_json::to_vec(&signed).map_err(|_| damaged())?, 4096);
    let mut sealed = vec![VERSION as u8];
    sealed.extend(epoch.to_be_bytes());
    sealed.extend(seal(&ring.current_keys()?.head, &head_context(&ring.vault, epoch, seq), &plain)?);
    Ok((head, Blob(sealed)))
}

fn known(bytes: &[u8], body: HeadBody) -> Head {
    let hash = sha256(&context(HEAD, &[bytes]));
    let mut seen = body.seen;
    seen.retain(|seen| seen.device != body.author);
    seen.push(Seen { device: body.author, seq: body.seq, hash, at_ms: body.made_ms });
    Head { seq: body.seq, hash, seen, pages: body.pages }
}

/// Opens the head that the server says is the newest and checks that it may be. `last` is the newest one this device
/// has seen.
pub fn read_head(ring: &Keyring, seq: u64, sealed: Option<&Blob>, last: Option<&Head>) -> Outcome<Option<Head>> {
    let Some(sealed) = sealed else {
        // Members and this device remember heads, so "there is none" is not believable once there was one.
        let had_one = last.is_some() || ring.record(ring.epoch()).is_some_and(|record| record.head.is_some());
        return if had_one || seq != 0 { Err(SyncProblem::RolledBack) } else { Ok(None) };
    };
    let (header, rest) = sealed.0.split_first_chunk::<HEAD_HEADER>().ok_or_else(damaged)?;
    if u32::from(header[0]) > VERSION {
        return Err(SyncProblem::NewerFormat);
    }
    let epoch = u32::from_be_bytes([header[1], header[2], header[3], header[4]]);
    let keys = ring.keys(epoch).ok_or_else(damaged)?;
    let plain = open(&keys.head, &head_context(&ring.vault, epoch, seq), rest).ok_or_else(damaged)?;
    let signed: SignedHead = unpad(&plain).and_then(|plain| serde_json::from_slice(plain).ok()).ok_or_else(damaged)?;
    let body: HeadBody = serde_json::from_slice(&signed.body.0).map_err(|_| damaged())?;
    let record = ring.record(epoch).ok_or_else(damaged)?;
    let author = record
        .members
        .iter()
        .find(|m| m.kind == MemberKind::Device && m.keys.id() == body.author)
        .ok_or_else(damaged)?;
    let fits = body.vault == ring.vault
        && (body.epoch, body.seq) == (epoch, seq)
        && verify(&author.keys.sign, HEAD, &signed.body.0, &signed.signature);
    if !fits {
        return Err(damaged());
    }
    let previous = body.previous;
    let head = known(&signed.body.0, body);
    // Nobody may write with the key of an epoch that is over: a removed device still has it.
    let closed = (epoch + 1..=ring.epoch()).all(|later| ring.record(later).is_some_and(|r| r.head == Some(head.pin())));
    let started =
        record.head.is_none_or(|pin| head.seq > pin.seq && (head.seq > pin.seq + 1 || previous == Some(pin.hash)));
    if !closed || !started || last.is_some_and(|last| !head.continues(last)) {
        return Err(SyncProblem::RolledBack);
    }
    Ok(Some(head))
}

/// Splits the list of files into pages. Where a page ends follows from the path alone, so one changed note changes one
/// page and the rest keep their ids.
pub fn write_pages(files: &Files) -> Outcome<Vec<Vec<u8>>> {
    let mut pages: Vec<Vec<&FileEntry>> = Vec::new();
    for entry in files.values() {
        let starts = sha256(entry.path.as_bytes()).0[0] < 2;
        match pages.last_mut() {
            Some(page) if !starts && page.len() < 1000 => page.push(entry),
            _ => pages.push(vec![entry]),
        }
    }
    pages.iter().map(|page| serde_json::to_vec(page).map_err(|_| damaged())).collect()
}

pub fn read_page(data: &[u8], files: &mut Files) -> Outcome<()> {
    let wrong = || SyncProblem::Damaged { what: "the list of files".to_owned() };
    let page: Vec<FileEntry> = serde_json::from_slice(data).map_err(|_| wrong())?;
    for entry in page {
        if files.insert(entry.path.clone(), entry).is_some() {
            return Err(wrong());
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sync::{crypto::Secret, keyring::KnownMember};

    fn identity(kind: MemberKind, seed: u8) -> Identity {
        Identity::new(kind, &Secret([seed; 32]))
    }

    fn ring(members: &[&Identity]) -> Keyring {
        let words = identity(MemberKind::Recovery, 9);
        let mut ring = Keyring::create(VaultId([1; 16]), members[0], "", &words, 0).unwrap();
        change(&mut ring, members, None);
        ring
    }

    fn change(ring: &mut Keyring, members: &[&Identity], head: Option<&Head>) {
        let list: Vec<_> = members
            .iter()
            .map(|m| KnownMember { kind: m.kind, keys: m.keys, added_ms: 0, name: String::new() })
            .collect();
        let next = ring.next(members[0], &list, head.map(Head::pin), None, 0).unwrap();
        ring.extend(vec![next], members[0]).unwrap();
    }

    fn read(ring: &Keyring, sealed: &(Head, Blob), last: Option<&Head>) -> Outcome<Option<Head>> {
        read_head(ring, sealed.0.seq, Some(&sealed.1), last)
    }

    #[test]
    fn a_head_has_to_continue_what_this_device_saw() {
        let (a, b) = (identity(MemberKind::Device, 1), identity(MemberKind::Device, 2));
        let ring = ring(&[&a, &b]);
        let write = |who: &Identity, previous: Option<&Head>| write_head(&ring, who, previous, vec![], 5).unwrap();
        let first = write(&a, None);
        let second = write(&b, Some(&first.0));
        assert_eq!(read(&ring, &second, Some(&first.0)), Ok(Some(second.0.clone())));
        assert_eq!(read(&ring, &second, Some(&second.0)), Ok(Some(second.0.clone())));
        // Older, gone, or another line of changes from the same start, however long it becomes.
        assert_eq!(read(&ring, &first, Some(&second.0)), Err(SyncProblem::RolledBack));
        assert_eq!(read_head(&ring, 0, None, Some(&first.0)), Err(SyncProblem::RolledBack));
        let mut fork = write(&a, Some(&first.0));
        assert_eq!(read(&ring, &fork, Some(&second.0)), Err(SyncProblem::RolledBack));
        for _ in 0..3 {
            fork = write(&a, Some(&fork.0));
            assert_eq!(read(&ring, &fork, Some(&second.0)), Err(SyncProblem::RolledBack));
        }
    }

    #[test]
    fn a_head_is_bound_to_its_number_vault_and_author() {
        let (a, b) = (identity(MemberKind::Device, 1), identity(MemberKind::Device, 2));
        let ring = ring(&[&a]);
        let first = write_head(&ring, &a, None, vec![], 0).unwrap();
        assert!(matches!(read_head(&ring, 2, Some(&first.1), None), Err(SyncProblem::Damaged { .. })));
        // Someone with the key of the epoch who is not a member, or the holder of the words.
        for stranger in [&b, &identity(MemberKind::Recovery, 9)] {
            let forged = write_head(&ring, stranger, None, vec![], 0).unwrap();
            assert!(matches!(read(&ring, &forged, None), Err(SyncProblem::Damaged { .. })));
        }
        for at in 1..first.1.0.len() {
            let mut changed = first.clone();
            changed.1.0[at] ^= 1;
            assert!(read(&ring, &changed, None).is_err(), "byte {at}");
        }
    }

    #[test]
    fn a_removed_device_cannot_write_with_the_key_it_still_has() {
        let (a, b) = (identity(MemberKind::Device, 1), identity(MemberKind::Device, 2));
        let old = ring(&[&a, &b]);
        let first = write_head(&old, &a, None, vec![], 0).unwrap();
        let stale = write_head(&old, &b, Some(&first.0), vec![], 0).unwrap();
        let mut new = ring_like(&old, &a);
        change(&mut new, &[&a], Some(&first.0));
        assert_eq!(read(&new, &first, Some(&first.0)), Ok(Some(first.0.clone())));
        assert_eq!(read(&new, &stale, Some(&first.0)), Err(SyncProblem::RolledBack));
        // Even a device that never saw a head knows from the record that there was one.
        assert_eq!(read_head(&new, 0, None, None), Err(SyncProblem::RolledBack));
        let next = write_head(&new, &a, Some(&first.0), vec![], 0).unwrap();
        assert!(read(&new, &next, Some(&first.0)).is_ok());
        let restart = write_head(&new, &a, None, vec![], 0).unwrap();
        assert_eq!(read(&new, &restart, None), Err(SyncProblem::RolledBack));
    }

    fn ring_like(ring: &Keyring, me: &Identity) -> Keyring {
        Keyring::stored(ring.vault, ring.records().map(|(_, r)| r.clone()).collect(), me).unwrap()
    }

    #[test]
    fn one_changed_note_changes_one_page() {
        let entry =
            |n: u32, hash| FileEntry { path: format!("Notes/{n}.md"), size: 1, hash: Hash([hash; 32]), chunks: vec![] };
        let mut files: Files = (0..5000).map(|n| entry(n, 0)).map(|e| (e.path.clone(), e)).collect();
        let before = write_pages(&files).unwrap();
        assert!((10..200).contains(&before.len()), "{} pages", before.len());
        files.insert("Notes/77.md".into(), entry(77, 1));
        files.insert("Notes/new.md".into(), FileEntry { path: "Notes/new.md".into(), ..entry(0, 2) });
        let after = write_pages(&files).unwrap();
        assert!(after.iter().filter(|page| !before.contains(page)).count() <= 3);
        let mut read = Files::new();
        after.iter().for_each(|page| read_page(page, &mut read).unwrap());
        assert_eq!(read, files);
        assert!(read_page(&after[0], &mut read).is_err(), "a path listed twice");
    }
}
