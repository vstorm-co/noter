import { batch, computed, effect, type Signal, signal } from "@preact/signals";
import type { Api } from "../api";
import type { DatedTask, NewNote, NoteSummary, Overview, PropertyEdit, QuickTask, SaveOutcome, Settings, TaskChange, TypedDate } from "../api/types";
import { iso } from "../days";
import { language, tr } from "../i18n";
import { fileName, hasTag, isPicture, titleOf } from "../text";
import { describe, isFailure } from "./failure";
import { OpenNote } from "./note";
import { Pictures } from "./pictures";

export type Place =
  | { kind: "all" | "today" | "trash" | "settings" }
  | { kind: "folder"; folder: string }
  | { kind: "tag"; tag: string }
  | { kind: "board"; path: string };

export type LinkTarget = { name: string; wiki: boolean };

/** What the rest of the app can ask of the open editor. */
export type EditorHandle = {
  focus: () => void;
  insert: (text: string) => void;
  toggleCheckbox: () => void;
  wrap: (mark: string) => void;
  find: () => void;
  revealLine: (line: number) => void;
};

const SAVE_AFTER = 500;
const SETTINGS_AFTER = 300;

const nothing: Overview = {
  notes: [], folders: [], tags: [], templates: [], folderTemplates: [], knownProperties: [], trash: [], tasks: [],
};

export const samePlace = (a: Place, b: Place): boolean => JSON.stringify(a) === JSON.stringify(b);
const hasList = (place: Place): boolean => place.kind === "all" || place.kind === "folder" || place.kind === "tag";

/// The open folder and what is written in it: lists, the open note and board, saving, and changes from outside.
export class AppModel {
  readonly settings: Signal<Settings>;
  readonly folder = signal<string | null>(null);
  readonly lists = signal<Overview>(nothing);
  readonly place = signal<Place>({ kind: "all" });
  readonly note = signal<OpenNote | null>(null);
  /** The board on screen, or the last one. It is saved like the open note. */
  readonly board = signal<OpenNote | null>(null);
  readonly noteBeside = signal(false);
  readonly history = signal(false);
  readonly palette = signal(false);
  readonly addingProperty = signal(false);
  readonly message = signal<string | null>(null);
  readonly pictures: Pictures;
  editor: EditorHandle | null = null;

  readonly notes = computed(() => this.lists.value.notes.filter((note) => !note.board && !note.path.startsWith("templates/")));
  readonly boards = computed(() => {
    const order = new Intl.Collator(language.value, { numeric: true });
    return this.lists.value.notes
      .filter((note) => note.board && !note.path.startsWith("templates/"))
      .sort((a, b) => order.compare(a.title, b.title));
  });
  readonly shown = computed(() => {
    const place = this.place.value;
    const all = this.lists.value.notes;
    if (place.kind === "folder") return all.filter((note) => !note.board && note.path.startsWith(`${place.folder}/`));
    if (place.kind === "tag") return all.filter((note) => !note.board && hasTag(note.tags, place.tag));
    return this.notes.value;
  });
  readonly hasList = computed(() => hasList(this.place.value));

  readonly #api: Api;
  #saveTimer: ReturnType<typeof setTimeout> | undefined;
  #settingsTimer: ReturnType<typeof setTimeout> | undefined;
  /** Saves run one after another, or two could be compared with the same old text. */
  #saves: Promise<unknown> = Promise.resolve();
  #refreshing = false;
  #refreshAgain = false;
  #beforeSettings: Place = { kind: "all" };
  /** Only the last of several quick clicks opens its note. */
  #opening = 0;

  /** `captures`: whether this computer lets the app listen to a shortcut in other apps. */
  constructor(api: Api, settings: Settings, readonly captures = true) {
    this.#api = api;
    this.settings = signal(settings);
    this.pictures = new Pictures(api);
    effect(() => { language.value = this.settings.value.language; });
  }

