//! Behaviour on a real folder and real SQLite files.

#![allow(clippy::unwrap_used, reason = "a failed step should fail the test")]

use std::{fs, path::Path, sync::Arc};

use noter_core::{
    ChangeKind, GraphKind, NewNote, Noter, NoterError, PropertyKind, SaveOutcome, VersionReason, open_tasks,
};
use tempfile::TempDir;

struct Setup {
    vault: TempDir,
    data: TempDir,
    noter: Noter,
}

impl Setup {
    fn new(files: &[(&str, &str)]) -> Self {
        let (vault, data) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        for (path, text) in files {
            put(vault.path(), path, text);
        }
        let noter = open(vault.path(), data.path());
        Self { vault, data, noter }
    }

    fn disk(&self, path: &str) -> String {
        fs::read_to_string(self.vault.path().join(path)).unwrap()
    }

    fn found(&self, query: &str) -> Vec<String> {
        self.noter.search(query.into(), 20).unwrap().into_iter().map(|n| n.title).collect()
    }
}

fn open(vault: &Path, data: &Path) -> Noter {
    Noter::open(vault.to_str().unwrap().into(), data.to_str().unwrap().into()).unwrap()
}

fn put(root: &Path, path: &str, text: &str) {
    let full = root.join(path);
    fs::create_dir_all(full.parent().unwrap()).unwrap();
    fs::write(full, text).unwrap();
}

#[test]
fn saving_keeps_the_replaced_text() {
    let s = Setup::new(&[("a.md", "one\n")]);
    assert_eq!(s.noter.save("a.md".into(), "one\n".into(), "two\n".into()).unwrap(), SaveOutcome::Saved);
    assert_eq!(s.disk("a.md"), "two\n");
    let versions = s.noter.versions("a.md".into()).unwrap();
    assert_eq!(versions.len(), 1);
    s.noter.restore_version("a.md".into(), versions[0].id).unwrap();
    assert_eq!(s.disk("a.md"), "one\n");
    // The text replaced by the restore can be brought back as well.
    let versions = s.noter.versions("a.md".into()).unwrap();
    assert_eq!(versions[0].reason, VersionReason::BeforeRestore);
    s.noter.restore_version("a.md".into(), versions[0].id).unwrap();
    assert_eq!(s.disk("a.md"), "two\n");
}

#[test]
fn autosaves_in_a_row_make_one_version() {
    let s = Setup::new(&[("a.md", "0")]);
    for n in 0..5 {
        s.noter.save("a.md".into(), n.to_string(), (n + 1).to_string()).unwrap();
    }
    assert_eq!(s.noter.versions("a.md".into()).unwrap().len(), 1);
}

#[test]
fn a_change_made_elsewhere_is_merged() {
    let s = Setup::new(&[("a.md", "a\nb\nc\n")]);
    put(s.vault.path(), "a.md", "a\nb\nC\n");
    let outcome = s.noter.save("a.md".into(), "a\nb\nc\n".into(), "A\nb\nc\n".into()).unwrap();
    assert_eq!(outcome, SaveOutcome::Merged { text: "A\nb\nC\n".into() });
    assert_eq!(s.disk("a.md"), "A\nb\nC\n");
}

#[test]
fn a_conflict_writes_nothing_until_it_is_resolved() {
    let s = Setup::new(&[("a.md", "old\n")]);
    put(s.vault.path(), "a.md", "theirs\n");
    let outcome = s.noter.save("a.md".into(), "old\n".into(), "mine\n".into()).unwrap();
    let SaveOutcome::Conflict { on_disk, .. } = outcome else { panic!("expected a conflict, got {outcome:?}") };
    assert_eq!(s.disk("a.md"), "theirs\n");
    assert_eq!(s.noter.versions("a.md".into()).unwrap()[0].reason, VersionReason::Unsaved);
    s.noter.save("a.md".into(), on_disk, "both\n".into()).unwrap();
    assert_eq!(s.disk("a.md"), "both\n");
}

#[test]
fn a_note_deleted_elsewhere_returns_only_with_unsaved_writing() {
    let s = Setup::new(&[("a.md", "x"), ("b.md", "x")]);
    for name in ["a.md", "b.md"] {
        fs::remove_file(s.vault.path().join(name)).unwrap();
    }
    s.noter.save("a.md".into(), "x".into(), "x".into()).unwrap();
    s.noter.save("b.md".into(), "x".into(), "new".into()).unwrap();
    assert!(!s.vault.path().join("a.md").exists());
    assert_eq!(s.disk("b.md"), "new");
}

