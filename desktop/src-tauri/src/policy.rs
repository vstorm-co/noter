//! What a page may load and where it may go.

use std::hash::{BuildHasher, Hasher, RandomState};

/// Different at every start and not guessable from a note. The seeds come from the system.
pub fn nonce() -> String {
    let half = || RandomState::new().build_hasher().finish();
    format!("{:016x}{:016x}", half(), half())
}

/// Everything comes from the app itself. Pictures of notes arrive through a command as blobs.
pub fn content_policy(nonce: &str, commands: &str) -> String {
    format!(
        "default-src 'none'; script-src 'self'; style-src 'self' 'nonce-{nonce}'; img-src 'self' blob: data:; \
         font-src 'self'; connect-src {commands}; base-uri 'none'; form-action 'none'; frame-ancestors 'none'; object-src 'none'"
    )
}

/// A note may come from anyone, so it can only open web pages and mail.
pub fn may_open(url: &str) -> bool {
    let scheme = url.split_once(':').map(|(scheme, _)| scheme.to_ascii_lowercase());
    matches!(scheme.as_deref(), Some("http" | "https" | "mailto")) && !url.chars().any(|c| c.is_control() || c == ' ')
}

/// Files that a click opens in another app. Anything else, such as a program, is only shown in its folder.
pub fn is_document(path: &str) -> bool {
    let extension = path.rsplit_once('.').map(|(_, extension)| extension.to_ascii_lowercase());
    matches!(extension.as_deref(), Some("png" | "jpg" | "jpeg" | "gif" | "webp" | "bmp" | "tiff" | "heic" | "pdf"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn notes_open_only_pages_mail_and_documents() {
        for allowed in ["https://vstorm.co", "HTTP://a.b/?q=%20", "mailto:a@b.co"] {
            assert!(may_open(allowed), "{allowed}");
        }
        for refused in ["file:///etc/passwd", "javascript:alert(1)", "ms-msdt:/id", "C:\\a.exe", "a", "https://a b", ""]
        {
            assert!(!may_open(refused), "{refused}");
        }
        assert!(is_document("attachments/Scan.PDF"));
        assert!(!is_document("attachments/setup.exe") && !is_document("run") && !is_document("a.pdf/b"));
    }

    #[test]
    fn the_policy_allows_no_inline_code_and_changes_every_time() {
        let (one, two) = (nonce(), nonce());
        assert_ne!(one, two);
        assert_eq!(one.len(), 32);
        let policy = content_policy(&one, "ipc:");
        assert!(!policy.contains("unsafe") && !policy.contains("https"));
    }
}
