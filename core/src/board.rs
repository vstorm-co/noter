//! Boards: Markdown in the format of the Obsidian Kanban plugin. A board is read into columns and cards, and each edit
//! changes only the lines it concerns, so everything this module does not understand stays as it was.

use std::ops::Range;

use crate::{
    error::{NoterError, Result},
    parse::{self, Property},
    vault::safe_name,
};

const PROPERTY: &str = "kanban-plugin";
/// The plugin's sign that cards in a column are done.
const COMPLETE: &str = "**Complete**";
const SETTINGS: &str = "%% kanban:settings";
/// The plugin's indent for further lines of a card.
const INDENT: &str = "\t";

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Board {
    pub columns: Vec<BoardColumn>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BoardColumn {
    pub title: String,
    /// Cards that arrive here become done.
    pub completes: bool,
    pub cards: Vec<BoardCard>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BoardCard {
    /// Markdown without the checkbox and without the indent of further lines.
    pub text: String,
    /// The first line as a reader sees it, without dates: a name for a note made from the card.
    pub title: String,
    pub done: bool,
    /// Targets of `[[links]]`.
    pub links: Vec<String>,
}

/// Columns and cards are named by their position in the text the edit is made on.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum BoardEdit {
    AddColumn {
        title: String,
    },
    RenameColumn {
        column: u32,
        title: String,
    },
    /// Its cards go with it.
    DeleteColumn {
        column: u32,
    },
    /// `to` is the position after the move.
    MoveColumn {
        column: u32,
        to: u32,
    },
    /// Adds at the end of the column.
    AddCard {
        column: u32,
        text: String,
    },
    EditCard {
        column: u32,
        card: u32,
        text: String,
    },
    /// `to` is the position after the move.
    MoveCard {
        column: u32,
        card: u32,
        to_column: u32,
        to: u32,
    },
    CompleteCard {
        column: u32,
        card: u32,
        done: bool,
    },
    DeleteCard {
        column: u32,
        card: u32,
    },
    /// `target` is what `[[ ]]` should hold.
    LinkCard {
        column: u32,
        card: u32,
        target: String,
    },
}

struct Column {
    start: usize,
    title: Range<usize>,
    completes: bool,
    /// After the heading and the sign of a completing column.
    body: usize,
    /// End of the last line with content, before its line break. What follows only separates columns.
    filled: usize,
    end: usize,
    cards: Vec<Card>,
}

struct Card {
    /// Whole lines, with the last line break when there is one.
    range: Range<usize>,
    /// The character between the brackets.
    status: Range<usize>,
    text: usize,
}

struct Layout {
    columns: Vec<Column>,
    /// Where the archive, the settings or the end of the file begins.
    end: usize,
}

/// The first line, counted from 0, of the archive or settings below the columns.
pub fn end_line(text: &str) -> u32 {
    text[..scan(text).end].matches('\n').count() as u32
}

pub fn is_board(properties: &[Property]) -> bool {
    properties.iter().any(|p| p.name == PROPERTY && p.values.iter().any(|v| !v.is_empty()))
}

/// `## Title`, with the bytes of the title.
fn heading(line: &str) -> Option<Range<usize>> {
    let rest = line.strip_prefix("##")?;
    if !rest.is_empty() && !rest.starts_with([' ', '\t']) {
        return None;
    }
    let start = line.len() - rest.trim_start().len();
    Some(start..start.max(line.trim_end().len()))
}

/// Bytes of the status character and the start of the text in `- [ ] text`.
fn checkbox(line: &str) -> Option<(Range<usize>, usize)> {
    let inside = ["- [", "* [", "+ ["].iter().find_map(|open| line.strip_prefix(open))?;
    let status = inside.chars().next()?;
    let rest = inside[status.len_utf8()..].strip_prefix(']')?;
    let text = rest.strip_prefix([' ', '\t']).or(rest.is_empty().then_some(rest))?;
    Some((3..3 + status.len_utf8(), line.len() - text.len()))
}

fn is_rule(line: &str) -> bool {
    let marks: Vec<char> = line.chars().filter(|c| !c.is_whitespace()).collect();
    marks.len() >= 3 && ['*', '-', '_'].iter().any(|mark| marks.iter().all(|c| c == mark))
}

fn fence(line: &str) -> Option<&'static str> {
    ["```", "~~~"].into_iter().find(|mark| line.starts_with(mark))
}

