//! Optional sync through the user's own repository and the installed `git`.
//! Never rebases, resets or force-pushes, and stores no credentials.

use std::{
    fs,
    path::Path,
    process::{Command, Stdio},
};

use crate::{
    error::{NoterError, Result},
    merge::{MergeChunk, three_way},
};

/// Local-only and secret files that must never be committed by an automatic sync.
const EXCLUDED: [&str; 3] = [".noter/", ".env", ".env.*"];

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct GitStatus {
    pub connected: bool,
    pub branch: String,
    pub remote: Option<String>,
    pub changed_files: u32,
    pub conflicts: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum GitOutcome {
    /// Saved in the local repository; there is no remote to send it to.
    LocalOnly,
    Synced,
    Conflicts {
        count: u32,
    },
}

/// One file changed on both sides. A missing side means it was deleted there.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct GitConflict {
    pub path: String,
    pub ours: Option<String>,
    pub theirs: Option<String>,
    /// Empty when a side is deleted or is not text: then only a whole side can be chosen.
    pub chunks: Vec<MergeChunk>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum Side {
    Ours,
    Theirs,
}

struct Output {
    ok: bool,
    stdout: Vec<u8>,
    stderr: String,
}

fn run(root: &Path, args: &[&str]) -> Result<Output> {
    let output = Command::new("git")
        // Opening a folder must not run code stored in it.
        .args([
            "-c",
            "core.hooksPath=/dev/null",
            "-c",
            "core.fsmonitor=false",
            "-c",
            "core.quotePath=false",
            "-c",
            "core.autocrlf=false",
        ])
        .args(["-c", "http.lowSpeedLimit=1000", "-c", "http.lowSpeedTime=30", "-c", "merge.conflictStyle=merge"])
        .arg("-C")
        .arg(root)
        .args(args)
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_EDITOR", "true")
        .env("LC_ALL", "C")
        .stdin(Stdio::null())
        .output()
        .map_err(|e| NoterError::Git { detail: format!("cannot start git: {e}") })?;
    Ok(Output {
        ok: output.status.success(),
        stdout: output.stdout,
        stderr: String::from_utf8_lossy(&output.stderr).trim().to_owned(),
    })
}

fn git(root: &Path, args: &[&str]) -> Result<String> {
    let output = run(root, args)?;
    if !output.ok {
        let detail = if output.stderr.is_empty() { format!("git {} failed", args[0]) } else { output.stderr };
        return Err(NoterError::Git { detail });
    }
    Ok(String::from_utf8_lossy(&output.stdout).trim_end().to_owned())
}

/// Only a repository rooted at the vault counts: a parent repository holds unrelated files.
fn is_connected(root: &Path) -> Result<bool> {
    let top = run(root, &["rev-parse", "--show-toplevel"])?;
    Ok(top.ok && Path::new(String::from_utf8_lossy(&top.stdout).trim_end()) == root)
}

fn require_connected(root: &Path) -> Result<()> {
    if is_connected(root)? {
        return Ok(());
    }
    Err(NoterError::Git { detail: "this folder is not a Git repository of its own".to_owned() })
}

fn unmerged(root: &Path) -> Result<Vec<String>> {
    let output = git(root, &["diff", "--name-only", "--diff-filter=U", "-z"])?;
    Ok(output.split('\0').filter(|p| !p.is_empty()).map(str::to_owned).collect())
}

fn remote(root: &Path) -> Result<Option<String>> {
    let output = run(root, &["remote", "get-url", "origin"])?;
    Ok(output.ok.then(|| String::from_utf8_lossy(&output.stdout).trim_end().to_owned()))
}

fn merging(root: &Path) -> Result<bool> {
    Ok(run(root, &["rev-parse", "-q", "--verify", "MERGE_HEAD"])?.ok)
}

pub fn status(root: &Path) -> Result<GitStatus> {
    if !is_connected(root)? {
        return Ok(GitStatus { connected: false, branch: String::new(), remote: None, changed_files: 0, conflicts: 0 });
    }
    let changed = git(root, &["status", "--porcelain", "-z", "--no-renames", "-uall"])?;
    Ok(GitStatus {
        connected: true,
        branch: git(root, &["symbolic-ref", "--short", "HEAD"]).unwrap_or_default(),
        remote: remote(root)?.map(|url| without_credentials(&url)),
        changed_files: changed.split('\0').filter(|l| !l.is_empty()).count() as u32,
        conflicts: unmerged(root)?.len() as u32,
    })
}

/// A URL may carry a token; it must not reach the screen or logs.
fn without_credentials(url: &str) -> String {
    match (url.split_once("://"), url.rsplit_once('@')) {
        (Some((scheme, _)), Some((_, host))) => format!("{scheme}://{host}"),
        _ => url.to_owned(),
    }
}

/// Starts a repository in the vault. Nothing is sent until the first sync.
pub fn connect(root: &Path, url: Option<&str>) -> Result<()> {
    if url.is_some_and(|u| u.starts_with('-') || u.contains("::")) {
        return Err(NoterError::Git { detail: "this address is not supported".to_owned() });
    }
    if !is_connected(root)? {
        let branch = match url {
            Some(url) => default_branch(root, url)?,
            None => "main".to_owned(),
        };
        git(root, &["init", "-q", "-b", &branch])?;
    }
    if let Some(url) = url {
        let action = if remote(root)?.is_some() { "set-url" } else { "add" };
        git(root, &["remote", action, "origin", url])?;
    }
    Ok(())
}

fn default_branch(root: &Path, url: &str) -> Result<String> {
    let head = git(root, &["ls-remote", "--symref", "--", url, "HEAD"])?;
    let name = head.lines().find_map(|l| l.strip_prefix("ref: refs/heads/")?.split('\t').next());
    Ok(name.unwrap_or("main").to_owned())
}

fn exclude_private_files(root: &Path) -> Result<()> {
    let file = root.join(git(root, &["rev-parse", "--git-path", "info/exclude"])?);
    let mut text = fs::read_to_string(&file).unwrap_or_default();
    let missing: Vec<&str> = EXCLUDED.into_iter().filter(|e| !text.lines().any(|l| l == *e)).collect();
    if missing.is_empty() {
        return Ok(());
    }
    if !text.is_empty() && !text.ends_with('\n') {
        text.push('\n');
    }
    text.push_str(&missing.join("\n"));
    text.push('\n');
    if let Some(folder) = file.parent() {
        fs::create_dir_all(folder)?;
    }
    Ok(fs::write(file, text)?)
}

fn commit_all(root: &Path) -> Result<()> {
    git(root, &["add", "-A"])?;
    if run(root, &["diff", "--cached", "--quiet"])?.ok {
        return Ok(());
    }
    git(root, &["commit", "-q", "-m", "Update notes"])?;
    Ok(())
}

/// Commit, fetch, merge, push. Stops at conflicts, which stay in the repository until resolved.
pub fn sync(root: &Path) -> Result<GitOutcome> {
    require_connected(root)?;
    exclude_private_files(root)?;
    let branch = git(root, &["symbolic-ref", "--short", "HEAD"])
        .map_err(|_| NoterError::Git { detail: "the repository is not on a branch".to_owned() })?;
    let open = unmerged(root)?.len();
    if open > 0 {
        return Ok(GitOutcome::Conflicts { count: open as u32 });
    }
    if merging(root)? {
        git(root, &["commit", "-q", "--no-edit"])?;
    }
    commit_all(root)?;
    if remote(root)?.is_none() {
        return Ok(GitOutcome::LocalOnly);
    }
    let theirs = format!("refs/remotes/origin/{branch}");
    let target = format!("HEAD:refs/heads/{branch}");
    let mut attempts = 0;
    loop {
        git(root, &["fetch", "-q", "origin"])?;
        if run(root, &["rev-parse", "-q", "--verify", &theirs])?.ok {
            let merged = run(root, &["merge", "-q", "--no-edit", "--allow-unrelated-histories", &theirs])?;
            if !merged.ok {
                let files = unmerged(root)?;
                if files.is_empty() {
                    return Err(NoterError::Git { detail: merged.stderr });
                }
                // Notes stay readable while waiting: conflict markers never reach the editor.
                for path in &files {
                    run(root, &["checkout", "-q", "--ours", "--", path])?;
                }
                return Ok(GitOutcome::Conflicts { count: files.len() as u32 });
            }
        }
        // An empty repository has nothing to send yet.
        if !run(root, &["rev-parse", "-q", "--verify", "HEAD"])?.ok {
            return Ok(GitOutcome::Synced);
        }
        let pushed = run(root, &["push", "-q", "origin", &target])?;
        if pushed.ok {
            return Ok(GitOutcome::Synced);
        }
        attempts += 1;
        // Another device may have pushed between the fetch and the push.
        let overtaken = pushed.stderr.contains("fetch first") || pushed.stderr.contains("non-fast-forward");
        if attempts >= 3 || !overtaken {
            return Err(NoterError::Git { detail: pushed.stderr });
        }
    }
}

fn stage(root: &Path, number: u8, path: &str) -> Result<Option<Vec<u8>>> {
    let output = run(root, &["show", &format!(":{number}:{path}")])?;
    Ok(output.ok.then_some(output.stdout))
}

pub fn conflicts(root: &Path) -> Result<Vec<GitConflict>> {
    require_connected(root)?;
    let mut found = Vec::new();
    for path in unmerged(root)? {
        let text = |bytes: Option<Vec<u8>>| bytes.and_then(|b| String::from_utf8(b).ok());
        let base = text(stage(root, 1, &path)?).unwrap_or_default();
        let (ours, theirs) = (text(stage(root, 2, &path)?), text(stage(root, 3, &path)?));
        let chunks = match (&ours, &theirs) {
            (Some(ours), Some(theirs)) => three_way(&base, ours, theirs),
            _ => Vec::new(),
        };
        found.push(GitConflict { path, ours, theirs, chunks });
    }
    Ok(found)
}

fn require_conflict(root: &Path, path: &str) -> Result<()> {
    if unmerged(root)?.iter().any(|p| p == path) {
        return Ok(());
    }
    Err(NoterError::NotFound { path: path.to_owned() })
}

/// Marks the file as it is on disk now as the answer.
pub fn accept_file(root: &Path, path: &str) -> Result<()> {
    require_conflict(root, path)?;
    git(root, &["add", "--", path])?;
    Ok(())
}

pub fn choose_side(root: &Path, path: &str, side: Side) -> Result<()> {
    require_conflict(root, path)?;
    let (number, flag) = match side {
        Side::Ours => (2, "--ours"),
        Side::Theirs => (3, "--theirs"),
    };
    if stage(root, number, path)?.is_none() {
        git(root, &["rm", "-q", "-f", "--", path])?;
        return Ok(());
    }
    git(root, &["checkout", "-q", flag, "--", path])?;
    accept_file(root, path)
}

/// Returns to the state before the merge; both sides' commits stay in place.
pub fn abort(root: &Path) -> Result<()> {
    require_connected(root)?;
    git(root, &["merge", "--abort"])?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tokens_are_removed_from_the_shown_address() {
        assert_eq!(without_credentials("https://me:secret@example.com/n.git"), "https://example.com/n.git");
        assert_eq!(without_credentials("git@example.com:n.git"), "git@example.com:n.git");
    }
}
