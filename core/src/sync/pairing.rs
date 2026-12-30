//! Adding a device with a code shown on another one, and the recovery words.
//!
//! The code holds a random secret of 256 bits. Whoever has it can open the mailbox on the server through which the two
//! devices exchange public keys, so nothing that a person could guess protects it.

use bip39::Mnemonic;
use data_encoding::BASE64URL_NOPAD;
use noter_sync_protocol::{Hash, MemberKeys, PairingId, PairingToken, VaultId, context};
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use zeroize::Zeroizing;

use super::{
    crypto::{Secret, open, pad, seal, unpad},
    problem::SyncProblem,
    server::MailSide,
};

type Outcome<T> = Result<T, SyncProblem>;

const CODE: &str = "noter-pair-1.";
const DEVICE: &str = "noter-device-1.";

/// The secrets of one pairing, all from the code.
pub struct Mailbox {
    pub vault: VaultId,
    pub server: String,
    pub id: PairingId,
    pub token: PairingToken,
    secret: Secret,
}

#[derive(Serialize, Deserialize)]
struct Code {
    #[serde(rename = "u")]
    server: String,
    #[serde(rename = "v")]
    vault: VaultId,
    #[serde(rename = "s")]
    secret: Hash,
}

/// From the new device.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct JoinRequest {
    pub version: u32,
    pub keys: MemberKeys,
    pub name: String,
}

/// From the device that showed the code: the record in which the new one is a member.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct JoinResponse {
    pub version: u32,
    pub epoch: u32,
    pub record: Hash,
}

impl Mailbox {
    pub fn new(server: String, vault: VaultId, secret: Secret) -> Self {
        let key = |purpose| secret.derive(&vault.0, purpose);
        let mut id = [0; 16];
        id.copy_from_slice(&key("pairing-id").0[..16]);
        Self { id: PairingId(id), token: PairingToken(key("pairing-token").0), vault, server, secret }
    }

    pub fn code(&self) -> Outcome<String> {
        let code = Code { server: self.server.clone(), vault: self.vault, secret: Hash(self.secret.0) };
        let json = Zeroizing::new(serde_json::to_vec(&code).map_err(|_| SyncProblem::InvalidCode)?);
        Ok(format!("{CODE}{}", BASE64URL_NOPAD.encode(&json)))
    }

    pub fn from_code(text: &str) -> Outcome<Self> {
        // A code that was copied may have line breaks in it.
        let text: String = text.split_whitespace().collect();
        let encoded = text.strip_prefix(CODE).ok_or(SyncProblem::InvalidCode)?;
        let json = Zeroizing::new(BASE64URL_NOPAD.decode(encoded.as_bytes()).map_err(|_| SyncProblem::InvalidCode)?);
        let code: Code = serde_json::from_slice(&json).map_err(|_| SyncProblem::InvalidCode)?;
        Ok(Self::new(code.server, code.vault, Secret(code.secret.0)))
    }

    fn part(&self, side: MailSide) -> (Secret, Vec<u8>) {
        let purpose = match side {
            MailSide::Request => "pairing-request",
            MailSide::Response => "pairing-response",
        };
        (self.secret.derive(&self.vault.0, purpose), context("noter-sync/1/pairing", &[&self.id.0]))
    }

    pub fn seal(&self, side: MailSide, message: &impl Serialize) -> Outcome<Vec<u8>> {
        let plain = serde_json::to_vec(message).map_err(|_| SyncProblem::InvalidCode)?;
        let (key, about) = self.part(side);
        seal(&key, &about, &pad(&plain, 1024))
    }

    pub fn open<T: DeserializeOwned>(&self, side: MailSide, sealed: &[u8]) -> Outcome<T> {
        let damaged = || SyncProblem::Damaged { what: "the pairing message".to_owned() };
        let (key, about) = self.part(side);
        let plain = open(&key, &about, sealed).ok_or_else(damaged)?;
        serde_json::from_slice(unpad(&plain).ok_or_else(damaged)?).map_err(|_| damaged())
    }

    /// Six digits that both screens show. Different when somebody else answered the code.
    pub fn check_number(&self, request: &JoinRequest) -> String {
        let key = self.secret.derive(&self.vault.0, "pairing-check");
        let mac = key.mac(&[&context("noter-sync/1/check", &[&request.keys.id().0, request.name.as_bytes()])]);
        let number = u64::from_be_bytes([mac[0], mac[1], mac[2], mac[3], mac[4], mac[5], mac[6], mac[7]]) % 1_000_000;
        format!("{:03} {:03}", number / 1000, number % 1000)
    }
}

