//! Keys and sealing. Only published constructions: XChaCha20-Poly1305, HKDF and HMAC with SHA-256, Ed25519, and HPKE
//! (RFC 9180) with X25519. Formats and reasons are in `docs/encrypted-sync.md`.

use chacha20poly1305::{
    XChaCha20Poly1305, XNonce,
    aead::{Aead, KeyInit, Payload},
};
use ed25519_dalek::SigningKey;
use hkdf::Hkdf;
use hmac::{Hmac, Mac};
use hpke::{Deserializable, Kem as _, OpModeR, OpModeS, Serializable, aead::ChaCha20Poly1305, kdf::HkdfSha256};
use noter_sync_protocol::{MemberId, MemberKeys, MemberKind, ObjectId, PublicKey, VaultId, context};
use sha2::Sha256;
use zeroize::{Zeroize, ZeroizeOnDrop, Zeroizing};

use super::problem::SyncProblem;

type Kem = hpke::kem::X25519HkdfSha256;
type Outcome<T> = Result<T, SyncProblem>;

const NONCE: usize = 24;
const ENCAPSULATED: usize = 32;
/// The largest piece of a file in one object. With the length before it, a full piece fills 4 MiB exactly.
pub const CHUNK: usize = 4 * 1024 * 1024 - LENGTH;
const LENGTH: usize = 4;
const OBJECT_VERSION: u8 = 1;
const OBJECT_HEADER: usize = 6;

pub fn random<const N: usize>() -> Outcome<[u8; N]> {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).map_err(|_| SyncProblem::NoRandomness)?;
    Ok(bytes)
}

#[derive(Clone, Zeroize, ZeroizeOnDrop)]
pub struct Secret(pub [u8; 32]);

impl Secret {
    pub fn random() -> Outcome<Self> {
        random().map(Self)
    }

    /// HKDF-SHA256. `salt` is the vault, or empty for keys that exist before one is known.
    pub fn derive(&self, salt: &[u8], purpose: &str) -> Self {
        let mut out = Self([0; 32]);
        if Hkdf::<Sha256>::new(Some(salt), &self.0)
            .expand(&context("noter-sync/1", &[purpose.as_bytes()]), &mut out.0)
            .is_err()
        {
            unreachable!("HKDF gives up to 8160 bytes");
        }
        out
    }

    pub fn mac(&self, parts: &[&[u8]]) -> [u8; 32] {
        let Ok(mut mac) = <Hmac<Sha256> as hmac::KeyInit>::new_from_slice(&self.0) else {
            unreachable!("HMAC takes keys of any length")
        };
        for part in parts {
            mac.update(part);
        }
        mac.finalize().into_bytes().into()
    }
}

/// `nonce || ciphertext || tag`. The nonce is random: 192 bits do not repeat in practice.
pub fn seal(key: &Secret, about: &[u8], plain: &[u8]) -> Outcome<Vec<u8>> {
    let nonce: [u8; NONCE] = random()?;
    let sealed = XChaCha20Poly1305::new(&key.0.into())
        .encrypt(&XNonce::from(nonce), Payload { msg: plain, aad: about })
        .map_err(|_| SyncProblem::Damaged { what: "a message is too long".to_owned() })?;
    Ok([nonce.as_slice(), &sealed].concat())
}

/// None when the key, `about` or any bit of `sealed` is not what it was.
pub fn open(key: &Secret, about: &[u8], sealed: &[u8]) -> Option<Zeroizing<Vec<u8>>> {
    let (nonce, sealed) = sealed.split_first_chunk::<NONCE>()?;
    let payload = Payload { msg: sealed, aad: about };
    XChaCha20Poly1305::new(&key.0.into()).decrypt(&XNonce::from(*nonce), payload).ok().map(Zeroizing::new)
}

/// Padmé: at most 12 % longer, and only the rough size stays visible. `at_least` hides how short a short text is.
fn padded_length(length: usize, at_least: usize) -> usize {
    let length = length.max(at_least).max(2);
    let exponent = length.ilog2();
    let mask = (1 << (exponent - (exponent.ilog2() + 1).min(exponent))) - 1;
    (length + mask) & !mask
}

pub fn pad(data: &[u8], at_least: usize) -> Zeroizing<Vec<u8>> {
    let mut out = Zeroizing::new(Vec::with_capacity(padded_length(LENGTH + data.len(), at_least)));
    out.extend((data.len() as u32).to_be_bytes());
    out.extend(data);
    out.resize(padded_length(LENGTH + data.len(), at_least), 0);
    out
}

