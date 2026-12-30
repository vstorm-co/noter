//! What encrypted sync needs from a server, and the one implementation, over HTTPS.

use std::{sync::Arc, time::Duration};

use noter_sync_protocol::{
    AppendRecord, Blob, CreateVault, DeleteObjects, ErrorBody, ErrorCode, Hash, MAX_OBJECT_BYTES, ObjectId, ObjectIds,
    OpenPairing, PairingId, PairingOpened, PairingToken, PutHead, SIGNUP_HEADER, SignedRecord, VaultId, VaultState,
    Vaults, authorization,
};
use serde::{Serialize, de::DeserializeOwned};
use ureq::{
    Agent,
    http::Uri,
    tls::{RootCerts, TlsConfig},
};

use super::{crypto::Identity, problem::SyncProblem};
use crate::text::now_ms;

const CONNECT: Duration = Duration::from_secs(15);
/// One request carries at most 4 MiB, so this allows for a line of about 30 KB a second.
const REQUEST: Duration = Duration::from_secs(150);
/// Key records and the head of a vault.
const MAX_STATE_BYTES: u64 = 64 * 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ServerError {
    /// The server answered and did nothing.
    Refused(ErrorCode),
    /// No answer. The request may or may not have been carried out.
    Offline(String),
    Unexpected(String),
}

pub type Answer<T> = Result<T, ServerError>;

impl From<ServerError> for SyncProblem {
    fn from(error: ServerError) -> Self {
        match error {
            ServerError::Offline(detail) => Self::Offline { detail },
            ServerError::Unexpected(detail) => Self::UnexpectedAnswer { detail },
            ServerError::Refused(code) => match code {
                ErrorCode::WrongClock => Self::WrongClock,
                ErrorCode::SignupRefused => Self::SignupRefused,
                ErrorCode::NotMember => Self::NotMember,
                ErrorCode::VaultMissing => Self::RemoteMissing,
                ErrorCode::ObjectMissing => Self::Damaged { what: "a part is missing on the server".to_owned() },
                ErrorCode::Overtaken => Self::Busy,
                ErrorCode::Full => Self::Full,
                ErrorCode::PairingMissing => Self::CodeExpired,
                ErrorCode::PairingUsed => Self::CodeUsed,
                ErrorCode::BadRequest | ErrorCode::TooLarge | ErrorCode::PairingWaiting | ErrorCode::ServerFailure => {
                    Self::UnexpectedAnswer { detail: format!("{code:?}") }
                }
            },
        }
    }
}

impl From<ServerError> for crate::NoterError {
    fn from(error: ServerError) -> Self {
        SyncProblem::from(error).into()
    }
}

/// Every call can be repeated: writes either have the same effect twice or are bound to the state they were made for.
/// The caller decides about repeating; an implementation never does. Nothing returned here is trusted.
pub trait SyncServer: Send + Sync {
    fn create_vault(&self, password: &str, vault: VaultId, record: &SignedRecord) -> Answer<()>;
    /// Vaults whose newest record has the key that signs the requests.
    fn find_vaults(&self) -> Answer<Vec<VaultId>>;
    fn state(&self, vault: VaultId, after_epoch: u32) -> Answer<VaultState>;
    /// `Overtaken` unless the vault is at the epoch before the record and at `seq`.
    fn append_record(&self, vault: VaultId, seq: u64, record: &SignedRecord) -> Answer<()>;
    /// `Overtaken` unless the vault is at `epoch` and at `seq - 1`.
    fn put_head(&self, vault: VaultId, epoch: u32, seq: u64, head: &Blob) -> Answer<()>;
    /// Which of these the server does not have. The others are kept for at least another week.
    fn missing(&self, vault: VaultId, ids: &[ObjectId]) -> Answer<Vec<ObjectId>>;
    fn put_object(&self, vault: VaultId, id: ObjectId, sealed: &[u8]) -> Answer<()>;
    fn get_object(&self, vault: VaultId, id: ObjectId) -> Answer<Vec<u8>>;
    /// Objects that nobody uploaded or asked about for a week.
    fn idle_objects(&self, vault: VaultId) -> Answer<Vec<ObjectId>>;
    /// `Overtaken` unless the vault is at `seq`. Objects used within a week stay.
    fn delete_objects(&self, vault: VaultId, seq: u64, ids: &[ObjectId]) -> Answer<()>;
    fn delete_vault(&self, vault: VaultId) -> Answer<()>;
    /// Returns when the mailbox closes.
    fn open_pairing(&self, vault: VaultId, id: PairingId, token_hash: Hash) -> Answer<i64>;
    /// Each side of a mailbox is written once: `PairingUsed` for the second time.
    fn put_mail(&self, id: PairingId, token: PairingToken, side: MailSide, message: &[u8]) -> Answer<()>;
    /// None until the other side has written.
    fn get_mail(&self, id: PairingId, token: PairingToken, side: MailSide) -> Answer<Option<Vec<u8>>>;
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum MailSide {
    Request,
    Response,
}

impl MailSide {
    fn name(self) -> &'static str {
        match self {
            Self::Request => "request",
            Self::Response => "response",
        }
    }
}

