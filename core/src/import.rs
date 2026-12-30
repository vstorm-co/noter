//! Notes from Apple Notes: their HTML as Markdown, with pictures as separate files.

use std::{collections::HashMap, iter::Peekable, str::Chars};

use base64::{Engine, engine::general_purpose::STANDARD};

/// A note as another app gives it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ForeignNote {
    /// What the other app calls it for good. It is kept in the note, so that importing again adds only new notes.
    pub source: String,
    pub folder: String,
    pub title: String,
    pub html: String,
    pub created_ms: i64,
    pub modified_ms: i64,
    /// Files that are not in the HTML.
    pub files: Vec<ForeignFile>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ForeignFile {
    pub name: String,
    pub data: Vec<u8>,
}

/// Property that says where an imported note comes from.
pub const SOURCE: &str = "imported-from";

pub struct Picture {
    /// Stands in the text where the picture belongs.
    pub mark: String,
    pub extension: String,
    pub data: Vec<u8>,
}

pub struct Converted {
    pub text: String,
    pub pictures: Vec<Picture>,
}

enum Piece {
    Open { name: String, attributes: HashMap<String, String> },
    Close(String),
    Text(String),
}

/// Never fails: what is not understood is left out and its text is kept.
fn pieces(html: &str) -> Vec<Piece> {
    let mut found = Vec::new();
    let mut chars = html.chars().peekable();
    let mut text = String::new();
    while let Some(c) = chars.next() {
        let starts_tag = chars.peek().is_some_and(|n| n.is_ascii_alphabetic() || matches!(n, '/' | '!' | '?'));
        if c != '<' || !starts_tag {
            text.push(c);
            continue;
        }
        if !text.is_empty() {
            found.push(Piece::Text(decoded(&std::mem::take(&mut text))));
        }
        if chars.next_if_eq(&'/').is_some() {
            let name: String = chars.by_ref().take_while(|c| *c != '>').collect();
            found.push(Piece::Close(name.trim().to_lowercase()));
            continue;
        }
        let mut name = String::new();
        while let Some(c) = chars.next_if(|c| !c.is_whitespace() && *c != '>' && *c != '/') {
            name.push(c);
        }
        let attributes = attributes(&mut chars);
        if !name.starts_with(['!', '?']) {
            found.push(Piece::Open { name: name.to_lowercase(), attributes });
        }
    }
    if !text.is_empty() {
        found.push(Piece::Text(decoded(&text)));
    }
    found
}

/// Reads up to and including `>`.
fn attributes(chars: &mut Peekable<Chars>) -> HashMap<String, String> {
    let mut found = HashMap::new();
    loop {
        while chars.next_if(|c| c.is_whitespace() || *c == '/').is_some() {}
        if chars.next_if_eq(&'>').is_some() || chars.peek().is_none() {
            return found;
        }
        let mut name = String::new();
        while let Some(c) = chars.next_if(|c| !c.is_whitespace() && !matches!(c, '=' | '>')) {
            name.push(c);
        }
        let mut value = String::new();
        if chars.next_if_eq(&'=').is_some() {
            match chars.next_if(|c| matches!(c, '"' | '\'')) {
                Some(quote) => value.extend(chars.by_ref().take_while(|c| *c != quote)),
                None => {
                    while let Some(c) = chars.next_if(|c| !c.is_whitespace() && *c != '>') {
                        value.push(c);
                    }
                }
            }
        }
        found.insert(name.to_lowercase(), decoded(&value));
    }
}

fn decoded(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(at) = rest.find('&') {
        out.push_str(&rest[..at]);
        rest = &rest[at..];
        let known = rest.find(';').filter(|end| *end <= 10).and_then(|end| {
            let name = &rest[1..end];
            let code = name.strip_prefix('#').map(|n| match n.strip_prefix(['x', 'X']) {
                Some(hex) => u32::from_str_radix(hex, 16),
                None => n.parse(),
            });
            let character = match (name, code) {
                (_, Some(code)) => char::from_u32(code.ok()?)?,
                ("amp", _) => '&',
                ("lt", _) => '<',
                ("gt", _) => '>',
                ("quot", _) => '"',
                ("apos", _) => '\'',
                ("nbsp", _) => ' ',
                _ => return None,
            };
            Some((character, end + 1))
        });
        let (character, length) = known.unwrap_or(('&', 1));
        out.push(if character == '\u{a0}' { ' ' } else { character });
        rest = &rest[length..];
    }
    out.push_str(rest);
    out
}

