//! What to do with one file, from three facts: what was agreed last, what is here and what is on the server.

use noter_sync_protocol::Hash;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Local {
    Absent,
    File(Hash),
    /// Not downloaded by another sync service, or not readable. Never taken for a deletion.
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Step {
    /// Both sides have the same.
    Agree,
    /// Leave both sides alone.
    Leave,
    /// The server's version, or its deletion, comes here.
    Receive,
    /// The version here, or its deletion, goes to the server.
    Send,
    /// Both sides changed the content.
    Merge,
}

/// An edit wins over a deletion, because a deleted note can be deleted again but writing cannot be repeated.
pub fn step(base: Option<Hash>, local: Local, remote: Option<Hash>) -> Step {
    let local = match local {
        Local::Unknown => return Step::Leave,
        Local::Absent => None,
        Local::File(hash) => Some(hash),
    };
    if local == remote {
        Step::Agree
    } else if local == base {
        Step::Receive
    } else if remote == base {
        Step::Send
    } else if local.is_none() {
        Step::Receive
    } else if remote.is_none() {
        Step::Send
    } else {
        Step::Merge
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_combination() {
        let [a, b, c] = [1, 2, 3].map(|n| Hash([n; 32]));
        let is = |hash| Local::File(hash);
        for (base, local, remote, want) in [
            (None, Local::Absent, None, Step::Agree),
            (None, Local::Absent, Some(a), Step::Receive),
            (None, is(a), None, Step::Send),
            (None, is(a), Some(a), Step::Agree),
            (None, is(a), Some(b), Step::Merge),
            (Some(a), is(a), Some(a), Step::Agree),
            (Some(a), is(a), Some(b), Step::Receive),
            (Some(a), is(a), None, Step::Receive),
            (Some(a), is(b), Some(a), Step::Send),
            (Some(a), is(b), Some(b), Step::Agree),
            (Some(a), is(b), Some(c), Step::Merge),
            (Some(a), is(b), None, Step::Send),
            (Some(a), Local::Absent, Some(a), Step::Send),
            (Some(a), Local::Absent, Some(b), Step::Receive),
            (Some(a), Local::Absent, None, Step::Agree),
        ] {
            assert_eq!(step(base, local, remote), want, "{base:?} {local:?} {remote:?}");
        }
        for remote in [None, Some(a), Some(b)] {
            for base in [None, Some(a)] {
                assert_eq!(step(base, Local::Unknown, remote), Step::Leave);
            }
        }
    }
}
