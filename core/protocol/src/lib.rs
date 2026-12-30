//! Messages between Noter and the server for encrypted sync, and the public part of the key records.
//! Everything secret in them is already encrypted by `noter-core`. See `docs/encrypted-sync.md`.

use std::fmt;

use data_encoding::{BASE64URL_NOPAD, HEXLOWER};
use ed25519_dalek::{Signature, Signer, SigningKey, VerifyingKey};
use serde::{Deserialize, Deserializer, Serialize, Serializer, de::Error as _};
use sha2::{Digest as _, Sha256};

/// The largest sealed object: a full chunk with its header, nonce and tag, and some room.
pub const MAX_OBJECT_BYTES: usize = 4 * 1024 * 1024 + 1024;
/// The largest body of any other request.
pub const MAX_MESSAGE_BYTES: usize = 1024 * 1024;
pub const MAX_MEMBERS: usize = 64;
/// How far the clocks of a device and the server may differ.
pub const CLOCK_TOLERANCE_MS: i64 = 15 * 60 * 1000;
pub const SIGNUP_HEADER: &str = "x-noter-signup";

/// Joins parts so that no two different lists give the same bytes: every part has its length before it.
pub fn context(purpose: &str, parts: &[&[u8]]) -> Vec<u8> {
    let mut out = Vec::new();
    for part in std::iter::once(&purpose.as_bytes()).chain(parts) {
        out.extend((part.len() as u64).to_be_bytes());
        out.extend(*part);
    }
    out
}

pub fn sha256(data: &[u8]) -> Hash {
    Hash(Sha256::digest(data).into())
}

macro_rules! hex_bytes {
    ($(#[$doc:meta])* $name:ident, $len:literal) => {
        $(#[$doc])*
        #[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
        pub struct $name(pub [u8; $len]);

        impl $name {
            pub fn parse(text: &str) -> Option<Self> {
                HEXLOWER.decode(text.as_bytes()).ok()?.try_into().ok().map(Self)
            }
        }

        impl fmt::Display for $name {
            fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str(&HEXLOWER.encode(&self.0))
            }
        }

        impl fmt::Debug for $name {
            fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                fmt::Display::fmt(self, f)
            }
        }

        impl Serialize for $name {
            fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
                serializer.collect_str(self)
            }
        }

        impl<'de> Deserialize<'de> for $name {
            fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
                let text = String::deserialize(deserializer)?;
                Self::parse(&text).ok_or_else(|| D::Error::custom(concat!("not a ", stringify!($name))))
            }
        }
    };
}

hex_bytes!(VaultId, 16);
hex_bytes!(MemberId, 16);
hex_bytes!(PairingId, 16);
hex_bytes!(ObjectId, 32);
hex_bytes!(
    /// SHA-256.
    Hash,
    32
);
hex_bytes!(PublicKey, 32);
hex_bytes!(
    /// Opens one pairing mailbox. The server keeps only its hash.
    PairingToken,
    32
);
hex_bytes!(SignatureBytes, 64);

/// Bytes that travel as base64url in JSON.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Blob(pub Vec<u8>);

impl Serialize for Blob {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(&BASE64URL_NOPAD.encode(&self.0))
    }
}

impl<'de> Deserialize<'de> for Blob {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let text = String::deserialize(deserializer)?;
        BASE64URL_NOPAD.decode(text.as_bytes()).map(Self).map_err(D::Error::custom)
    }
}

/// Signs `message` for one purpose; a signature made for another purpose does not verify.
pub fn sign(key: &SigningKey, purpose: &str, message: &[u8]) -> SignatureBytes {
    SignatureBytes(key.sign(&context(purpose, &[message])).to_bytes())
}

pub fn verify(key: &PublicKey, purpose: &str, message: &[u8], signature: &SignatureBytes) -> bool {
    let Ok(key) = VerifyingKey::from_bytes(&key.0) else { return false };
    // Strict: refuses weak keys and signatures that verify for more than one of them.
    key.verify_strict(&context(purpose, &[message]), &Signature::from_bytes(&signature.0)).is_ok()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum MemberKind {
    Device,
    /// The holder of the recovery words. It adds devices and never writes notes.
    Recovery,
}

/// The three public keys of a member, each for one use.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct MemberKeys {
    /// Ed25519, signs key records and heads.
    pub sign: PublicKey,
    /// Ed25519, signs requests to the server.
    pub auth: PublicKey,
    /// X25519, receives epoch keys.
    pub kem: PublicKey,
}

impl MemberKeys {
    /// Follows from the keys, so an id cannot be claimed with other keys.
    pub fn id(&self) -> MemberId {
        let hash = sha256(&context("noter-sync/1/member", &[&self.sign.0, &self.auth.0, &self.kem.0]));
        let mut id = [0; 16];
        id.copy_from_slice(&hash.0[..16]);
        MemberId(id)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Member {
    pub kind: MemberKind,
    pub keys: MemberKeys,
    pub added_ms: i64,
    /// The name, sealed with the key of the epoch.
    pub name: Blob,
    /// The key of the epoch for this member: the HPKE encapsulated key, then the ciphertext.
    pub wrapped_key: Blob,
}

/// The last head before a change of members.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct HeadPin {
    pub seq: u64,
    pub hash: Hash,
}

/// One epoch: who the members are and, for each, the key of the epoch. Every change of members makes a new one.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeyRecord {
    pub version: u32,
    pub vault: VaultId,
    pub epoch: u32,
    /// The hash of the record before. None in the first one.
    pub previous: Option<Hash>,
    pub head: Option<HeadPin>,
    pub made_ms: i64,
    pub author: MemberId,
    pub members: Vec<Member>,
    /// The key of the previous epoch, sealed with the key of this one.
    pub older_key: Option<Blob>,
}