#[test]
fn two_writers_never_lose_a_line() {
    let s = Setup::new(&[("a.md", "")]);
    let noter = Arc::new(s.noter);
    std::thread::scope(|scope| {
        for writer in 0..2 {
            let noter = Arc::clone(&noter);
            scope.spawn(move || {
                for n in 0..25 {
                    let line = format!("w{writer}-{n}");
                    loop {
                        let base = noter.read("a.md".into()).unwrap();
                        let text = format!("{base}{line}\n");
                        match noter.save("a.md".into(), base, text).unwrap() {
                            SaveOutcome::Conflict { .. } => {}
                            _ => break,
                        }
                    }
                }
            });
        }
    });
    let text = noter.read("a.md".into()).unwrap();
    for writer in 0..2 {
        for n in 0..25 {
            assert!(text.lines().any(|l| l == format!("w{writer}-{n}")), "lost w{writer}-{n}");
        }
    }
}

#[test]
fn outside_changes_and_deletions_reach_history() {
    let s = Setup::new(&[("a.md", "before\n"), ("b.md", "gone\n")]);
    put(s.vault.path(), "a.md", "after, longer\n");
    fs::remove_file(s.vault.path().join("b.md")).unwrap();
    assert_eq!(s.noter.refresh().unwrap(), ["a.md", "b.md"]);
    assert_eq!(s.noter.versions("a.md".into()).unwrap()[0].reason, VersionReason::OutsideChange);
    assert_eq!(s.noter.versions("b.md".into()).unwrap().len(), 1);
    assert!(s.noter.refresh().unwrap().is_empty());
}

#[test]
fn paths_outside_the_vault_are_refused() {
    let s = Setup::new(&[("a.md", "x")]);
    let outside = tempfile::tempdir().unwrap();
    put(outside.path(), "secret.md", "secret");
    let mut paths = vec!["../x.md", "/etc/hosts", "a/../../x.md", ".noter/x.md", "", "a\0.md", "C:/x.md", "a\\b.md"];
    // Making a link on Windows needs administrator rights.
    #[cfg(unix)]
    {
        std::os::unix::fs::symlink(outside.path(), s.vault.path().join("link")).unwrap();
        std::os::unix::fs::symlink(outside.path().join("new.md"), s.vault.path().join("dangling.md")).unwrap();
        paths.extend(["link/secret.md", "dangling.md"]);
    }
    paths.retain(|path| cfg!(windows) || *path != "C:/x.md");
    for path in paths {
        assert!(matches!(s.noter.read(path.into()), Err(NoterError::InvalidPath { .. })), "{path:?}");
        assert!(s.noter.save(path.into(), String::new(), "x".into()).is_err(), "{path:?}");
    }
    assert!(!outside.path().join("new.md").exists());
}

#[test]
fn the_data_folder_must_be_outside_the_vault() {
    let vault = tempfile::tempdir().unwrap();
    let root = vault.path().to_str().unwrap().to_owned();
    assert!(Noter::open(root.clone(), format!("{root}/data")).is_err());
}

#[test]
fn a_file_that_is_not_text_is_listed_and_left_alone() {
    let s = Setup::new(&[]);
    fs::write(s.vault.path().join("bin.md"), [0xff, 0xfe, 0x00]).unwrap();
    s.noter.refresh().unwrap();
    assert!(!s.noter.notes().unwrap()[0].readable);
    assert!(matches!(s.noter.save("bin.md".into(), String::new(), "x".into()), Err(NoterError::NotText { .. })));
    assert_eq!(fs::read(s.vault.path().join("bin.md")).unwrap(), [0xff, 0xfe, 0x00]);
}

#[test]
fn search_ignores_case_diacritics_and_small_typos() {
    let s = Setup::new(&[
        ("Żółta łódź.md", "Rejs po jeziorze #wakacje/mazury\n"),
        ("Synchronizacja.md", "Git oraz iCloud #praca\n"),
        ("Zakupy.md", "mleko\n"),
    ]);
    assert_eq!(s.found("zolta lodz"), ["Żółta łódź"]);
    assert_eq!(s.found("SYNCHRO"), ["Synchronizacja"]);
    assert_eq!(s.found("synchronizajca"), ["Synchronizacja"]);
    assert_eq!(s.found("#wakacje"), ["Żółta łódź"]);
    assert_eq!(s.found("#praca git"), ["Synchronizacja"]);
    assert!(s.found("#wakacje git").is_empty());
    // Characters with a meaning in the query language are only text here.
    for query in ["\"", "a\" OR *", "NEAR(", "#", "-", "'; DROP TABLE files"] {
        s.noter.search(query.into(), 5).unwrap();
    }
}

