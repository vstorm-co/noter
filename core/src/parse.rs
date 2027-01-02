//! Reads structure out of a note. Parsing never changes the text.

use std::{ops::Range, sync::LazyLock};

use regex::Regex;

use crate::property::{self, Property};

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Checkbox {
    pub line: u32,
    pub text: String,
    pub done: bool,
    /// ISO date after `📅`, as in the Tasks and Planner plugins.
    pub due: Option<String>,
    /// `HH:MM`, so that times sort as text.
    pub time: Option<String>,
    /// The rule after `🔁`, even one that is not understood.
    pub repeats: Option<String>,
    /// The whole line. A task is changed only while its line still reads like this.
    pub source: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Link {
    pub target: String,
    /// Bytes of the target inside the note, for rewriting after a rename.
    pub range: Range<usize>,
    pub embed: bool,
    pub wiki: bool,
    pub sentence: String,
}

#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct Parsed {
    pub heading: Option<String>,
    pub properties: Vec<Property>,
    pub frontmatter_error: Option<String>,
    pub tags: Vec<String>,
    pub links: Vec<Link>,
    pub tasks: Vec<Checkbox>,
    /// Readable text for list previews and search.
    pub body: String,
}

macro_rules! pattern {
    ($name:ident, $re:literal) => {
        #[allow(clippy::unwrap_used, reason = "constant pattern, covered by every parse test")]
        static $name: LazyLock<Regex> = LazyLock::new(|| Regex::new($re).unwrap());
    };
}
pub(crate) use pattern;
pattern!(TAG, r"(?:^|[\s(])#([\p{L}\p{N}_][\p{L}\p{N}_/-]*)");
pattern!(WIKI, r"(!?)\[\[([^\[\]|#\n]+)(?:#[^\[\]|\n]*)?(?:\|[^\[\]\n]*)?\]\]");
pattern!(INLINE, r"(!?)\[[^\[\]\n]*\]\(([^()\s#]+)(?:#[^()\s]*)?\)");
pattern!(TASK, r"^\s*[-*+] \[([ xX/-])\] (.*)$");
pattern!(DUE, r"📅\s*(\d{4}-\d{2}-\d{2})");
pattern!(TIME, r"🕒\s*(\d{1,2}:\d{2})");
pattern!(CODE, r"`[^`\n]+`");
pattern!(LEAD, r"^\s*(?:#{1,6}\s+|>\s?(?:\[!\w+\][+-]?\s*)?|[-*+]\s+(?:\[[ xX/-]\]\s*)?)");

/// Bytes of the YAML between the `---` lines and the start of the body.
pub fn frontmatter(text: &str) -> Option<(Range<usize>, usize)> {
    let first = text.split_inclusive('\n').next()?;
    if first.trim_end() != "---" {
        return None;
    }
    let mut at = first.len();
    for line in text[first.len()..].split_inclusive('\n') {
        if matches!(line.trim_end(), "---" | "...") {
            return Some((first.len()..at, at + line.len()));
        }
        at += line.len();
    }
    None
}

pub fn body_start(text: &str) -> usize {
    frontmatter(text).map_or(0, |(_, body)| body)
}

pub fn is_tag(tag: &str) -> bool {
    tag.chars().any(|c| !c.is_ascii_digit() && c != '/')
}

pub fn is_task(line: &str) -> bool {
    TASK.is_match(line)
}

/// The Markdown of a task up to its dates and other fields.
pub fn task_name(content: &str) -> &str {
    const MARKS: [char; 20] = [
        '📅', '🕒', '🔁', '⌛', '➕', '✅', '🆔', '🛫', '🏷', '📄', '⏫', '❌', '📜', '⏳', '⛔', '🏁', '🔺', '🔼',
        '🔽', '⏬',
    ];
    content[..content.find(MARKS).unwrap_or(content.len())].trim()
}

