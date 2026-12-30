//! Review, similar notes, questions, text in pictures and import, through the public API.

#![allow(clippy::unwrap_used, reason = "a failed step should fail the test")]

use std::{
    fs,
    time::{Duration, SystemTime},
};

use noter_core::{ForeignFile, ForeignNote, Noter, NoterError};
use tempfile::TempDir;

struct Setup {
    vault: TempDir,
    _data: TempDir,
    noter: Noter,
}

impl Setup {
    fn new(files: &[(&str, &str)]) -> Self {
        let (vault, data) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        for (path, text) in files {
            let full = vault.path().join(path);
            fs::create_dir_all(full.parent().unwrap()).unwrap();
            fs::write(full, text).unwrap();
        }
        let noter = Noter::open(vault.path().to_str().unwrap().into(), data.path().to_str().unwrap().into()).unwrap();
        Self { vault, _data: data, noter }
    }

    fn disk(&self, path: &str) -> String {
        fs::read_to_string(self.vault.path().join(path)).unwrap()
    }

    fn found(&self, query: &str) -> Vec<String> {
        self.noter.search(query.into(), 20).unwrap().into_iter().map(|n| n.path).collect()
    }
}

fn day(offset: i64) -> String {
    (jiff::ZonedDateTime::now().date() + jiff::Span::new().days(offset)).to_string()
}

#[test]
fn a_review_tells_what_was_done_and_what_is_left() {
    let (today, before, late) = (day(0), day(-9), day(-3));
    let s = Setup::new(&[
        (
            "a.md",
            &format!(
                "- [x] Nowe 📅 {late} ✅ {today}\n- [x] Stare ✅ {before}\n- [x] Bez daty\n- [ ] Luźne\n- [ ] Na potem 📅 {}\n",
                day(5)
            ),
        ),
        ("b.md", &format!("- [ ] Spóźnione 📅 {late}\n- [ ] Dziś 📅 {today}\n")),
        ("old.md", "- [ ] Zapomniane\n"),
        ("templates/t.md", "- [ ] Wzór\n"),
        ("board.md", "---\nkanban-plugin: board\n---\n\n## A\n\n- [ ] Karta\n"),
    ]);
    let file = fs::File::options().write(true).open(s.vault.path().join("old.md")).unwrap();
    file.set_modified(SystemTime::now() - Duration::from_secs(20 * 86400)).unwrap();
    s.noter.refresh().unwrap();

    let review = s.noter.review(day(-6), today.clone()).unwrap();
    assert_eq!(review.finished.iter().map(|t| (t.text.as_str(), &t.on)).collect::<Vec<_>>(), [("Nowe", &today)]);
    assert_eq!(review.late.iter().map(|t| t.task.text.as_str()).collect::<Vec<_>>(), ["Spóźnione"]);
    assert_eq!(
        review.loose.iter().map(|n| (n.title.as_str(), n.tasks.clone())).collect::<Vec<_>>(),
        [("a", vec!["Luźne".to_owned()])]
    );
    let mut notes: Vec<_> = review.notes.iter().map(|n| n.path.as_str()).collect();
    notes.sort_unstable();
    assert_eq!(notes, ["a.md", "b.md"]);
    assert!(matches!(s.noter.review("wczoraj".into(), today), Err(NoterError::InvalidDate { .. })));
}

#[test]
fn similar_notes_share_rare_words_and_are_not_linked_yet() {
    let filler: Vec<(String, String)> =
        (0..20).map(|n| (format!("x{n}.md"), format!("Zwykła notatka numer{n} o pogodzie i zakupach"))).collect();
    let mut files: Vec<(&str, &str)> = filler.iter().map(|(p, t)| (p.as_str(), t.as_str())).collect();
    files.extend([
        ("Oferta.md", "Wycena wdrożenia agenta dla banku, integracja z hurtownią i harmonogram migracji. [[Umowa]]"),
        ("Bank.md", "Spotkanie w banku: agent, hurtownia danych, migracja w marcu"),
        ("Umowa.md", "Umowa z bankiem na agenta, hurtownię i migrację"),
        ("Ogród.md", "Podlewanie pomidorów, agenta brak"),
        ("templates/Bank.md", "bank agent hurtownia migracja"),
    ]);
    let s = Setup::new(&files);
    let similar =
        |path: &str| s.noter.similar_notes(path.into(), 5).unwrap().into_iter().map(|n| n.path).collect::<Vec<_>>();
    assert_eq!(similar("Oferta.md"), ["Bank.md"]);
    assert_eq!(similar("Ogród.md"), Vec::<String>::new());
    assert_eq!(similar("x1.md"), Vec::<String>::new());
    assert_eq!(similar("nie ma.md"), Vec::<String>::new());
}

