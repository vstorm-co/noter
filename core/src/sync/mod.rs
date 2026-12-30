//! End-to-end encrypted sync. Experimental and off until the user turns it on; nobody outside the project has reviewed
//! it yet. The design, with what it does not protect, is in `docs/encrypted-sync.md`.

mod crypto;
mod engine;
mod keyring;
mod local;
mod pairing;
mod plan;
mod problem;
mod server;
mod snapshot;
mod store;
#[cfg(test)]
mod tests;

use std::{
    path::PathBuf,
    sync::{Arc, Mutex, MutexGuard, PoisonError, TryLockError},
};

use noter_sync_protocol::{ErrorCode, MAX_MEMBERS, MemberId, MemberKind, sha256};

pub use engine::{SkipReason, SkippedFile, SyncOutcome, SyncReport};
pub use problem::SyncProblem;

use crate::{GitConflict, Noter, Side, error::Result, text::now_ms};
use crypto::{Identity, Secret, random};
use engine::Client;
use keyring::{Anchor, Keyring, KnownMember, VERSION};
use pairing::{JoinRequest, JoinResponse, Mailbox};
use server::{Connect, MailSide, ServerError, checked_address};
use store::{Config, Store};

const ATTEMPTS: usize = 5;

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum SyncState {
    Off,
    /// On, but the secret from the keychain has not been given yet.
    Locked,
    On,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SyncStatus {
    pub state: SyncState,
    pub running: bool,
    pub server: Option<String>,
    pub last_sync_ms: Option<i64>,
    pub conflicts: u32,
}

/// Neither is kept by the core.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SyncCreated {
    /// For the keychain of this device only; it must not be synced or backed up elsewhere.
    pub secret: String,
    /// To show once and have the user write down.
    pub recovery_words: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SyncDevice {
    pub id: String,
    pub name: String,
    pub added_ms: i64,
    /// When it last sent a change, by its own clock.
    pub last_change_ms: Option<i64>,
    pub this_device: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PairingCode {
    /// To show as a QR code or to copy. Whoever sees it before it is used can ask to join.
    pub code: String,
    pub expires_at_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct PairingRequest {
    pub name: String,
    /// Has to be the same as on the new device.
    pub check_number: String,
}

struct Offer {
    mailbox: Mailbox,
    request: Option<JoinRequest>,
}

struct Joining {
    mailbox: Mailbox,
    secret: Secret,
    me: Arc<Identity>,
}

/// Only in memory. Dropping it erases the keys.
#[derive(Default)]
struct Session {
    me: Option<Arc<Identity>>,
    offer: Option<Offer>,
    joining: Option<Joining>,
}

pub(crate) struct Sync {
    data: PathBuf,
    connect: Connect,
    session: Mutex<Session>,
    /// One change of the vault at a time. Held during network work, so nothing else may wait for it.
    running: Mutex<()>,
}

impl Sync {
    pub(crate) fn new(data: PathBuf) -> Self {
        Self { data, connect: server::connect, session: Mutex::default(), running: Mutex::new(()) }
    }

    fn session(&self) -> MutexGuard<'_, Session> {
        self.session.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn run(&self) -> MutexGuard<'_, ()> {
        self.running.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn require_off(&self) -> Result<()> {
        if Store::exists(&self.data) { Err(SyncProblem::AlreadyOn.into()) } else { Ok(()) }
    }

    fn ring(store: &Store, me: &Identity) -> Result<Keyring> {
        Ok(Keyring::stored(store.config()?.vault, store.records()?, me)?)
    }

    fn client(&self) -> Result<(Store, Client)> {
        let store = Store::open(&self.data)?;
        let me = self.session().me.clone().ok_or(SyncProblem::Locked)?;
        let (server, ring, head) =
            ((self.connect)(&store.config()?.server, Arc::clone(&me))?, Self::ring(&store, &me)?, store.last_head()?);
        Ok((store, Client { me, server, ring, head }))
    }

    /// Turns sync on here, with everything that was verified.
    fn start(&self, address: String, client: &Client) -> Result<()> {
        let config = Config { server: address, vault: client.ring.vault, device: client.me.id() };
        let store = Store::create(&self.data, &config, &client.ring)?;
        if let Some(head) = &client.head {
            store.set_last_head(head)?;
        }
        let mut session = self.session();
        *session = Session { me: Some(Arc::clone(&client.me)), ..Session::default() };
        Ok(())
    }
}

/// Makes a new epoch with the members that `change` leaves. `change` returns false when there is nothing to do.
fn change_members(
    client: &mut Client,
    recovery: Option<&Identity>,
    change: impl Fn(&mut Vec<KnownMember>) -> std::result::Result<bool, SyncProblem>,
) -> Result<()> {
    for _ in 0..ATTEMPTS {
        client.fetch()?;
        let mut members = client.ring.members()?;
        if !change(&mut members)? {
            return Ok(());
        }
        if members.len() > MAX_MEMBERS {
            return Err(SyncProblem::InvalidDevice.into());
        }
        let (pin, seq) = (client.head.as_ref().map(|head| head.pin()), client.head.as_ref().map_or(0, |head| head.seq));
        let record = client.ring.next(&client.me, &members, pin, recovery, now_ms())?;
        match client.server.append_record(client.ring.vault, seq, &record) {
            Ok(()) => return Ok(client.ring.extend(vec![record], &client.me)?),
            Err(ServerError::Refused(ErrorCode::Overtaken)) => {}
            Err(error) => return Err(error.into()),
        }
    }
    Err(SyncProblem::Busy.into())
}

fn device_name(name: &str) -> std::result::Result<String, SyncProblem> {
    let name: String = name.trim().chars().filter(|c| !c.is_control()).collect();
    if name.is_empty() { Err(SyncProblem::InvalidDevice) } else { Ok(name) }
}

/// Encrypted sync. Every call that talks to the server waits for it, so an app makes them outside its main thread.
#[uniffi::export]
impl Noter {
    pub fn sync_status(&self) -> Result<SyncStatus> {
        let running = matches!(self.sync.running.try_lock(), Err(TryLockError::WouldBlock));
        if !Store::exists(&self.sync.data) {
            return Ok(SyncStatus { state: SyncState::Off, running, server: None, last_sync_ms: None, conflicts: 0 });
        }
        let store = Store::open(&self.sync.data)?;
        let state = if self.sync.session().me.is_some() { SyncState::On } else { SyncState::Locked };
        Ok(SyncStatus {
            state,
            running,
            server: Some(store.config()?.server),
            last_sync_ms: store.last_sync_ms()?,
            conflicts: store.waiting()?.len() as u32,
        })
    }

    /// Makes a new vault on the server, with this device as the only one. The notes are sent by the first sync.
    /// `password` is the sign-up password of the server; it is not kept.
    pub fn sync_create(&self, server: String, password: String, device_name: String) -> Result<SyncCreated> {
        let _running = self.sync.run();
        self.sync.require_off()?;
        let (address, name) = (checked_address(&server)?, self::device_name(&device_name)?);
        let (secret, words) = (Secret::random()?, Secret::random()?);
        let me = Arc::new(Identity::new(MemberKind::Device, &secret));
        let recovery = Identity::new(MemberKind::Recovery, &words);
        let vault = noter_sync_protocol::VaultId(random()?);
        let ring = Keyring::create(vault, &me, &name, &recovery, now_ms())?;
        let connected = (self.sync.connect)(&address, Arc::clone(&me))?;
        if let Some((_, record)) = ring.records().next() {
            connected.create_vault(&password, vault, record)?;
        }
        self.sync.start(address, &Client { me, server: connected, ring, head: None })?;
        Ok(SyncCreated { secret: pairing::device_secret_text(&secret), recovery_words: pairing::words_of(&words)? })
    }

    /// Gives back the secret of this device after a start of the app.
    pub fn sync_unlock(&self, secret: String) -> Result<()> {
        let store = Store::open(&self.sync.data)?;
        let me = Identity::new(MemberKind::Device, &pairing::read_device_secret(&secret)?);
        if me.id() != store.config()?.device {
            return Err(SyncProblem::WrongSecret.into());
        }
        self.sync.session().me = Some(Arc::new(me));
        Ok(())
    }

    /// Exchanges changes with the server. Notes changed here and elsewhere are merged; lines changed on both sides wait
    /// in `sync_conflicts`. Can be repeated after any failure.
    pub fn sync_now(&self, allow_many_deletions: bool) -> Result<SyncOutcome> {
        let _running = self.sync.run();
        let (mut store, mut client) = self.sync.client()?;
        // Changes made by other programs enter the history before anything can replace them.
        self.refresh()?;
        engine::sync(self, &mut store, &mut client, allow_many_deletions)
    }

    /// Notes changed in the same lines here and on another device, in the form of Git conflicts. `ours` is in the
    /// folder. All other files keep syncing.
    pub fn sync_conflicts(&self) -> Result<Vec<GitConflict>> {
        let store = Store::open(&self.sync.data)?;
        let mut found = Vec::new();
        for waiting in store.waiting()? {
            let (Some(theirs), Ok(ours)) = (waiting.theirs.text, self.vault.read(&waiting.path)) else { continue };
            let chunks = local::merge_chunks(store.base_text(&waiting.path)?.as_deref(), &ours, &theirs);
            found.push(GitConflict { path: waiting.path, ours: Some(ours), theirs: Some(theirs), chunks });
        }
        Ok(found)
    }

    /// The answer goes to the other devices with the next sync. Both versions stay in the history.
    pub fn sync_resolve_with_text(&self, path: String, text: String) -> Result<()> {
        self.resolve(&path, |_| Some(text))
    }

    pub fn sync_resolve_with_side(&self, path: String, side: Side) -> Result<()> {
        self.resolve(&path, |theirs| match side {
            Side::Ours => None,
            Side::Theirs => Some(theirs.to_owned()),
        })
    }

    /// Starts adding a device. A new code replaces an earlier one.
    pub fn sync_pairing_code(&self) -> Result<PairingCode> {
        let _running = self.sync.run();
        let (store, client) = self.sync.client()?;
        let mailbox = Mailbox::new(store.config()?.server, client.ring.vault, Secret::random()?);
        let expires_at_ms = client.server.open_pairing(mailbox.vault, mailbox.id, sha256(&mailbox.token.0))?;
        let code = mailbox.code()?;
        self.sync.session().offer = Some(Offer { mailbox, request: None });
        Ok(PairingCode { code, expires_at_ms })
    }

    /// The device that used the code, once there is one. Ask every second or two while the code is on the screen.
    pub fn sync_pairing_request(&self) -> Result<Option<PairingRequest>> {
        let _running = self.sync.run();
        let (_, client) = self.sync.client()?;
        let (id, token) = {
            let session = self.sync.session();
            let offer = session.offer.as_ref().ok_or(SyncProblem::NoPairing)?;
            (offer.mailbox.id, offer.mailbox.token)
        };
        let Some(message) = client.server.get_mail(id, token, MailSide::Request)? else { return Ok(None) };
        let mut session = self.sync.session();
        let offer = session.offer.as_mut().ok_or(SyncProblem::NoPairing)?;
        let request: JoinRequest = offer.mailbox.open(MailSide::Request, &message)?;
        if request.version > VERSION {
            return Err(SyncProblem::NewerFormat.into());
        }
        let found =
            PairingRequest { name: device_name(&request.name)?, check_number: offer.mailbox.check_number(&request) };
        // What the user approves is what was shown, whatever the server answers later.
        let shown = offer.request.get_or_insert_with(|| request.clone());
        if *shown != request {
            return Err(SyncProblem::Damaged { what: "the pairing message".to_owned() }.into());
        }
        Ok(Some(found))
    }

    /// Lets the device from `sync_pairing_request` in. Call it only after the user has compared the numbers. It can
    /// then read all notes, also older ones. Can be repeated after a failure.
    pub fn sync_approve_pairing(&self) -> Result<()> {
        let _running = self.sync.run();
        let (mut store, mut client) = self.sync.client()?;
        let request = self.sync.session().offer.as_ref().and_then(|offer| offer.request.clone());
        let request = request.ok_or(SyncProblem::NoPairing)?;
        let name = device_name(&request.name)?;
        change_members(&mut client, None, |members| {
            if members.iter().any(|member| member.keys == request.keys) {
                return Ok(false);
            }
            let keys = request.keys;
            members.push(KnownMember { kind: MemberKind::Device, keys, added_ms: now_ms(), name: name.clone() });
            Ok(true)
        })?;
        store.keep_records(&client.ring)?;
        let (epoch, record) = client.ring.anchor().ok_or(SyncProblem::NoPairing)?;
        let (id, token, response) = {
            let session = self.sync.session();
            let mailbox = &session.offer.as_ref().ok_or(SyncProblem::NoPairing)?.mailbox;
            let response = JoinResponse { version: VERSION, epoch, record };
            (mailbox.id, mailbox.token, mailbox.seal(MailSide::Response, &response)?)
        };
        match client.server.put_mail(id, token, MailSide::Response, &response) {
            // Written by an earlier call whose answer was lost.
            Ok(()) | Err(ServerError::Refused(ErrorCode::PairingUsed)) => {}
            Err(error) => return Err(error.into()),
        }
        self.sync.session().offer = None;
        Ok(())
    }

    pub fn sync_cancel_pairing(&self) {
        let mut session = self.sync.session();
        (session.offer, session.joining) = (None, None);
    }

    /// Asks the device that shows `code` to let this one in. Returns the number to compare on both screens. The notes
    /// already in this folder will be joined with the others.
    pub fn sync_join(&self, code: String, device_name: String) -> Result<String> {
        let _running = self.sync.run();
        self.sync.require_off()?;
        let (mailbox, name) = (Mailbox::from_code(&code)?, self::device_name(&device_name)?);
        let secret = Secret::random()?;
        let me = Arc::new(Identity::new(MemberKind::Device, &secret));
        let request = JoinRequest { version: VERSION, keys: me.keys, name };
        let server = (self.sync.connect)(&checked_address(&mailbox.server)?, Arc::clone(&me))?;
        server.put_mail(mailbox.id, mailbox.token, MailSide::Request, &mailbox.seal(MailSide::Request, &request)?)?;
        let number = mailbox.check_number(&request);
        self.sync.session().joining = Some(Joining { mailbox, secret, me });
        Ok(number)
    }

    /// The secret for the keychain once the other device has approved, None while it has not. Ask every second or two.
    pub fn sync_finish_join(&self) -> Result<Option<String>> {
        let _running = self.sync.run();
        self.sync.require_off()?;
        let joining = self.sync.session().joining.take().ok_or(SyncProblem::NoPairing)?;
        let result = self.finish_join(&joining);
        if !matches!(result, Ok(true)) {
            self.sync.session().joining = Some(joining);
            return result.map(|_| None);
        }
        Ok(Some(pairing::device_secret_text(&joining.secret)))
    }

    /// Turns sync on with the recovery words, as a new device. Returns the secret for the keychain. Devices that are
    /// lost stay on the list until they are removed.
    pub fn sync_recover(&self, server: String, words: String, device_name: String) -> Result<String> {
        let _running = self.sync.run();
        self.sync.require_off()?;
        let (address, name) = (checked_address(&server)?, self::device_name(&device_name)?);
        let holder = Arc::new(Identity::new(MemberKind::Recovery, &pairing::read_words(&words)?));
        let connected = (self.sync.connect)(&address, Arc::clone(&holder))?;
        let vault = connected.find_vaults()?.into_iter().next().ok_or(SyncProblem::UnknownWords)?;
        let ring = Keyring::verified(vault, connected.state(vault, 0)?.records, &holder, &Anchor::Words)?;
        let mut client = Client { me: holder, server: connected, ring, head: None };
        let secret = Secret::random()?;
        let me = Arc::new(Identity::new(MemberKind::Device, &secret));
        change_members(&mut client, None, |members| {
            let keys = me.keys;
            members.push(KnownMember { kind: MemberKind::Device, keys, added_ms: now_ms(), name: name.clone() });
            Ok(true)
        })?;
        let Client { ring, head, .. } = client;
        let records = ring.records().map(|(_, signed)| signed.clone()).collect();
        let (server, ring) = ((self.sync.connect)(&address, Arc::clone(&me))?, Keyring::stored(vault, records, &me)?);
        self.sync.start(address, &Client { me, server, ring, head })?;
        Ok(pairing::device_secret_text(&secret))
    }

    /// New recovery words. The old ones stop working for everything written from now on. After an error the old ones may
    /// have stopped already, because only the answer was lost: the app has to say so and call this again.
    pub fn sync_replace_recovery_words(&self) -> Result<String> {
        let _running = self.sync.run();
        let (mut store, mut client) = self.sync.client()?;
        let words = Secret::random()?;
        let recovery = Identity::new(MemberKind::Recovery, &words);
        change_members(&mut client, Some(&recovery), |members| {
            members.retain(|member| member.kind != MemberKind::Recovery);
            let keys = recovery.keys;
            members.push(KnownMember { kind: MemberKind::Recovery, keys, added_ms: now_ms(), name: String::new() });
            Ok(true)
        })?;
        store.keep_records(&client.ring)?;
        Ok(pairing::words_of(&words)?)
    }

    /// As of the last sync.
    pub fn sync_devices(&self) -> Result<Vec<SyncDevice>> {
        let store = Store::open(&self.sync.data)?;
        let me = self.sync.session().me.clone().ok_or(SyncProblem::Locked)?;
        let (ring, head) = (Sync::ring(&store, &me)?, store.last_head()?);
        let seen = head.map_or_else(Vec::new, |head| head.seen);
        let devices = ring.members()?.into_iter().filter(|member| member.kind == MemberKind::Device);
        let listed = devices.map(|member| {
            let id = member.keys.id();
            SyncDevice {
                id: id.to_string(),
                name: member.name,
                added_ms: member.added_ms,
                last_change_ms: seen.iter().find(|seen| seen.device == id).map(|seen| seen.at_ms),
                this_device: id == me.id(),
            }
        });
        Ok(listed.collect())
    }

    /// Takes a device off the list. It can neither reach the server nor read anything written after this. What it has
    /// already, it keeps.
    pub fn sync_remove_device(&self, id: String) -> Result<()> {
        let _running = self.sync.run();
        let (mut store, mut client) = self.sync.client()?;
        let id = MemberId::parse(&id).filter(|id| *id != client.me.id()).ok_or(SyncProblem::InvalidDevice)?;
        change_members(&mut client, None, |members| {
            let before = members.len();
            members.retain(|member| member.kind != MemberKind::Device || member.keys.id() != id);
            Ok(members.len() < before)
        })?;
        store.keep_records(&client.ring)
    }

    /// Stops syncing on this device. The notes stay here, on the server and on other devices. The app also deletes the
    /// secret from the keychain. Another device should take this one off the list.
    pub fn sync_turn_off(&self) -> Result<()> {
        let _running = self.sync.run();
        *self.sync.session() = Session::default();
        if Store::exists(&self.sync.data) { Store::remove(&self.sync.data) } else { Ok(()) }
    }

    /// Deletes everything the server has of these notes, for all devices, and turns sync off here. The notes in the
    /// folders stay. It cannot be undone, so the app asks first.
    pub fn sync_delete_server_copy(&self) -> Result<()> {
        {
            let _running = self.sync.run();
            let (_, client) = self.sync.client()?;
            client.server.delete_vault(client.ring.vault)?;
        }
        self.sync_turn_off()
    }
}

impl Noter {
    fn resolve(&self, path: &str, answer: impl FnOnce(&str) -> Option<String>) -> Result<()> {
        let _running = self.sync.run();
        let mut store = Store::open(&self.sync.data)?;
        let missing = || crate::NoterError::NotFound { path: path.to_owned() };
        let waiting = store.waiting()?.into_iter().find(|waiting| waiting.path == path).ok_or_else(missing)?;
        let theirs = waiting.theirs.text.as_deref().ok_or_else(missing)?;
        self.answer_conflict(path, theirs, answer(theirs).as_deref())?;
        // The version here is now an edit of theirs, so the next sync sends it.
        store.agree(&[(path.to_owned(), Some(waiting.theirs))])
    }

    fn finish_join(&self, joining: &Joining) -> Result<bool> {
        let Joining { mailbox, me, .. } = joining;
        let address = checked_address(&mailbox.server)?;
        let server = (self.sync.connect)(&address, Arc::clone(me))?;
        let Some(message) = server.get_mail(mailbox.id, mailbox.token, MailSide::Response)? else { return Ok(false) };
        let response: JoinResponse = mailbox.open(MailSide::Response, &message)?;
        if response.version > VERSION {
            return Err(SyncProblem::NewerFormat.into());
        }
        let records = server.state(mailbox.vault, 0)?.records;
        let ring = Keyring::verified(mailbox.vault, records, me, &Anchor::Record(response.epoch, response.record))?;
        self.sync.start(address, &Client { me: Arc::clone(me), server, ring, head: None })?;
        Ok(true)
    }
}