#[test]
fn backlinks_show_the_sentence() {
    let s = Setup::new(&[
        ("Plan.md", "x"),
        ("a/Jeden.md", "Wstęp\nZobacz [[plan#Cel|nasz plan]] jutro.\n"),
        ("a/Dwa.md", "[p](../Plan.md)"),
        ("a/Trzy.md", "`[[Plan]]`"),
    ]);
    let mut links = s.noter.info("Plan.md".into()).unwrap().backlinks;
    links.sort_by(|a, b| a.title.cmp(&b.title));
    assert_eq!(links.iter().map(|l| l.title.as_str()).collect::<Vec<_>>(), ["Dwa", "Jeden"]);
    assert_eq!(links[1].sentence, "Zobacz nasz plan jutro.");
}

#[test]
fn renaming_updates_every_link_to_the_note() {
    let s = Setup::new(&[
        ("Plan.md", "Sam: [[Plan]], obraz ![](img/a.png)\n"),
        ("img/a.png", "png"),
        ("b/Notatka.md", "[[Plan#Cel|tekst]] i [x](../Plan.md) i [[Inna]]\n"),
        ("Inna.md", ""),
    ]);
    let report = s.noter.rename_note("Plan.md".into(), "c".into(), "Nowy plan".into()).unwrap();
    assert_eq!(report.path, "c/Nowy plan.md");
    assert_eq!(report.updated_notes, ["b/Notatka.md"]);
    assert!(report.failed_notes.is_empty());
    assert_eq!(s.disk("b/Notatka.md"), "[[Nowy plan#Cel|tekst]] i [x](../c/Nowy%20plan.md) i [[Inna]]\n");
    assert_eq!(s.disk("c/Nowy plan.md"), "Sam: [[Nowy plan]], obraz ![](../img/a.png)\n");
    assert_eq!(s.noter.info("c/Nowy plan.md".into()).unwrap().backlinks.len(), 1);
}

#[test]
fn renaming_never_replaces_another_note() {
    let s = Setup::new(&[("a.md", "a"), ("b.md", "b")]);
    assert!(matches!(
        s.noter.rename_note("a.md".into(), String::new(), "b".into()),
        Err(NoterError::AlreadyExists { .. })
    ));
    assert_eq!((s.disk("a.md"), s.disk("b.md")), ("a".into(), "b".into()));
    // Changing only the case of a letter works on a case-insensitive disk.
    assert_eq!(s.noter.rename_note("a.md".into(), String::new(), "A".into()).unwrap().path, "A.md");
}

#[test]
fn trash_returns_the_note_without_overwriting() {
    let s = Setup::new(&[("a/n.md", "first")]);
    let item = s.noter.delete("a/n.md".into()).unwrap();
    assert!(s.noter.notes().unwrap().is_empty());
    assert_eq!(s.noter.trash_text(item.id.clone()).unwrap(), "first");
    put(s.vault.path(), "a/n.md", "second");
    assert_eq!(s.noter.restore_from_trash(item.id).unwrap(), "a/n 2.md");
    assert_eq!((s.disk("a/n.md"), s.disk("a/n 2.md")), ("second".into(), "first".into()));
    assert!(s.noter.trash().unwrap().is_empty());
    assert!(s.noter.delete_forever("../a".into()).is_err());
}

#[test]
fn templates_and_names() {
    let s = Setup::new(&[("templates/Spotkanie.md", "# {{title}}\nData: {{date}}\n")]);
    let template = s.noter.templates().unwrap()[0].path.clone();
    let path = s
        .noter
        .create_note("Praca".into(), "Rozmowa: Ola/Jan".into(), NewNote::FromTemplate { path: template }, false)
        .unwrap();
    assert_eq!(path, "Praca/Rozmowa OlaJan.md");
    assert!(s.disk(&path).starts_with("# Rozmowa OlaJan\nData: 20"));
    assert_eq!(s.noter.create_note(String::new(), "x".into(), NewNote::Empty, false).unwrap(), "x.md");
    assert_eq!(s.noter.create_note(String::new(), "x".into(), NewNote::Empty, false).unwrap(), "x 2.md");
}