struct Writer {
    lines: Vec<String>,
    line: String,
    /// Where each open mark such as `**` began in the line.
    marks: Vec<(&'static str, usize)>,
    /// Kind of each open list and the number of its last item.
    lists: Vec<Option<u32>>,
    /// What the next line begins with, such as `- `.
    lead: String,
    heading: usize,
    code: bool,
    link: Option<(String, usize)>,
    /// Rows of the table being read.
    table: Option<Vec<Vec<String>>>,
    pictures: Vec<Picture>,
}

impl Writer {
    fn open(&mut self, mark: &'static str) {
        self.marks.push((mark, self.line.len()));
    }

    fn close(&mut self, mark: &'static str) {
        let Some(at) = self.marks.iter().rposition(|(open, _)| *open == mark) else { return };
        let (_, start) = self.marks.remove(at);
        self.surround(mark, start);
    }

    /// Spaces stay outside, because `** a**` is not bold.
    fn surround(&mut self, mark: &str, start: usize) {
        let Some(inside) = self.line.get(start..) else { return };
        let words = inside.trim();
        if words.is_empty() || (self.heading > 0 && mark == "**") {
            return;
        }
        let (before, after) = (inside.len() - inside.trim_start().len(), inside.len() - inside.trim_end().len());
        let text = format!("{}{mark}{words}{mark}{}", &inside[..before], &inside[inside.len() - after..]);
        self.line.replace_range(start.., &text);
    }

    /// Ends the line. `keep` also writes an empty one.
    fn end(&mut self, keep: bool) {
        // Marks do not reach over lines.
        for (mark, start) in std::mem::take(&mut self.marks).into_iter().rev() {
            self.surround(mark, start);
            self.marks.insert(0, (mark, 0));
        }
        let text = std::mem::take(&mut self.line);
        if let Some(cell) = self.table.as_mut().map(|rows| rows.last_mut().and_then(|row| row.last_mut())) {
            if let Some(cell) = cell.filter(|_| !text.trim().is_empty()) {
                if !cell.is_empty() {
                    cell.push_str("<br>");
                }
                cell.push_str(&text.trim().replace('|', "\\|"));
            }
            return;
        }
        if text.trim().is_empty() {
            if keep && self.lines.last().is_some_and(|l| !l.is_empty()) {
                self.lines.push(String::new());
            }
            return;
        }
        let lead = std::mem::take(&mut self.lead);
        let hashes = if self.heading > 0 { format!("{} ", "#".repeat(self.heading)) } else { String::new() };
        if self.heading > 0 && self.lines.last().is_some_and(|l| !l.is_empty()) {
            self.lines.push(String::new());
        }
        self.lines.push(format!("{lead}{hashes}{}", if lead.is_empty() { text.trim() } else { text.trim_start() }));
    }

    fn end_table(&mut self) {
        let Some(mut rows) = self.table.take() else { return };
        rows.retain(|row| !row.is_empty());
        let width = rows.iter().map(Vec::len).max().unwrap_or(0);
        if width == 0 {
            return;
        }
        if self.lines.last().is_some_and(|l| !l.is_empty()) {
            self.lines.push(String::new());
        }
        for (index, mut row) in rows.into_iter().enumerate() {
            row.resize(width, String::new());
            self.lines.push(format!("| {} |", row.join(" | ")));
            if index == 0 {
                self.lines.push(format!("|{}", " --- |".repeat(width)));
            }
        }
        self.lines.push(String::new());
    }

