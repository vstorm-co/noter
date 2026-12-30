//! Line-based three-way merge that keeps conflicts as data instead of text markers.

use similar::{Algorithm, DiffOp, capture_diff_slices};

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum, serde::Serialize)]
#[serde(tag = "kind", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum MergeChunk {
    Agreed { text: String },
    Conflict { base: String, ours: String, theirs: String },
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub enum LineKind {
    Same,
    Added,
    Removed,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DiffLine {
    pub kind: LineKind,
    pub text: String,
}

/// Splitting on `\n` turns a final newline into a last empty line, so it merges like any other.
fn lines(text: &str) -> Vec<&str> {
    text.split('\n').collect()
}

/// For every base line, the index of the matching line in `other`.
fn matches(base: &[&str], other: &[&str]) -> Vec<Option<usize>> {
    let mut found = vec![None; base.len()];
    for op in capture_diff_slices(Algorithm::Myers, base, other) {
        if let DiffOp::Equal { old_index, new_index, len } = op {
            for i in 0..len {
                found[old_index + i] = Some(new_index + i);
            }
        }
    }
    found
}

/// Chunks join with `\n` in between; an empty slice contributes no chunk.
pub fn three_way(base: &str, ours: &str, theirs: &str) -> Vec<MergeChunk> {
    let (o, a, b) = (lines(base), lines(ours), lines(theirs));
    let (in_a, in_b) = (matches(&o, &a), matches(&o, &b));
    let (mut lo, mut la, mut lb) = (0, 0, 0);
    let mut agreed: Vec<&str> = Vec::new();
    let mut chunks = Vec::new();

    loop {
        while lo < o.len() && in_a[lo] == Some(la) && in_b[lo] == Some(lb) {
            agreed.push(o[lo]);
            (lo, la, lb) = (lo + 1, la + 1, lb + 1);
        }
        if lo == o.len() && la == a.len() && lb == b.len() {
            break;
        }
        let (no, na, nb) =
            (lo..o.len()).find_map(|i| Some((i, in_a[i]?, in_b[i]?))).unwrap_or((o.len(), a.len(), b.len()));
        let (was, mine, other) = (&o[lo..no], &a[la..na], &b[lb..nb]);
        if mine == other || other == was {
            agreed.extend(mine);
        } else if mine == was {
            agreed.extend(other);
        } else {
            if !agreed.is_empty() {
                chunks.push(MergeChunk::Agreed { text: agreed.join("\n") });
                agreed.clear();
            }
            chunks.push(MergeChunk::Conflict { base: was.join("\n"), ours: mine.join("\n"), theirs: other.join("\n") });
        }
        (lo, la, lb) = (no, na, nb);
    }
    if !agreed.is_empty() {
        chunks.push(MergeChunk::Agreed { text: agreed.join("\n") });
    }
    chunks
}

/// Merges two texts whose common origin is not known. Lines that only one side has stay, because leaving them out could
/// lose writing; lines that differ in the same place are for the user to decide.
pub fn two_way(ours: &str, theirs: &str) -> Vec<MergeChunk> {
    let (a, b) = (lines(ours), lines(theirs));
    let mut agreed: Vec<&str> = Vec::new();
    let mut chunks = Vec::new();
    for op in capture_diff_slices(Algorithm::Myers, &a, &b) {
        match op {
            DiffOp::Equal { old_index, len, .. } => agreed.extend(&a[old_index..old_index + len]),
            DiffOp::Delete { old_index, old_len, .. } => agreed.extend(&a[old_index..old_index + old_len]),
            DiffOp::Insert { new_index, new_len, .. } => agreed.extend(&b[new_index..new_index + new_len]),
            DiffOp::Replace { old_index, old_len, new_index, new_len } => {
                if !agreed.is_empty() {
                    chunks.push(MergeChunk::Agreed { text: agreed.join("\n") });
                    agreed.clear();
                }
                chunks.push(MergeChunk::Conflict {
                    base: String::new(),
                    ours: a[old_index..old_index + old_len].join("\n"),
                    theirs: b[new_index..new_index + new_len].join("\n"),
                });
            }
        }
    }
    if !agreed.is_empty() {
        chunks.push(MergeChunk::Agreed { text: agreed.join("\n") });
    }
    chunks
}

/// The merged text when nothing overlaps.
pub fn clean(chunks: &[MergeChunk]) -> Option<String> {
    let mut parts = Vec::new();
    for chunk in chunks {
        match chunk {
            MergeChunk::Agreed { text } => parts.push(text.as_str()),
            MergeChunk::Conflict { .. } => return None,
        }
    }
    Some(parts.join("\n"))
}

pub fn diff(old: &str, new: &str) -> Vec<DiffLine> {
    let (a, b) = (lines(old), lines(new));
    let mut out = Vec::new();
    let mut push = |kind: LineKind, slice: &[&str]| {
        out.extend(slice.iter().map(|l| DiffLine { kind: kind.clone(), text: (*l).to_owned() }));
    };
    for op in capture_diff_slices(Algorithm::Myers, &a, &b) {
        match op {
            DiffOp::Equal { old_index, len, .. } => push(LineKind::Same, &a[old_index..old_index + len]),
            DiffOp::Delete { old_index, old_len, .. } => {
                push(LineKind::Removed, &a[old_index..old_index + old_len]);
            }
            DiffOp::Insert { new_index, new_len, .. } => {
                push(LineKind::Added, &b[new_index..new_index + new_len]);
            }
            DiffOp::Replace { old_index, old_len, new_index, new_len } => {
                push(LineKind::Removed, &a[old_index..old_index + old_len]);
                push(LineKind::Added, &b[new_index..new_index + new_len]);
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn merged(base: &str, ours: &str, theirs: &str) -> Option<String> {
        clean(&three_way(base, ours, theirs))
    }

    #[test]
    fn independent_edits_merge() {
        assert_eq!(merged("a\nb\nc\nd\n", "A\nb\nc\nd\n", "a\nb\nc\nD\n").as_deref(), Some("A\nb\nc\nD\n"));
        assert_eq!(merged("a\nb\nc\n", "a\nc\n", "a\nb\nc\nd\n").as_deref(), Some("a\nc\nd\n"));
    }

    #[test]
    fn one_sided_and_identical_edits_are_kept() {
        for (base, ours, theirs, want) in [
            ("a", "a", "b", "b"),
            ("a", "b", "a", "b"),
            ("a", "b", "b", "b"),
            ("", "x\n", "", "x\n"),
            ("a\n", "", "a\n", ""),
            ("a", "a\n", "a", "a\n"),
        ] {
            assert_eq!(merged(base, ours, theirs).as_deref(), Some(want), "{base:?} {ours:?} {theirs:?}");
        }
    }

    #[test]
    fn overlapping_edits_are_reported_with_all_three_texts() {
        assert_eq!(
            three_way("a\nb\nc", "a\nours\nc", "a\ntheirs\nc"),
            vec![
                MergeChunk::Agreed { text: "a".into() },
                MergeChunk::Conflict { base: "b".into(), ours: "ours".into(), theirs: "theirs".into() },
                MergeChunk::Agreed { text: "c".into() },
            ]
        );
    }

    #[test]
    fn without_an_origin_nothing_is_left_out() {
        assert_eq!(clean(&two_way("a\nb\nc\n", "a\nc\nd\n")).as_deref(), Some("a\nb\nc\nd\n"));
        assert_eq!(clean(&two_way("a\n", "a\n")).as_deref(), Some("a\n"));
        assert_eq!(
            two_way("a\nours\nc", "a\ntheirs\nc"),
            vec![
                MergeChunk::Agreed { text: "a".into() },
                MergeChunk::Conflict { base: String::new(), ours: "ours".into(), theirs: "theirs".into() },
                MergeChunk::Agreed { text: "c".into() },
            ]
        );
    }

    #[test]
    fn edit_against_deletion_is_a_conflict() {
        assert_eq!(merged("a\nb\nc", "a\nc", "a\nB\nc"), None);
    }

    /// Every text over a small alphabet: a merge may conflict, but must never lose a one-sided edit.
    #[test]
    fn exhaustive_small_inputs_respect_one_sided_edits() {
        let mut texts = vec![String::new()];
        for _ in 0..3 {
            let longer: Vec<String> = texts.iter().flat_map(|t| ["x", "y", "\n"].map(|c| format!("{t}{c}"))).collect();
            texts.extend(longer);
        }
        texts.sort();
        texts.dedup();
        for base in &texts {
            for edit in &texts {
                assert_eq!(merged(base, edit, base).as_ref(), Some(edit));
                assert_eq!(merged(base, base, edit).as_ref(), Some(edit));
                assert_eq!(merged(base, edit, edit).as_ref(), Some(edit));
            }
        }
    }
}
