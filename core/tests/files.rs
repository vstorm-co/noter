//! Files that are not notes: adding, attaching, moving and deleting them, through the public API.

#![allow(clippy::unwrap_used, reason = "a failed step should fail the test")]

use std::fs;

use noter_core::{Noter, NoterError};
use tempfile::TempDir;

struct Setup {
    vault: TempDir,
    outside: TempDir,
    _data: TempDir,
    noter: Noter,
}

impl Setup {
    fn new(files: &[(&str, &str)]) -> Self {
        let (vault, outside, data) =
            (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        for (path, text) in files {
            let full = vault.path().join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, text).unwrap();
        }
        let noter = Noter::open(vault.path().to_str().unwrap().into(), data.path().to_str().unwrap().into()).unwrap();
        Self { vault, outside, _data: data, noter }
    }

    /// A file somewhere else on the disk.
    fn other(&self, path: &str, text: &str) -> String {
        let full = self.outside.path().join(path);
        fs::create_dir_all(full.parent().unwrap()).unwrap();
        fs::write(&full, text).unwrap();
        full.to_str().unwrap().into()
    }

    fn disk(&self, path: &str) -> String {
        fs::read_to_string(self.vault.path().join(path)).unwrap()
    }

    fn files(&self) -> Vec<String> {
        let mut paths: Vec<String> = self.noter.files().unwrap().into_iter().map(|f| f.path).collect();
        paths.sort();
        paths
    }
}

#[test]
fn a_file_goes_into_a_folder_without_a_note() {
    let s = Setup::new(&[("Work/Plan.md", "tekst\n"), ("attachments/old.png", "x")]);
    let source = s.other("Umowa.docx", "one");
    assert_eq!(s.noter.add_file(source.clone(), "Work".into()).unwrap(), ["Work/Umowa.docx"]);
    fs::write(&source, "two").unwrap();
    assert_eq!(s.noter.add_file(source, "Work".into()).unwrap(), ["Work/Umowa 2.docx"]);
    assert_eq!((s.disk("Work/Umowa.docx").as_str(), s.disk("Work/Umowa 2.docx").as_str()), ("one", "two"));
    // What belongs to notes is not listed, and nothing temporary is left.
    assert_eq!(s.files(), ["Work/Umowa 2.docx", "Work/Umowa.docx"]);
    assert_eq!(fs::read_dir(s.vault.path().join("Work")).unwrap().count(), 3);

    let note = s.other("Notatka.md", "- [ ] Zadanie 📅 2026-01-01\n");
    assert_eq!(s.noter.add_file(note, String::new()).unwrap(), ["Notatka.md"]);
    assert_eq!(s.noter.dated_tasks("2026-12-31".into()).unwrap().len(), 1);
    assert!(s.noter.refresh().unwrap().is_empty());
    assert!(matches!(s.noter.add_file(s.other("a.txt", "a"), "../x".into()), Err(NoterError::InvalidPath { .. })));
}

#[test]
fn a_folder_comes_with_what_is_in_it() {
    let s = Setup::new(&[("A.md", "a\n")]);
    s.other("Projekt/Opis.md", "opis\n");
    s.other("Projekt/dane/tabela.csv", "1,2\n");
    s.other("Projekt/.git/config", "hidden");
    let folder = s.outside.path().join("Projekt").to_str().unwrap().to_owned();
    let mut added = s.noter.add_file(folder, String::new()).unwrap();
    added.sort();
    assert_eq!(added, ["Projekt/Opis.md", "Projekt/dane/tabela.csv"]);
    assert!(!s.vault.path().join("Projekt/.git").exists());
    // A folder cannot go into itself.
    let own = s.vault.path().join("Projekt").to_str().unwrap().to_owned();
    assert!(s.noter.add_file(own, "Projekt/dane".into()).is_err());
    let above = s.vault.path().parent().unwrap().to_str().unwrap().to_owned();
    assert!(s.noter.add_file(above, String::new()).is_err());
}

