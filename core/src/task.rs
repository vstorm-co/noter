//! Dated tasks in the format of the Obsidian Tasks and Planner plugins: completing, repeating and quick adding.

use std::sync::LazyLock;

use jiff::{
    Span, ToSpan,
    civil::{Date, Weekday},
};
use regex::Regex;

use crate::{
    error::{NoterError, Result},
    parse::{self, Checkbox, pattern},
    text::fold,
};

/// The note that quick tasks are added to.
pub const TASKS_NOTE: &str = "Tasks.md";

pattern!(DATE, r"([📅🛫⏳])\u{FE0F}?\s*(\d{4}-\d{2}-\d{2})");
pattern!(DUE, r"(📅\u{FE0F}?\s*)\d{4}-\d{2}-\d{2}");
pattern!(CREATED, r"(➕\u{FE0F}?\s*)\d{4}-\d{2}-\d{2}");
pattern!(REPEAT, r"🔁\u{FE0F}?\s*([\p{L}0-9, !]*)");
pattern!(STATUS, r"^(\s*[-*+] \[)[ xX/-]\]");
pattern!(BLOCK, r"\s+\^[A-Za-z0-9-]+\s*$");
// What names one line or task and must not appear twice.
pattern!(IDENTITY, r"\s*(?:🆔|⛔)\u{FE0F}?\s*[A-Za-z0-9_-]+(?:\s*,\s*[A-Za-z0-9_-]+)*");
pattern!(HOUR, r"\s*🕒\u{FE0F}?\s*\d{1,2}:\d{2}");
pattern!(TIME, r"^\d{1,2}:\d{2}$");

/// One edit of a note's lines, kept so that it can be undone.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TaskChange {
    pub path: String,
    /// First changed line, counted from 0 in the file.
    pub line: u32,
    pub before: String,
    pub after: String,
    /// How far the lines below moved.
    pub added_lines: u32,
}

/// A task to be written.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct QuickTask {
    pub text: String,
    pub due: String,
    pub time: Option<String>,
}

/// What a typed phrase such as "Send offer tomorrow 15:00" says. The caller decides what a missing date means.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct QuickPhrase {
    pub text: String,
    pub due: Option<String>,
    pub time: Option<String>,
}

/// What takes the place of a word such as `@tomorrow`.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TypedDate {
    /// The length of the word with its `@`, in UTF-16.
    pub length: u32,
    pub text: String,
}

pub fn iso_date(text: &str) -> Result<Date> {
    text.parse().map_err(|_| NoterError::InvalidDate { text: text.to_owned() })
}

/// The lines that replace a completed task: the next occurrence, when it repeats, then the finished one.
pub fn completed(task: &Checkbox, today: Date) -> Result<Vec<String>> {
    let mut lines = Vec::new();
    if let Some(rule) = &task.repeats {
        let unknown = || NoterError::UnknownRepeat { rule: rule.clone() };
        let due: Date = task.due.as_deref().and_then(|d| d.parse().ok()).ok_or_else(unknown)?;
        let next = next_date(rule, due, today).ok_or_else(unknown)?;
        lines.push(next_occurrence(&task.source, due, next, today).ok_or_else(unknown)?);
    }
    let done = STATUS.replace(&task.source, "${1}x]");
    // A block id only works at the very end of the line.
    let end = BLOCK.find(&done).map_or(done.trim_end().len(), |id| id.start());
    lines.push(format!("{} ✅ {today}{}", &done[..end], &done[end..]));
    Ok(lines)
}

/// A task without a date gets one.
pub fn moved(task: &Checkbox, to: Date) -> String {
    let source = &task.source;
    if !DUE.is_match(source) {
        // A name for links has to stay at the end.
        let end = BLOCK.find(source).map_or(source.trim_end().len(), |id| id.start());
        return format!("{} 📅 {to}{}", &source[..end], &source[end..]);
    }
    DUE.replace(&task.source, format!("${{1}}{to}")).into_owned()
}