pub fn parse(text: &str) -> Parsed {
    let mut out = Parsed::default();
    let mut start = 0;
    if let Some((yaml, body)) = frontmatter(text) {
        start = body;
        match property::parse_yaml(&text[yaml]) {
            Ok(found) => out.properties = found,
            Err(error) => out.frontmatter_error = Some(error),
        }
    }
    for property in &out.properties {
        if property.standard.as_deref() == Some(property::TAGS) {
            let split = property.values.iter().flat_map(|v| v.split([',', ' ']));
            out.tags.extend(split.map(|t| t.trim_start_matches('#').to_owned()).filter(|t| is_tag(t)));
        }
    }

    let mut fence: Option<&str> = None;
    let mut at = start;
    for (number, raw) in text[start..].split_inclusive('\n').enumerate() {
        let (offset, line) = (at, raw.trim_end_matches(['\n', '\r']));
        at += raw.len();
        let trimmed = line.trim_start();
        let marker = ["```", "~~~"].into_iter().find(|m| trimmed.starts_with(m));
        if let Some(open) = fence {
            if marker == Some(open) {
                fence = None;
            } else {
                out.body.push_str(line);
                out.body.push('\n');
            }
            continue;
        }
        if marker.is_some() {
            fence = marker;
            continue;
        }
        // Same byte length, so ranges found here are valid in the original text.
        let visible = CODE.replace_all(line, |c: &regex::Captures| " ".repeat(c[0].len()));

        if out.heading.is_none()
            && let Some(heading) = line.strip_prefix("# ")
        {
            out.heading = Some(heading.trim().to_owned());
        } else if !trimmed.is_empty() {
            out.body.push_str(trimmed);
            out.body.push('\n');
        }
        out.tags.extend(
            TAG.captures_iter(&visible).map(|c| c[1].trim_end_matches(['/', '-']).to_owned()).filter(|t| is_tag(t)),
        );
        for (pattern, wiki) in [(&*WIKI, true), (&*INLINE, false)] {
            for found in pattern.captures_iter(&visible) {
                let Some(target) = found.get(2) else { continue };
                let name = target.as_str();
                if !wiki && (name.contains("://") || name.starts_with("mailto:")) {
                    continue;
                }
                let trimmed_name = name.trim();
                let lead = name.len() - name.trim_start().len();
                let from = offset + target.start() + lead;
                out.links.push(Link {
                    target: if wiki { trimmed_name.to_owned() } else { percent_decode(trimmed_name) },
                    range: from..from + trimmed_name.len(),
                    embed: &found[1] == "!",
                    wiki,
                    sentence: preview(line),
                });
            }
        }
        if let Some(task) = TASK.captures(line) {
            let content = &task[2];
            let first = |re: &Regex| re.captures(content).map(|c| c[1].to_owned());
            let name = plain(task_name(content));
            out.tasks.push(Checkbox {
                line: (text[..start].matches('\n').count() + number) as u32,
                // Dates may also be written before the name.
                text: if name.is_empty() { plain(content) } else { name },
                done: matches!(&task[1], "x" | "X" | "-"),
                due: first(&DUE).filter(|d| d.parse::<jiff::civil::Date>().is_ok()),
                time: first(&TIME).and_then(|t| crate::task::clock(&t)),
                repeats: crate::task::repeat_rule(content),
                source: line.to_owned(),
            });
        }
    }
    let mut seen = std::collections::HashSet::new();
    out.tags.retain(|tag| seen.insert(crate::text::fold(tag)));
    out
}

/// A line for the list of notes, where the dates of a task are only noise.
pub fn preview(line: &str) -> String {
    let name = if TASK.is_match(line) { plain(task_name(line)) } else { String::new() };
    if name.is_empty() { plain(line) } else { name }
}

/// A line as a reader sees it, for previews and backlinks.
pub fn plain(line: &str) -> String {
    let named = WIKI.replace_all(line, |c: &regex::Captures| {
        let inside = c[0].trim_start_matches(['!', '[']).trim_end_matches(']');
        inside.rsplit_once('|').map_or(inside, |(_, shown)| shown).to_owned()
    });
    let named = INLINE.replace_all(&named, |c: &regex::Captures| {
        c[0].trim_start_matches(['!', '[']).split(']').next().unwrap_or_default().to_owned()
    });
    LEAD.replace(&named, "").replace("**", "").replace("==", "").replace('`', "").trim().to_owned()
}

/// Words and characters as a reader sees them: without properties, markup and addresses of links.
pub fn length(text: &str) -> (u32, u32) {
    let (mut words, mut characters) = (0, 0);
    for line in text[body_start(text)..].lines() {
        let line = plain(line);
        // A rule, or the line under the header of a table.
        if !line.contains(char::is_alphanumeric) {
            continue;
        }
        words += line.split_whitespace().filter(|word| word.contains(char::is_alphanumeric)).count() as u32;
        characters += line.chars().count() as u32;
    }
    (words, characters)
}

