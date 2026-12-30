//! Who the members are and which keys they share: a chain of signed records, one for each change of members.

use std::collections::{BTreeMap, BTreeSet};

use noter_sync_protocol::{
    Blob, Hash, HeadPin, KeyRecord, MAX_MEMBERS, Member, MemberId, MemberKeys, MemberKind, SignedRecord, VaultId,
    context, sha256, sign, verify,
};

use super::{
    crypto::{EpochKeys, Identity, Secret, open, pad, seal, unpad, wrap_key},
    problem::SyncProblem,
};

type Outcome<T> = Result<T, SyncProblem>;

pub const VERSION: u32 = 1;
const RECORD: &str = "noter-sync/1/key-record";
const RECOVERY: &str = "noter-sync/1/recovery";
/// A device name is cut to this, so that every sealed name has one length.
const NAME_BYTES: usize = 60;

/// Where trust starts, when it cannot start from what this device already knows.
pub enum Anchor {
    /// This record, named by a device over the pairing code.
    Record(u32, Hash),
    /// The record signed by the recovery words.
    Words,
}

struct Link {
    signed: SignedRecord,
    record: KeyRecord,
    hash: Hash,
}

/// A member with its name in clear.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KnownMember {
    pub kind: MemberKind,
    pub keys: MemberKeys,
    pub added_ms: i64,
    pub name: String,
}

pub struct Keyring {
    pub vault: VaultId,
    links: Vec<Link>,
    keys: BTreeMap<u32, EpochKeys>,
}

fn damaged(what: &str) -> SyncProblem {
    SyncProblem::Damaged { what: what.to_owned() }
}

fn record_hash(record: &Blob) -> Hash {
    sha256(&context(RECORD, &[&record.0]))
}

fn name_context(vault: &VaultId, epoch: u32, member: &MemberId) -> Vec<u8> {
    context("noter-sync/1/name", &[&vault.0, &epoch.to_be_bytes(), &member.0])
}

fn older_context(vault: &VaultId, epoch: u32) -> Vec<u8> {
    context("noter-sync/1/older-key", &[&vault.0, &epoch.to_be_bytes()])
}

impl Keyring {
    /// Checks a whole chain and that it contains the anchor. Everything before the anchor is held by its hash,
    /// everything after it by signatures of members.
    pub fn verified(vault: VaultId, records: Vec<SignedRecord>, me: &Identity, anchor: &Anchor) -> Outcome<Self> {
        let mut ring = Self { vault, links: Vec::new(), keys: BTreeMap::new() };
        for signed in records {
            ring.add(signed)?;
        }
        let trusted = match anchor {
            Anchor::Record(epoch, hash) => ring.link(*epoch).is_some_and(|link| link.hash == *hash),
            Anchor::Words => ring.links.iter().any(|link| {
                let signature = link.signed.recovery_signature.as_ref();
                signature.is_some_and(|s| verify(&me.keys.sign, RECOVERY, &link.signed.record.0, s))
            }),
        };
        if !trusted {
            return Err(damaged("the list of devices"));
        }
        ring.unlock(me)?;
        Ok(ring)
    }

    /// Records that this device checked before and kept.
    pub fn stored(vault: VaultId, records: Vec<SignedRecord>, me: &Identity) -> Outcome<Self> {
        let last =
            records.last().map(|signed| record_hash(&signed.record)).ok_or_else(|| damaged("the list of devices"))?;
        Self::verified(vault, records.clone(), me, &Anchor::Record(records.len() as u32, last))
    }

    /// The first record of a new vault.
    pub fn create(vault: VaultId, me: &Identity, name: &str, recovery: &Identity, now_ms: i64) -> Outcome<Self> {
        let mut ring = Self { vault, links: Vec::new(), keys: BTreeMap::new() };
        let member = |who: &Identity, name: &str| KnownMember {
            kind: who.kind,
            keys: who.keys,
            added_ms: now_ms,
            name: name.to_owned(),
        };
        let first = ring.next(me, &[member(me, name), member(recovery, "")], None, Some(recovery), now_ms)?;
        ring.extend(vec![first], me)?;
        Ok(ring)
    }

    pub fn epoch(&self) -> u32 {
        self.links.len() as u32
    }

    pub fn records(&self) -> impl Iterator<Item = (u32, &SignedRecord)> {
        self.links.iter().map(|link| (link.record.epoch, &link.signed))
    }