#[test]
fn attachments_get_their_own_name_and_resolve() {
    let s = Setup::new(&[("n.md", "")]);
    assert_eq!(s.noter.add_attachment("a.png".into(), vec![1]).unwrap(), "attachments/a.png");
    assert_eq!(s.noter.add_attachment("a.png".into(), vec![2]).unwrap(), "attachments/a 2.png");
    let found = s.noter.resolve_link("n.md".into(), "a 2.png".into(), true).unwrap();
    assert_eq!(found.as_deref(), Some("attachments/a 2.png"));
}

#[test]
fn an_agent_session_can_be_reviewed_and_undone() {
    let s = Setup::new(&[("a.md", "one\n"), ("b.md", "two\n"), ("same.md", "")]);
    let session = s.noter.begin_agent_session().unwrap();
    put(s.vault.path(), "a.md", "one\nadded\n");
    put(s.vault.path(), "c.md", "new\n");
    fs::remove_file(s.vault.path().join("b.md")).unwrap();
    let changes = s.noter.session_changes(session).unwrap();
    let seen: Vec<_> = changes.iter().map(|c| (c.path.as_str(), c.kind, c.added_lines, c.removed_lines)).collect();
    assert_eq!(
        seen,
        [("a.md", ChangeKind::Edited, 1, 0), ("c.md", ChangeKind::Added, 1, 0), ("b.md", ChangeKind::Deleted, 0, 1)]
    );
    for path in ["a.md", "b.md", "c.md"] {
        s.noter.undo_session_change(session, path.into()).unwrap();
    }
    assert!(s.noter.session_changes(session).unwrap().is_empty());
    assert_eq!((s.disk("a.md"), s.disk("b.md")), ("one\n".into(), "two\n".into()));
    assert_eq!(s.noter.trash().unwrap()[0].original_path, "c.md");
}

#[test]
fn the_index_can_be_deleted_without_losing_history() {
    let s = Setup::new(&[("a.md", "one #tag 1\n- [ ] Zadanie 📅 2026-12-30\n")]);
    s.noter.save("a.md".into(), s.disk("a.md"), "dwa #tag\n- [ ] Zadanie 📅 2026-12-30\n".into()).unwrap();
    let Setup { vault, data, noter } = s;
    drop(noter);
    for name in ["index.db", "index.db-wal", "index.db-shm"] {
        let _ = fs::remove_file(data.path().join(name));
    }
    let noter = open(vault.path(), data.path());
    assert_eq!(noter.tags().unwrap()[0].tag, "tag");
    assert_eq!(noter.versions("a.md".into()).unwrap().len(), 1);
    assert_eq!(noter.dated_tasks("2026-12-30".into()).unwrap()[0].task.text, "Zadanie");
    assert!(noter.dated_tasks("2026-12-29".into()).unwrap().is_empty());
}

fn today() -> String {
    jiff::ZonedDateTime::now().date().to_string()
}

#[test]
fn a_new_note_gets_the_template_of_the_nearest_folder() {
    let s = Setup::new(&[
        ("templates/Spotkanie.md", "---\ntype: spotkanie\ncreated: {{date}}\n---\n# {{title}}\n"),
        ("templates/Inne.md", "inne\n"),
    ]);
    s.noter.create_folder("Praca".into()).unwrap();
    let set = |folder: &str, template: Option<&str>| {
        s.noter.set_folder_template(folder.into(), template.map(|t| format!("templates/{t}.md"))).unwrap();
    };
    set("Praca", Some("Spotkanie"));
    set("", Some("Inne"));
    let new =
        |folder: &str| s.disk(&s.noter.create_note(folder.into(), "Ola".into(), NewNote::OfFolder, true).unwrap());
    let day = today();
    assert_eq!(
        new("Praca/2026"),
        format!("---\ntype: spotkanie\ncreated: {day}\nupdated: {day}\ntags: []\n---\n# Ola\n")
    );
    assert_eq!(new("Dom"), format!("---\ncreated: {day}\nupdated: {day}\ntags: []\n---\ninne\n"));

    // Another template for the folder replaces the first, and the folder of a renamed template follows it.
    set("Praca", Some("Inne"));
    s.noter.rename_note("templates/Inne.md".into(), "templates".into(), "Nowe".into()).unwrap();
    let folders: Vec<_> = s.noter.folder_templates().unwrap().into_iter().map(|f| (f.folder, f.template)).collect();
    assert_eq!(folders, [("".into(), "templates/Nowe.md".into()), ("Praca".into(), "templates/Nowe.md".into())]);
    set("Praca", None);
    s.noter.set_folder_template(String::new(), None).unwrap();
    assert!(s.noter.folder_templates().unwrap().is_empty());
    assert_eq!(s.disk("templates/Nowe.md"), "inne\n");
    assert_eq!(s.disk("templates/Spotkanie.md"), "---\ntype: spotkanie\ncreated: {{date}}\n---\n# {{title}}\n");
}