/// A line that starts a new block even without an empty line before it.
fn interrupts(line: &str) -> bool {
    let title = line.trim_start_matches('#');
    is_rule(line)
        || fence(line).is_some()
        || (title.len() < line.len() && title.starts_with([' ', '\t']))
        || ["- ", "* ", "+ ", ">", "%%"].iter().any(|mark| line.starts_with(mark))
}

fn scan(text: &str) -> Layout {
    let mut layout = Layout { columns: Vec::new(), end: text.len() };
    let mut open_fence = None;
    let (mut in_card, mut after_blank) = (false, false);
    // A rule belongs to the archive only when the heading of the archive follows it.
    let mut rule: Option<(usize, usize)> = None;
    let mut next = parse::body_start(text);
    for raw in text[next..].split_inclusive('\n') {
        let (start, end) = (next, next + raw.len());
        next = end;
        let line = raw.trim_end_matches(['\n', '\r']);
        if open_fence.is_none() {
            if line.trim().is_empty() {
                after_blank = true;
                continue;
            }
            if line.starts_with(SETTINGS) {
                layout.end = start;
                break;
            }
            if let Some(title) = heading(line) {
                let name = line[title.clone()].to_lowercase();
                if let Some((at, filled)) = rule
                    && matches!(name.as_str(), "archive" | "archiwum")
                {
                    layout.end = at;
                    if let Some(last) = layout.columns.last_mut() {
                        last.filled = filled;
                    }
                    break;
                }
                layout.columns.push(Column {
                    start,
                    title: start + title.start..start + title.end,
                    completes: false,
                    body: end,
                    filled: start + line.len(),
                    end: 0,
                    cards: Vec::new(),
                });
                (in_card, after_blank, rule) = (false, false, None);
                continue;
            }
        }
        let separated = std::mem::take(&mut after_blank);
        let filled = layout.columns.last().map_or(start, |c| c.filled);
        if let Some(mark) = open_fence {
            if line.starts_with(mark) {
                open_fence = None;
            }
        } else {
            open_fence = fence(line);
            rule = is_rule(line).then_some((start, filled));
        }
        let Some(column) = layout.columns.last_mut() else { continue };
        column.filled = start + line.len();
        if open_fence.is_some() || fence(line).is_some() {
            in_card = false;
        } else if let Some((status, at)) = checkbox(line) {
            in_card = true;
            let status = start + status.start..start + status.end;
            column.cards.push(Card { range: start..end, status, text: start + at });
        } else if in_card && (line.starts_with([' ', '\t']) || !separated && !interrupts(line)) {
            if let Some(card) = column.cards.last_mut() {
                card.range.end = end;
            }
        } else {
            in_card = false;
            if column.cards.is_empty() && line.trim() == COMPLETE {
                (column.completes, column.body) = (true, end);
            }
        }
    }
    let starts: Vec<usize> = layout.columns.iter().skip(1).map(|c| c.start).chain([layout.end]).collect();
    for (column, end) in layout.columns.iter_mut().zip(starts) {
        column.end = end;
        column.body = column.body.min(end);
    }
    layout
}

/// The lines of a card after the first, as they are and without their indent.
fn further_lines<'a>(text: &'a str, card: &Card) -> Vec<(&'a str, &'a str)> {
    let lines: Vec<&str> = text[card.text..card.range.end].lines().skip(1).collect();
    let indent = indent(&lines);
    lines.into_iter().map(|raw| (raw, raw.strip_prefix(indent).unwrap_or_else(|| raw.trim_start()))).collect()
}

fn indent<'a>(lines: &[&'a str]) -> &'a str {
    let Some(first) = lines.iter().find(|l| !l.trim().is_empty()) else { return INDENT };
    if first.starts_with('\t') {
        return &first[..1];
    }
    &first[..first.len().min(4).min(first.len() - first.trim_start_matches(' ').len())]
}

fn card_text(text: &str, card: &Card) -> String {
    let first = text[card.text..card.range.end].lines().next().unwrap_or_default();
    let further = further_lines(text, card);
    [first].into_iter().chain(further.into_iter().map(|(_, line)| line)).collect::<Vec<_>>().join("\n")
}