/// The task on another day and at another hour, or at none.
pub fn scheduled(task: &Checkbox, to: Date, time: Option<&str>) -> String {
    let line = moved(task, to);
    let line = HOUR.replace_all(&line, "");
    let Some(time) = time else { return line.into_owned() };
    // Next to the date, where the format of the plugins has it.
    let end = DUE.find(&line).map_or(line.len(), |date| date.end());
    format!("{} 🕒 {time}{}", &line[..end], &line[end..])
}

pub fn repeat_rule(content: &str) -> Option<String> {
    REPEAT.captures(content).map(|c| c[1].trim().to_owned())
}

fn next_occurrence(line: &str, due: Date, next: Date, today: Date) -> Option<String> {
    let shift = due.until(next).ok()?;
    let mut out = String::new();
    let mut at = 0;
    for found in DATE.captures_iter(line) {
        let date = found.get(2)?;
        // A date that does not exist was never a date of this task.
        let Ok(old) = date.as_str().parse::<Date>() else { continue };
        out.push_str(&line[at..date.start()]);
        out.push_str(&old.checked_add(shift).ok()?.to_string());
        at = date.end();
    }
    out.push_str(&line[at..]);
    let open = STATUS.replace(&out, "${1} ]");
    let created = CREATED.replace(&open, format!("${{1}}{today}"));
    let plain = BLOCK.replace(&created, "");
    Some(IDENTITY.replace_all(&plain, "").trim_end().to_owned())
}

/// The first date after `due` that fits the rule. None when the rule is not understood.
fn next_date(rule: &str, due: Date, today: Date) -> Option<Date> {
    let rule = rule.to_lowercase();
    let mut words: Vec<&str> = rule.split([' ', ',']).filter(|w| !w.is_empty()).collect();
    let mut from = due;
    if let Some(rest) = words.strip_suffix(&["when", "done"]) {
        from = today;
        words = rest.to_vec();
    }
    let rest = words.strip_prefix(&["every"])?;
    let (count, rest) = match rest.split_first()? {
        (first, rest) if first.parse::<u16>().is_ok() => (first.parse::<u16>().ok().filter(|n| *n > 0)?, rest),
        _ => (1, rest),
    };
    let add = |span: Span| from.checked_add(span).ok();
    match rest {
        ["day" | "days"] => add(i64::from(count).days()),
        ["week" | "weeks"] => add(i64::from(count).weeks()),
        // Past the end of a shorter month this gives its last day.
        ["month" | "months"] => add(i64::from(count).months()),
        ["year" | "years"] => add(i64::from(count).years()),
        ["weekday"] if count == 1 => {
            from.series(1.day()).skip(1).find(|d| !matches!(d.weekday(), Weekday::Saturday | Weekday::Sunday))
        }
        ["week" | "weeks", "on", days @ ..] => next_weekday(from, days, count),
        days if count == 1 => next_weekday(from, days, 1),
        _ => None,
    }
}

/// The next of the named days this week, otherwise the first one `weeks` later. Weeks start on Monday.
fn next_weekday(from: Date, names: &[&str], weeks: u16) -> Option<Date> {
    let days: Vec<Weekday> =
        names.iter().filter(|n| **n != "and").map(|name| english_day(name)).collect::<Option<_>>()?;
    let after = |start: Date| start.series(1.day()).take(7).find(|d| *d > from && days.contains(&d.weekday()));
    let monday = from.checked_sub(i64::from(from.weekday().to_monday_zero_offset()).days()).ok()?;
    after(monday).or_else(|| after(monday.checked_add(i64::from(weeks).weeks()).ok()?))
}

fn english_day(word: &str) -> Option<Weekday> {
    Some(match word {
        "monday" => Weekday::Monday,
        "tuesday" => Weekday::Tuesday,
        "wednesday" => Weekday::Wednesday,
        "thursday" => Weekday::Thursday,
        "friday" => Weekday::Friday,
        "saturday" => Weekday::Saturday,
        "sunday" => Weekday::Sunday,
        _ => return None,
    })
}