pub fn unpad(padded: &[u8]) -> Option<&[u8]> {
    let (length, rest) = padded.split_first_chunk::<LENGTH>()?;
    let (data, zeros) = rest.split_at_checked(u32::from_be_bytes(*length) as usize)?;
    zeros.iter().all(|byte| *byte == 0).then_some(data)
}

/// What an object holds. Part of its id and of what its seal covers, so one kind cannot stand for another.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ObjectKind {
    File = 1,
    Page = 2,
}

/// The key of an epoch and those made from it, each for one use.
pub struct EpochKeys {
    pub root: Secret,
    pub head: Secret,
    pub names: Secret,
    pub older: Secret,
    object: Secret,
    object_id: Secret,
}

impl EpochKeys {
    pub fn new(vault: &VaultId, root: Secret) -> Self {
        let key = |purpose| root.derive(&vault.0, purpose);
        Self {
            head: key("head"),
            names: key("names"),
            older: key("older-key"),
            object: key("object"),
            object_id: key("object-id"),
            root,
        }
    }

    /// The same content has the same id within an epoch, so a repeated upload changes nothing. Without the key the id
    /// says nothing about the content.
    pub fn object_id(&self, kind: ObjectKind, data: &[u8]) -> ObjectId {
        ObjectId(self.object_id.mac(&[&[kind as u8], data]))
    }

    pub fn seal_object(
        &self,
        vault: &VaultId,
        epoch: u32,
        kind: ObjectKind,
        data: &[u8],
    ) -> Outcome<(ObjectId, Vec<u8>)> {
        let id = self.object_id(kind, data);
        let sealed = seal(&self.object, &object_context(vault, epoch, kind, &id), &pad(data, 1024))?;
        let mut out = Vec::with_capacity(OBJECT_HEADER + sealed.len());
        out.extend([OBJECT_VERSION, kind as u8]);
        out.extend(epoch.to_be_bytes());
        out.extend(sealed);
        Ok((id, out))
    }

    pub fn open_object(
        &self,
        vault: &VaultId,
        epoch: u32,
        kind: ObjectKind,
        id: &ObjectId,
        sealed: &[u8],
    ) -> Outcome<Zeroizing<Vec<u8>>> {
        let damaged = || SyncProblem::Damaged { what: format!("object {id}") };
        let (header, sealed) = sealed.split_first_chunk::<OBJECT_HEADER>().ok_or_else(damaged)?;
        if header[0] > OBJECT_VERSION {
            return Err(SyncProblem::NewerFormat);
        }
        let plain = open(&self.object, &object_context(vault, epoch, kind, id), sealed).ok_or_else(damaged)?;
        let data = unpad(&plain).ok_or_else(damaged)?;
        // The cipher does not commit to its key; the id does commit to key and content.
        if self.object_id(kind, data) != *id || header[1] != kind as u8 || header[2..] != epoch.to_be_bytes() {
            return Err(damaged());
        }
        Ok(Zeroizing::new(data.to_vec()))
    }
}

fn object_context(vault: &VaultId, epoch: u32, kind: ObjectKind, id: &ObjectId) -> Vec<u8> {
    context("noter-sync/1/object", &[&vault.0, &epoch.to_be_bytes(), &[kind as u8], &id.0])
}

/// The private keys of a device or of the recovery words, all made from one secret of 32 bytes.
pub struct Identity {
    pub kind: MemberKind,
    pub sign: SigningKey,
    pub auth: SigningKey,
    kem: <Kem as hpke::Kem>::PrivateKey,
    pub keys: MemberKeys,
}

impl Identity {
    pub fn new(kind: MemberKind, secret: &Secret) -> Self {
        let holder: &[u8] = match kind {
            MemberKind::Device => b"device",
            MemberKind::Recovery => b"recovery",
        };
        let sign = SigningKey::from_bytes(&secret.derive(holder, "sign").0);
        let auth = SigningKey::from_bytes(&secret.derive(holder, "auth").0);
        let (kem, kem_public) = Kem::derive_keypair(&secret.derive(holder, "kem").0);
        let keys = MemberKeys {
            sign: PublicKey(sign.verifying_key().to_bytes()),
            auth: PublicKey(auth.verifying_key().to_bytes()),
            kem: PublicKey(kem_public.to_bytes().into()),
        };
        Self { kind, sign, auth, kem, keys }
    }

    pub fn id(&self) -> MemberId {
        self.keys.id()
    }

