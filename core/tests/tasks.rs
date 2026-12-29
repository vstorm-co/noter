//! Changing dated tasks in real files.

#![allow(clippy::unwrap_used, reason = "a failed step should fail the test")]

use std::{fs, path::PathBuf};

use noter_core::{DatedTask, Noter, NoterError, QuickTask, SaveOutcome};
use tempfile::TempDir;

const TODAY: &str = "2026-12-29";

struct Setup {
    vault: TempDir,
    _data: TempDir,
    noter: Noter,
}

impl Setup {
    fn new(files: &[(&str, &str)]) -> Self {
        let (vault, data) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        for (path, text) in files {
            fs::write(vault.path().join(path), text).unwrap();
        }
        let noter = Noter::open(vault.path().to_str().unwrap().into(), data.path().to_str().unwrap().into()).unwrap();
        Self { vault, _data: data, noter }
    }

    fn file(&self, path: &str) -> PathBuf {
        self.vault.path().join(path)
    }

    fn disk(&self, path: &str) -> String {
        fs::read_to_string(self.file(path)).unwrap()
    }

    fn tasks(&self) -> Vec<DatedTask> {
        self.noter.dated_tasks("2099-12-31".into()).unwrap()
    }

    fn complete(&self, item: &DatedTask) -> noter_core::Result<noter_core::TaskChange> {
        self.noter.complete_task(item.path.clone(), item.task.line, item.task.source.clone(), TODAY.into())
    }
}

#[test]
fn completing_and_undoing_touches_only_the_task() {
    let text = "---\na: 1\n---\n# Plan\r\n- [ ] Bez daty\r\n- [ ] Oferta 📅 2026-12-29\r\n\r\nkoniec";
    let s = Setup::new(&[("a.md", text)]);
    let tasks = s.tasks();
    assert_eq!(tasks.len(), 1);
    let change = s.complete(&tasks[0]).unwrap();
    assert_eq!(s.disk("a.md"), text.replace("- [ ] Oferta 📅 2026-12-29", "- [x] Oferta 📅 2026-12-29 ✅ 2026-12-29"));
    assert!(s.tasks().is_empty());
    assert_eq!(s.noter.versions("a.md".into()).unwrap().len(), 1);
    s.noter.undo_task_change(change).unwrap();
    assert_eq!(s.disk("a.md"), text);
    assert_eq!(s.tasks(), tasks);
}

#[test]
fn a_repeating_task_gets_its_next_occurrence_and_undo_removes_it() {
    let text = "- [ ] Raport 🔁 every weekday 📅 2026-12-25\n  - [ ] krok\n";
    let s = Setup::new(&[("a.md", text)]);
    let change = s.complete(&s.tasks()[0]).unwrap();
    assert_eq!(
        s.disk("a.md"),
        "- [ ] Raport 🔁 every weekday 📅 2026-12-28\n- [x] Raport 🔁 every weekday 📅 2026-12-25 ✅ 2026-12-29\n  - [ ] krok\n"
    );
    assert_eq!(change.added_lines, 1);
    assert_eq!(s.tasks()[0].task.due.as_deref(), Some("2026-12-28"));
    s.noter.undo_task_change(change).unwrap();
    assert_eq!(s.disk("a.md"), text);
}

#[test]
fn an_unknown_repeat_rule_leaves_the_file_alone() {
    let text = "- [ ] Raport 🔁 every full moon 📅 2026-12-25\n";
    let s = Setup::new(&[("a.md", text)]);
    let error = s.complete(&s.tasks()[0]).unwrap_err();
    assert!(matches!(error, NoterError::UnknownRepeat { rule } if rule == "every full moon"));
    assert_eq!(s.disk("a.md"), text);
}

#[test]
fn a_line_that_changed_meanwhile_is_refused() {
    let s = Setup::new(&[("a.md", "- [ ] Raz 📅 2026-12-29\n- [ ] Dwa 📅 2026-12-29\n")]);
    let task = s.tasks()[0].clone();
    for other in [
        "- [ ] Nowe 📅 2026-12-29\n- [ ] Raz 📅 2026-12-29\n- [ ] Dwa 📅 2026-12-29\n",
        "- [ ] Raz inaczej 📅 2026-12-29\n",
        "- [ ] Raz 📅 2026-12-29 🕒 15:00\n",
        "",
    ] {
        fs::write(s.file("a.md"), other).unwrap();
        assert!(matches!(s.complete(&task), Err(NoterError::TaskChanged { .. })), "{other}");
        let moved = s.noter.move_task("a.md".into(), task.task.line, task.task.source.clone(), "2027-01-01".into());
        assert!(matches!(moved, Err(NoterError::TaskChanged { .. })));
        assert_eq!(s.disk("a.md"), other);
    }
}