/// Signatures cover the exact bytes of `record`, so nothing depends on how JSON is written.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SignedRecord {
    /// JSON of a [`KeyRecord`].
    pub record: Blob,
    pub signature: SignatureBytes,
    /// By the recovery words, in the record that introduces them: where a recovering device starts to trust.
    pub recovery_signature: Option<SignatureBytes>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VaultState {
    pub epoch: u32,
    /// 0 before the first head.
    pub seq: u64,
    pub head: Option<Blob>,
    /// After the epoch that was asked for.
    pub records: Vec<SignedRecord>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CreateVault {
    pub vault: VaultId,
    pub record: SignedRecord,
}

/// Accepted only when the vault is at the epoch before the record and at `seq`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AppendRecord {
    pub seq: u64,
    pub record: SignedRecord,
}

/// Accepted only when the vault is at `epoch` and at `seq - 1`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PutHead {
    pub epoch: u32,
    pub seq: u64,
    pub head: Blob,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ObjectIds {
    pub ids: Vec<ObjectId>,
}

/// Accepted only when the vault is still at `seq`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeleteObjects {
    pub seq: u64,
    pub ids: Vec<ObjectId>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OpenPairing {
    pub id: PairingId,
    pub token_hash: Hash,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PairingOpened {
    pub expires_ms: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Vaults {
    pub vaults: Vec<VaultId>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ErrorCode {
    BadRequest,
    /// The clocks differ by more than [`CLOCK_TOLERANCE_MS`].
    WrongClock,
    SignupRefused,
    NotMember,
    VaultMissing,
    ObjectMissing,
    /// Something changed since the state that the request was made for.
    Overtaken,
    Full,
    TooLarge,
    /// Unknown or expired.
    PairingMissing,
    /// Another device answered this code already.
    PairingUsed,
    /// The other side has not answered yet.
    PairingWaiting,
    ServerFailure,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ErrorBody {
    pub error: ErrorCode,
}

const REQUEST: &str = "noter-sync/1/request";

fn request_message(method: &str, path: &str, time_ms: i64, body: &[u8]) -> Vec<u8> {
    context(REQUEST, &[method.as_bytes(), path.as_bytes(), &time_ms.to_be_bytes(), &sha256(body).0])
}

/// The value of `Authorization` for one request. A copy of it is of no use for another request; the same request
/// repeated changes nothing, because every change is bound to the state it was made for.
pub fn authorization(key: &SigningKey, method: &str, path: &str, time_ms: i64, body: &[u8]) -> String {
    let signature = sign(key, REQUEST, &request_message(method, path, time_ms, body));
    format!("Noter {}.{time_ms}.{signature}", PublicKey(key.verifying_key().to_bytes()))
}

/// The key that signed the request.
pub fn authorized(header: &str, method: &str, path: &str, now_ms: i64, body: &[u8]) -> Result<PublicKey, ErrorCode> {
    let parse = || {
        let mut parts = header.strip_prefix("Noter ")?.splitn(3, '.');
        let key = PublicKey::parse(parts.next()?)?;
        let time: i64 = parts.next()?.parse().ok()?;
        Some((key, time, SignatureBytes::parse(parts.next()?)?))
    };
    let (key, time, signature) = parse().ok_or(ErrorCode::NotMember)?;
    if !verify(&key, REQUEST, &request_message(method, path, time, body), &signature) {
        return Err(ErrorCode::NotMember);
    }
    if now_ms.abs_diff(time) > CLOCK_TOLERANCE_MS as u64 {
        return Err(ErrorCode::WrongClock);
    }
    Ok(key)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn different_parts_never_join_to_the_same_bytes() {
        assert_ne!(context("p", &[b"ab", b"c"]), context("p", &[b"a", b"bc"]));
        assert_ne!(context("p", &[b"", b"a"]), context("p", &[b"a", b""]));
        assert_ne!(context("pa", &[b"b"]), context("p", &[b"ab"]));
    }

    /// RFC 8032, section 7.1, test 2.
    #[test]
    fn ed25519_known_answer() {
        let key = |text: &str| -> [u8; 32] { HEXLOWER.decode(text.as_bytes()).unwrap().try_into().unwrap() };
        let secret = SigningKey::from_bytes(&key("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb"));
        assert_eq!(
            PublicKey(secret.verifying_key().to_bytes()).to_string(),
            "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c"
        );
        assert_eq!(
            SignatureBytes(secret.sign(&[0x72]).to_bytes()).to_string(),
            "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"
        );
    }

    #[test]
    fn a_signed_request_is_good_only_for_itself() {
        let key = SigningKey::from_bytes(&[7; 32]);
        let header = authorization(&key, "PUT", "/v1/a", 1_000_000, b"body");
        let check = |method, path, now, body: &[u8]| authorized(&header, method, path, now, body);
        assert_eq!(check("PUT", "/v1/a", 1_000_000, b"body"), Ok(PublicKey(key.verifying_key().to_bytes())));
        assert_eq!(check("GET", "/v1/a", 1_000_000, b"body"), Err(ErrorCode::NotMember));
        assert_eq!(check("PUT", "/v1/b", 1_000_000, b"body"), Err(ErrorCode::NotMember));
        assert_eq!(check("PUT", "/v1/a", 1_000_000, b"other"), Err(ErrorCode::NotMember));
        assert_eq!(check("PUT", "/v1/a", 1_000_001 + CLOCK_TOLERANCE_MS, b"body"), Err(ErrorCode::WrongClock));
        assert_eq!(authorized("Bearer x", "PUT", "/v1/a", 0, b""), Err(ErrorCode::NotMember));
    }
}