#[test]
fn a_file_added_to_a_note_is_shown_or_linked() {
    let s = Setup::new(&[("Work/Plan.md", "tekst\n"), ("Work/Szkic.png", "own")]);
    let attach = |source: String| s.noter.attach_file(source, "Work/Plan.md".into()).unwrap();
    assert_eq!(attach(s.other("Zdjęcie.PNG", "p")), "![[Zdjęcie.PNG]]");
    assert_eq!(attach(s.other("Umowa.docx", "d")), "[[Umowa.docx]]");
    // The same file again, and another one with its name.
    assert_eq!(attach(s.other("Umowa.docx", "d")), "[[Umowa.docx]]");
    assert_eq!(attach(s.other("Umowa.docx", "e")), "[[Umowa 2.docx]]");
    // A name that is taken elsewhere needs the whole path, or the link would mean the other file.
    let link = attach(s.other("Szkic.png", "new"));
    assert_eq!(link, "![[attachments/Szkic.png]]");
    // A file of the vault stays where it is.
    let own = s.vault.path().join("Work/Szkic.png").to_str().unwrap().to_owned();
    assert_eq!(attach(own), "![[Work/Szkic.png]]");
    assert_eq!(attach(s.other("Obca.md", "x\n")), "[[Obca]]");
    assert_eq!(s.disk("Work/Obca.md"), "x\n");
}

#[test]
fn links_follow_a_moved_file() {
    let s = Setup::new(&[
        ("A.md", "![[Szkic.png]] i ![opis](Work/Szkic.png)\n"),
        ("Work/B.md", "[plik](Szkic.png)\n"),
        ("Work/Szkic.png", "p"),
        ("Inne/.keep", ""),
    ]);
    let done = s.noter.rename_note("Work/Szkic.png".into(), "Inne".into(), "Rysunek".into()).unwrap();
    assert_eq!((done.path.as_str(), done.updated_notes.len()), ("Inne/Rysunek.png", 2));
    assert_eq!(s.disk("A.md"), "![[Rysunek.png]] i ![opis](Inne/Rysunek.png)\n");
    assert_eq!(s.disk("Work/B.md"), "[plik](../Inne/Rysunek.png)\n");
    assert_eq!(s.noter.file_links("Inne/Rysunek.png".into()).unwrap().len(), 2);

    let item = s.noter.delete("Inne/Rysunek.png".into()).unwrap();
    assert!(s.files().is_empty());
    s.noter.restore_from_trash(item.id).unwrap();
    assert_eq!(s.files(), ["Inne/Rysunek.png"]);
}

#[test]
fn an_exported_note_takes_its_files_along() {
    let note = "![[Szkic.png]] ![opis](../Obrazy/Szkic.png) [[Inna]] [strona](https://example.com)\n";
    let s = Setup::new(&[
        ("Work/Plan.md", note),
        ("Work/Szkic.png", "one"),
        ("Obrazy/Szkic.png", "two"),
        ("Inna.md", "x\n"),
    ]);
    let place = s.outside.path().to_str().unwrap().to_owned();
    let folder = s.noter.export_note("Work/Plan.md".into(), place.clone()).unwrap();
    let read = |path: &str| fs::read_to_string(std::path::Path::new(&folder).join(path)).unwrap();
    assert!(folder.ends_with("Plan"));
    let mut names: Vec<String> = fs::read_dir(std::path::Path::new(&folder).join("attachments"))
        .unwrap()
        .map(|e| e.unwrap().file_name().into_string().unwrap())
        .collect();
    names.sort();
    assert_eq!(names, ["Szkic 2.png", "Szkic.png"]);
    let text = read("Plan.md");
    assert!(text.contains("[[Inna]]") && text.contains("https://example.com"));
    assert!(text.contains("![[Szkic.png]]") && text.contains("](attachments/Szkic%202.png)"), "{text}");
    // The note itself did not change, and a second copy does not replace the first.
    assert_eq!(s.disk("Work/Plan.md"), note);
    assert!(s.noter.export_note("Work/Plan.md".into(), place).unwrap().ends_with("Plan 2"));
}