/// How the core reaches a server: the address, and whose requests they are.
pub type Connect = fn(&str, Arc<Identity>) -> Result<Arc<dyn SyncServer>, SyncProblem>;

/// The address without a final slash. Only `https`, except on this computer: a sign-up password and the public
/// keys would otherwise travel in clear.
pub fn checked_address(address: &str) -> Result<String, SyncProblem> {
    let address = address.trim().trim_end_matches('/');
    let uri: Uri = address.parse().map_err(|_| SyncProblem::InvalidAddress)?;
    let host = uri.host().ok_or(SyncProblem::InvalidAddress)?;
    let local = matches!(host, "localhost" | "127.0.0.1" | "[::1]");
    let secure = uri.scheme_str() == Some("https") || (uri.scheme_str() == Some("http") && local);
    if !secure || uri.query().is_some() || uri.authority().is_some_and(|a| a.as_str().contains('@')) {
        return Err(SyncProblem::InvalidAddress);
    }
    Ok(address.to_owned())
}

pub fn connect(address: &str, me: Arc<Identity>) -> Result<Arc<dyn SyncServer>, SyncProblem> {
    // The certificates of the system, so that one's own authority works for one's own server.
    let tls = TlsConfig::builder().root_certs(RootCerts::PlatformVerifier).build();
    let config = Agent::config_builder()
        .tls_config(tls)
        .timeout_connect(Some(CONNECT))
        .timeout_global(Some(REQUEST))
        .http_status_as_error(false)
        // A signed request is meant for the address the user typed.
        .max_redirects(0)
        .user_agent("noter")
        .build();
    Ok(Arc::new(Http { address: checked_address(address)?, agent: config.new_agent(), me }))
}

struct Http {
    address: String,
    agent: Agent,
    me: Arc<Identity>,
}

enum Pass<'a> {
    Signed,
    SignedWithPassword(&'a str),
    Mailbox(PairingToken),
}

impl Http {
    fn send(&self, method: &str, path: &str, pass: Pass<'_>, body: &[u8], limit: u64) -> Answer<Vec<u8>> {
        let request = ureq::http::Request::builder().method(method).uri(format!("{}{path}", self.address));
        let signed = || authorization(&self.me.auth, method, path, now_ms(), body);
        let request = match pass {
            Pass::Signed => request.header("authorization", signed()),
            Pass::SignedWithPassword(password) => {
                request.header("authorization", signed()).header(SIGNUP_HEADER, password)
            }
            Pass::Mailbox(token) => request.header("authorization", format!("Bearer {token}")),
        };
        let request = request.body(body).map_err(|e| ServerError::Unexpected(e.to_string()))?;
        let offline = |error: ureq::Error| ServerError::Offline(error.to_string());
        let mut response = self.agent.run(request).map_err(offline)?;
        let status = response.status();
        let answer = response.body_mut().with_config().limit(limit).read_to_vec().map_err(offline)?;
        if status.is_success() {
            return Ok(answer);
        }
        // A proxy in front of the server has its own error pages.
        let refused = serde_json::from_slice::<ErrorBody>(&answer).ok().map(|body| ServerError::Refused(body.error));
        Err(refused.unwrap_or_else(|| ServerError::Unexpected(format!("status {}", status.as_u16()))))
    }

    fn call<T: DeserializeOwned>(&self, method: &str, path: &str, pass: Pass<'_>, body: &impl Serialize) -> Answer<T> {
        let unexpected = |error: serde_json::Error| ServerError::Unexpected(error.to_string());
        let body = serde_json::to_vec(body).map_err(unexpected)?;
        serde_json::from_slice(&self.send(method, path, pass, &body, MAX_STATE_BYTES)?).map_err(unexpected)
    }

    fn get<T: DeserializeOwned>(&self, path: &str) -> Answer<T> {
        let answer = self.send("GET", path, Pass::Signed, b"", MAX_STATE_BYTES)?;
        serde_json::from_slice(&answer).map_err(|error| ServerError::Unexpected(error.to_string()))
    }
}

impl SyncServer for Http {
    fn create_vault(&self, password: &str, vault: VaultId, record: &SignedRecord) -> Answer<()> {
        let body = CreateVault { vault, record: record.clone() };
        self.call("POST", "/v1/vaults", Pass::SignedWithPassword(password), &body)
    }

