//! Properties of a note: YAML between `---` lines. An edit changes only the lines of its property.

use std::ops::Range;

use jiff::civil::Date;
use serde_yaml_ng::Value;

use crate::{
    error::{NoterError, Result},
    parse,
    text::fold,
};

pub const CREATED: &str = "created";
pub const UPDATED: &str = "updated";
pub const TAGS: &str = "tags";
/// In a template: the folders whose new notes are made from it.
pub const TEMPLATE_FOR: &str = "template-for";
/// Set to `true` in a note that stays at the top of lists.
pub const PINNED: &str = "pinned";

/// Offered before the notes use any, with what they hold.
pub const STANDARD: [(&str, PropertyKind); 7] = [
    (TAGS, PropertyKind::List),
    ("status", PropertyKind::Text),
    ("type", PropertyKind::Text),
    (CREATED, PropertyKind::Date),
    (UPDATED, PropertyKind::Date),
    ("source", PropertyKind::Text),
    ("summary", PropertyKind::Text),
];

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub enum PropertyKind {
    Text,
    List,
    Date,
    Number,
    Checkbox,
    /// Nested YAML, which is only changed as text.
    Other,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Property {
    pub name: String,
    pub values: Vec<String>,
    pub kind: PropertyKind,
    /// The name Noter uses for this, such as `created` for `createdAt`.
    pub standard: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NoteProperties {
    pub properties: Vec<Property>,
    /// Why the block could not be read. It is never rewritten then.
    pub error: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum, serde::Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum PropertyEdit {
    /// Adds the property when it is missing.
    Set {
        name: String,
        values: Vec<String>,
        list: bool,
    },
    Rename {
        name: String,
        to: String,
    },
    Remove {
        name: String,
    },
}

/// Other apps write the same thing as `createdAt`, `date_created` and so on.
pub fn standard_name(name: &str) -> Option<&'static str> {
    let key: String = fold(name).chars().filter(|c| c.is_alphanumeric()).collect();
    match key.as_str() {
        "created" | "createdat" | "createdon" | "datecreated" | "creationdate" | "utworzono" => Some(CREATED),
        "updated" | "updatedat" | "updatedon" | "dateupdated" | "lastupdated" | "modified" | "modifiedat"
        | "datemodified" | "lastmodified" | "zmieniono" => Some(UPDATED),
        "tags" | "tag" => Some(TAGS),
        _ => None,
    }
}

fn scalar(value: &Value) -> String {
    match value {
        Value::Null => String::new(),
        Value::String(s) => s.clone(),
        other => serde_yaml_ng::to_string(other).unwrap_or_default().trim_end().to_owned(),
    }
}

fn is_date(text: &str) -> bool {
    text.len() == 10 && text.parse::<Date>().is_ok()
}

fn is_nested(value: &Value) -> bool {
    matches!(value, Value::Mapping(_) | Value::Sequence(_) | Value::Tagged(_))
}

fn property(key: &Value, value: &Value) -> Property {
    let name = scalar(key);
    let standard = standard_name(&name);
    let (values, kind) = match value {
        Value::Sequence(items) if items.iter().any(is_nested) => {
            (items.iter().map(scalar).collect(), PropertyKind::Other)
        }
        Value::Sequence(items) => (items.iter().map(scalar).collect(), PropertyKind::List),
        Value::Null => (Vec::new(), kind_of(standard.unwrap_or(&name))),
        Value::Bool(_) => (vec![scalar(value)], PropertyKind::Checkbox),
        Value::Number(_) => (vec![scalar(value)], PropertyKind::Number),
        Value::String(text) if is_date(text) => (vec![text.clone()], PropertyKind::Date),
        Value::String(text) => (vec![text.clone()], PropertyKind::Text),
        Value::Mapping(_) | Value::Tagged(_) => (vec![scalar(value)], PropertyKind::Other),
    };
    Property { name, values, kind, standard: standard.map(str::to_owned) }
}

/// What a property holds when nothing is written in it yet.
pub fn kind_of(name: &str) -> PropertyKind {
    STANDARD.iter().find(|(known, _)| *known == name).map_or(PropertyKind::Text, |(_, kind)| *kind)
}

pub fn parse_yaml(yaml: &str) -> std::result::Result<Vec<Property>, String> {
    match serde_yaml_ng::from_str::<Value>(yaml).map_err(|e| e.to_string())? {
        Value::Null => Ok(Vec::new()),
        Value::Mapping(map) => Ok(map.iter().map(|(key, value)| property(key, value)).collect()),
        _ => Err("frontmatter must be a list of `name: value` lines".to_owned()),
    }
}

/// The properties of a whole note. Without a block there are none.
pub fn read(text: &str) -> NoteProperties {
    match parse::frontmatter(text).map_or(Ok(Vec::new()), |(yaml, _)| parse_yaml(&text[yaml])) {
        Ok(properties) => NoteProperties { properties, error: None },
        Err(error) => NoteProperties { properties: Vec::new(), error: Some(error) },
    }
}

/// Lines of one property, without empty lines and comments after it.
fn entry(yaml: &str, name: &str) -> Option<Range<usize>> {
    let mut entries: Vec<Range<usize>> = Vec::new();
    let mut at = 0;
    for line in yaml.split_inclusive('\n') {
        let (start, end) = (at, at + line.len());
        at = end;
        let shown = line.trim_end();
        let continues = line.starts_with([' ', '\t']) || shown == "-" || line.starts_with("- ");
        if shown.is_empty() || shown.starts_with('#') {
            continue;
        }
        match entries.last_mut() {
            Some(last) if continues => last.end = end,
            _ => entries.push(start..end),
        }
    }
    entries.into_iter().find(|range| {
        let found = serde_yaml_ng::from_str::<Value>(&yaml[range.clone()]);
        matches!(found, Ok(Value::Mapping(map)) if map.keys().next().is_some_and(|key| scalar(key) == name))
    })
}

/// The text as it is when YAML reads it back the same, and in quotes otherwise.
fn written(text: &str, before: &str, after: &str) -> String {
    let same = |value: &Value| !matches!(value, Value::Null) && !is_nested(value) && scalar(value) == text;
    let plain = !text.contains(['\n', '\r'])
        && match serde_yaml_ng::from_str::<Value>(&format!("{before}{text}{after}")) {
            Ok(Value::Sequence(items)) => items.len() == 1 && same(&items[0]),
            Ok(Value::Mapping(map)) => map.len() == 1 && map.values().all(same),
            _ => false,
        };
    // A JSON string is a YAML string too.
    if plain { text.to_owned() } else { quoted(text) }
}

fn quoted(text: &str) -> String {
    serde_json::to_string(text).unwrap_or_default()
}

fn key(name: &str) -> String {
    let plain = matches!(serde_yaml_ng::from_str::<Value>(&format!("{name}: 1")), Ok(Value::Mapping(map))
        if map.len() == 1 && map.iter().all(|(k, v)| k.as_str() == Some(name) && v.is_number()));
    if plain { name.to_owned() } else { quoted(name) }
}

/// ` # comment` at the end of a one-line property.
fn comment(old: &str) -> &str {
    let line = old.trim_end();
    let read = |text: &str| serde_yaml_ng::from_str::<Value>(text).ok();
    match line.rfind(" #") {
        Some(at) if !line.contains('\n') && read(&line[..at]) == read(line) => &line[at..],
        _ => "",
    }
}

fn lines(name: &str, values: &[String], list: bool, old: Option<&str>, eol: &str) -> String {
    let key = key(name);
    let note = old.map_or("", comment);
    if !list {
        let value = values.first().filter(|v| !v.is_empty()).map(|v| format!(" {}", written(v, "k: ", "")));
        return format!("{key}:{}{note}{eol}", value.unwrap_or_default());
    }
    // A list with an item on each line stays one.
    let item = old.and_then(|old| old.lines().skip(1).find(|line| line.trim_start().starts_with("- ")));
    if let (Some(item), false) = (item, values.is_empty()) {
        let indent = &item[..item.len() - item.trim_start().len()];
        let items: String = values.iter().map(|v| format!("{indent}- {}{eol}", written(v, "- ", ""))).collect();
        return format!("{key}:{eol}{items}");
    }
    let items: Vec<String> = values.iter().map(|v| written(v, "[", "]")).collect();
    format!("{key}: [{}]{note}{eol}", items.join(", "))
}

/// The whole note after one edit. Refused when anything but the wanted property would read differently.
pub fn edit(text: &str, edit: &PropertyEdit) -> Result<String> {
    let before = read(text);
    if before.error.is_some() {
        return Err(NoterError::InvalidEdit);
    }
    let known = |name: &str| before.properties.iter().position(|p| p.name == name);
    let eol = if text.split_inclusive('\n').next().is_some_and(|line| line.ends_with("\r\n")) { "\r\n" } else { "\n" };
    let mut wanted: Vec<(String, Vec<String>)> =
        before.properties.iter().map(|p| (p.name.clone(), p.values.clone())).collect();
    let block = parse::frontmatter(text);
    let yaml = block.as_ref().map_or("", |(yaml, _)| &text[yaml.clone()]);
    let place = |name: &str| entry(yaml, name).ok_or(NoterError::InvalidEdit);

    let (range, new) = match edit {
        PropertyEdit::Set { name, values, list } => {
            let name = name.trim();
            if name.is_empty() || name.contains(['\n', '\r']) {
                return Err(NoterError::InvalidEdit);
            }
            let values: Vec<String> = values.iter().filter(|v| !v.is_empty()).cloned().collect();
            match known(name) {
                Some(index) => {
                    let range = place(name)?;
                    let new = lines(name, &values, *list, Some(&yaml[range.clone()]), eol);
                    wanted[index].1 = values;
                    (range, new)
                }
                None => {
                    let new = lines(name, &values, *list, None, eol);
                    wanted.push((name.to_owned(), values));
                    (yaml.len()..yaml.len(), new)
                }
            }
        }
        PropertyEdit::Rename { name, to } => {
            let (Some(index), None, false) = (known(name), known(to.trim()), to.trim().is_empty()) else {
                return Err(NoterError::InvalidEdit);
            };
            let range = place(name)?;
            let old = &yaml[range.clone()];
            let written_as = [key(name), quoted(name), format!("'{name}'")];
            let rest = written_as.iter().find_map(|k| old.strip_prefix(k.as_str())).ok_or(NoterError::InvalidEdit)?;
            wanted[index].0 = to.trim().to_owned();
            (range, format!("{}{rest}", key(to.trim())))
        }
        PropertyEdit::Remove { name } => {
            let Some(index) = known(name) else { return Ok(text.to_owned()) };
            wanted.remove(index);
            (place(name)?, String::new())
        }
    };

    let new = match block {
        // Nothing is left to say between the lines.
        Some((_, body)) if wanted.is_empty() => text[body..].to_owned(),
        Some((at, _)) => {
            let (start, end) = (at.start + range.start, at.start + range.end);
            [&text[..start], &new, &text[end..]].concat()
        }
        None => format!("---{eol}{new}---{eol}{text}"),
    };
    let after = read(&new);
    let same = after.error.is_none()
        && after.properties.len() == wanted.len()
        && after.properties.iter().zip(&wanted).all(|(p, (name, values))| p.name == *name && p.values == *values);
    if same { Ok(new) } else { Err(NoterError::InvalidEdit) }
}

/// The note with or without a tag in its properties. Words of the tag are joined, because a space would end it.
pub fn with_tag(text: &str, tag: &str, on: bool) -> Result<String> {
    let tag = tag.trim().trim_start_matches('#').split_whitespace().collect::<Vec<_>>().join("-");
    if tag.contains(',') || !parse::is_tag(&tag) {
        return Err(NoterError::InvalidEdit);
    }
    let same = |other: &str| fold(other.trim_start_matches('#')) == fold(&tag);
    if on && parse::parse(text).tags.iter().any(|t| same(t)) {
        return Ok(text.to_owned());
    }
    let properties = read(text).properties;
    let held = properties.iter().find(|p| p.standard.as_deref() == Some(TAGS));
    let name = held.map_or(TAGS, |p| &p.name).to_owned();
    // Some notes have them in one line of text, without brackets.
    let mut values: Vec<String> = match held {
        Some(p) if p.kind == PropertyKind::List => p.values.clone(),
        Some(p) => {
            p.values.iter().flat_map(|v| v.split([',', ' '])).filter(|v| !v.is_empty()).map(str::to_owned).collect()
        }
        None => Vec::new(),
    };
    if on {
        values.push(tag);
    } else {
        let before = values.len();
        values.retain(|v| !same(v));
        if values.len() == before {
            return Ok(text.to_owned());
        }
    }
    edit(
        text,
        &if values.is_empty() { PropertyEdit::Remove { name } } else { PropertyEdit::Set { name, values, list: true } },
    )
}

/// Whether the note stays at the top of lists.
pub fn is_pinned(properties: &[Property]) -> bool {
    let pinned = properties.iter().find(|p| p.name == PINNED);
    pinned.is_some_and(|p| p.kind == PropertyKind::Checkbox && p.values.iter().any(|v| v == "true"))
}

/// A new note with the standard properties it does not have yet. A block that cannot be read stays as it is.
pub fn with_standard(text: String, today: Date) -> String {
    let mut text = text;
    for (name, list) in [(CREATED, false), (UPDATED, false), (TAGS, true)] {
        let found = read(&text);
        let old = found.properties.iter().find(|p| p.standard.as_deref() == Some(name));
        if old.is_some_and(|p| list || !p.values.is_empty()) {
            continue;
        }
        let values = if list { Vec::new() } else { vec![today.to_string()] };
        let name = old.map_or(name, |p| &p.name).to_owned();
        text = edit(&text, &PropertyEdit::Set { name, values, list }).unwrap_or(text);
    }
    text
}

/// Brings the date of the last change up to today, when the note keeps one and this edit did not set it by hand.
/// A time after the date is dropped rather than left wrong. Once a day, so that it does not fill the history.
pub fn stamped(base: &str, text: &str, today: Date) -> Option<String> {
    let find = |text: &str| read(text).properties.into_iter().find(|p| p.standard.as_deref() == Some(UPDATED));
    let now = find(text)?;
    if find(base).as_ref() != Some(&now) {
        return None;
    }
    let old = now.values.first().map_or("", String::as_str);
    let today = today.to_string();
    if now.values.len() > 1 || !(old.is_empty() || old.get(..10).is_some_and(is_date)) || old.starts_with(&today) {
        return None;
    }
    edit(text, &PropertyEdit::Set { name: now.name, values: vec![today], list: false }).ok()
}

/// Gives two versions of a note the later of their dates of the last change. Every edit moves that date, so two devices
/// that changed the note on different days would otherwise always disagree about it.
pub fn with_same_update(ours: &str, theirs: &str) -> Option<(String, String)> {
    let find = |text: &str| read(text).properties.into_iter().find(|p| p.standard.as_deref() == Some(UPDATED));
    let (mine, other) = (find(ours)?, find(theirs)?);
    let [a, b] = [&mine, &other].map(|p| p.values.first().filter(|v| v.get(..10).is_some_and(is_date)));
    let later = a?.max(b?).clone();
    let set = |text: &str, name: String| {
        edit(text, &PropertyEdit::Set { name, values: vec![later.clone()], list: false }).ok()
    };
    if a == b || mine.name != other.name || mine.values.len() > 1 || other.values.len() > 1 {
        return None;
    }
    Some((set(ours, mine.name)?, set(theirs, other.name)?))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn two_versions_get_the_later_date_of_the_last_change() {
        let note = |date: &str, text: &str| format!("---\nupdated: {date}\nstatus: x\n---\n{text}\n");
        let (ours, theirs) = with_same_update(&note("2026-12-29", "a"), &note("2026-12-30", "b")).unwrap();
        assert_eq!((ours, theirs), (note("2026-12-30", "a"), note("2026-12-30", "b")));
        assert_eq!(with_same_update(&note("2026-12-30", "a"), &note("2026-12-30", "b")), None);
        assert_eq!(with_same_update("a", &note("2026-12-30", "b")), None);
        assert_eq!(with_same_update(&note("soon", "a"), &note("2026-12-30", "b")), None);
    }

    const NOTE: &str = "---\n# mój opis\nstatus: szkic # ważne\ntags:\n  - praca\n  - dom\n\nauthor:\n  name: Ola\n\"dziwna: nazwa\": 1\n---\n# Tekst\n";

    fn set(text: &str, name: &str, values: &[&str], list: bool) -> Result<String> {
        edit(text, &PropertyEdit::Set { name: name.into(), values: values.iter().map(|v| (*v).into()).collect(), list })
    }

    #[test]
    fn an_edit_changes_only_its_property() {
        assert_eq!(set(NOTE, "status", &["gotowe"], false).unwrap(), NOTE.replace("szkic", "gotowe"));
        assert_eq!(
            set(NOTE, "tags", &["dom", "a: b"], true).unwrap(),
            NOTE.replace("  - praca\n  - dom", "  - dom\n  - \"a: b\"")
        );
        let added = set(NOTE, "ocena", &["5"], false).unwrap();
        assert_eq!(added, NOTE.replace(": 1\n---", ": 1\nocena: 5\n---"));
        let removed = edit(NOTE, &PropertyEdit::Remove { name: "author".into() }).unwrap();
        assert_eq!(removed, NOTE.replace("author:\n  name: Ola\n", ""));
        let renamed = edit(NOTE, &PropertyEdit::Rename { name: "dziwna: nazwa".into(), to: "liczba".into() }).unwrap();
        assert_eq!(renamed, NOTE.replace("\"dziwna: nazwa\"", "liczba"));
        assert!(edit(NOTE, &PropertyEdit::Rename { name: "status".into(), to: "tags".into() }).is_err());
    }

    #[test]
    fn values_read_back_as_written() {
        for value in
            ["a # b", "- x", "null", "007", "tak: nie", "\"", "{{date}}", "2026-12-30", "true", "x, y", "[a]", "a\nb"]
        {
            for list in [false, true] {
                let text = set("tekst\r\n", "p", &[value], list).unwrap();
                assert!(text.starts_with("---\r\np: ") && text.ends_with("---\r\ntekst\r\n"), "{text:?}");
                assert_eq!(read(&text).properties[0].values, [value]);
            }
        }
    }

    #[test]
    fn a_block_appears_and_disappears_with_its_properties() {
        let text = set("tekst\n", "tags", &[], true).unwrap();
        assert_eq!(text, "---\ntags: []\n---\ntekst\n");
        assert_eq!(edit(&text, &PropertyEdit::Remove { name: "tags".into() }).unwrap(), "tekst\n");
        assert!(set("---\na: [1\n---\n", "b", &["1"], false).is_err());
    }

    #[test]
    fn kinds_and_other_spellings_are_recognised() {
        let text =
            "---\ncreatedAt: 2026-12-30\nmodified: 2026-12-30T10:00\nn: 5\nok: true\nl: [1]\nm: {a: 1}\ntags:\n---\n";
        let found: Vec<_> = read(text).properties.into_iter().map(|p| (p.kind, p.standard)).collect();
        use PropertyKind::*;
        assert_eq!(found.iter().map(|f| f.0).collect::<Vec<_>>(), [Date, Text, Number, Checkbox, List, Other, List]);
        assert_eq!(found[0].1.as_deref(), Some("created"));
        assert_eq!(found[1].1.as_deref(), Some("updated"));
    }

    #[test]
    fn standard_properties_fill_what_is_missing() {
        let today: jiff::civil::Date = "2026-12-30".parse().unwrap();
        assert_eq!(
            with_standard(String::new(), today),
            "---\ncreated: 2026-12-30\nupdated: 2026-12-30\ntags: []\n---\n"
        );
        assert_eq!(
            with_standard("---\ncreatedAt:\ntags: [a]\n---\nx".into(), today),
            "---\ncreatedAt: 2026-12-30\ntags: [a]\nupdated: 2026-12-30\n---\nx"
        );
        assert_eq!(with_standard("---\na: [1\n---\n".into(), today), "---\na: [1\n---\n");
    }

    #[test]
    fn the_date_of_the_last_change_follows_edits() {
        let today: jiff::civil::Date = "2026-12-30".parse().unwrap();
        let note = |date: &str, body: &str| format!("---\nupdatedAt: {date}\n---\n{body}");
        let stamp = |old: &str, base: &str| stamped(&note(base, "a"), &note(old, "b"), today);
        assert_eq!(stamp("2026-12-01", "2026-12-01"), Some(note("2026-12-30", "b")));
        assert_eq!(stamp("2026-12-01T10:00", "2026-12-01T10:00"), Some(note("2026-12-30", "b")));
        assert_eq!(stamp("2026-12-30T08:00", "2026-12-30T08:00"), None);
        assert_eq!(stamp("2026-11-01", "2026-12-01"), None);
        assert_eq!(stamp("kiedyś", "kiedyś"), None);
        assert_eq!(stamped("a", "b", today), None);
    }
}