    pub fn record(&self, epoch: u32) -> Option<&KeyRecord> {
        self.link(epoch).map(|link| &link.record)
    }

    pub fn anchor(&self) -> Option<(u32, Hash)> {
        self.links.last().map(|link| (link.record.epoch, link.hash))
    }

    pub fn keys(&self, epoch: u32) -> Option<&EpochKeys> {
        self.keys.get(&epoch)
    }

    pub fn current_keys(&self) -> Outcome<&EpochKeys> {
        self.keys(self.epoch()).ok_or(SyncProblem::Locked)
    }

    /// Adds newer records from the server. The ring stays as it was when one of them is not right.
    pub fn extend(&mut self, records: Vec<SignedRecord>, me: &Identity) -> Outcome<()> {
        let before = self.links.len();
        let result = records.into_iter().try_for_each(|signed| self.add(signed)).and_then(|()| self.unlock(me));
        if result.is_err() {
            self.links.truncate(before);
        }
        result
    }

    pub fn members(&self) -> Outcome<Vec<KnownMember>> {
        let (epoch, keys) = (self.epoch(), self.current_keys()?);
        let record = self.record(epoch).ok_or(SyncProblem::Locked)?;
        let open_name = |member: &Member| {
            let plain = open(&keys.names, &name_context(&self.vault, epoch, &member.keys.id()), &member.name.0)?;
            String::from_utf8(unpad(&plain)?.to_vec()).ok()
        };
        let known = record.members.iter().map(|member| {
            let name = open_name(member).ok_or_else(|| damaged("the name of a device"))?;
            Ok(KnownMember { kind: member.kind, keys: member.keys, added_ms: member.added_ms, name })
        });
        known.collect()
    }

    /// The record of a new epoch with a new key for exactly `members`. `head` is the last head made before it.
    pub fn next(
        &self,
        me: &Identity,
        members: &[KnownMember],
        head: Option<HeadPin>,
        recovery: Option<&Identity>,
        now_ms: i64,
    ) -> Outcome<SignedRecord> {
        let (epoch, root) = (self.epoch() + 1, Secret::random()?);
        let keys = EpochKeys::new(&self.vault, root.clone());
        let older_key = match self.keys(self.epoch()) {
            Some(older) => Some(Blob(seal(&keys.older, &older_context(&self.vault, epoch), &older.root.0)?)),
            None => None,
        };
        let members = members.iter().map(|member| {
            let id = member.keys.id();
            let name = pad(short_name(&member.name).as_bytes(), NAME_BYTES + 4);
            Ok(Member {
                kind: member.kind,
                keys: member.keys,
                added_ms: member.added_ms,
                name: Blob(seal(&keys.names, &name_context(&self.vault, epoch, &id), &name)?),
                wrapped_key: Blob(wrap_key(&self.vault, epoch, &member.keys, &root)?),
            })
        });
        let record = KeyRecord {
            version: VERSION,
            vault: self.vault,
            epoch,
            previous: self.links.last().map(|link| link.hash),
            head,
            made_ms: now_ms,
            author: me.id(),
            members: members.collect::<Outcome<_>>()?,
            older_key,
        };
        let bytes = serde_json::to_vec(&record).map_err(|error| damaged(&error.to_string()))?;
        Ok(SignedRecord {
            signature: sign(&me.sign, RECORD, &bytes),
            recovery_signature: recovery.map(|words| sign(&words.sign, RECOVERY, &bytes)),
            record: Blob(bytes),
        })
    }

    fn link(&self, epoch: u32) -> Option<&Link> {
        self.links.get(epoch.checked_sub(1)? as usize)
    }

