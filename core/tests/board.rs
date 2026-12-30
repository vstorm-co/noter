//! Boards on a real folder, through the same save as notes.

#![allow(clippy::unwrap_used, reason = "a failed step should fail the test")]

use std::fs;

use noter_core::{BoardEdit, NewNote, Noter, SaveOutcome, edit_board, read_board};
use tempfile::TempDir;

fn setup() -> (TempDir, TempDir, Noter, String) {
    let (vault, data) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let noter = Noter::open(vault.path().to_str().unwrap().into(), data.path().to_str().unwrap().into()).unwrap();
    let columns = vec!["Do zrobienia".into(), "Zrobione".into()];
    let path = noter.create_board(String::new(), "Praca".into(), columns).unwrap();
    (vault, data, noter, path)
}

fn add(text: &str, column: u32, card: &str) -> String {
    edit_board(text.into(), BoardEdit::AddCard { column, text: card.into() }).unwrap()
}

#[test]
fn a_board_is_listed_as_one_and_shows_in_backlinks() {
    let (_vault, _data, noter, path) = setup();
    let note = noter.create_note(String::new(), "Plan".into(), NewNote::Empty, false).unwrap();
    let base = noter.read(path.clone()).unwrap();
    let target = noter.link_target(note.clone()).unwrap();
    noter.save(path.clone(), base.clone(), add(&base, 0, &format!("Napisać [[{target}]]"))).unwrap();
    let listed: Vec<_> = noter.notes().unwrap().into_iter().map(|n| (n.title, n.board)).collect();
    assert!(listed.contains(&("Praca".into(), true)) && listed.contains(&("Plan".into(), false)));
    let backlinks = noter.info(note.clone()).unwrap().backlinks;
    assert_eq!((backlinks[0].title.as_str(), backlinks[0].sentence.as_str()), ("Praca", "Napisać Plan"));

    noter.rename_note(note, String::new(), "Projekt".into()).unwrap();
    assert_eq!(read_board(noter.read(path).unwrap()).columns[0].cards[0].text, "Napisać [[Projekt]]");
    noter.create_folder("Inne".into()).unwrap();
    noter.create_note("Inne".into(), "Projekt".into(), NewNote::Empty, false).unwrap();
    assert_eq!(noter.link_target("Inne/Projekt.md".into()).unwrap(), "Inne/Projekt");
}

#[test]
fn a_change_made_elsewhere_survives_an_edit() {
    let (vault, _data, noter, path) = setup();
    let base = noter.read(path.clone()).unwrap();
    let file = vault.path().join(&path);
    fs::write(&file, add(&base, 1, "z zewnątrz")).unwrap();
    let mine = add(&base, 0, "moja");
    let SaveOutcome::Merged { text } = noter.save(path.clone(), base.clone(), mine.clone()).unwrap() else { panic!() };
    let board = read_board(text.clone());
    assert_eq!((board.columns[0].cards.len(), board.columns[1].cards.len()), (1, 1));

    // Taking the edit back leaves the outside change.
    noter.save(path.clone(), mine, base.clone()).unwrap();
    assert_eq!(fs::read_to_string(&file).unwrap(), add(&base, 1, "z zewnątrz"));

    // Two different cards in the same place are a question for the user, and nothing is written.
    let outside = add(&base, 0, "inna");
    fs::write(&file, &outside).unwrap();
    assert!(matches!(noter.save(path, base.clone(), add(&base, 0, "moja")).unwrap(), SaveOutcome::Conflict { .. }));
    assert_eq!(fs::read_to_string(&file).unwrap(), outside);
}