    pub fn unwrap_key(&self, vault: &VaultId, epoch: u32, wrapped: &[u8]) -> Option<Secret> {
        let (encapsulated, sealed) = wrapped.split_at_checked(ENCAPSULATED)?;
        let encapsulated = <Kem as hpke::Kem>::EncappedKey::from_bytes(encapsulated).ok()?;
        let info = wrap_info(vault, epoch, &self.id());
        let plain = hpke::single_shot_open::<ChaCha20Poly1305, HkdfSha256, Kem>(
            &OpModeR::Base,
            &self.kem,
            &encapsulated,
            &info,
            sealed,
            b"",
        );
        Some(Secret(Zeroizing::new(plain.ok()?).as_slice().try_into().ok()?))
    }
}

/// HPKE in base mode. Who made the key is proved by the signature of the record it is in.
pub fn wrap_key(vault: &VaultId, epoch: u32, member: &MemberKeys, key: &Secret) -> Outcome<Vec<u8>> {
    let refused = |_| SyncProblem::Damaged { what: "the key of a device".to_owned() };
    let public = <Kem as hpke::Kem>::PublicKey::from_bytes(&member.kem.0).map_err(refused)?;
    let info = wrap_info(vault, epoch, &member.id());
    let (encapsulated, sealed) =
        hpke::single_shot_seal::<ChaCha20Poly1305, HkdfSha256, Kem>(&OpModeS::Base, &public, &info, &key.0, b"")
            .map_err(refused)?;
    Ok([encapsulated.to_bytes().as_slice(), &sealed].concat())
}

fn wrap_info(vault: &VaultId, epoch: u32, member: &MemberId) -> Vec<u8> {
    context("noter-sync/1/epoch-key", &[&vault.0, &epoch.to_be_bytes(), &member.0])
}

#[cfg(test)]
mod tests {
    use data_encoding::HEXLOWER;

    use super::*;

    fn hex(text: &str) -> Vec<u8> {
        HEXLOWER.decode(text.replace([' ', '\n'], "").as_bytes()).unwrap()
    }

    fn secret(text: &str) -> Secret {
        Secret(hex(text).try_into().unwrap())
    }

