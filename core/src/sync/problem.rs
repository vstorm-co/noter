/// Why encrypted sync could not do something. Notes on this device are never changed because of any of these.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Enum, serde::Serialize)]
#[serde(tag = "kind", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum SyncProblem {
    #[error("it is off for this folder")]
    Off,
    #[error("it is already on for this folder")]
    AlreadyOn,
    /// Call `sync_unlock` with the secret from the keychain.
    #[error("the secret of this device is missing")]
    Locked,
    #[error("this secret belongs to another folder or device")]
    WrongSecret,
    #[error("the address must start with https://")]
    InvalidAddress,
    /// Nothing is known about a change that was being sent. Sync again.
    #[error("no answer from the server: {detail}")]
    Offline { detail: String },
    #[error("the server answered in a way Noter does not understand: {detail}")]
    UnexpectedAnswer { detail: String },
    #[error("the server did not accept the sign-up password")]
    SignupRefused,
    /// Another device removed this one, or the server does not know it.
    #[error("this device is not on the list of devices")]
    NotMember,
    #[error("the notes are not on the server")]
    RemoteMissing,
    #[error("the server has no more room for these notes")]
    Full,
    #[error("the clock of this device or of the server is wrong")]
    WrongClock,
    /// The server showed an older or a different line of changes than before.
    #[error("the server returned older or different data than this device has already seen")]
    RolledBack,
    /// Wrong key, changed data or missing data. They cannot be told apart.
    #[error("data from the server is damaged or was changed: {what}")]
    Damaged { what: String },
    #[error("the data was written by a newer version of Noter")]
    NewerFormat,
    #[error("other devices kept changing the notes; try again")]
    Busy,
    #[error("this is not a pairing code")]
    InvalidCode,
    #[error("the pairing code has expired")]
    CodeExpired,
    /// If no other device of yours used it, somebody else did: do not approve the request.
    #[error("the pairing code was already used")]
    CodeUsed,
    #[error("no device is waiting to be paired")]
    NoPairing,
    /// A word is misspelled, missing or in the wrong place.
    #[error("these are not recovery words")]
    InvalidWords,
    #[error("the server has no notes for these recovery words")]
    UnknownWords,
    #[error("this device or name cannot be used here")]
    InvalidDevice,
    #[error("the system gave no random numbers")]
    NoRandomness,
}