    fn add(&mut self, signed: SignedRecord) -> Outcome<()> {
        let wrong = || damaged("the list of devices");
        // The version is read first, because a newer record may not have the fields below.
        let version: Versioned = serde_json::from_slice(&signed.record.0).map_err(|_| wrong())?;
        if version.version > VERSION {
            return Err(SyncProblem::NewerFormat);
        }
        let record: KeyRecord = serde_json::from_slice(&signed.record.0).map_err(|_| wrong())?;
        let last = self.links.last();
        // The first record has nobody before it; its own members sign it, and the anchor decides whether to trust it.
        let signers = last.map_or(&record.members, |link| &link.record.members);
        let author = signers.iter().find(|member| member.keys.id() == record.author).ok_or_else(wrong)?;
        let ids: BTreeSet<MemberId> = record.members.iter().map(|member| member.keys.id()).collect();
        let recovery = record.members.iter().filter(|member| member.kind == MemberKind::Recovery).count();
        let fits = record.vault == self.vault
            && record.epoch == self.epoch() + 1
            && record.previous == last.map(|link| link.hash)
            && record.older_key.is_some() == last.is_some()
            && ids.len() == record.members.len()
            && record.members.len() <= MAX_MEMBERS
            && recovery <= 1
            && verify(&author.keys.sign, RECORD, &signed.record.0, &signed.signature);
        // A record never points at an earlier head than the one before it.
        let earlier =
            last.and_then(|link| link.record.head).is_some_and(|pin| record.head.is_none_or(|h| h.seq < pin.seq));
        if !fits || earlier {
            return Err(wrong());
        }
        self.links.push(Link { hash: record_hash(&signed.record), signed, record });
        Ok(())
    }

    /// Opens the newest key and, with it, all older ones that are still missing.
    fn unlock(&mut self, me: &Identity) -> Outcome<()> {
        let mut epoch = self.epoch();
        if self.keys.contains_key(&epoch) {
            return Ok(());
        }
        let record = self.record(epoch).ok_or_else(|| damaged("the list of devices"))?;
        let member =
            record.members.iter().find(|m| m.keys == me.keys && m.kind == me.kind).ok_or(SyncProblem::NotMember)?;
        let mut root = me
            .unwrap_key(&self.vault, epoch, &member.wrapped_key.0)
            .ok_or_else(|| damaged("the key of this device"))?;
        let mut found = BTreeMap::new();
        loop {
            let keys = EpochKeys::new(&self.vault, root);
            let sealed = self.record(epoch).and_then(|record| record.older_key.as_ref());
            let older = sealed.map(|sealed| {
                let plain = open(&keys.older, &older_context(&self.vault, epoch), &sealed.0)?;
                Some(Secret(plain.as_slice().try_into().ok()?))
            });
            found.insert(epoch, keys);
            epoch -= 1;
            let Some(older) = older else { break };
            root = older.ok_or_else(|| damaged("an older key"))?;
            if let Some(known) = self.keys.get(&epoch) {
                if known.root.0 != root.0 {
                    return Err(damaged("an older key"));
                }
                break;
            }
        }
        self.keys.append(&mut found);
        Ok(())
    }
}

#[derive(serde::Deserialize)]
struct Versioned {
    version: u32,
}

/// Cut between characters, not inside one.
fn short_name(name: &str) -> &str {
    &name[..name.floor_char_boundary(NAME_BYTES)]
}

#[cfg(test)]
mod tests {
    use super::*;

    const VAULT: VaultId = VaultId([5; 16]);

    fn device(seed: u8) -> Identity {
        Identity::new(MemberKind::Device, &Secret([seed; 32]))
    }

    fn words(seed: u8) -> Identity {
        Identity::new(MemberKind::Recovery, &Secret([seed; 32]))
    }

    fn known(who: &Identity, name: &str) -> KnownMember {
        KnownMember { kind: who.kind, keys: who.keys, added_ms: 0, name: name.into() }
    }

    fn all(ring: &Keyring) -> Vec<SignedRecord> {
        ring.records().map(|(_, signed)| signed.clone()).collect()
    }

    /// A vault of device 1 to which device 2 was added, and from which it was removed again.
    fn three_epochs() -> Keyring {
        let (a, b) = (device(1), device(2));
        let mut ring = Keyring::create(VAULT, &a, "Mac", &words(9), 0).unwrap();
        for list in [
            vec![known(&a, "Mac"), known(&b, "iPhone"), known(&words(9), "")],
            vec![known(&a, "Mac"), known(&words(9), "")],
        ] {
            let next = ring.next(&a, &list, None, None, 0).unwrap();
            ring.extend(vec![next], &a).unwrap();
        }
        ring
    }