    /// draft-irtf-cfrg-xchacha-03, appendix A.3.1.
    #[test]
    fn xchacha20_poly1305_known_answer() {
        let key = secret("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f");
        let sealed = hex("404142434445464748494a4b4c4d4e4f5051525354555657
            bd6d179d3e83d43b9576579493c0e939572a1700252bfaccbed2902c21396cbb731c7f1b0b4aa6440bf3a82f4eda7e39
            ae64c6708c54c216cb96b72e1213b4522f8c9ba40db5d945b11b69b982c1bb9e3f3fac2bc369488f76b2383565d3fff9
            21f9664c97637da9768812f615c68b13b52ec0875924c1c7987947deafd8780acf49");
        let plain = open(&key, &hex("50515253c0c1c2c3c4c5c6c7"), &sealed).unwrap();
        assert_eq!(
            plain.as_slice(),
            b"Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."
        );
    }

    /// RFC 5869, A.1, through the same calls as `derive`.
    #[test]
    fn hkdf_sha256_known_answer() {
        let mut out = [0; 42];
        let info = hex("f0f1f2f3f4f5f6f7f8f9");
        Hkdf::<Sha256>::new(Some(&hex("000102030405060708090a0b0c")), &[0x0b; 22]).expand(&info, &mut out).unwrap();
        assert_eq!(
            HEXLOWER.encode(&out),
            "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"
        );
    }

    /// RFC 4231, test case 1 with its key filled to a block, which HMAC does itself.
    #[test]
    fn hmac_sha256_known_answer() {
        let mut key = [0; 32];
        key[..20].fill(0x0b);
        assert_eq!(
            HEXLOWER.encode(&Secret(key).mac(&[b"Hi ", b"There"])),
            "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"
        );
    }

    /// RFC 9180, A.2.1: X25519, HKDF-SHA256, ChaCha20-Poly1305, base mode, sequence number 0.
    #[test]
    fn hpke_known_answer() {
        let private = <Kem as hpke::Kem>::PrivateKey::from_bytes(&hex(
            "8057991eef8f1f1af18f4a9491d16a1ce333f695d4db8e38da75975c4478e0fb",
        ))
        .unwrap();
        let encapsulated = <Kem as hpke::Kem>::EncappedKey::from_bytes(&hex(
            "1afa08d3dec047a643885163f1180476fa7ddb54c6a8029ea33f95796bf2ac4a",
        ))
        .unwrap();
        let plain = hpke::single_shot_open::<ChaCha20Poly1305, HkdfSha256, Kem>(
            &OpModeR::Base,
            &private,
            &encapsulated,
            &hex("4f6465206f6e2061204772656369616e2055726e"),
            &hex("1c5250d8034ec2b784ba2cfd69dbdb8af406cfe3ff938e131f0def8c8b60b4db21993c62ce81883d2dd1b51a28"),
            &hex("436f756e742d30"),
        );
        assert_eq!(plain.unwrap(), b"Beauty is truth, truth beauty");
    }

    #[test]
    fn a_seal_covers_key_context_and_every_bit() {
        let key = Secret([1; 32]);
        let sealed = seal(&key, b"about", b"text").unwrap();
        assert_eq!(open(&key, b"about", &sealed).unwrap().as_slice(), b"text");
        assert!(open(&Secret([2; 32]), b"about", &sealed).is_none());
        assert!(open(&key, b"other", &sealed).is_none());
        for at in 0..sealed.len() {
            let mut changed = sealed.clone();
            changed[at] ^= 1;
            assert!(open(&key, b"about", &changed).is_none(), "byte {at}");
            assert!(open(&key, b"about", &sealed[..at]).is_none(), "cut at {at}");
        }
        assert_ne!(sealed, seal(&key, b"about", b"text").unwrap(), "nonces differ");
    }

    #[test]
    fn an_object_is_bound_to_its_vault_epoch_kind_and_id() {
        let vault = VaultId([1; 16]);
        let keys = EpochKeys::new(&vault, Secret([1; 32]));
        let (id, sealed) = keys.seal_object(&vault, 3, ObjectKind::File, b"text").unwrap();
        let open = |keys: &EpochKeys, vault, epoch, kind, id| keys.open_object(vault, epoch, kind, id, &sealed);
        assert_eq!(open(&keys, &vault, 3, ObjectKind::File, &id).unwrap().as_slice(), b"text");
        assert!(open(&keys, &VaultId([2; 16]), 3, ObjectKind::File, &id).is_err());
        assert!(open(&keys, &vault, 4, ObjectKind::File, &id).is_err());
        assert!(open(&keys, &vault, 3, ObjectKind::Page, &id).is_err());
        assert!(open(&keys, &vault, 3, ObjectKind::File, &ObjectId([0; 32])).is_err());
        assert!(open(&EpochKeys::new(&vault, Secret([2; 32])), &vault, 3, ObjectKind::File, &id).is_err());
        let mut newer = sealed.clone();
        newer[0] = 2;
        assert_eq!(keys.open_object(&vault, 3, ObjectKind::File, &id, &newer), Err(SyncProblem::NewerFormat));
        for at in 1..OBJECT_HEADER {
            let mut changed = sealed.clone();
            changed[at] ^= 1;
            assert!(keys.open_object(&vault, 3, ObjectKind::File, &id, &changed).is_err());
        }
    }

    #[test]
    fn padding_is_small_reversible_and_checked() {
        for length in (0..3000).chain([CHUNK - 1, CHUNK]) {
            let data = vec![7; length];
            let padded = pad(&data, 64);
            assert_eq!(unpad(&padded), Some(data.as_slice()));
            assert!(padded.len() <= 64.max((length + 4) * 112 / 100 + 1), "{length} became {}", padded.len());
        }
        assert_eq!(pad(&[7; CHUNK], 1024).len(), 4 * 1024 * 1024);
        assert_eq!(pad(b"a", 1024).len(), pad(&[0; 900], 1024).len());
        assert_eq!(unpad(&[0, 0, 0, 9, 1]), None);
        assert_eq!(unpad(&[0, 0, 0, 1, 1, 1]), None);
        assert_eq!(unpad(&[0]), None);
    }

    #[test]
    fn a_wrapped_key_opens_only_for_its_member_vault_and_epoch() {
        let vault = VaultId([1; 16]);
        let (me, other) =
            (Identity::new(MemberKind::Device, &Secret([1; 32])), Identity::new(MemberKind::Device, &Secret([2; 32])));
        let wrapped = wrap_key(&vault, 1, &me.keys, &Secret([9; 32])).unwrap();
        assert_eq!(me.unwrap_key(&vault, 1, &wrapped).unwrap().0, [9; 32]);
        assert!(me.unwrap_key(&vault, 2, &wrapped).is_none());
        assert!(me.unwrap_key(&VaultId([2; 16]), 1, &wrapped).is_none());
        assert!(other.unwrap_key(&vault, 1, &wrapped).is_none());
        assert_ne!(me.id(), Identity::new(MemberKind::Recovery, &Secret([1; 32])).id());
    }
}