    fn picture(&mut self, source: &str) {
        let Some((kind, data)) = source.strip_prefix("data:image/").and_then(|s| s.split_once(";base64,")) else {
            return;
        };
        let data: String = data.chars().filter(|c| !c.is_whitespace()).collect();
        let Ok(data) = STANDARD.decode(data) else { return };
        let extension = match kind.split([';', '+']).next().unwrap_or(kind) {
            "jpeg" => "jpg",
            kind if kind.chars().all(|c| c.is_ascii_alphanumeric()) => kind,
            _ => return,
        };
        // A private character cannot be a part of the text of the note.
        let mark = format!("\u{F8FE}{}\u{F8FE}", self.pictures.len());
        self.line.push_str(&mark);
        self.pictures.push(Picture { mark, extension: extension.to_owned(), data });
    }
}

/// `title` is left out of the text when it is its first line, because the note is named after it.
pub fn markdown(html: &str, title: &str) -> Converted {
    let mut w = Writer {
        lines: Vec::new(),
        line: String::new(),
        marks: Vec::new(),
        lists: Vec::new(),
        lead: String::new(),
        heading: 0,
        code: false,
        link: None,
        table: None,
        pictures: Vec::new(),
    };
    let mut hidden = 0;
    for piece in pieces(html) {
        match piece {
            Piece::Open { name, attributes } => match name.as_str() {
                "style" | "script" | "title" => hidden += 1,
                "div" | "p" => w.end(false),
                "br" => w.end(true),
                "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => {
                    w.end(false);
                    w.heading = usize::from(name.as_bytes()[1] - b'0');
                }
                "b" | "strong" => w.open("**"),
                "i" | "em" => w.open("*"),
                "s" | "strike" | "del" => w.open("~~"),
                "tt" | "code" if !w.code => w.open("`"),
                "pre" => {
                    w.end(false);
                    w.lines.push("```".to_owned());
                    w.code = true;
                }
                "a" => w.link = attributes.get("href").map(|href| (href.clone(), w.line.len())),
                "ul" | "ol" => {
                    w.end(false);
                    w.lists.push((name == "ol").then_some(0));
                }
                "li" => {
                    w.end(false);
                    let depth = w.lists.len().saturating_sub(1);
                    let mark = match w.lists.last_mut() {
                        Some(Some(number)) => {
                            *number += 1;
                            format!("{number}. ")
                        }
                        _ => "- ".to_owned(),
                    };
                    w.lead = format!("{}{mark}", "    ".repeat(depth));
                }
                "table" => {
                    w.end(false);
                    w.table = Some(Vec::new());
                }
                "tr" => w.table.iter_mut().for_each(|rows| rows.push(Vec::new())),
                "td" | "th" => {
                    w.line.clear();
                    if let Some(row) = w.table.as_mut().and_then(|rows| rows.last_mut()) {
                        row.push(String::new());
                    }
                }
                "img" => w.picture(attributes.get("src").map_or("", String::as_str)),
                _ => {}
            },
            Piece::Close(name) => match name.as_str() {
                "style" | "script" | "title" => hidden = (hidden - 1).max(0),
                "div" | "p" | "td" | "th" => w.end(false),
                "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => {
                    w.end(false);
                    w.heading = 0;
                }
                "b" | "strong" => w.close("**"),
                "i" | "em" => w.close("*"),
                "s" | "strike" | "del" => w.close("~~"),
                "tt" | "code" if !w.code => w.close("`"),
                "pre" => {
                    let line = std::mem::take(&mut w.line);
                    if !line.is_empty() {
                        w.lines.push(line);
                    }
                    w.lines.push("```".to_owned());
                    w.code = false;
                }
                "a" => {
                    if let Some((href, start)) = w.link.take()
                        && let Some(shown) = w.line.get(start..).map(str::to_owned)
                        && !shown.trim().is_empty()
                        && shown.trim() != href
                    {
                        let address = href.replace(' ', "%20").replace('(', "%28").replace(')', "%29");
                        w.line.replace_range(start.., &format!("[{}]({address})", shown.trim()));
                    }
                }
                "li" => {
                    w.end(false);
                    w.lead.clear();
                }
                "ul" | "ol" => {
                    w.end(false);
                    w.lists.pop();
                    if w.lists.is_empty() && w.lines.last().is_some_and(|l| !l.is_empty()) {
                        w.lines.push(String::new());
                    }
                }
                "table" => w.end_table(),
                _ => {}
            },
            Piece::Text(text) if hidden > 0 => drop(text),
            Piece::Text(text) if w.code => {
                for (index, part) in text.split('\n').enumerate() {
                    if index > 0 {
                        let line = std::mem::take(&mut w.line);
                        w.lines.push(line);
                    }
                    w.line.push_str(part);
                }
            }
            Piece::Text(text) => {
                // A new line between tags is only the way the HTML is written.
                let flat = text.replace(['\n', '\r', '\t'], " ");
                if !(flat.trim().is_empty() && (w.line.is_empty() || text.contains('\n'))) {
                    w.line.push_str(&flat);
                }
            }
        }
    }
    w.end(false);
    w.end_table();
    let first = w.lines.first().map(|line| line.trim_start_matches('#').trim().to_owned());
    if first.is_some_and(|line| line == title.trim()) {
        w.lines.remove(0);
    }
    let text = w.lines.join("\n");
    let text = text.trim_matches('\n');
    Converted { text: if text.is_empty() { String::new() } else { format!("{text}\n") }, pictures: w.pictures }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text(html: &str) -> String {
        markdown(html, "").text
    }

    #[test]
    fn a_note_of_apple_notes_becomes_markdown() {
        let html = "<div><h1>Plan &amp; cele</h1></div>\n<div>Raz <b>dwa </b>trzy</div>\n<div><br></div>\n<div><b><h2>Etap</h2></b></div>\n\
            <ul>\n<li>mleko</li>\n<ul>\n<li>owsiane</li>\n</ul>\n<li><i>chleb</i></li>\n</ul>\n<ol>\n<li>a</li>\n<li>b</li>\n</ol>\n\
            <div><a href=\"https://a.b/c (d)\">strona</a> i <a href=\"https://x.y\">https://x.y</a></div>\n";
        let found = markdown(html, "Plan & cele");
        assert_eq!(
            found.text,
            "Raz **dwa** trzy\n\n## Etap\n- mleko\n    - owsiane\n- *chleb*\n\n1. a\n2. b\n\n[strona](https://a.b/c%20%28d%29) i https://x.y\n"
        );
    }

    #[test]
    fn tables_keep_their_cells() {
        let html = "<div>Przed</div><object><table><tbody><tr><td><div>A|1</div></td><td><div><b>B</b></div></td></tr>\
            <tr><td><div>x</div><div>y</div></td></tr></tbody></table></object><div>Po</div>";
        assert_eq!(text(html), "Przed\n\n| A\\|1 | **B** |\n| --- | --- |\n| x<br>y |  |\n\nPo\n");
    }

    #[test]
    fn pictures_leave_a_mark_in_their_place() {
        let found = markdown("<div>a <img style=\"max-width: 100%\" src=\"data:image/jpeg;base64,aGVq\"/> b</div>", "");
        assert_eq!((found.pictures[0].extension.as_str(), found.pictures[0].data.as_slice()), ("jpg", &b"hej"[..]));
        assert_eq!(found.text, format!("a {} b\n", found.pictures[0].mark));
        assert!(markdown("<img src=\"data:image/png;base64,@@\">", "").pictures.is_empty());
        assert!(markdown("<img src=\"https://a.b/c.png\">", "").pictures.is_empty());
    }

    #[test]
    fn broken_html_keeps_its_words() {
        assert_eq!(text("a < b &nieznane; &#380;&#x142; <b>c"), "a < b &nieznane; żł **c**\n");
        assert_eq!(text("<div>raz<br>dwa</div><div>trzy"), "raz\ndwa\ntrzy\n");
        assert_eq!(text("<style>x{}</style><b></b><a href='"), "");
        assert_eq!(text("<pre>a\n  b</pre>"), "```\na\n  b\n```\n");
        assert_eq!(text("<b>raz<br>dwa</b> trzy"), "**raz**\n**dwa** trzy\n");
    }
}
