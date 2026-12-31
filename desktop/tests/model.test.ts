import { beforeEach, describe, expect, it, vi } from "vitest";
import type { Api } from "../src/api";
import type { BoardCard, DatedTask, Overview, QuickPhrase, SaveOutcome, Settings } from "../src/api/types";
import { AppModel } from "../src/model/app";
import { cardLabels, noteFields, USUAL } from "../src/model/board";
import { readCapture } from "../src/model/capture";
import { OpenNote, resolved } from "../src/model/note";
import { TodayTasks } from "../src/model/today";
import { folded } from "../src/ui/History";

const settings: Settings = {
  vault: "/notes", language: "en", theme: "system", textSize: 16, lineWidth: 580, columnWidth: 340, sidebarShown: true, sidebarWidth: 224, listWidth: 260,
  panelWidth: 432, hiddenParts: [], foldedParts: [], counts: true, standardProperties: true, propertiesOpen: false, capture: true, shortcut: "Alt+Shift+KeyN",
};
const empty: Overview = { notes: [], folders: [], tags: [], templates: [], folderTemplates: [], knownProperties: [], trash: [], tasks: [] };

/** Only the commands a test names exist; any other call fails it. */
const fake = (commands: Partial<Api>): Api => ({ overview: async () => empty, noteInfo: async () => ({ tags: [], backlinks: [], words: 0, characters: 0, minutes: 0 }), ...commands }) as Api;
const split = async (text: string) => ({ frontmatter: "", body: text });
const later = <T>() => {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>((run) => { resolve = run; });
  return { promise, resolve };
};

describe("saving", () => {
  const saveNote = vi.fn<Api["saveNote"]>();
  let app: AppModel;
  let note: OpenNote;
  beforeEach(() => {
    vi.useFakeTimers();
    saveNote.mockReset();
    app = new AppModel(fake({ saveNote, splitNote: split }), settings);
    note = new OpenNote("a.md", { frontmatter: "", body: "old" });
    [app.folder.value, app.note.value] = ["/notes", note];
  });

  it("compares with the text that was loaded", async () => {
    saveNote.mockResolvedValue({ kind: "saved" });
    note.type("new");
    await app.saveNow();
    note.type("newer");
    await app.saveNow();
    expect(saveNote.mock.calls).toEqual([["a.md", "old", "new"], ["a.md", "new", "newer"]]);
    expect(note.dirty).toBe(false);
    await app.saveNow();
    expect(saveNote).toHaveBeenCalledTimes(2);
  });

  it("shows a merged text", async () => {
    saveNote.mockResolvedValue({ kind: "merged", text: "new + theirs" });
    note.type("new");
    await app.saveNow();
    expect([note.text, note.base, note.dirty, note.loads.value]).toEqual(["new + theirs", "new + theirs", false, 1]);
  });

  it("keeps what was typed during a save, and merges it next time", async () => {
    const answer = later<SaveOutcome>();
    saveNote.mockReturnValueOnce(answer.promise).mockResolvedValue({ kind: "merged", text: "new more + theirs" });
    note.type("new");
    const saving = app.saveNow();
    await vi.advanceTimersByTimeAsync(0);
    note.type("new more");
    answer.resolve({ kind: "merged", text: "new + theirs" });
    await saving;
    expect([note.text, note.dirty]).toEqual(["new more", true]);
    await vi.advanceTimersByTimeAsync(1000);
    expect(saveNote.mock.calls[1]).toEqual(["a.md", "new", "new more"]);
    expect(note.text).toBe("new more + theirs");
  });

  it("waits in a conflict and continues from the chosen text", async () => {
    const chunks = [{ kind: "agreed", text: "a" }, { kind: "conflict", base: "b", ours: "o", theirs: "t" }] as const;
    saveNote.mockResolvedValueOnce({ kind: "conflict", onDisk: "a\nt", chunks: [...chunks] }).mockResolvedValue({ kind: "saved" });
    note.type("a\no");
    await app.saveNow();
    await app.saveNow();
    expect(saveNote).toHaveBeenCalledTimes(1);
    expect(await app.settled()).toBe(false);
    await app.resolve(note, resolved([...chunks], new Map([[1, "both"]])));
    expect(saveNote.mock.calls[1]).toEqual(["a.md", "a\nt", "a\no\nt"]);
    expect(await app.settled()).toBe(true);
  });

  it("pins the open note after saving it, and reads it again", async () => {
    const setPinned = vi.fn<Api["setPinned"]>().mockResolvedValue();
    Object.assign(app.api, { setPinned, readNote: async () => ({ frontmatter: "---\npinned: true\n---\n", body: "new" }) });
    saveNote.mockResolvedValue({ kind: "saved" });
    note.type("new");
    await app.pin({ path: "a.md", title: "a", preview: "", modifiedMs: 1, tags: [], readable: true, board: false, pinned: false });
    expect(saveNote.mock.invocationCallOrder[0]).toBeLessThan(setPinned.mock.invocationCallOrder[0] ?? 0);
    expect(setPinned.mock.calls).toEqual([["a.md", true]]);
    expect([note.text, note.dirty]).toEqual(["---\npinned: true\n---\nnew", false]);
  });

  it("keeps unsaved words after a failure and does not leave the note or delete it", async () => {
    const [readNote, deleteNote] = [vi.fn(), vi.fn()];
    Object.assign(app.api, { readNote, deleteNote });
    saveNote.mockRejectedValue({ kind: "io", detail: "disk full" });
    note.type("new");
    expect(await app.show("b.md")).toBe(false);
    await app.trash("a.md");
    expect([app.note.value, note.text, readNote.mock.calls.length, deleteNote.mock.calls.length]).toEqual([note, "new", 0, 0]);
    expect(app.message.value).toContain("disk full");
  });
});