#[test]
fn saving_brings_the_date_of_the_last_change_up_to_today() {
    let old = "---\nupdated: 2020-01-01\n---\na\n";
    let s = Setup::new(&[("n.md", old), ("templates/t.md", old)]);
    let new = old.replace("\na\n", "\nb\n");
    let want = new.replace("2020-01-01", &today());
    let saved = s.noter.save("n.md".into(), old.into(), new.clone()).unwrap();
    assert_eq!((saved, s.disk("n.md")), (SaveOutcome::Merged { text: want.clone() }, want.clone()));
    // Letters typed while the first save was running are merged, not in conflict.
    let typed = new.replace("\nb\n", "\nbc\n");
    s.noter.save("n.md".into(), new.clone(), typed).unwrap();
    assert_eq!(s.disk("n.md"), want.replace("\nb\n", "\nbc\n"));
    assert_eq!(s.noter.save("templates/t.md".into(), old.into(), new).unwrap(), SaveOutcome::Saved);
}

#[test]
fn properties_in_use_are_offered_with_their_values() {
    let s = Setup::new(&[
        ("a.md", "---\nstatus: szkic\nklient: Ola\ncreated: 2026-12-01\n---\n#dom"),
        ("b.md", "---\nstatus: gotowe\ncreatedAt: 2026-12-02\n---\n"),
        ("c.md", "---\nstatus: gotowe\nocena: 5\n---\n"),
        ("templates/t.md", "---\nukryte: x\n---\n"),
        ("Tablica.md", "---\nkanban-plugin: board\n---\n"),
    ]);
    let known = s.noter.known_properties().unwrap();
    assert_eq!((known[0].name.as_str(), known[0].notes), ("status", 3));
    assert_eq!(known[0].values, ["gotowe", "szkic"]);
    let find = |name: &str| known.iter().find(|p| p.name == name);
    assert_eq!(find("tags").unwrap().values, ["dom"]);
    assert_eq!(find("ocena").unwrap().kind, PropertyKind::Number);
    assert_eq!((find("updated").unwrap().kind, find("updated").unwrap().notes), (PropertyKind::Date, 0));
    assert_eq!(find("created").unwrap().notes, 2);
    assert!(find("createdAt").is_none());
    assert!(find("ukryte").is_none() && find("kanban-plugin").is_none());
    assert_eq!(s.noter.first_value("a.md".into(), "created".into()).unwrap(), [today()]);
}

#[test]
fn the_graph_has_notes_boards_and_what_is_not_written_yet() {
    let s = Setup::new(&[
        ("a.md", "[[b]] [[b|raz jeszcze]] [[a]] [[Nowa]] ![[foto.png]] [x](p/c.md) #tag"),
        ("b.md", "[[nowa]]"),
        ("p/c.md", ""),
        ("Tablica.md", "---\nkanban-plugin: board\n---\n## A\n- [ ] [[c]]\n"),
        ("templates/t.md", "[[a]]"),
    ]);
    let graph = s.noter.graph().unwrap();
    let title = |at: u32| graph.nodes[at as usize].title.as_str();
    let mut links: Vec<_> = graph.links.iter().map(|l| (title(l.from), title(l.to))).collect();
    links.sort();
    assert_eq!(links, [("Tablica", "c"), ("a", "Nowa"), ("a", "b"), ("a", "c"), ("b", "Nowa")]);
    let kinds: Vec<_> = graph.nodes.iter().map(|n| (n.title.as_str(), n.kind)).collect();
    assert_eq!(kinds.len(), 5);
    assert!(kinds.contains(&("Tablica", GraphKind::Board)) && kinds.contains(&("Nowa", GraphKind::Missing)));
    assert_eq!(graph.nodes.iter().find(|n| n.title == "a").unwrap().tags, ["tag"]);
}