/// The first line up to its dates and other fields.
fn head(card_text: &str) -> String {
    let first = card_text.lines().next().unwrap_or_default();
    let task = parse::parse(&format!("- [ ] {first}")).tasks.pop().map(|t| t.text).unwrap_or_default();
    let end = ["@{", "@[["].iter().filter_map(|mark| task.find(mark)).min().unwrap_or(task.len());
    task[..end].trim().to_owned()
}

pub fn read(text: &str) -> Board {
    let card = |card: &Card| {
        let content = card_text(text, card);
        let mut links = Vec::new();
        for link in parse::parse(&format!("- [ ] {content}")).links {
            if link.wiki && !link.embed && !links.contains(&link.target) {
                links.push(link.target);
            }
        }
        BoardCard {
            title: parse::plain(&head(&content)),
            done: matches!(&text[card.status.clone()], "x" | "X" | "-"),
            text: content,
            links,
        }
    };
    let layout = scan(text);
    let columns = layout.columns.iter().map(|c| BoardColumn {
        title: text[c.title.clone()].to_owned(),
        completes: c.completes,
        cards: c.cards.iter().map(card).collect(),
    });
    Board { columns: columns.collect() }
}

/// An empty board. The last column marks its cards as done.
pub fn create(columns: &[String]) -> Result<String> {
    let mut text = format!("---\n\n{PROPERTY}: board\n\n---\n\n");
    for (index, title) in columns.iter().enumerate() {
        text.push_str(&format!("## {}\n\n", column_title(title)?));
        if index + 1 == columns.len() {
            text.push_str(&format!("{COMPLETE}\n"));
        }
        text.push_str("\n\n");
    }
    text.push_str(&format!("\n\n{SETTINGS}\n```\n{{\"{PROPERTY}\":\"board\"}}\n```\n%%\n"));
    Ok(text)
}

fn replaced(text: &str, range: Range<usize>, with: &str) -> String {
    [&text[..range.start], with, &text[range.end..]].concat()
}

fn column_title(title: &str) -> Result<String> {
    let title = title.split_whitespace().collect::<Vec<_>>().join(" ");
    if title.is_empty() { Err(NoterError::InvalidEdit) } else { Ok(title) }
}

fn line_break(text: &str) -> &'static str {
    match text.find('\n') {
        Some(at) if text[..at].ends_with('\r') => "\r\n",
        _ => "\n",
    }
}

fn item<T>(items: &[T], index: u32) -> Result<&T> {
    items.get(index as usize).ok_or(NoterError::InvalidEdit)
}

