//! Git sync between two vaults through a real bare repository.

#![allow(clippy::unwrap_used, reason = "a failed step should fail the test")]

use std::{fs, path::Path, process::Command};

use noter_core::{GitOutcome, MergeChunk, Noter, Side};
use tempfile::TempDir;

struct Device {
    vault: TempDir,
    _data: TempDir,
    noter: Noter,
}

fn git(folder: &Path, args: &[&str]) -> String {
    let output = Command::new("git").arg("-C").arg(folder).args(args).output().unwrap();
    assert!(output.status.success(), "{args:?}: {}", String::from_utf8_lossy(&output.stderr));
    String::from_utf8_lossy(&output.stdout).into_owned()
}

fn device(remote: Option<&Path>) -> Device {
    let (vault, data) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let noter = Noter::open(vault.path().to_str().unwrap().into(), data.path().to_str().unwrap().into()).unwrap();
    noter.git_connect(remote.map(|r| r.to_str().unwrap().into())).unwrap();
    git(vault.path(), &["config", "user.name", "Test"]);
    git(vault.path(), &["config", "user.email", "test@example.com"]);
    Device { vault, _data: data, noter }
}

fn pair() -> (TempDir, Device, Device) {
    let remote = tempfile::tempdir().unwrap();
    git(remote.path(), &["init", "-q", "--bare", "-b", "main"]);
    let (a, b) = (device(Some(remote.path())), device(Some(remote.path())));
    (remote, a, b)
}

impl Device {
    fn write(&self, path: &str, text: &str) {
        fs::write(self.vault.path().join(path), text).unwrap();
    }
    fn disk(&self, path: &str) -> String {
        fs::read_to_string(self.vault.path().join(path)).unwrap()
    }
    fn sync(&self) -> GitOutcome {
        self.noter.git_sync().unwrap()
    }
}

#[test]
fn notes_travel_and_independent_edits_merge() {
    let (_remote, a, b) = pair();
    a.write("n.md", "a\nb\nc\nd\ne\n");
    assert_eq!(a.sync(), GitOutcome::Synced);
    assert_eq!(b.sync(), GitOutcome::Synced);
    a.write("n.md", "A\nb\nc\nd\ne\n");
    b.write("n.md", "a\nb\nc\nd\nE\n");
    assert_eq!(a.sync(), GitOutcome::Synced);
    assert_eq!(b.sync(), GitOutcome::Synced);
    assert_eq!(a.sync(), GitOutcome::Synced);
    assert_eq!(a.disk("n.md"), "A\nb\nc\nd\nE\n");
    assert_eq!(b.disk("n.md"), a.disk("n.md"));
}

#[test]
fn a_conflict_stays_readable_and_can_be_resolved() {
    let (_remote, a, b) = pair();
    a.write("Zażółć.md", "start\n");
    a.write("other.md", "start\n");
    a.sync();
    b.sync();
    for (device, text) in [(&a, "from a\n"), (&b, "from b\n")] {
        device.write("Zażółć.md", text);
        device.write("other.md", text);
    }
    a.sync();
    assert_eq!(b.sync(), GitOutcome::Conflicts { count: 2 });
    assert_eq!(b.disk("Zażółć.md"), "from b\n");
    assert_eq!(b.sync(), GitOutcome::Conflicts { count: 2 });

    let conflicts = b.noter.git_conflicts().unwrap();
    let conflict = conflicts.iter().find(|c| c.path == "Zażółć.md").unwrap();
    assert!(matches!(&conflict.chunks[0], MergeChunk::Conflict { base, ours, theirs }
        if base == "start" && ours == "from b" && theirs == "from a"));
    b.noter.git_resolve_with_text("Zażółć.md".into(), "from both\n".into()).unwrap();
    b.noter.git_resolve_with_side("other.md".into(), Side::Theirs).unwrap();
    assert_eq!(b.sync(), GitOutcome::Synced);
    a.sync();
    assert_eq!(a.disk("Zażółć.md"), "from both\n");
    assert_eq!(b.disk("other.md"), "from a\n");
}

#[test]
fn deleting_against_editing_is_a_choice() {
    let (_remote, a, b) = pair();
    a.write("n.md", "start\n");
    a.write("m.md", "start\n");
    a.sync();
    b.sync();
    for name in ["n.md", "m.md"] {
        a.write(name, "edited\n");
        fs::remove_file(b.vault.path().join(name)).unwrap();
    }
    a.sync();
    assert_eq!(b.sync(), GitOutcome::Conflicts { count: 2 });
    let conflicts = b.noter.git_conflicts().unwrap();
    assert!(
        conflicts.iter().all(|c| c.ours.is_none() && c.theirs.as_deref() == Some("edited\n") && c.chunks.is_empty())
    );
    b.noter.git_resolve_with_side("n.md".into(), Side::Theirs).unwrap();
    b.noter.git_resolve_with_side("m.md".into(), Side::Ours).unwrap();
    assert_eq!(b.sync(), GitOutcome::Synced);
    assert_eq!(b.disk("n.md"), "edited\n");
    assert!(!b.vault.path().join("m.md").exists());
}

#[test]
fn aborting_returns_the_local_text() {
    let (_remote, a, b) = pair();
    a.write("n.md", "start\n");
    a.sync();
    b.sync();
    a.write("n.md", "a\n");
    b.write("n.md", "b\n");
    a.sync();
    b.sync();
    b.noter.git_abort_merge().unwrap();
    assert_eq!(b.disk("n.md"), "b\n");
    assert_eq!(b.noter.git_status().unwrap().conflicts, 0);
}

#[test]
fn trash_and_secrets_are_not_committed_and_hooks_do_not_run() {
    let a = device(None);
    let hook = a.vault.path().join(".git/hooks/pre-commit");
    fs::create_dir_all(hook.parent().unwrap()).unwrap();
    fs::write(&hook, "#!/bin/sh\ntouch hook-ran\n").unwrap();
    use std::os::unix::fs::PermissionsExt;
    fs::set_permissions(&hook, fs::Permissions::from_mode(0o755)).unwrap();
    a.write("n.md", "x");
    a.write("gone.md", "x");
    a.write(".env", "KEY=1");
    a.noter.refresh().unwrap();
    a.noter.delete("gone.md".into()).unwrap();
    assert_eq!(a.sync(), GitOutcome::LocalOnly);
    assert_eq!(git(a.vault.path(), &["ls-files"]), "n.md\n");
    assert!(!a.vault.path().join("hook-ran").exists());
}

#[test]
fn a_parent_repository_is_not_touched() {
    let parent = tempfile::tempdir().unwrap();
    git(parent.path(), &["init", "-q"]);
    let vault = parent.path().join("notes");
    fs::create_dir(&vault).unwrap();
    let data = tempfile::tempdir().unwrap();
    let noter = Noter::open(vault.to_str().unwrap().into(), data.path().to_str().unwrap().into()).unwrap();
    assert!(!noter.git_status().unwrap().connected);
    assert!(noter.git_sync().is_err());
}