#[test]
fn cards_know_the_notes_they_link_to() {
    let s = Setup::new(&[("Plan.md", "---\nstatus: szkic\n---\n# Plan\nPierwsza wersja\n"), ("x/B.md", "")]);
    let notes = s.noter.card_notes("x/B.md".into(), vec!["plan".into(), "Nie ma".into()]).unwrap();
    assert_eq!(notes.len(), 1);
    assert_eq!((notes[0].target.as_str(), notes[0].path.as_str()), ("plan", "Plan.md"));
    assert_eq!((notes[0].preview.as_str(), notes[0].properties[0].values[0].as_str()), ("Pierwsza wersja", "szkic"));
}

/// iCloud Drive may keep `.Plan.md.icloud` in place of a file that is not on this device.
#[test]
fn a_note_that_is_not_downloaded_is_never_taken_for_a_deleted_one() {
    let s = Setup::new(&[("plan.md", "old text\n"), ("sub/.new.md.icloud", "placeholder")]);
    assert_eq!(s.noter.waiting_notes(), ["sub/new.md"]);
    assert!(s.noter.notes().unwrap().iter().any(|n| n.path == "sub/new.md" && !n.readable));

    fs::rename(s.vault.path().join("plan.md"), s.data.path().join("cloud")).unwrap();
    put(s.vault.path(), ".plan.md.icloud", "placeholder");
    assert_eq!(s.noter.refresh().unwrap(), Vec::<String>::new());
    assert_eq!(s.noter.waiting_notes(), ["plan.md", "sub/new.md"]);
    assert_eq!(s.found("old"), ["plan"]);
    let refused = |result: Result<(), NoterError>| assert!(matches!(result, Err(NoterError::NotDownloaded { .. })));
    refused(s.noter.read("plan.md".into()).map(drop));
    // The note exists elsewhere, so neither unsaved writing nor a new note may take its place.
    refused(s.noter.save("plan.md".into(), "old text\n".into(), "mine\n".into()).map(drop));
    refused(s.noter.rename_note("plan.md".into(), String::new(), "Other".into()).map(drop));
    refused(s.noter.delete("plan.md".into()).map(drop));
    assert_eq!(s.noter.create_note(String::new(), "plan".into(), NewNote::Empty, false).unwrap(), "plan 2.md");

    fs::remove_file(s.vault.path().join(".plan.md.icloud")).unwrap();
    put(s.vault.path(), "plan.md", "changed on the other device\n");
    assert_eq!(s.noter.refresh().unwrap(), ["plan.md"]);
    assert_eq!(s.noter.waiting_notes(), ["sub/new.md"]);
    assert_eq!(s.noter.versions("plan.md".into()).unwrap()[0].reason, VersionReason::OutsideChange);
}

#[test]
fn a_version_set_aside_by_a_sync_service_is_merged_or_becomes_a_conflict() {
    let s = Setup::new(&[("a.md", "one\ntwo\nthree\n")]);
    let merged = s.noter.merge_version("a.md".into(), "one\nthree\nfour\n".into()).unwrap();
    assert_eq!(merged, SaveOutcome::Merged { text: "one\ntwo\nthree\nfour\n".into() });
    assert_eq!(s.disk("a.md"), "one\ntwo\nthree\nfour\n");

    let other = "one\nTWO\nthree\nfour\n";
    let SaveOutcome::Conflict { on_disk, chunks } = s.noter.merge_version("a.md".into(), other.into()).unwrap() else {
        panic!("both sides changed the second line")
    };
    assert_eq!((on_disk.as_str(), chunks.len()), ("one\ntwo\nthree\nfour\n", 3));
    assert_eq!(s.disk("a.md"), on_disk);
    // Whatever the user decides, the other version can be brought back.
    let versions = s.noter.versions("a.md".into()).unwrap();
    assert_eq!(versions[0].reason, VersionReason::Unsaved);
    s.noter.restore_version("a.md".into(), versions[0].id).unwrap();
    assert_eq!(s.disk("a.md"), other);
    assert_eq!(s.noter.merge_version("a.md".into(), other.into()).unwrap(), SaveOutcome::Saved);
}

#[test]
fn what_is_left_to_do_is_told_without_dates() {
    let text = "---\na: b\n---\n- [ ] Send the offer 📅 2027-01-02 🆔 ab1\n- [x] Book a room\n- [ ] \n  - [ ] Ask [[Ola]]\n- [-] Cancelled\n```\n- [ ] code\n```\n";
    assert_eq!(open_tasks(text.into()), ["Send the offer", "Ask Ola"]);
}