/// The secret of a device as the app keeps it in the keychain.
pub fn device_secret_text(secret: &Secret) -> String {
    format!("{DEVICE}{}", BASE64URL_NOPAD.encode(&secret.0))
}

pub fn read_device_secret(text: &str) -> Outcome<Secret> {
    let encoded = text.trim().strip_prefix(DEVICE).ok_or(SyncProblem::WrongSecret)?;
    let bytes = Zeroizing::new(BASE64URL_NOPAD.decode(encoded.as_bytes()).map_err(|_| SyncProblem::WrongSecret)?);
    bytes.as_slice().try_into().map(Secret).map_err(|_| SyncProblem::WrongSecret)
}

/// 24 English words of BIP-39: 256 random bits and a checksum of 8 bits, which finds 255 of 256 mistakes. The bits
/// themselves are the secret; the key stretching of BIP-39 is for wallets and adds nothing to 256 random bits.
pub fn words_of(secret: &Secret) -> Outcome<String> {
    Mnemonic::from_entropy(&secret.0).map(|words| words.to_string()).map_err(|_| SyncProblem::InvalidWords)
}

pub fn read_words(text: &str) -> Outcome<Secret> {
    let text = text.split_whitespace().collect::<Vec<_>>().join(" ").to_lowercase();
    let words = Mnemonic::parse_in(bip39::Language::English, text).map_err(|_| SyncProblem::InvalidWords)?;
    let bytes = Zeroizing::new(words.to_entropy());
    bytes.as_slice().try_into().map(Secret).map_err(|_| SyncProblem::InvalidWords)
}

#[cfg(test)]
mod tests {
    use noter_sync_protocol::MemberKind;

    use super::{super::crypto::Identity, *};

    fn request(seed: u8, name: &str) -> JoinRequest {
        let keys = Identity::new(MemberKind::Device, &Secret([seed; 32])).keys;
        JoinRequest { version: 1, keys, name: name.into() }
    }

    #[test]
    fn a_code_gives_both_sides_the_same_mailbox() {
        let shown = Mailbox::new("https://x".into(), VaultId([1; 16]), Secret([2; 32]));
        let code = shown.code().unwrap();
        let read = Mailbox::from_code(&format!(" {}\n{} ", &code[..40], &code[40..])).unwrap();
        assert_eq!(
            (read.id, read.token, read.vault, read.server.as_str()),
            (shown.id, shown.token, shown.vault, "https://x")
        );
        let message = request(3, "iPhone");
        let sealed = read.seal(MailSide::Request, &message).unwrap();
        assert_eq!(shown.open::<JoinRequest>(MailSide::Request, &sealed).unwrap(), message);
        assert!(shown.open::<JoinRequest>(MailSide::Response, &sealed).is_err(), "a request is not a response");
        assert_eq!(shown.check_number(&message), read.check_number(&message));
        assert_ne!(shown.check_number(&message), read.check_number(&request(4, "iPhone")));
        let other = Mailbox::new("https://x".into(), VaultId([1; 16]), Secret([9; 32]));
        assert!(other.open::<JoinRequest>(MailSide::Request, &sealed).is_err());
        for wrong in ["", "noter-pair-1.", "noter-pair-2.AAAA", &code[..30]] {
            assert!(matches!(Mailbox::from_code(wrong), Err(SyncProblem::InvalidCode)));
        }
    }

    /// The vector of 32 bytes `7f` from the BIP-39 reference list.
    #[test]
    fn bip39_known_answer() {
        let words = "legal winner thank year wave sausage worth useful legal winner thank year wave sausage worth useful legal winner thank year wave sausage worth title";
        assert_eq!(words_of(&Secret([0x7f; 32])).unwrap(), words);
        assert_eq!(read_words(&format!("  {}\n", words.to_uppercase())).unwrap().0, [0x7f; 32]);
        for wrong in [
            words.replace("title", "useful"),
            words.replace("legal", "legall"),
            words.replace(" title", ""),
            "legal winner thank year wave sausage worth useful legal winner thank yellow".into(),
        ] {
            assert_eq!(read_words(&wrong).err(), Some(SyncProblem::InvalidWords));
        }
    }

    #[test]
    fn a_device_secret_survives_the_keychain() {
        let text = device_secret_text(&Secret([5; 32]));
        assert_eq!(read_device_secret(&text).unwrap().0, [5; 32]);
        assert_eq!(read_device_secret("noter-device-1.AAAA").err(), Some(SyncProblem::WrongSecret));
        assert_eq!(read_device_secret(&"legal ".repeat(24)).err(), Some(SyncProblem::WrongSecret));
    }
}