describe("Today", () => {
  const task = (text: string, line: number): DatedTask => ({
    path: "Tasks.md", title: "Tasks", task: { line, text, done: false, due: "2026-12-30", time: null, repeats: null, source: `- [ ] ${text}` },
  });
  it("completes quick clicks one after another and takes one back", async () => {
    vi.useFakeTimers();
    let tasks = [task("a", 0), task("b", 1)];
    const undoTask = vi.fn(async () => undefined);
    const app = new AppModel(fake({
      overview: async () => ({ ...empty, tasks }),
      // The first repeats, so its next one takes a line above the second.
      completeTask: async (path, line, source) => {
        tasks = source.includes("] a") ? [{ ...task("a", 0), task: { ...task("a", 0).task, due: "2027-01-06" } }, task("b", 2)] : tasks.slice(0, 1);
        return { path, line, before: source, after: "", addedLines: source.includes("] a") ? 1 : 0 };
      },
      undoTask,
    }), settings);
    app.lists.value = { ...empty, tasks };
    const today = new TodayTasks(app);
    const [a, b] = today.rows.value;
    await Promise.all([today.toggle(a!), today.toggle(b!)]);
    expect(today.rows.value.filter((row) => row.finished !== null).map((row) => row.item.task.text)).toEqual(["a", "b"]);
    await today.undo(today.notice.value!.id);
    expect(undoTask).toHaveBeenCalledWith(expect.objectContaining({ line: 2, before: "- [ ] b" }));
    await vi.advanceTimersByTimeAsync(2000);
    expect(today.rows.value.every((row) => row.finished === null)).toBe(true);
  });
});

describe("quick capture", () => {
  const phrases: Record<string, QuickPhrase> = { "Call Ola tomorrow": { text: "Call Ola", due: "2026-12-31", time: null } };
  const api = fake({ readPhrase: async (text) => phrases[text] ?? { text, due: null, time: null } });
  const read = (text: string, asTask: boolean | null = null) => readCapture(api, text, asTask, "2026-12-30");
  it("makes a task of a line with a day", async () => {
    expect(await read("Call Ola tomorrow")).toEqual({ kind: "task", task: { text: "Call Ola", due: "2026-12-31", time: null } });
    expect(await read("Call Ola tomorrow", false)).toEqual({ kind: "note", title: "Call Ola tomorrow", text: "" });
    expect(await read("Idea", true)).toEqual({ kind: "task", task: { text: "Idea", due: "2026-12-30", time: null } });
  });
  it("names a note after its first line", async () => {
    expect(await read("Idea\n\nmore")).toEqual({ kind: "note", title: "Idea", text: "more\n" });
    const long = "word ".repeat(30).trim();
    expect(await read(long)).toEqual({ kind: "note", title: "word ".repeat(12).trim(), text: `${long}\n` });
    expect(await read("  ")).toBeNull();
  });
});

describe("boards", () => {
  const card: BoardCard = {
    text: "", title: "", done: false, links: [], name: "", description: "", tags: ["x"], due: "2026-12-30", time: null, repeats: null, priority: 2, steps: 3, stepsDone: 1,
  };
  it("show the chosen values", () => {
    expect(cardLabels(card, new Set(USUAL), [], "2026-12-30").map(({ id, strong }) => [id, strong])).toEqual([["priority", true], ["date", true], ["steps", false], ["#x", false]]);
    expect(cardLabels(card, new Set(["checkbox"]), [])).toEqual([]);
    const note = { target: "a", path: "a.md", preview: "", properties: [{ name: "Etap", values: ["b", "c"], kind: "list" as const, standard: null }] };
    expect(cardLabels(card, new Set(["note.Etap"]), [note]).map((label) => label.text)).toEqual(["b, c"]);
  });
  it("offer a chosen property that no note has any more", () => {
    expect(noteFields([{ name: "status", kind: "text", notes: 2, values: [] }], new Set(["note.old"]))).toEqual(["note.status", "note.old"]);
  });
});

describe("a comparison", () => {
  it("folds what did not change", () => {
    const same = (text: string) => ({ kind: "same" as const, text });
    const lines = [..."abcdef"].map(same);
    expect(folded([...lines, { kind: "added", text: "x" }, ...lines])).toEqual([4, same("e"), same("f"), { kind: "added", text: "x" }, same("a"), same("b"), 4]);
  });
});