/// Polish names in the forms used after "w", "na" and "do", without diacritics.
fn polish_day(word: &str) -> Option<Weekday> {
    Some(match word {
        "poniedzialek" | "poniedzialku" => Weekday::Monday,
        "wtorek" | "wtorku" => Weekday::Tuesday,
        "sroda" | "srode" | "srody" => Weekday::Wednesday,
        "czwartek" | "czwartku" => Weekday::Thursday,
        "piatek" | "piatku" => Weekday::Friday,
        "sobota" | "sobote" | "soboty" => Weekday::Saturday,
        "niedziela" | "niedziele" | "niedzieli" => Weekday::Sunday,
        _ => return None,
    })
}

fn weekday(word: &str) -> Option<Weekday> {
    english_day(word).or_else(|| polish_day(word))
}

/// The day a word names, without capitals and diacritics. A weekday is the coming one, never today.
fn named_day(word: &str, today: Date) -> Option<Date> {
    match word {
        "today" | "dzis" | "dzisiaj" => return Some(today),
        "tomorrow" | "jutro" => return today.tomorrow().ok(),
        _ => {}
    }
    if let Some(day) = weekday(word) {
        return today.nth_weekday(1, day).ok();
    }
    // Only the full form; `parse` alone would also take other ISO notations.
    (word.len() == 10).then(|| word.parse().ok()).flatten()
}

/// The day of a word after `@`. The sign says that a date is meant, so more words count than in a sentence.
fn marked_day(word: &str, today: Date) -> Option<Date> {
    match fold(word).as_str() {
        "yesterday" | "wczoraj" => today.yesterday().ok(),
        "pojutrze" => today.checked_add(2.days()).ok(),
        word => named_day(word, today),
    }
}

/// Reads the word before the column. A task without a date gets a due date, and any other text the plain date.
pub fn typed_date(line: &str, column: u32, today: Date) -> Option<TypedDate> {
    let mut left = column as usize;
    let end = line.char_indices().find_map(|(at, c)| {
        let here = left == 0;
        left = left.saturating_sub(c.len_utf16());
        here.then_some(at)
    });
    let before = &line[..end.unwrap_or(line.len())];
    let start = before.rfind('@')?;
    // An address such as ola@today and code in backticks stay as they are.
    if before[..start].chars().next_back().is_some_and(|c| !c.is_whitespace() && c != '(') {
        return None;
    }
    let day = marked_day(&before[start + 1..], today)?;
    let sign = if parse::is_task(line) && !line.contains('📅') { "📅 " } else { "" };
    Some(TypedDate { length: before[start..].encode_utf16().count() as u32, text: format!("{sign}{day}") })
}

/// Words before a weekday that make it mean something else than the coming one.
const OTHER_DAY: [&str; 16] = [
    "next", "last", "every", "each", "and", "co", "i", "kazdy", "kazda", "przyszly", "przyszla", "nastepny",
    "nastepna", "zeszly", "zeszla", "ostatni",
];
const PREPOSITIONS: [&str; 9] = ["on", "at", "by", "for", "w", "we", "o", "na", "do"];

/// Finds a date and a time in the phrase; the last ones count, because a task may be about another day.
/// Without a date the task is for today. None when there is nothing to do in it.
pub fn quick(input: &str, today: Date) -> Option<QuickPhrase> {
    let unmarked = input.replace(['📅', '🕒'], " ");
    let mut words: Vec<&str> = unmarked.split_whitespace().collect();
    let time = take_last(&mut words, |_, word| clock(word));
    let due = take_last(&mut words, |before, word| {
        if let Some(marked) = word.strip_prefix('@') {
            return marked_day(marked, today);
        }
        let word = fold(word);
        let other = before.is_some_and(|b| OTHER_DAY.contains(&fold(b.trim_end_matches(',')).as_str()));
        if other && weekday(&word).is_some() { None } else { named_day(&word, today) }
    });
    let text = words.join(" ").trim_end_matches([',', ' ']).to_owned();
    (!text.is_empty()).then(|| QuickPhrase { text, due: due.map(|d| d.to_string()), time })
}