#[test]
fn a_pinned_note_says_so_in_its_file() {
    let s = Setup::new(&[("Plan.md", "---\nstatus: szkic\n---\nDwa słowa.\n"), ("Inna.md", "tekst\n")]);
    let pinned =
        || -> Vec<String> { s.noter.notes().unwrap().into_iter().filter(|n| n.pinned).map(|n| n.path).collect() };
    assert!(pinned().is_empty());
    s.noter.set_pinned("Plan.md".into(), true).unwrap();
    s.noter.set_pinned("Inna.md".into(), true).unwrap();
    assert_eq!(pinned().len(), 2);
    assert_eq!(s.disk("Plan.md"), "---\nstatus: szkic\npinned: true\n---\nDwa słowa.\n");
    s.noter.set_pinned("Inna.md".into(), false).unwrap();
    s.noter.set_pinned("Inna.md".into(), false).unwrap();
    assert_eq!(s.disk("Inna.md"), "tekst\n");
    assert_eq!(pinned(), ["Plan.md"]);
    // The other one is newer.
    assert_eq!(s.noter.notes().unwrap()[0].path, "Plan.md");
    // It is a switch of the app, not something to offer for other notes.
    assert!(s.noter.known_properties().unwrap().iter().all(|p| p.name != "pinned"));
    assert_eq!(s.noter.info("Plan.md".into()).unwrap().words, 2);
}

#[test]
fn a_tag_is_added_once_and_taken_away() {
    let s = Setup::new(&[
        ("Pusta.md", "tekst\n"),
        ("Lista.md", "---\ntags:\n  - dom\n---\ntekst\n"),
        ("Wiersz.md", "---\ntags: dom, praca\n---\ntekst\n"),
        ("W tekście.md", "jest #Nowy tu\n"),
    ]);
    let set = |path: &str, tag: &str, on: bool| s.noter.set_tag(path.into(), tag.into(), on).unwrap();
    assert!(set("Pusta.md", "#nowy", true));
    assert_eq!(s.disk("Pusta.md"), "---\ntags: [nowy]\n---\ntekst\n");
    assert!(!set("Pusta.md", "Nowy", true));
    assert!(set("Lista.md", "nowy", true));
    assert_eq!(s.disk("Lista.md"), "---\ntags:\n  - dom\n  - nowy\n---\ntekst\n");
    assert!(set("Wiersz.md", "nowy", true));
    assert_eq!(s.disk("Wiersz.md"), "---\ntags: [dom, praca, nowy]\n---\ntekst\n");
    assert!(!set("W tekście.md", "nowy", true));
    assert!(!set("W tekście.md", "nowy", false));
    for (path, text) in [("Pusta.md", "tekst\n"), ("Lista.md", "---\ntags:\n  - dom\n---\ntekst\n")] {
        assert!(set(path, "nowy", false));
        assert_eq!(s.disk(path), text);
    }
    assert!(set("Pusta.md", "dwa słowa", true));
    assert_eq!(s.disk("Pusta.md"), "---\ntags: [dwa-słowa]\n---\ntekst\n");
    for wrong in ["", "#", "12", "a,b"] {
        assert!(
            matches!(s.noter.set_tag("Pusta.md".into(), wrong.into(), true), Err(NoterError::InvalidEdit)),
            "{wrong}"
        );
    }
}

#[test]
fn an_address_opens_only_notes_of_the_folder() {
    let s = Setup::new(&[("Praca/Plan B.md", "tekst\n"), ("attachments/umowa.pdf", "x")]);
    let address = s.noter.note_address("Praca/Plan B.md".into());
    assert_eq!(address, "noter://note/Praca/Plan%20B.md");
    assert_eq!(s.noter.note_at(address.clone()).unwrap().as_deref(), Some("Praca/Plan B.md"));
    let moved = s.noter.rename_note("Praca/Plan B.md".into(), String::new(), "Plan B".into()).unwrap().path;
    assert_eq!(s.noter.note_at(address).unwrap(), Some(moved));
    for other in ["noter://note/attachments/umowa.pdf", "noter://note/../secret.md", "noter://note//etc/hosts"] {
        assert_eq!(s.noter.note_at(other.into()).unwrap(), None);
    }
}