    fn find_vaults(&self) -> Answer<Vec<VaultId>> {
        Ok(self.get::<Vaults>("/v1/vaults")?.vaults)
    }

    fn state(&self, vault: VaultId, after_epoch: u32) -> Answer<VaultState> {
        self.get(&format!("/v1/vaults/{vault}/state/{after_epoch}"))
    }

    fn append_record(&self, vault: VaultId, seq: u64, record: &SignedRecord) -> Answer<()> {
        let body = AppendRecord { seq, record: record.clone() };
        self.call("POST", &format!("/v1/vaults/{vault}/records"), Pass::Signed, &body)
    }

    fn put_head(&self, vault: VaultId, epoch: u32, seq: u64, head: &Blob) -> Answer<()> {
        let body = PutHead { epoch, seq, head: head.clone() };
        self.call("PUT", &format!("/v1/vaults/{vault}/head"), Pass::Signed, &body)
    }

    fn missing(&self, vault: VaultId, ids: &[ObjectId]) -> Answer<Vec<ObjectId>> {
        let body = ObjectIds { ids: ids.to_vec() };
        let answer: ObjectIds = self.call("POST", &format!("/v1/vaults/{vault}/missing"), Pass::Signed, &body)?;
        Ok(answer.ids)
    }

    fn put_object(&self, vault: VaultId, id: ObjectId, sealed: &[u8]) -> Answer<()> {
        self.send("PUT", &format!("/v1/vaults/{vault}/objects/{id}"), Pass::Signed, sealed, 1024).map(drop)
    }

    fn get_object(&self, vault: VaultId, id: ObjectId) -> Answer<Vec<u8>> {
        self.send("GET", &format!("/v1/vaults/{vault}/objects/{id}"), Pass::Signed, b"", MAX_OBJECT_BYTES as u64)
    }

    fn idle_objects(&self, vault: VaultId) -> Answer<Vec<ObjectId>> {
        Ok(self.get::<ObjectIds>(&format!("/v1/vaults/{vault}/idle"))?.ids)
    }

    fn delete_objects(&self, vault: VaultId, seq: u64, ids: &[ObjectId]) -> Answer<()> {
        let body = DeleteObjects { seq, ids: ids.to_vec() };
        self.call("POST", &format!("/v1/vaults/{vault}/delete"), Pass::Signed, &body)
    }

    fn delete_vault(&self, vault: VaultId) -> Answer<()> {
        self.send("DELETE", &format!("/v1/vaults/{vault}"), Pass::Signed, b"", 1024).map(drop)
    }

    fn open_pairing(&self, vault: VaultId, id: PairingId, token_hash: Hash) -> Answer<i64> {
        let body = OpenPairing { id, token_hash };
        let opened: PairingOpened = self.call("POST", &format!("/v1/vaults/{vault}/pairings"), Pass::Signed, &body)?;
        Ok(opened.expires_ms)
    }

    fn put_mail(&self, id: PairingId, token: PairingToken, side: MailSide, message: &[u8]) -> Answer<()> {
        let path = format!("/v1/pairings/{id}/{}", side.name());
        self.send("PUT", &path, Pass::Mailbox(token), message, 1024).map(drop)
    }

    fn get_mail(&self, id: PairingId, token: PairingToken, side: MailSide) -> Answer<Option<Vec<u8>>> {
        let path = format!("/v1/pairings/{id}/{}", side.name());
        match self.send("GET", &path, Pass::Mailbox(token), b"", 64 * 1024) {
            Ok(message) => Ok(Some(message)),
            Err(ServerError::Refused(ErrorCode::PairingWaiting)) => Ok(None),
            Err(error) => Err(error),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_encrypted_or_local_addresses() {
        assert_eq!(
            checked_address(" https://notes.example.com/sync/ ").as_deref(),
            Ok("https://notes.example.com/sync")
        );
        assert_eq!(checked_address("http://127.0.0.1:8480").as_deref(), Ok("http://127.0.0.1:8480"));
        for wrong in [
            "http://notes.example.com",
            "http://localhost.example.com",
            "https://a:b@example.com",
            "ftp://x",
            "notes",
            "",
            "https://x/?a=b",
        ] {
            assert_eq!(checked_address(wrong), Err(SyncProblem::InvalidAddress), "{wrong}");
        }
    }

    #[test]
    fn nobody_listening_means_offline() {
        let me =
            Arc::new(Identity::new(noter_sync_protocol::MemberKind::Device, &super::super::crypto::Secret([1; 32])));
        let server = connect("http://127.0.0.1:1", me).unwrap();
        assert!(matches!(server.find_vaults(), Err(ServerError::Offline(_))));
    }
}