/// Removes the last word that `read` understands, together with a preposition before it.
fn take_last<T>(words: &mut Vec<&str>, read: impl Fn(Option<&str>, &str) -> Option<T>) -> Option<T> {
    let (at, found) = (0..words.len()).rev().find_map(|at| {
        let before = at.checked_sub(1).map(|b| words[b]);
        Some((at, read(before, words[at].trim_end_matches([',', '.', ';', '!', '?']))?))
    })?;
    words.remove(at);
    if at > 0 && PREPOSITIONS.contains(&words[at - 1].to_lowercase().as_str()) {
        words.remove(at - 1);
    }
    Some(found)
}

/// "9:30" as "09:30", so that times sort as text. None when the clock has no such time.
pub fn clock(text: &str) -> Option<String> {
    let padded = format!("{text:0>5}");
    (TIME.is_match(text) && padded.parse::<jiff::civil::Time>().is_ok()).then_some(padded)
}

pub fn quick_line(task: &QuickTask) -> String {
    let time = task.time.as_ref().map(|t| format!(" 🕒 {t}")).unwrap_or_default();
    format!("- [ ] {} 📅 {}{time}", task.text, task.due)
}

/// Replaces whole lines starting at `line` when the text there is exactly `old`; None when it is not.
pub fn replace_lines(text: &str, line: u32, old: &str, new: &[&str]) -> Option<String> {
    let start: usize = text.split_inclusive('\n').take(line as usize).map(str::len).sum();
    let rest = text[start..].strip_prefix(old)?;
    let ends = rest.is_empty() || rest.starts_with('\n') || rest.starts_with("\r\n");
    ends.then(|| format!("{}{}{rest}", &text[..start], new.join(line_end(text))))
}

pub fn line_end(text: &str) -> &'static str {
    if text.contains("\r\n") { "\r\n" } else { "\n" }
}

