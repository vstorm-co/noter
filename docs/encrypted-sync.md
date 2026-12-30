# Encrypted sync (experimental)

!!! danger "Not reviewed"
    Nobody outside the project has checked this design or its code. It is off by default. The Mac and the iPhone
    app have a screen for it, the Windows and Linux app does not.
    Do not rely on it for notes whose disclosure would hurt you, and keep a backup.

Notes sync through a server that you can run yourself. They are encrypted on your device, and the server keeps only
ciphertext. Changes from two devices are merged on the device, by the same rules as everywhere else in Noter.

## Turn it on

Run the server first, see [Run a server](#run-a-server). Then open **Settings › Synchronization** on the Mac, or **Settings › Encrypted
sync** on the iPhone.

- **First device:** give the address and the password of the server. Write down the 24 recovery words: they are shown once.
- **Another device:** choose **Add a device** on the first one and copy its code to the new one. Compare the number on both screens
  before you confirm.
- **No device left:** use the recovery words.

Noter syncs a few seconds after you stop writing and every three minutes. When the same line was changed on two devices, a warning
appears in the corner of the sidebar and you choose what stays. When many files are gone from the folder at once, Noter sends
nothing until you confirm.

This page describes what is protected, what is not, and how it works. It is written for a reviewer.

## What it protects

| Who | Can learn | Cannot do |
|---|---|---|
| Someone on the network | the address of the server, when you sync, about how much data moves | read or change anything, as long as TLS holds |
| The server, or someone who copies its disk | see the next section | read names, folders, text or attachments; change, swap or add notes without a device noticing |
| A removed device | everything it could read before, and what was written before its removal | read later changes, or write, except as described in [Removing a lost device](#removing-a-lost-device) |
| A device on the list | everything | nothing is withheld from it. It can also remove other devices, replace the recovery words and delete the server copy |
| Someone with the recovery words | everything, and can add a device | |

A device on the list is trusted with the content of notes, but not with the rest of the disk: a path that leaves the notes
folder, or points into `.git` or `.noter`, is refused.

### What the server knows

- how many devices there are, their public keys, when each was added, and which entry is the recovery words. Device names are
  encrypted.
- the IP address of each device, when it syncs, and which device wrote which change
- how many objects there are and the size of each, rounded up. A small note counts as 1 KB; larger ones are at most 12 %
  longer than they are. A file over 4 MB is split, so its size is known to within that rounding.
- roughly how many files there are, and how many changed in one sync
- that a file has the same content as an earlier one, when both were sent under the same key. It cannot tell what the content
  is, or test a guess.
- which objects a new device downloads, and in which order

### What it does not have

Signal protects a message with a key that is erased after use. This design keeps old notes readable on purpose, so it cannot do that.

- **No forward secrecy.** Whoever gets the current key of the vault can read everything on the server, also the oldest.
- **No recovery after a break-in.** Someone who copied the secret of a device can read everything until you remove that device.
  Nothing heals by itself.
- **No protection on the device.** Notes are plain files, and `sync.db` beside the index has their last synced texts. FileVault and the
  lock of the phone protect those.
- **No deniability.** Changes are signed by the device that made them.
- **Not safe from a future quantum computer.** Keys are wrapped with X25519. Someone who records the server's data today could open
  it with such a computer later.
- **No promise of delivery.** The server can delete everything, or show nothing new. Your notes stay in the folder, but devices drift
  apart.

## Keys

All keys are 32 bytes. `HKDF` is HKDF-SHA256. `context(purpose, parts…)` puts the length of every part before it, as 8 bytes big-endian, so two
different lists never give the same bytes.

| Key | Where it comes from | Where it is kept |
|---|---|---|
| Device secret | the random generator of the system | the system keychain. The core returns it once and writes it nowhere |
| Signing, sign-in and wrapping key of a device | HKDF from the device secret | memory |
| Recovery secret | random; shown as 24 words (BIP-39, English) | on paper, by you |
| Vault key | random, new for each *epoch* | on the server, wrapped for each member |
| Keys for objects, object ids, heads, device names, the older vault key | HKDF from the vault key, with the vault id as salt | memory |

An epoch is the time between two changes of the list of members. Each one starts with a signed **key record**:

- it lists the members, the hash of the record before it, and the newest head at that moment
- it has the new vault key wrapped for each member with HPKE (RFC 9180, base mode, X25519, HKDF-SHA256, ChaCha20-Poly1305). `info` names
  the vault, the epoch and the member
- it has the vault key of the epoch before, sealed with the new one. A new device can therefore read old notes, and a removed one
  gets no newer key
- a member of the record before it signs it. The first one is signed by its own only device

A record that brings new recovery words is also signed by them. The words are a member of their own kind: they can read and add a device,
but a head signed by them is refused.

The key that signs in to the server is separate from the one that signs notes. The server never receives a secret; the sign-up password only
allows a new vault and protects no notes.

### Primitives

| Use | Primitive | Crate |
|---|---|---|
| Encryption | XChaCha20-Poly1305, random 192-bit nonce | `chacha20poly1305` |
| Signatures | Ed25519, strict verification | `ed25519-dalek` |
| Wrapping keys | HPKE | `hpke` |
| Derivation, ids | HKDF, HMAC, SHA-256 | `hkdf`, `hmac`, `sha2` |
| Words | BIP-39 | `bip39` |
| TLS | rustls with aws-lc-rs; certificates checked by the system | `ureq` |

None of these is home-made. How far others have checked them differs. NCC Group audited an earlier version of `chacha20poly1305`. Quarkslab
[reviewed the dalek libraries](https://blog.quarkslab.com/security-audit-of-dalek-libraries.html) in 2019, also in earlier versions. `hpke` says
that nobody has paid for an audit; Cloudflare [reviewed version 0.8](https://blog.cloudflare.com/using-hpke-to-encrypt-request-payloads/)
internally. We found no audit of `bip39` or the HKDF and HMAC crates.

## Formats

Everything starts with a version, now 1. A device that meets a higher one says so and stops; it does not guess. Records, heads and pages are JSON,
and signatures cover their exact bytes.

**Object** (`PUT /v1/vaults/{vault}/objects/{id}`): a piece of a file of up to 4 MB, or a page of the list of files.

```text
version (1)  kind (1)  epoch (4)  nonce (24)  ciphertext  tag (16)
plaintext      = length (4)  data  zeros
associated     = context("noter-sync/1/object", vault, epoch, kind, id)
id             = HMAC-SHA256(object id key, kind, data)
```

- The id is made from the content with a secret key. A repeated upload changes nothing, and a device checks after opening that the id fits. This also
  ties the ciphertext to one key, which Poly1305 does not.
- The zeros follow Padmé: at least 1 KB, then at most 12 % more.

**Page**: a list of files with path, size, SHA-256 and the objects of each. Where a page ends follows from the paths, so one changed note replaces one
page of about 128 files.

**Head**: names the pages. Its plaintext is padded to 4 KB or more, signed by the device, and sealed with its number and epoch as associated data.
It has:

- a number, one higher than the head before, and the hash of that head
- for each device, the newest head of it that the author knew (`seen`)

**Pairing code**: `noter-pair-1.` and base64url of the server address, the vault id and 256 random bits.

## Rollback, forks and withholding

The server swaps the head only when the number before it and the epoch are the ones the device saw. Of two devices, one wins and the other
fetches, merges and tries again.

A device does not trust the server about order. It keeps the newest head and record it has seen, and refuses with *RolledBack*:

- a lower number, or another head with the same number
- a head whose author did not know everything this device has seen. A server that showed two devices different lines of changes cannot join them again
- a head signed under an old epoch that the next record does not name. A removed device still has that key
- no head, when there was one

What cannot be detected:

- a server that **stops showing changes**, or keeps two devices apart forever. The list of devices shows when each last changed something; that is the
  only sign.
- an old state shown to a device that starts from the **recovery words**, because it has seen nothing before. It notices only heads that are
  older than the newest record it is shown. A device added with a code learns the current record from the other device.

## Adding a device

1. A device on the list shows a code, as text or a QR code. The code opens a mailbox on the server for ten minutes.
2. The new device makes its own keys and puts the public ones in the mailbox, sealed with a key from the code. Each side can be written once.
3. Both screens show the same six digits, made from the code and the new keys. You compare them.
4. The first device adds the new one in a new record and puts the hash of this record in the mailbox.
5. The new device accepts only a chain of records that contains this hash.

The secret of the new device never leaves it. The server sees the mailbox but not the code.

**The code is as good as a key until you compare the digits.** Someone who photographs it can answer first. Then your device gets *CodeUsed*, or the digits
differ: do not approve. Someone who has the code *and* controls the server can try keys until six digits agree, which takes about a million tries. Show
the code only to your own camera.

## Recovery

The 24 words are the only way back when all devices are lost. They hold 256 random bits, so they need no slow hashing. Nobody can reset them.

Entering them on a new device adds it as a member; the lost ones stay on the list until you remove them. If someone may have seen the words, replace
them. The old ones then open nothing written later, but whoever copied the server's data before can still read that copy.

## Removing a lost device

Removing makes a new vault key that the lost device does not get, and the server stops answering it.

- It keeps the notes that are on it. Nothing is erased remotely.
- It can still open what was written before, if someone gives it the server's data.
- **Someone who took it while it was unlocked is a full member until then.** They can remove your devices first. Removing it quickly matters.
- **If the server helps the thief**, it can hide the new record from your other devices. They keep writing with the old key, which the thief has, until
  they see the record. Check the list of devices on each one after a removal.
- If the thief could have seen the recovery words, replace them too.

## Merging and what protects your notes

For each file, a device compares the version last agreed, the one in the folder and the one on the server.

| Here | On the server | Result |
|---|---|---|
| changed | the same | sent |
| the same | changed | replaced; the text before goes to the history, another file to the trash |
| changed | changed, in other lines | merged; the text before goes to the history |
| changed | changed, in the same lines | the folder keeps its version, and the other waits for your choice |
| changed, not text | changed | both stay: `picture (other device).png` |
| changed | deleted, or the other way round | the edit stays |
| the same | deleted | goes to the trash |

- A missing vault, a damaged list, a wrong key or a rollback is an error. It changes nothing in the folder.
- A damaged file is left alone and named in the result; the rest syncs.
- When more than five files and more than half of them are gone here, nothing is sent until you confirm. A disk that is not connected looks the same.
- A file that iCloud has not downloaded is not a deleted file.
- An interrupted sync can be repeated at any point. Files arrive in a hidden temporary file, are checked, and then replace the old one.
- Objects that no file uses are removed from the server after a week.

## Limits

- Empty folders, the version history and the trash are not synced.
- Use one kind of sync for a folder. Encrypted sync together with iCloud Drive or Git may produce extra merges.
- Up to 64 members. The server's default room is 10 GB for a vault.
- A sync has no progress and cannot be cancelled. A larger file starts again at the first piece the server does not have.
- A damaged object is not repaired by itself. Save the file again on a device that has it.
- Two files whose names differ only in upper and lower case, or in how accents are stored, cannot both exist on a Mac; one is skipped.
- When the answer to *create* is lost, an empty vault stays on the server.
- A clock that is wrong by more than 15 minutes stops the sync with a message.

## Run a server

One program, one folder. It speaks plain HTTP and needs a reverse proxy with HTTPS in front of it; Noter refuses `http://` except on this computer.

```bash
cd core
cargo build --release --locked -p noter-sync-server
NOTER_SYNC_PASSWORD="$(openssl rand -base64 24)" target/release/noter-sync-server
```

Or with Docker, also from `core`:

```bash
docker build -f server/Dockerfile -t noter-sync-server .
docker run -d -p 127.0.0.1:8480:8480 -v noter-sync:/data --env-file sync.env noter-sync-server
```

| Setting | Default | Meaning |
|---|---|---|
| `NOTER_SYNC_PASSWORD` | none, required | at least 16 characters; needed only to create a vault |
| `NOTER_SYNC_DATA` | `noter-sync-data` (`/data` in Docker) | folder for the database and the objects |
| `NOTER_SYNC_LISTEN` | `127.0.0.1:8480` | address and port |
| `NOTER_SYNC_QUOTA_MB` | `10240` | room for one vault |

- The proxy must allow bodies of 5 MB and must not change paths. `/health` answers `ok`. There is no limit on requests per address; set one in the proxy.
- Stop the server before copying its folder. **Restoring an older copy looks like a rollback**, and every device will refuse it. Then turn sync off on
  each device, create a new vault and pair the devices again. The notes are in their folders.

## For the screens

The calls are in `core/src/sync/mod.rs`. They wait for the network, so make them outside the main actor.

| Screen | Calls |
|---|---|
| Turn on | `syncCreate` returns the device secret and the words. Save the secret in the keychain (this device only) first, then show the words and ask for two of them |
| Start of the app | `syncStatus`; when it is `locked`, `syncUnlock` with the secret |
| Sync | `syncNow(false)` on start, after saving with a pause, and every few minutes. Save the open note first. On `manyDeletions`, ask, then `syncNow(true)` |
| Result | `changed` files are read again; `skipped` and `conflicts` are shown |
| Conflicts | `syncConflicts` gives the same type as Git. `syncResolveWithSide`, `syncResolveWithText`, then sync |
| Add a device | `syncPairingCode`, ask `syncPairingRequest` every second or two, show the name and digits, `syncApprovePairing` or `syncCancelPairing` |
| Join | `syncJoin` returns the digits, then `syncFinishJoin` until it returns the secret for the keychain |
| Recover | `syncRecover` returns the secret for the keychain |
| Devices | `syncDevices`, `syncRemoveDevice` |
| Words | `syncReplaceRecoveryWords`. **After an error the old words may be dead**: say so and repeat |
| Turn off | `syncTurnOff` and delete the secret. `syncDeleteServerCopy` is for all devices and needs a confirmation |

The screen that turns it on has to say that sync is experimental and that nobody outside the project has reviewed it. On the iPhone, reads and writes go through file
coordination, so `syncNow` has to run inside it as other calls do.

## Questions for a reviewer

1. Is the chain of key records sound: who may sign, the link to the head, and the start from a record hash or from the words?
2. Any member can remove any other. Should removal need the recovery words, or a delay?
3. Are six digits enough, when the code itself has 256 bits? Should the keys be committed to before the digits are shown?
4. Is an HMAC of the content as object id acceptable, given that it shows equal content within one epoch? Does it give the key commitment we rely on?
5. Is the rule for continuing a head (`seen`) enough to find forks? What should a device do about withholding?
6. HPKE in base mode with the author proved only by the signature on the record: is anything missing?
7. Requests are signed with method, path, time and body, but not the name of the server or a nonce. Is a repeat within 15 minutes harmless in every case?
8. Is what the server learns acceptable: sizes, times, equal content, the graph of devices?
9. Should keys be wrapped with a hybrid such as X-Wing before anyone depends on this?
10. Is it right that recovery words can read everything forever, or should old epochs be closed at some point?
11. Secrets are erased from memory where the crates allow it. Copies in JSON, Swift strings and the allocator remain. Does that matter here?