#[test]
fn undo_is_refused_after_another_change_to_the_line() {
    let s = Setup::new(&[("a.md", "- [ ] Raz 📅 2026-12-29\n")]);
    let change = s.complete(&s.tasks()[0]).unwrap();
    let edited = "- [x] Raz i pół 📅 2026-12-29 ✅ 2026-12-29\n";
    fs::write(s.file("a.md"), edited).unwrap();
    assert!(matches!(s.noter.undo_task_change(change), Err(NoterError::TaskChanged { .. })));
    assert_eq!(s.disk("a.md"), edited);
}

#[test]
fn unsaved_writing_merges_with_a_completed_task() {
    let base = "Wstęp\n\n- [ ] Raz 📅 2026-12-29\n\nKoniec\n";
    let s = Setup::new(&[("a.md", base)]);
    s.complete(&s.tasks()[0]).unwrap();
    let outcome = s.noter.save("a.md".into(), base.into(), base.replace("Koniec", "Koniec dopisany")).unwrap();
    let want = "Wstęp\n\n- [x] Raz 📅 2026-12-29 ✅ 2026-12-29\n\nKoniec dopisany\n";
    assert_eq!(outcome, SaveOutcome::Merged { text: want.into() });
    assert_eq!(s.disk("a.md"), want);
}

#[test]
fn moving_a_task_changes_its_date() {
    let s = Setup::new(&[("a.md", "- [ ] Raz 📅 2026-12-29 🕒 9:00\n")]);
    let task = &s.tasks()[0];
    let path = || "a.md".to_owned();
    s.noter.move_task(path(), 0, task.task.source.clone(), "2027-01-05".into()).unwrap();
    assert_eq!(s.disk("a.md"), "- [ ] Raz 📅 2027-01-05 🕒 9:00\n");
    let bad = s.noter.move_task(path(), 0, s.tasks()[0].task.source.clone(), "2027-02-30".into());
    assert!(matches!(bad, Err(NoterError::InvalidDate { .. })));
}

#[test]
fn quick_tasks_go_to_the_end_of_the_tasks_note() {
    let s = Setup::new(&[]);
    let task = |text: &str, time: Option<&str>| QuickTask {
        text: text.into(),
        due: "2026-12-30".into(),
        time: time.map(Into::into),
    };
    s.noter.add_task(task("Oferta", Some("15:00"))).unwrap();
    assert_eq!(s.disk("Tasks.md"), "- [ ] Oferta 📅 2026-12-30 🕒 15:00\n");
    fs::write(s.file("Tasks.md"), "# Zadania\n\nbez końca").unwrap();
    s.noter.add_task(task("Mleko", None)).unwrap();
    assert_eq!(s.disk("Tasks.md"), "# Zadania\n\nbez końca\n- [ ] Mleko 📅 2026-12-30\n");
}

#[test]
fn tasks_are_ordered_by_day_and_timed_ones_come_first() {
    let s = Setup::new(&[(
        "a.md",
        "- [ ] c 📅 2026-12-29\n- [ ] b 📅 2026-12-29 🕒 15:00\n- [ ] a 📅 2026-12-29 🕒 9:30\n- [ ] z 📅 2026-12-28\n",
    )]);
    assert_eq!(s.tasks().iter().map(|t| t.task.text.as_str()).collect::<Vec<_>>(), ["z", "a", "b", "c"]);
}

#[test]
fn archived_cards_are_not_tasks() {
    let board = "---\nkanban-plugin: board\n---\n\n## Plan\n\n- [ ] Nowa 📅 2026-12-29\n\n***\n\n## Archive\n\n- [ ] Stara 📅 2026-12-29\n";
    let note = board.replace("kanban-plugin: board", "a: b");
    let s = Setup::new(&[("board.md", board), ("note.md", &note)]);
    let found: Vec<_> = s.tasks().iter().map(|t| format!("{} {}", t.path, t.task.text)).collect();
    assert_eq!(found, ["board.md Nowa", "note.md Nowa", "note.md Stara"]);
}