  get api(): Api { return this.#api; }

  // Errors

  readonly report = (error: unknown): void => { this.message.value = describe(error); };

  /** Runs an action and shows its error. Returns nothing when it failed. */
  async attempt<T>(work: () => Promise<T>): Promise<T | undefined> {
    try { return await work(); } catch (error) { this.report(error); return undefined; }
  }

  // Settings

  /** Shows a change at once and writes it a moment later, because a slider changes many times. */
  set(change: Partial<Settings>): void {
    this.settings.value = { ...this.settings.value, ...change };
    clearTimeout(this.#settingsTimer);
    this.#settingsTimer = setTimeout(() => void this.writeSettings(), SETTINGS_AFTER);
  }

  async writeSettings(): Promise<boolean> {
    clearTimeout(this.#settingsTimer);
    return (await this.attempt(async () => { await this.#api.saveSettings(this.settings.value); return true; })) ?? false;
  }

  // The folder

  /** A folder is open in the core. Shows what is in it. */
  async opened(folder: string): Promise<void> {
    batch(() => {
      [this.folder.value, this.note.value, this.board.value] = [folder, null, null];
      [this.place.value, this.history.value, this.noteBeside.value] = [{ kind: "all" }, false, false];
      this.settings.value = { ...this.settings.value, vault: folder };
    });
    this.pictures.clear();
    await this.reload();
  }

  async openFirst(): Promise<void> {
    const first = this.notes.value.find((note) => note.readable);
    if (first) await this.show(first.path);
  }

  async chooseVault(): Promise<void> {
    if (!(await this.#readyToSwitch())) return;
    const folder = await this.attempt(() => this.#api.chooseVault());
    if (!folder) return;
    await this.opened(folder);
    await this.openFirst();
  }

  async createVault(): Promise<void> {
    if (!(await this.#readyToSwitch())) return;
    const folder = await this.attempt(() => this.#api.createVault(tr("My notes")));
    if (!folder) return;
    await this.opened(folder);
    const path = await this.newNote(tr("Start here"), firstNote(this.captures ? this.settings.value.shortcut : null));
    await this.reload();
    if (path) await this.show(path);
  }

  async #readyToSwitch(): Promise<boolean> {
    await this.saveNow();
    const ready = this.#open().every((note) => !note.conflict.value && !note.dirty);
    if (!ready && !this.message.value) this.message.value = tr("Resolve the conflict in the open note first.");
    return ready;
  }

  // Lists

  async reload(): Promise<void> {
    const lists = await this.attempt(() => this.#api.overview(iso(new Date(), 7)));
    if (lists) this.lists.value = lists;
    await this.updateInfo();
  }

  /** Called when files change on disk, whoever changed them. */
  async refresh(): Promise<void> {
    if (this.folder.value === null) return;
    if (this.#refreshing) { this.#refreshAgain = true; return; }
    this.#refreshing = true;
    try {
      do {
        this.#refreshAgain = false;
        const changed = await this.attempt(() => this.#api.refresh());
        if (!changed) return;
        for (const note of this.#open()) if (changed.includes(note.path.value)) await this.reloadNote(note);
        if (changed.length > 0) this.pictures.clear();
        else this.pictures.retry();
        await this.reload();
      } while (this.#refreshAgain);
    } finally {
      this.#refreshing = false;
    }
  }

  async pin(note: NoteSummary): Promise<void> {
    await this.saveNow();
    await this.attempt(() => this.#api.setPinned(note.path, !note.pinned));
    for (const open of this.#open()) await this.reloadNote(open);
    await this.reload();
  }

  async createFolder(name: string): Promise<void> {
    if (!name.trim()) return;
    await this.attempt(() => this.#api.createFolder(name.trim()));
    await this.reload();
  }

  go(place: Place): void {
    if (place.kind === "settings") {
      if (this.place.value.kind !== "settings") this.#beforeSettings = this.place.value;
    }
    batch(() => {
      this.place.value = place;
      if (place.kind !== "board") this.noteBeside.value = false;
    });
    if (place.kind === "board") void this.#openBoard(place.path);
  }

  closeSettings(): void { this.go(this.#beforeSettings); }

  // The open note

  #open(): OpenNote[] { return [this.note.value, this.board.value].filter((note) => note !== null); }

  async show(path: string): Promise<boolean> {
    if (this.lists.value.notes.some((note) => note.path === path && note.board)) { this.go({ kind: "board", path }); return true; }
    if (this.place.value.kind === "board") batch(() => { this.noteBeside.value = true; this.history.value = false; });
    else if (!hasList(this.place.value)) this.go({ kind: "all" });
    if (this.note.value?.path.value === path) return true;
    const turn = ++this.#opening;
    await this.saveNow();
    const open = this.note.value;
    if (open?.conflict.value) { this.message.value = tr("Resolve the conflict in this note first."); return false; }
    // Its writing is only here until it can be saved.
    if (open?.dirty) return false;
    const parts = await this.attempt(() => this.#api.readNote(path));
    if (!parts || turn !== this.#opening || this.note.value?.dirty) return false;
    batch(() => {
      this.note.value = new OpenNote(path, parts);
      this.addingProperty.value = false;
    });
    await this.updateInfo();
    return true;
  }

  async updateInfo(): Promise<void> {
    const note = this.note.value;
    if (!note) return;
    const path = note.path.value;
    const info = await this.#api.noteInfo(path).catch(() => null);
    if (info && note.path.value === path) note.info.value = info;
  }

  /** Something was written in a note or board; it is saved once the writing stops for a moment. */
  readonly scheduleSave = (): void => {
    clearTimeout(this.#saveTimer);
    this.#saveTimer = setTimeout(() => void this.saveNow(), SAVE_AFTER);
  };

  async saveNow(): Promise<void> {
    clearTimeout(this.#saveTimer);
    for (const note of this.#open()) await this.save(note);
  }

  async save(note: OpenNote): Promise<void> {
    const turn = this.#saves.then(() => this.#save(note));
    this.#saves = turn;
    if (await turn) await this.reload();
  }

  /** Returns whether anything was written. */
  async #save(note: OpenNote): Promise<boolean> {
    if (note.conflict.value || !note.dirty) return false;
    const saving = note.beginSave();
    const outcome: SaveOutcome | undefined = await this.attempt(() => this.#api.saveNote(note.path.value, saving.base, saving.text));
    if (!outcome) return false;
    const next = saving.finish(outcome);
    if (next === "again") this.scheduleSave();
    else if (next !== "done") {
      const parts = await this.attempt(() => this.#api.splitNote(next.merged));
      // Typed while the text was being split: the note still has its old base, and the next save merges again.
      if (parts && note.text === saving.text) note.load(parts);
      else this.scheduleSave();
    }
    return true;
  }

  /** Everything is in the files. Asked before the window closes. */
  async settled(): Promise<boolean> {
    await this.saveNow();
    return this.#open().every((note) => !note.dirty && !note.conflict.value);
  }

  async reloadNote(note: OpenNote): Promise<void> {
    if (note.conflict.value) return;
    // Unsaved writing goes through a save, which merges both sides.
    if (note.dirty) return this.save(note);
    const path = note.path.value;
    try {
      const parts = await this.#api.readNote(path);
      if (note.dirty || note.path.value !== path) return;
      if (parts.frontmatter + parts.body !== note.base) note.load(parts);
    } catch (error) {
      if (!isFailure(error) || error.kind !== "notFound") return this.report(error);
      if (this.note.value === note) this.note.value = null;
      if (this.board.value === note) this.#closeBoard();
    }
  }

  async resolve(note: OpenNote, text: string): Promise<void> {
    const conflict = note.conflict.value;
    const parts = await this.attempt(() => this.#api.splitNote(text));
    if (!conflict || !parts) return;
    note.resolve(parts, conflict.onDisk);
    await this.saveNow();
  }

  // Making, moving and deleting

  /** A note with a text in the main folder. Returns its path. */
  async newNote(title: string, text: string): Promise<string | undefined> {
    return this.attempt(async () => {
      const path = await this.#api.createNote("", title, { kind: "ofFolder" });
      if (text) {
        const { frontmatter, body } = await this.#api.readNote(path);
        const base = frontmatter + body;
        await this.#api.saveNote(path, base, base + text);
      }
      return path;
    });
  }

  /** A new note in the chosen folder, from the template of the folder when none is named. */
  async create(title: string = tr("Untitled"), template?: string): Promise<void> {
    const place = this.place.value;
    const start: NewNote = template ? { kind: "fromTemplate", path: template } : { kind: "ofFolder" };
    const path = await this.attempt(() => this.#api.createNote(place.kind === "folder" ? place.folder : "", title, start));
    if (!path) return;
    await this.reload();
    if (await this.show(path)) this.editor?.focus();
  }

  async rename(note: OpenNote, title: string): Promise<void> {
    if (title !== note.title) await this.move(note.path.value, note.folder, title);
  }

  async move(path: string, folder: string, title: string = titleOf(path)): Promise<void> {
    await this.saveNow();
    if (this.#open().some((note) => note.path.value === path && (note.dirty || note.conflict.value))) return;
    const report = await this.attempt(() => this.#api.renameNote(path, folder, title));
    if (!report) return;
    batch(() => {
      for (const note of this.#open()) if (note.path.value === path) note.path.value = report.path;
      if (this.place.value.kind === "board" && this.place.value.path === path) this.place.value = { kind: "board", path: report.path };
    });
    for (const note of this.#open()) {
      if (note.path.value === report.path || report.updatedNotes.includes(note.path.value)) await this.reloadNote(note);
    }
    await this.reload();
    if (report.failedNotes.length > 0) {
      this.message.value = tr("Links could not be updated in: {0}.", report.failedNotes.map(titleOf).join(", "));
    }
  }

  async trash(path: string): Promise<void> {
    await this.saveNow();
    // What could not be saved would be gone with the open note.
    if (this.#open().some((note) => note.path.value === path && note.dirty && !note.conflict.value)) return;
    if (await this.attempt(async () => { await this.#api.deleteNote(path); return true; })) {
      if (this.note.value?.path.value === path) this.note.value = null;
      if (this.board.value?.path.value === path) this.#closeBoard();
      this.message.value = tr("“{0}” is in the Trash.", titleOf(path));
    }
    await this.reload();
  }

  async putBack(id: string): Promise<void> {
    const path = await this.attempt(() => this.#api.restoreTrash(id));
    await this.reload();
    if (path?.toLowerCase().endsWith(".md")) await this.show(path);
  }

  async deleteForever(id: string): Promise<void> {
    await this.attempt(() => this.#api.deleteForever(id));
    await this.reload();
  }

  async restoreVersion(note: OpenNote, id: number): Promise<void> {
    await this.saveNow();
    if (note.conflict.value || note.dirty) return;
    await this.attempt(() => this.#api.restoreVersion(note.path.value, id));
    await this.reloadNote(note);
    await this.reload();
  }

  async setTemplate(folder: string, template: string | null): Promise<void> {
    await this.saveNow();
    await this.attempt(() => this.#api.setFolderTemplate(folder, template));
    for (const note of this.#open()) await this.reloadNote(note);
    await this.reload();
  }

  /** Makes a template for a folder and opens it. */
  async createTemplate(folder: string): Promise<void> {
    const title = folder ? titleOf(folder) : tr("New note");
    const path = await this.attempt(() => this.#api.createNote("templates", title, { kind: "empty" }));
    if (!path) return;
    await this.setTemplate(folder, path);
    this.go({ kind: "folder", folder: "templates" });
    if (await this.show(path)) this.editor?.focus();
  }

  // Links and files

  /** `from` is the file with the link. */
  async open(target: LinkTarget, from: string): Promise<void> {
    if (!target.wiki && /^[a-z][a-z0-9+.-]*:/i.test(target.name)) {
      await this.attempt(() => this.#api.openLink(target.name));
      return;
    }
    const found = await this.attempt(() => this.#api.resolveLink(from, target.name, target.wiki));
    if (found === undefined) return;
    if (found === null) {
      if (target.wiki) await this.create(target.name);
      else this.message.value = tr("There is no such file: {0}", target.name);
    } else if (found.toLowerCase().endsWith(".md")) {
      await this.show(found);
    } else {
      await this.attempt(() => this.#api.openFile(found));
    }
  }

  /** The date for a word such as `@tomorrow` that ends at this column. Words of the day follow the clock of the user. */
  async typedDate(line: string, column: number): Promise<TypedDate | null> {
    return (await this.attempt(() => this.#api.readTypedDate(line, column, iso()))) ?? null;
  }

  async attach(files: File[]): Promise<void> {
    for (const file of files) {
      const path = await this.attempt(async () => this.#api.addAttachment(file.name, new Uint8Array(await file.arrayBuffer())));
      if (path) this.editor?.insert(`${isPicture(path) ? "!" : ""}[[${fileName(path)}]]\n`);
    }
  }

  // Properties

  async edit(note: OpenNote, edit: PropertyEdit): Promise<void> {
    const old = note.frontmatter.value;
    const text = await this.attempt(() => this.#api.editProperty(old, edit));
    // Changed meanwhile, for example by a merge: the edit was made for another block.
    if (text === undefined || note.frontmatter.value !== old) return;
    this.setProperties(note, text);
  }

  setProperties(note: OpenNote, block: string): void {
    note.frontmatter.value = block;
    note.type(note.body);
    this.scheduleSave();
  }

  // Tasks

  complete(item: DatedTask): Promise<TaskChange | undefined> {
    return this.#changeTask(() => this.#api.completeTask(item.path, item.task.line, item.task.source, iso()));
  }

  moveTask(item: DatedTask, due: string): Promise<TaskChange | undefined> {
    return this.#changeTask(() => this.#api.moveTask(item.path, item.task.line, item.task.source, due));
  }

  async undo(change: TaskChange): Promise<boolean> {
    return (await this.#changeTask(async () => { await this.#api.undoTask(change); return true; })) ?? false;
  }

  async addTask(task: QuickTask): Promise<boolean> {
    return (await this.#changeTask(() => this.#api.addTask(task))) !== undefined;
  }

  /** Saves unsaved writing first and then reads the open note and board again, so that both changes stay. */
  async #changeTask<T>(work: () => Promise<T>): Promise<T | undefined> {
    await this.saveNow();
    const result = await this.attempt(work);
    for (const note of this.#open()) await this.reloadNote(note);
    // A refused change means that the list is older than the file.
    if (result === undefined) await this.refresh();
    else await this.reload();
    return result;
  }

  async openTask(item: DatedTask): Promise<void> {
    this.go({ kind: "all" });
    if (!(await this.show(item.path))) return;
    const note = this.note.value;
    if (note) this.editor?.revealLine(item.task.line - (note.frontmatter.value.split("\n").length - 1));
  }

  // Boards

  async createBoard(name: string): Promise<void> {
    if (!name.trim()) return;
    const path = await this.attempt(() => this.#api.createBoard("", name.trim(), [tr("To do"), tr("In progress"), tr("Done")]));
    await this.reload();
    if (path) this.go({ kind: "board", path });
  }

  async #openBoard(path: string): Promise<void> {
    const open = this.board.value;
    if (open?.path.value === path) return;
    await this.saveNow();
    if (open && (open.conflict.value || open.dirty)) {
      this.place.value = { kind: "board", path: open.path.value };
      if (open.conflict.value) this.message.value = tr("Resolve the conflict in this board first.");
      return;
    }
    const parts = await this.attempt(() => this.#api.readNote(path));
    if (!samePlace(this.place.value, { kind: "board", path })) return;
    if (parts) this.board.value = new OpenNote(path, parts);
    else this.go({ kind: "all" });
  }

  #closeBoard(): void {
    this.board.value = null;
    if (this.place.value.kind === "board") this.go({ kind: "all" });
  }
}

/** Every line works: the reader learns by clicking and changing it. */
function firstNote(shortcut: string | null): string {
  return [
    tr("Click anywhere and write. Noter saves by itself."), "",
    `- [ ] ${tr("Tick this box")}`,
    `- [ ] ${tr("Type / on an empty line to insert a table, a date or a picture")}`,
    `- [ ] ${tr("Press {0} to find a note or a command", keys("Mod+K"))}`,
    ...(shortcut ? [`- [ ] ${tr("Press {0} in any app to write something down", keys(shortcut))}`] : []), "",
    tr("Link notes with two square brackets, like [[Ideas]]. Mark a subject with a #tag."), "",
    tr("This note is an ordinary file. Delete it when you no longer need it."), "",
  ].join("\n");
}

const isMac = /Mac/.test(globalThis.navigator?.platform ?? "");

/** `Alt+Shift+KeyN` as it is written on the keys of this computer. */
export function keys(shortcut: string): string {
  const parts = shortcut.split("+").map((part) => part.replace(/^(Key|Digit)/, ""));
  if (!isMac) return parts.map((part) => (part === "Mod" ? "Ctrl" : part === "Control" ? "Ctrl" : part)).join("+");
  const signs: Record<string, string> = { Mod: "⌘", Super: "⌘", Control: "⌃", Alt: "⌥", Shift: "⇧" };
  return parts.map((part) => signs[part] ?? part).join("");
}