pub fn apply(text: &str, edit: &BoardEdit) -> Result<String> {
    let Layout { columns, end } = scan(text);
    let eol = line_break(text);
    let card_at = |column: u32, card: u32| item(&item(&columns, column)?.cards, card);
    match edit {
        BoardEdit::AddColumn { title } => {
            let title = column_title(title)?;
            if let Some(last) = columns.last() {
                return Ok(replaced(text, last.filled..last.filled, &format!("{eol}{eol}## {title}")));
            }
            let before = &text[..end];
            let gap = match before.strip_suffix(eol) {
                _ if before.is_empty() => String::new(),
                None => eol.repeat(2),
                Some(rest) if rest.ends_with('\n') => String::new(),
                Some(_) => eol.to_owned(),
            };
            let after = if end < text.len() { eol.repeat(2) } else { eol.to_owned() };
            Ok(replaced(text, end..end, &format!("{gap}## {title}{after}")))
        }
        BoardEdit::RenameColumn { column, title } => {
            let range = item(&columns, *column)?.title.clone();
            let space = if text[..range.start].ends_with('#') { " " } else { "" };
            Ok(replaced(text, range, &format!("{space}{}", column_title(title)?)))
        }
        BoardEdit::DeleteColumn { column } => {
            let gone = item(&columns, *column)?;
            let index = *column as usize;
            let range = match (index.checked_sub(1).map(|i| &columns[i]), columns.get(index + 1)) {
                (_, Some(next)) => gone.start..next.start,
                (Some(previous), None) => previous.filled..gone.filled,
                (None, None) => gone.start..gone.filled,
            };
            Ok(replaced(text, range, ""))
        }
        BoardEdit::MoveColumn { column, to } => {
            item(&columns, *column)?;
            item(&columns, *to)?;
            // Gaps keep their places, so a move back gives the same file.
            let gaps = columns.iter().map(|c| &text[c.filled..c.end]);
            let mut parts: Vec<&str> = columns.iter().map(|c| &text[c.start..c.filled]).collect();
            let moved = parts.remove(*column as usize);
            parts.insert(*to as usize, moved);
            let joined: String = parts.into_iter().zip(gaps).flat_map(|(part, gap)| [part, gap]).collect();
            Ok(replaced(text, columns[0].start..end, &joined))
        }
        BoardEdit::AddCard { column, text: content } => {
            let column = item(&columns, *column)?;
            let content = content.trim();
            if content.is_empty() {
                return Err(NoterError::InvalidEdit);
            }
            let status = if column.completes { 'x' } else { ' ' };
            let lines = content.lines().collect::<Vec<_>>().join(&format!("{eol}{INDENT}"));
            Ok(insert_card(text, column, column.cards.len(), &format!("- [{status}] {lines}"), eol))
        }
        BoardEdit::EditCard { column, card, text: content } => {
            edit_card(text, card_at(*column, *card)?, content.trim(), eol)
        }
        BoardEdit::MoveCard { column, card, to_column, to } => {
            let (from, target) = (item(&columns, *column)?, item(&columns, *to_column)?);
            let moved = card_at(*column, *card)?;
            let status = &text[moved.status.clone()];
            let status = match (from.completes, target.completes) {
                (false, true) => "x",
                (true, false) if matches!(status, "x" | "X") => " ",
                _ => status,
            };
            let block = [
                &text[moved.range.start..moved.status.start],
                status,
                text[moved.status.end..moved.range.end].trim_end_matches(['\n', '\r']),
            ]
            .concat();
            let without = replaced(text, moved.range.clone(), "");
            let columns = scan(&without).columns;
            let target = item(&columns, *to_column)?;
            if *to as usize > target.cards.len() {
                return Err(NoterError::InvalidEdit);
            }
            Ok(insert_card(&without, target, *to as usize, &block, eol))
        }
        BoardEdit::CompleteCard { column, card, done } => {
            Ok(replaced(text, card_at(*column, *card)?.status.clone(), if *done { "x" } else { " " }))
        }
        BoardEdit::DeleteCard { column, card } => Ok(replaced(text, card_at(*column, *card)?.range.clone(), "")),
        BoardEdit::LinkCard { column, card, target } => {
            let card = card_at(*column, *card)?;
            edit_card(text, card, &linked(&card_text(text, card), target), eol)
        }
    }
}

fn insert_card(text: &str, column: &Column, at: usize, block: &str, eol: &str) -> String {
    let insert = |at: usize, block: &str| replaced(text, at..at, block);
    if let Some(next) = column.cards.get(at) {
        return insert(next.range.start, &format!("{block}{eol}"));
    }
    if let Some(last) = column.cards.last() {
        let end = last.range.end;
        return if text[..end].ends_with('\n') {
            insert(end, &format!("{block}{eol}"))
        } else {
            insert(end, &format!("{eol}{block}"))
        };
    }
    if !text[..column.body].ends_with('\n') {
        return insert(column.body, &format!("{eol}{block}{eol}"));
    }
    let mut at = column.body;
    let blank = |from: usize| text[from..column.end].split_inclusive('\n').next().filter(|l| l.trim().is_empty());
    if let (false, Some(line)) = (column.completes, blank(at)) {
        at += line.len();
    }
    let gap = if at == text.len() || blank(at).is_some() { "" } else { eol };
    insert(at, &format!("{block}{eol}{gap}"))
}

fn edit_card(text: &str, card: &Card, content: &str, eol: &str) -> Result<String> {
    if content.is_empty() {
        return Err(NoterError::InvalidEdit);
    }
    if content == card_text(text, card).trim() {
        return Ok(text.to_owned());
    }
    let old = further_lines(text, card);
    let raw: Vec<&str> = old.iter().map(|(raw, _)| *raw).collect();
    let mut block = String::new();
    if text[..card.text].ends_with(']') {
        block.push(' ');
    }
    for (index, line) in content.lines().enumerate() {
        if index == 0 {
            block.push_str(line);
            continue;
        }
        block.push_str(eol);
        match old.iter().find(|(_, shown)| *shown == line) {
            // Lines the user left alone keep their own indent.
            Some((raw, _)) => block.push_str(raw),
            None => block.extend([Some(indent(&raw)).filter(|i| !i.is_empty()).unwrap_or(INDENT), line]),
        }
    }
    let end = card.text + text[card.text..card.range.end].trim_end_matches(['\n', '\r']).len();
    Ok(replaced(text, card.text..end, &block))
}

