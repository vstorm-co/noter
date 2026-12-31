//! Keeps `src/api/types.ts` true. One value of every shape that crosses to the pages is written as TypeScript, and the
//! type checker then refuses a field that is missing, new or of another type.

use std::{fs, path::Path};

use noter_core::*;
use serde::{Serialize, de::DeserializeOwned};
use serde_json::{Value, json};

use crate::{
    commands::{Launch, Overview},
    failure::{AppFailure, Failure},
    settings::Settings,
};

struct Contract(String);

impl Contract {
    fn write(&mut self, kind: &str, value: &Value) {
        let number = self.0.matches("export const").count();
        self.0 += &format!("export const value{number}: t.{kind} = {value};\n");
    }

    fn sent(&mut self, kind: &str, value: impl Serialize) {
        self.write(kind, &serde_json::to_value(value).unwrap());
    }

    /// Something a page sends: Rust has to be able to read it as well.
    fn received<T: DeserializeOwned>(&mut self, kind: &str, value: &Value) {
        serde_json::from_value::<T>(value.clone()).unwrap();
        self.write(kind, value);
    }
}

fn text(value: &str) -> String {
    value.to_owned()
}

#[test]
fn types_of_the_pages_match() {
    let property = Property {
        name: text("createdAt"),
        values: vec![text("2026-12-30")],
        kind: PropertyKind::Date,
        standard: Some(text("created")),
    };
    let note = NoteSummary {
        path: text("a.md"),
        title: text("a"),
        preview: text("b"),
        modified_ms: 1,
        tags: vec![text("t")],
        readable: true,
        board: false,
        pinned: false,
    };
    let task = Checkbox {
        line: 1,
        text: text("a"),
        done: false,
        due: Some(text("2026-12-30")),
        time: None,
        repeats: None,
        source: text("- [ ] a"),
    };
    let dated = DatedTask { path: text("a.md"), title: text("a"), task };
    let mut c = Contract(text(
        "// Written by the Rust tests from the real types. Do not edit.\nimport type * as t from \"./types\";\n\n",
    ));

    c.sent(
        "Launch",
        Launch {
            nonce: text("n"),
            settings: Settings { vault: Some(text("/a")), hidden_parts: vec![text("tags")], ..Settings::default() },
            folder: None,
            problem: Some(Failure::App(AppFailure::NoFolder)),
            material: false,
            system: "linux",
            capture_works: true,
        },
    );
    c.received::<Settings>("Settings", &serde_json::to_value(Settings::default()).unwrap());
    c.sent(
        "Overview",
        Overview {
            notes: vec![note.clone()],
            folders: vec![text("a")],
            tags: vec![TagCount { tag: text("t"), notes: 1 }],
            templates: vec![note],
            folder_templates: vec![FolderTemplate { folder: text("a"), template: text("templates/a.md") }],
            known_properties: vec![KnownProperty {
                name: text("status"),
                kind: PropertyKind::Text,
                notes: 1,
                values: vec![text("x")],
            }],
            trash: vec![TrashItem { id: text("1"), original_path: text("a.md"), deleted_at_ms: 1 }],
            tasks: vec![dated],
        },
    );
    c.sent("NoteParts", NoteParts { frontmatter: text("---\n---\n"), body: text("a") });
    let backlinks = vec![Backlink { path: text("b.md"), title: text("b"), sentence: text("see a") }];
    c.sent("NoteInfo", NoteInfo { tags: vec![text("t")], backlinks, words: 2, characters: 9, minutes: 1 });
    let chunks = vec![
        MergeChunk::Agreed { text: text("a") },
        MergeChunk::Conflict { base: text("a"), ours: text("b"), theirs: text("c") },
    ];
    c.sent("SaveOutcome", SaveOutcome::Saved);
    c.sent("SaveOutcome", SaveOutcome::Merged { text: text("a") });
    c.sent("SaveOutcome", SaveOutcome::Conflict { on_disk: text("a"), chunks });
    c.sent(
        "RenameReport",
        RenameReport { path: text("a.md"), updated_notes: vec![text("b.md")], failed_notes: vec![] },
    );
    for reason in [
        VersionReason::Edit,
        VersionReason::OutsideChange,
        VersionReason::BeforeMerge,
        VersionReason::BeforeRestore,
        VersionReason::Unsaved,
    ] {
        c.sent("Version", Version { id: 1, saved_at_ms: 1, reason });
    }
    for kind in [LineKind::Same, LineKind::Added, LineKind::Removed] {
        c.sent("DiffLine", DiffLine { kind, text: text("a") });
    }
    for kind in [
        PropertyKind::Text,
        PropertyKind::List,
        PropertyKind::Date,
        PropertyKind::Number,
        PropertyKind::Checkbox,
        PropertyKind::Other,
    ] {
        c.sent("Property", Property { kind, standard: None, ..property.clone() });
    }
    c.sent("NoteProperties", NoteProperties { properties: vec![property.clone()], error: None });
    c.sent("QuickPhrase", QuickPhrase { text: text("a"), due: None, time: Some(text("15:00")) });
    c.sent("TypedDate", TypedDate { length: 6, text: text("2026-12-30") });
    c.received::<QuickTask>("QuickTask", &json!({"text": "a", "due": "2026-12-30", "time": null}));
    let change = TaskChange { path: text("a.md"), line: 1, before: text("a"), after: text("b"), added_lines: 1 };
    c.received::<TaskChange>("TaskChange", &serde_json::to_value(change).unwrap());
    let card = BoardCard {
        text: text("a"),
        title: text("a"),
        done: false,
        links: vec![text("b")],
        name: text("a"),
        description: text(""),
        tags: vec![],
        due: None,
        time: None,
        repeats: None,
        priority: Some(1),
        steps: 2,
        steps_done: 1,
    };
    let columns = vec![BoardColumn { title: text("To do"), completes: false, cards: vec![card] }];
    c.sent("Board", Board { columns, card_fields: Some(vec![text("date")]) });
    c.sent(
        "CardNote",
        CardNote { target: text("b"), path: text("b.md"), preview: text("c"), properties: vec![property] },
    );

    for start in [json!({"kind": "ofFolder"}), json!({"kind": "empty"}), json!({"kind": "fromTemplate", "path": "a"})] {
        c.received::<NewNote>("NewNote", &start);
    }
    for edit in [
        json!({"kind": "set", "name": "a", "values": ["b"], "list": true}),
        json!({"kind": "rename", "name": "a", "to": "b"}),
        json!({"kind": "remove", "name": "a"}),
    ] {
        c.received::<PropertyEdit>("PropertyEdit", &edit);
    }
    for edit in [
        json!({"kind": "addColumn", "title": "a"}),
        json!({"kind": "renameColumn", "column": 0, "title": "a"}),
        json!({"kind": "deleteColumn", "column": 0}),
        json!({"kind": "moveColumn", "column": 0, "to": 1}),
        json!({"kind": "addCard", "column": 0, "text": "a"}),
        json!({"kind": "editCard", "column": 0, "card": 0, "text": "a"}),
        json!({"kind": "moveCard", "column": 0, "card": 0, "toColumn": 1, "to": 0}),
        json!({"kind": "completeCard", "column": 0, "card": 0, "done": true}),
        json!({"kind": "deleteCard", "column": 0, "card": 0}),
        json!({"kind": "linkCard", "column": 0, "card": 0, "target": "b"}),
        json!({"kind": "showFields", "fields": null}),
    ] {
        c.received::<BoardEdit>("BoardEdit", &edit);
    }
    let path = || text("a.md");
    for error in [
        NoterError::InvalidPath { path: path() },
        NoterError::NotFound { path: path() },
        NoterError::AlreadyExists { path: path() },
        NoterError::NotDownloaded { path: path() },
        NoterError::NotText { path: path() },
        NoterError::InvalidEdit,
        NoterError::Io { detail: text("a") },
        NoterError::Storage { detail: text("a") },
        NoterError::TaskChanged { path: path() },
        NoterError::UnknownRepeat { rule: text("a") },
        NoterError::InvalidDate { text: text("a") },
        NoterError::Git { detail: text("a") },
    ] {
        c.sent("Failure", Failure::from(error));
    }
    for failure in [
        AppFailure::NoFolder,
        AppFailure::FolderNotCreated { detail: text("a") },
        AppFailure::LinkRefused,
        AppFailure::ShortcutTaken,
        AppFailure::System { detail: text("a") },
    ] {
        c.sent("Failure", Failure::from(failure));
    }

    let file = Path::new(env!("CARGO_MANIFEST_DIR")).join("../src/api/contract.gen.ts");
    let written = fs::read_to_string(&file).unwrap_or_default().replace("\r\n", "\n");
    if written != c.0 {
        fs::write(&file, &c.0).unwrap();
        panic!("contract.gen.ts was out of date and is written again. Run `npm run check` and commit it.");
    }
}