/// The task on that line, if the line is still what the caller saw.
pub fn find(text: &str, line: u32, source: &str) -> Option<Checkbox> {
    parse::parse(text).tasks.into_iter().find(|t| t.line == line && t.source == source)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn day(text: &str) -> Date {
        text.parse().unwrap()
    }

    /// 2026-12-29 is a Tuesday.
    const TODAY: &str = "2026-12-29";

    fn complete(line: &str) -> Result<Vec<String>> {
        completed(&parse::parse(line).tasks[0], day(TODAY))
    }

    #[test]
    fn repeat_rules_give_the_next_date() {
        for (rule, due, want) in [
            ("every day", "2026-12-31", "2027-01-01"),
            ("every 3 days", "2026-12-20", "2026-12-23"),
            ("every weekday", "2026-12-24", "2026-12-25"),
            ("every weekday", "2026-12-25", "2026-12-28"),
            ("every week", "2026-12-29", "2027-01-05"),
            ("every 2 weeks", "2026-12-29", "2027-01-12"),
            ("every month", "2027-01-31", "2027-02-28"),
            ("every 3 months", "2026-12-01", "2027-03-01"),
            ("every year", "2028-02-29", "2029-02-28"),
            ("every 2 years", "2026-12-29", "2028-12-29"),
            ("every monday", "2026-12-28", "2027-01-04"),
            ("Every Monday", "2026-12-29", "2027-01-04"),
            ("every tuesday, friday", "2026-12-29", "2027-01-01"),
            ("every week on Wednesday, Friday, Sunday", "2027-01-03", "2027-01-06"),
            ("every week on Monday and Thursday", "2026-12-28", "2026-12-31"),
            ("every 2 weeks on Monday, Friday", "2026-12-28", "2027-01-01"),
            ("every 2 weeks on Monday, Friday", "2027-01-01", "2027-01-11"),
            ("every 2 days when done", "2026-12-01", "2026-12-31"),
        ] {
            assert_eq!(next_date(rule, day(due), day(TODAY)), Some(day(want)), "{rule} from {due}");
        }
    }

    #[test]
    fn unknown_repeat_rules_are_not_guessed() {
        for rule in [
            "",
            "every",
            "every 0 days",
            "every -1 days",
            "every full moon",
            "every month on the last",
            "every 2 weekdays",
            "every 2 mondays",
            "every week on",
            "every week on Monday, sometimes",
            "co tydzień",
            "daily",
            "every 99999999999 days",
        ] {
            assert_eq!(next_date(rule, day(TODAY), day(TODAY)), None, "{rule}");
        }
        assert!(matches!(
            complete("- [ ] Prać 🔁 co tydzień 📅 2026-12-29"),
            Err(NoterError::UnknownRepeat { rule }) if rule == "co tydzień"
        ));
    }

    #[test]
    fn completing_marks_the_task_and_keeps_a_block_id_last() {
        assert_eq!(
            complete("  * [/] Oferta 📅 2026-12-29 🕒 15:00").unwrap(),
            ["  * [x] Oferta 📅 2026-12-29 🕒 15:00 ✅ 2026-12-29"]
        );
        assert_eq!(
            complete("- [ ] Oferta 📅 2026-12-29 ^abc-1").unwrap(),
            ["- [x] Oferta 📅 2026-12-29 ✅ 2026-12-29 ^abc-1"]
        );
    }

    #[test]
    fn a_repeating_task_leaves_its_next_occurrence_above() {
        assert_eq!(
            complete(
                "- [/] Raport ⏫ 🔁 every week 🛫 2026-12-27 📅 2026-12-28 🕒 9:00 ➕ 2026-12-01 🆔 a1b2 #praca ^x"
            )
            .unwrap(),
            [
                "- [ ] Raport ⏫ 🔁 every week 🛫 2027-01-03 📅 2027-01-04 🕒 9:00 ➕ 2026-12-29 #praca",
                "- [x] Raport ⏫ 🔁 every week 🛫 2026-12-27 📅 2026-12-28 🕒 9:00 ➕ 2026-12-01 🆔 a1b2 #praca ✅ 2026-12-29 ^x",
            ]
        );
    }

    #[test]
    fn moving_changes_only_the_due_date() {
        let task = &parse::parse("- [ ] Umowa z 2026-12-01 🛫 2026-12-20 📅 2026-12-29 🕒 15:00").tasks[0];
        assert_eq!(moved(task, day("2027-01-04")), "- [ ] Umowa z 2026-12-01 🛫 2026-12-20 📅 2027-01-04 🕒 15:00");
    }

    #[test]
    fn an_hour_is_added_changed_and_taken_away() {
        let schedule = |line: &str, time| scheduled(&parse::parse(line).tasks[0], day("2027-01-04"), time);
        assert_eq!(
            schedule("- [ ] Umowa 📅 2026-12-29 #dom", Some("09:30")),
            "- [ ] Umowa 📅 2027-01-04 🕒 09:30 #dom"
        );
        assert_eq!(
            schedule("- [ ] Umowa 📅 2026-12-29 🕒 15:00 ➕ 2026-12-01", Some("09:30")),
            "- [ ] Umowa 📅 2027-01-04 🕒 09:30 ➕ 2026-12-01"
        );
        assert_eq!(schedule("- [ ] Umowa ^x", Some("09:30")), "- [ ] Umowa 📅 2027-01-04 🕒 09:30 ^x");
        assert_eq!(schedule("- [ ] Umowa 🕒 15:00 📅 2026-12-29 ^x", None), "- [ ] Umowa 📅 2027-01-04 ^x");
    }

    #[test]
    fn phrases_in_english_and_polish() {
        for (input, text, due, time) in [
            ("Send offer tomorrow 15:00", "Send offer", "2026-12-30", Some("15:00")),
            ("Wyślij ofertę jutro o 15:00", "Wyślij ofertę", "2026-12-30", Some("15:00")),
            ("Call Ola today, 9:05", "Call Ola", "2026-12-29", Some("09:05")),
            ("Zadzwoń do Oli dziś", "Zadzwoń do Oli", "2026-12-29", None),
            ("zadzwon dzisiaj", "zadzwon", "2026-12-29", None),
            ("Meet Jan on Friday at 10:30.", "Meet Jan", "2027-01-01", Some("10:30")),
            ("Trening w środę", "Trening", "2026-12-30", None),
            ("Raport do piątku", "Raport", "2027-01-01", None),
            ("Obiad w Niedzielę 13:00", "Obiad", "2027-01-03", Some("13:00")),
            // On a Tuesday "Tuesday" is the next one, because there is a word for today.
            ("Review tuesday", "Review", "2027-01-05", None),
            ("we wtorek siłownia", "siłownia", "2027-01-05", None),
            ("Tax 2027-04-30", "Tax", "2027-04-30", None),
            ("Tax 📅 2027-04-30 🕒 8:00", "Tax", "2027-04-30", Some("08:00")),
            // The last date is the due date.
            ("Prepare monday slides tomorrow", "Prepare monday slides", "2026-12-30", None),
            ("Buy milk", "Buy milk", "", None),
            ("Send offer @tomorrow 15:00", "Send offer", "2026-12-30", Some("15:00")),
            ("Oferta @pojutrze", "Oferta", "2026-12-31", None),
            ("Call 15:00", "Call", "", Some("15:00")),
        ] {
            let due = (!due.is_empty()).then(|| due.to_owned());
            let want = QuickPhrase { text: text.into(), due, time: time.map(Into::into) };
            assert_eq!(quick(input, day(TODAY)), Some(want), "{input}");
        }
    }

    #[test]
    fn a_word_after_at_becomes_a_date() {
        let typed = |line: &str| {
            let column = line.split('|').next().unwrap().encode_utf16().count() as u32;
            typed_date(&line.replace('|', ""), column, day(TODAY)).map(|d| (d.length, d.text))
        };
        for (line, length, text) in [
            ("- [ ] Oferta 🎉 @tomorrow|", 9, "📅 2026-12-30"),
            ("  * [/] @Dziś| dla Oli", 5, "📅 2026-12-29"),
            // A task has one due date; the second day is a part of the text.
            ("- [ ] Raport za @wczoraj| 📅 2027-01-02", 8, "2026-12-28"),
            ("Spotkanie @jutro| z Olą", 6, "2026-12-30"),
            ("(@pojutrze|)", 9, "2026-12-31"),
            ("- @piątek|", 7, "2027-01-01"),
            ("@tuesday|", 8, "2027-01-05"),
        ] {
            assert_eq!(typed(line), Some((length, text.to_owned())), "{line}");
        }
        for line in ["ola@today|", "`@today|", "@ola|", "@|", "jutro|", "@jutro rano|", "@today|s", "|@today", ""] {
            assert_eq!(typed(line).is_some(), line == "@today|s", "{line}");
        }
    }

    #[test]
    fn what_is_not_a_date_stays_in_the_text() {
        for input in [
            "Plan next friday",
            "Basen co środę",
            "Score 25:99",
            "Bad 2026-13-40",
            "Sun cream",
            "Ratio 1:2",
            "Log 20261230",
        ] {
            let task = quick(input, day(TODAY)).unwrap();
            assert_eq!((task.text.as_str(), task.due, task.time), (input, None, None));
        }
        for input in ["", "  ", "tomorrow", "jutro 15:00", "📅"] {
            assert_eq!(quick(input, day(TODAY)), None, "{input}");
        }
    }

    #[test]
    fn lines_are_replaced_only_when_they_match() {
        assert_eq!(replace_lines("a\r\nb\r\nc", 1, "b", &["x", "y"]).as_deref(), Some("a\r\nx\r\ny\r\nc"));
        assert_eq!(replace_lines("a\nb", 1, "b", &["x"]).as_deref(), Some("a\nx"));
        for (line, old) in [(0, "b"), (1, "bc"), (1, ""), (9, "b")] {
            assert_eq!(replace_lines("a\nbb\n", line, old, &["x"]), None, "{line} {old}");
        }
    }
}