/// The card with a link to the note: its title becomes the link when the note is named after it.
fn linked(card_text: &str, target: &str) -> String {
    let head = head(card_text);
    let name = target.rsplit('/').next().unwrap_or(target);
    let rest = card_text.strip_prefix(head.as_str());
    let wanted = safe_name(&head);
    // A taken name gets a number.
    let named_after = name.strip_prefix(wanted.as_str()).is_some_and(|number| {
        number.is_empty() || number.strip_prefix(' ').is_some_and(|n| n.bytes().all(|b| b.is_ascii_digit()))
    });
    if let Some(rest) = rest
        && named_after
        && !wanted.is_empty()
        && !head.contains(['[', ']', '|'])
    {
        let shown = if target == head { String::new() } else { format!("|{head}") };
        return format!("[[{target}{shown}]]{rest}");
    }
    // Before the dates: the Tasks plugin reads them from the end of the line.
    match rest {
        Some(rest) if !head.is_empty() => format!("{head} [[{target}]]{rest}"),
        _ => format!("[[{target}]] {card_text}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::merge::{LineKind, diff};
    use BoardEdit::{
        AddCard, AddColumn, CompleteCard, DeleteCard, DeleteColumn, EditCard, LinkCard, MoveCard, MoveColumn,
        RenameColumn,
    };

    /// Everything the plugin writes, and things people add by hand.
    const SAMPLE: &str = "---\n\nkanban-plugin: board\ncolor: red\n\n---\n\nWstęp\n\n## Do zrobienia (3)\n\n\
- [ ] Zadzwonić do [[Ola|Oli]] 📅 2026-12-30 🕒 15:00\n- [ ] Opis\n\tdruga linia\n\t- [x] krok\n\t\n\tpo przerwie #tag\n\
* [/] Gwiazdka ^abc\n\nLuźny akapit\n- punkt bez pola\n\n```\n## to nie kolumna\n- [ ] to nie karta\n```\n\n\n\
## Zrobione\n\n**Complete**\n- [x] Gotowe\n    cztery spacje\nleniwa linia\n\n\n***\n\n## Archive\n\n- [x] stara\n\n\
%% kanban:settings\n```\n{\"kanban-plugin\":\"board\",\"list-collapse\":[false,true]}\n```\n%%";

    fn cards(text: &str) -> Vec<Vec<String>> {
        read(text).columns.into_iter().map(|c| c.cards.into_iter().map(|c| c.text).collect()).collect()
    }

    fn changed(old: &str, new: &str) -> Vec<String> {
        let sign = |kind: &LineKind| if *kind == LineKind::Added { '+' } else { '-' };
        let lines = diff(old, new).into_iter().filter(|l| l.kind != LineKind::Same);
        lines.map(|l| format!("{}{}", sign(&l.kind), l.text)).collect()
    }

    /// The same edit on `\r\n` text has to give the same lines, all ending with `\r\n`.
    fn edited(text: &str, edit: &BoardEdit) -> String {
        let new = apply(text, edit).unwrap();
        if text.contains('\n') {
            assert_eq!(apply(&text.replace('\n', "\r\n"), edit).unwrap(), new.replace('\n', "\r\n"), "{edit:?}");
        }
        new
    }

    #[test]
    fn reads_columns_and_cards_and_nothing_else() {
        let board = read(SAMPLE);
        assert_eq!(board.columns.iter().map(|c| &c.title).collect::<Vec<_>>(), ["Do zrobienia (3)", "Zrobione"]);
        assert_eq!(board.columns.iter().map(|c| c.completes).collect::<Vec<_>>(), [false, true]);
        assert_eq!(
            cards(SAMPLE),
            [
                vec![
                    "Zadzwonić do [[Ola|Oli]] 📅 2026-12-30 🕒 15:00",
                    "Opis\ndruga linia\n- [x] krok\n\npo przerwie #tag",
                    "Gwiazdka ^abc"
                ],
                vec!["Gotowe\ncztery spacje\nleniwa linia"]
            ]
        );
        let call = &board.columns[0].cards[0];
        assert_eq!((call.title.as_str(), call.links.as_slice()), ("Zadzwonić do Oli", ["Ola".to_owned()].as_slice()));
        assert!(!call.done && board.columns[1].cards[0].done);
        assert_eq!(read(&SAMPLE.replace('\n', "\r\n")), board);
    }

    #[test]
    fn only_the_property_makes_a_board() {
        for (text, board) in [
            (SAMPLE, true),
            ("---\nkanban-plugin: basic\n---\n", true),
            ("---\nkanban-plugin:\n---\n", false),
            ("## A\n- [ ] kanban-plugin: board\n", false),
        ] {
            assert_eq!(is_board(&parse::parse(text).properties), board, "{text:?}");
        }
    }

    #[test]
    fn edits_change_only_their_lines() {
        for (edit, lines) in [
            (RenameColumn { column: 0, title: " Teraz\n(2) ".into() }, vec!["-## Do zrobienia (3)", "+## Teraz (2)"]),
            (AddColumn { title: "Nowa".into() }, vec!["+## Nowa", "+"]),
            (AddCard { column: 0, text: "raz\n\ndwa\n".into() }, vec!["+- [ ] raz", "+\t", "+\tdwa"]),
            (AddCard { column: 1, text: "raz".into() }, vec!["+- [x] raz"]),
            (
                EditCard { column: 0, card: 1, text: "Opis\ndruga\n- [x] krok\n\npo przerwie #tag".into() },
                vec!["-\tdruga linia", "+\tdruga"],
            ),
            (
                EditCard { column: 1, card: 0, text: "Gotowe\nnowa\nleniwa linia".into() },
                vec!["-    cztery spacje", "+    nowa"],
            ),
            (EditCard { column: 0, card: 0, text: "Zadzwonić do [[Ola|Oli]] 📅 2026-12-30 🕒 15:00".into() }, vec![]),
            (CompleteCard { column: 0, card: 2, done: true }, vec!["-* [/] Gwiazdka ^abc", "+* [x] Gwiazdka ^abc"]),
            (DeleteCard { column: 0, card: 2 }, vec!["-* [/] Gwiazdka ^abc"]),
            (
                MoveCard { column: 0, card: 2, to_column: 0, to: 0 },
                vec!["+* [/] Gwiazdka ^abc", "-* [/] Gwiazdka ^abc"],
            ),
            (
                MoveCard { column: 0, card: 2, to_column: 1, to: 1 },
                vec!["-* [/] Gwiazdka ^abc", "+* [x] Gwiazdka ^abc"],
            ),
        ] {
            let new = edited(SAMPLE, &edit);
            assert_eq!(changed(SAMPLE, &new), lines, "{edit:?}\n{new}");
        }
    }

    #[test]
    fn moves_can_be_reversed_byte_for_byte() {
        let there = edited(SAMPLE, &MoveColumn { column: 0, to: 1 });
        assert_eq!(read(&there).columns.iter().map(|c| c.completes).collect::<Vec<_>>(), [true, false]);
        assert_eq!(edited(&there, &MoveColumn { column: 1, to: 0 }), SAMPLE);

        let there = edited(SAMPLE, &MoveCard { column: 1, card: 0, to_column: 0, to: 1 });
        assert!(there.contains("- [ ] Gotowe\n    cztery spacje\nleniwa linia\n- [ ] Opis\n"));
        assert_eq!(edited(&there, &MoveCard { column: 0, card: 1, to_column: 1, to: 0 }), SAMPLE);

        let there = edited(SAMPLE, &AddColumn { title: "Nowa".into() });
        assert_eq!(edited(&there, &DeleteColumn { column: 2 }), SAMPLE);
    }

    #[test]
    fn deleting_a_column_leaves_the_rest() {
        let new = edited(SAMPLE, &DeleteColumn { column: 0 });
        let (before, after) = (SAMPLE.find("## Do").unwrap(), SAMPLE.find("## Zrobione").unwrap());
        assert_eq!(new, [&SAMPLE[..before], &SAMPLE[after..]].concat());
        let empty = edited(&new, &DeleteColumn { column: 0 });
        assert!(read(&empty).columns.is_empty() && empty.contains("***\n\n## Archive\n\n- [x] stara"));
        assert_eq!(cards(&edited(&empty, &AddColumn { title: "A".into() })), [Vec::<String>::new()]);
    }

    #[test]
    fn small_and_unusual_files_stay_well_formed() {
        for (text, edit, want) in [
            ("", AddColumn { title: "A".into() }, "## A\n"),
            ("tekst", AddColumn { title: "A".into() }, "tekst\n\n## A\n"),
            ("## A", AddCard { column: 0, text: "x".into() }, "## A\n- [ ] x\n"),
            ("## A\n## B\n", AddCard { column: 0, text: "x".into() }, "## A\n- [ ] x\n\n## B\n"),
            ("## A\n\n## B\n", AddCard { column: 0, text: "x".into() }, "## A\n\n- [ ] x\n\n## B\n"),
            ("## A\n\ntekst\n", AddCard { column: 0, text: "x".into() }, "## A\n\n- [ ] x\n\ntekst\n"),
            ("## A\n- [ ] a", AddCard { column: 0, text: "x".into() }, "## A\n- [ ] a\n- [ ] x"),
            ("## A\n- [ ]", EditCard { column: 0, card: 0, text: "x".into() }, "## A\n- [ ] x"),
            ("##\n", RenameColumn { column: 0, title: "A".into() }, "## A\n"),
            ("## A\n- [ ] a\n\n## B\n- [ ] b", MoveColumn { column: 0, to: 1 }, "## B\n- [ ] b\n\n## A\n- [ ] a"),
        ] {
            assert_eq!(edited(text, &edit), want, "{text:?} {edit:?}");
        }
        // Without its rule the archive is an ordinary column.
        assert_eq!(read("## Archive\n- [ ] a\n").columns.len(), 1);
    }

    #[test]
    fn a_link_joins_the_card_before_its_dates() {
        for (card, target, want) in [
            ("Plan podróży 📅 2026-12-30", "Plan podróży", "[[Plan podróży]] 📅 2026-12-30"),
            ("Plan: a/b\nopis", "Plan ab", "[[Plan ab|Plan: a/b]]\n\topis"),
            ("Plan", "Praca/Plan 2", "[[Praca/Plan 2|Plan]]"),
            ("Zadzwonić @{2026-12-30}", "Ola", "Zadzwonić [[Ola]] @{2026-12-30}"),
            ("Do [[Oli]]", "Plan", "Do [[Oli]] [[Plan]]"),
            ("📅 2026-12-30", "Plan", "[[Plan]] 📅 2026-12-30"),
        ] {
            let text = apply("## A\n", &AddCard { column: 0, text: card.into() }).unwrap();
            let new = edited(&text, &LinkCard { column: 0, card: 0, target: target.into() });
            assert_eq!(new, format!("## A\n- [ ] {want}\n"));
        }
    }

    #[test]
    fn edits_that_make_no_sense_are_refused() {
        for edit in [
            AddColumn { title: " \n".into() },
            AddCard { column: 0, text: "  ".into() },
            EditCard { column: 0, card: 0, text: String::new() },
            DeleteCard { column: 0, card: 3 },
            MoveColumn { column: 0, to: 2 },
            MoveCard { column: 0, card: 0, to_column: 0, to: 3 },
            MoveCard { column: 0, card: 0, to_column: 2, to: 0 },
        ] {
            assert!(matches!(apply(SAMPLE, &edit), Err(NoterError::InvalidEdit)), "{edit:?}");
        }
    }

    #[test]
    fn a_new_board_reads_back() {
        let text = create(&["Do zrobienia".into(), "Zrobione".into()]).unwrap();
        let board = read(&text);
        assert!(is_board(&parse::parse(&text).properties));
        assert_eq!(board.columns.iter().map(|c| c.completes).collect::<Vec<_>>(), [false, true]);
        let new = edited(&text, &AddCard { column: 1, text: "a".into() });
        assert_eq!(changed(&text, &new), ["+- [x] a"]);
    }
}