#[test]
fn passages_come_from_the_part_that_answers() {
    let long = "Nic ciekawego tutaj nie ma. ".repeat(60);
    let s = Setup::new(&[
        ("Dom.md", &format!("---\ntags: [dom]\n---\n# Dom\n{long}\n## Piec\nSerwis pieca robi Jan, telefon 600.\n")),
        ("Auto.md", "Serwis auta w maju."),
        ("Pusta.md", ""),
    ]);
    let found = s.noter.passages("Kto robi serwis pieca?".into(), 3).unwrap();
    assert_eq!(found[0].path, "Dom.md");
    assert!(found[0].text.starts_with("## Piec") && found[0].text.contains("Jan"));
    assert!(found.iter().all(|p| !p.text.contains("tags:")));
    assert_eq!(s.noter.passages("?".into(), 3).unwrap(), []);
}

#[test]
fn search_finds_the_note_with_the_text_of_its_picture() {
    let s = Setup::new(&[("Paragon.md", "Zakupy ![[rachunek.png]]"), ("Inna.md", "Zakupy"), ("plik.pdf", "x")]);
    let path = s.noter.add_attachment("rachunek.png".into(), vec![1, 2, 3]).unwrap();
    assert_eq!(s.noter.unread_pictures(10).unwrap(), [path.clone()]);
    s.noter.set_picture_text(path.clone(), "Żabka Kraków\nSUMA 42,10".into()).unwrap();
    assert!(s.noter.unread_pictures(10).unwrap().is_empty());
    assert_eq!(s.found("zabka krak"), ["Paragon.md"]);
    assert_eq!(s.found("zabka warszawa"), Vec::<String>::new());
    // The text goes away with the picture, and a new picture is read again.
    fs::write(s.vault.path().join(&path), [9; 40]).unwrap();
    s.noter.refresh().unwrap();
    assert_eq!(s.noter.unread_pictures(10).unwrap(), [path.clone()]);
    fs::remove_file(s.vault.path().join(&path)).unwrap();
    s.noter.refresh().unwrap();
    assert_eq!(s.found("zabka"), Vec::<String>::new());
    s.noter.set_picture_text("nie ma.png".into(), "x".into()).unwrap();
}

#[test]
fn a_note_is_imported_once_with_its_dates_and_files() {
    let s = Setup::new(&[]);
    let note = ForeignNote {
        source: "x-coredata://A/ICNote/p1".into(),
        folder: "Apple Notes/Praca: 2026".into(),
        title: "Plan/lista".into(),
        html: "<div><h1>Plan/lista</h1></div><div>Treść <img src=\"data:image/png;base64,aGVq\"></div>".into(),
        created_ms: 1_700_000_000_000,
        modified_ms: 1_750_000_000_000,
        files: vec![ForeignFile { name: "umowa.pdf".into(), data: vec![7] }],
    };
    let path = s.noter.import_note(note.clone()).unwrap().unwrap();
    assert_eq!(path, "Apple Notes/Praca 2026/Planlista.md");
    let text = s.disk(&path);
    assert!(text.contains("created: 2023-11-1") && text.contains("imported-from: x-coredata://A/ICNote/p1"), "{text}");
    assert!(text.ends_with("Treść ![[Planlista.png]]\n\n![[umowa.pdf]]\n"), "{text}");
    assert_eq!(fs::read(s.vault.path().join("attachments/Planlista.png")).unwrap(), b"hej");
    assert_eq!(s.noter.notes().unwrap()[0].modified_ms, 1_750_000_000_000);
    assert!(s.noter.refresh().unwrap().is_empty());
    assert_eq!(s.noter.import_note(note.clone()).unwrap(), None);
    // Another note with the same name does not replace the first one.
    let other = ForeignNote { source: "p2".into(), files: Vec::new(), ..note };
    assert_eq!(s.noter.import_note(other).unwrap().unwrap(), "Apple Notes/Praca 2026/Planlista 2.md");
    assert_eq!(s.noter.imported().unwrap().len(), 2);
}

#[test]
fn a_task_gets_an_hour_and_loses_it_again() {
    let s = Setup::new(&[("a.md", "- [ ] Umowa 📅 2026-12-30\n")]);
    let change = |source: &str, time: Option<&str>| {
        s.noter.schedule_task("a.md".into(), 0, source.into(), "2026-12-31".into(), time.map(Into::into))
    };
    let done = change("- [ ] Umowa 📅 2026-12-30", Some("9:30")).unwrap();
    assert_eq!(s.disk("a.md"), "- [ ] Umowa 📅 2026-12-31 🕒 09:30\n");
    assert!(change(&done.after, Some("25:00")).is_err());
    s.noter.undo_task_change(done).unwrap();
    assert_eq!(s.disk("a.md"), "- [ ] Umowa 📅 2026-12-30\n");
}