pub fn percent_decode(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        let hex = (bytes[i] == b'%').then(|| input.get(i + 1..i + 3)).flatten();
        if let Some(byte) = hex.and_then(|h| u8::from_str_radix(h, 16).ok()) {
            out.push(byte);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).unwrap_or_else(|_| input.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn previews_leave_out_the_dates_of_tasks() {
        assert_eq!(preview("- [ ] Odpisać **Oli** 🔁 every day 📅 2026-12-29"), "Odpisać Oli");
        assert_eq!(preview("Spotkanie 📅 2026-12-29"), "Spotkanie 📅 2026-12-29");
    }

    #[test]
    fn sentences_of_backlinks_leave_out_the_fields_of_tasks() {
        assert_eq!(parse("- [ ] Ustalić [[Plan]] 🔼 📅 2026-12-29").links[0].sentence, "Ustalić Plan");
        assert_eq!(parse("Zobacz [[Plan]] i dalej.").links[0].sentence, "Zobacz Plan i dalej.");
    }

    #[test]
    fn frontmatter_and_inline_tags_are_one_list() {
        let note =
            parse("---\ntags: [praca, Dom]\nstatus: szkic\n---\n# Plan\nTo jest #dom i #projekt/noter, nie #123.\n");
        assert_eq!(note.heading.as_deref(), Some("Plan"));
        assert_eq!(note.tags, ["praca", "Dom", "projekt/noter"]);
        assert_eq!(
            (note.properties[1].name.as_str(), note.properties[1].values.as_slice()),
            ("status", ["szkic".to_owned()].as_slice())
        );
    }

    #[test]
    fn broken_frontmatter_is_reported_and_the_body_still_read() {
        let note = parse("---\na: [1\n---\n#tag\n");
        assert!(note.frontmatter_error.is_some());
        assert_eq!(note.tags, ["tag"]);
    }

    #[test]
    fn a_rule_without_a_closing_line_is_not_frontmatter() {
        assert_eq!(parse("---\n#tag tekst").tags, ["tag"]);
    }

    #[test]
    fn code_is_not_read_as_tags_links_or_tasks() {
        let note = parse("`#nie [[Nie]]`\n```\n#nie [[Nie]]\n- [ ] nie\n```\n#tak [[Tak]]\n");
        assert_eq!(note.tags, ["tak"]);
        assert_eq!(note.links.len(), 1);
        assert!(note.tasks.is_empty());
    }

    #[test]
    fn link_ranges_point_at_the_target() {
        let text = "Zażółć [[Mój plan#Cel|tekst]], ![[foto.png]] i [x](Inna%20notatka.md) oraz [w](https://a.b)";
        let links = parse(text).links;
        assert_eq!(
            links.iter().map(|l| &text[l.range.clone()]).collect::<Vec<_>>(),
            ["Mój plan", "foto.png", "Inna%20notatka.md"]
        );
        assert_eq!(links[2].target, "Inna notatka.md");
        assert!(links[1].embed);
    }

    #[test]
    fn previews_have_no_markup() {
        for (line, want) in [
            ("- [ ] Zobacz [[Plan#Cel|nasz **plan**]] i [[Dom]]", "Zobacz nasz plan i Dom"),
            ("> [!note] Ważne: [strona](https://a.b)", "Ważne: strona"),
            ("## `kod` #tag", "kod #tag"),
        ] {
            assert_eq!(plain(line), want);
        }
    }

    #[test]
    fn length_counts_what_a_reader_sees() {
        let note = "---\ntags: [a, b]\n---\n# Mój plan\n\n- [ ] **Zadzwonić** do [Oli](https://a.b/c-d) – dziś\n---\n";
        assert_eq!(length(note), (6, 31));
        assert_eq!(length(""), (0, 0));
    }

    #[test]
    fn dated_task_uses_the_planner_format() {
        let note = parse(
            "---\na: 1\n---\n- [ ] Zadzwonić do **Oli** 🔁 every day 📅 2026-12-30 🕒 9:00\n- [x] Zrobione\n- [ ] Zła data 📅 2026-13-40\n",
        );
        assert_eq!(
            note.tasks[0],
            Checkbox {
                line: 3,
                text: "Zadzwonić do Oli".into(),
                done: false,
                due: Some("2026-12-30".into()),
                time: Some("09:00".into()),
                repeats: Some("every day".into()),
                source: "- [ ] Zadzwonić do **Oli** 🔁 every day 📅 2026-12-30 🕒 9:00".into(),
            }
        );
        assert!(note.tasks[1].done);
        assert_eq!(note.tasks[2].due, None);
    }
}