    #[test]
    fn a_new_member_reads_older_keys_and_a_removed_one_gets_no_newer() {
        let ring = three_epochs();
        let records = all(&ring);
        let (epoch, hash) = (2, record_hash(&records[1].record));
        let b = Keyring::verified(VAULT, records[..2].to_vec(), &device(2), &Anchor::Record(epoch, hash)).unwrap();
        assert_eq!(b.keys(1).unwrap().root.0, ring.keys(1).unwrap().root.0);
        assert_eq!(b.keys(2).unwrap().root.0, ring.keys(2).unwrap().root.0);
        assert_eq!(b.members().unwrap()[1].name, "iPhone");
        let mut b = b;
        assert_eq!(b.extend(records[2..].to_vec(), &device(2)), Err(SyncProblem::NotMember));
        assert_eq!(b.epoch(), 2, "a refused record is not kept");
        // The key of epoch 3 is random and sealed for others. Nothing the removed device holds opens it.
        let newest = ring.record(3).unwrap();
        for member in &newest.members {
            assert!(device(2).unwrap_key(&VAULT, 3, &member.wrapped_key.0).is_none());
        }
    }

    #[test]
    fn recovery_words_start_from_the_record_they_signed() {
        let ring = three_epochs();
        let found = Keyring::verified(VAULT, all(&ring), &words(9), &Anchor::Words).unwrap();
        assert_eq!(found.keys(1).unwrap().root.0, ring.keys(1).unwrap().root.0);
        // A server can make a vault for the public keys of the words, but not the signature of the words.
        let (thief, mut forged) = (device(66), Keyring { vault: VAULT, links: vec![], keys: BTreeMap::new() });
        let record = forged.next(&thief, &[known(&thief, ""), known(&words(9), "")], None, None, 0).unwrap();
        forged.extend(vec![record], &thief).unwrap();
        assert!(matches!(
            Keyring::verified(VAULT, all(&forged), &words(9), &Anchor::Words),
            Err(SyncProblem::Damaged { .. })
        ));
    }

    #[test]
    fn a_changed_missing_or_reordered_record_is_refused() {
        let ring = three_epochs();
        let records = all(&ring);
        let anchor = Anchor::Record(3, ring.anchor().unwrap().1);
        let check = |records: Vec<SignedRecord>| Keyring::verified(VAULT, records, &device(1), &anchor).err();
        assert_eq!(check(records.clone()), None);
        assert!(check(records[1..].to_vec()).is_some());
        assert!(check(records[..2].to_vec()).is_some(), "the anchor is missing");
        assert!(check(vec![records[0].clone(), records[2].clone()]).is_some());
        assert!(check(vec![records[1].clone(), records[0].clone(), records[2].clone()]).is_some());
        for at in 0..3 {
            let mut changed = records.clone();
            changed[at].signature.0[0] ^= 1;
            assert!(check(changed).is_some(), "signature {at}");
            let mut changed = records.clone();
            let end = changed[at].record.0.len() - 2;
            changed[at].record.0[end] ^= 1;
            assert!(check(changed).is_some(), "record {at}");
        }
        assert!(Keyring::verified(VaultId([6; 16]), records, &device(1), &anchor).is_err());
    }

    #[test]
    fn only_members_can_add_records() {
        let (a, thief) = (device(1), device(66));
        let mut ring = Keyring::create(VAULT, &a, "Mac", &words(9), 0).unwrap();
        let forged = ring.next(&thief, &[known(&a, "Mac"), known(&thief, "")], None, None, 0).unwrap();
        assert!(matches!(ring.extend(vec![forged], &a), Err(SyncProblem::Damaged { .. })));
        // Device 2 was removed in epoch 3, so it cannot add epoch 4.
        let mut ring = three_epochs();
        let forged = ring.next(&device(2), &[known(&a, "Mac"), known(&device(2), "")], None, None, 0).unwrap();
        assert!(matches!(ring.extend(vec![forged], &a), Err(SyncProblem::Damaged { .. })));
    }

    #[test]
    fn a_newer_format_is_named_as_such() {
        let mut ring = Keyring::create(VAULT, &device(1), "Mac", &words(9), 0).unwrap();
        let bytes = br#"{"version":2,"anything":true}"#.to_vec();
        let signature = sign(&device(1).sign, RECORD, &bytes);
        let signed = SignedRecord { record: Blob(bytes), signature, recovery_signature: None };
        assert_eq!(ring.extend(vec![signed], &device(1)), Err(SyncProblem::NewerFormat));
    }

    #[test]
    fn names_are_cut_between_characters_and_have_one_length() {
        let a = device(1);
        let ring = Keyring::create(VAULT, &a, &"ż".repeat(50), &words(9), 0).unwrap();
        assert_eq!(ring.members().unwrap()[0].name, "ż".repeat(30));
        let members = &ring.record(1).unwrap().members;
        assert_eq!(members[0].name.0.len(), members[1].name.0.len());
    }
}
