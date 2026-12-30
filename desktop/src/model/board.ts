import { computed, effect, signal } from "@preact/signals";
import type { BoardCard, BoardEdit, CardNote, KnownProperty } from "../api/types";
import { iso, label as dayLabel } from "../days";
import { type Text, tr } from "../i18n";
import { contains } from "../text";
import type { IconName } from "../ui/icons";
import type { AppModel } from "./app";
import type { OpenNote } from "./note";
import { priorityName, propertyIcon, propertyTitle } from "./properties";

/// An open board: what is on screen, what is being written and what is being dragged.
/// Its text lives in an `OpenNote`, so saving, merging and conflicts work as for notes.

/** `id` is made from the text, because the file has none. It stays the same when the card moves. */
export type CardItem = { id: string; column: number; index: number; card: BoardCard };
export type ColumnItem = { id: string; index: number; title: string; completes: boolean; cards: CardItem[] };

/** A field that is being written. `id` belongs to a card or a column. */
export type Writing = { kind: "newColumn" } | { kind: "title" | "newCard" | "card"; id: string };
export type Drag = { kind: "card" | "column"; id: string; column: number; index: number };
export type Direction = "up" | "down" | "left" | "right";

/** What cards show apart from their names. The names are written in the file of the board. */
export const OWN_FIELDS = {
  checkbox: ["Checkbox", "task"], description: ["Description", "text"], date: ["Date and repeating", "calendar"],
  priority: ["Priority", "priority"], tags: ["Tags", "tag"], steps: ["Checklist progress", "checklist"],
} as const satisfies Record<string, readonly [Text, IconName]>;
export const USUAL: readonly string[] = Object.keys(OWN_FIELDS);

export type CardLabel = { id: string; icon?: IconName; text: string; strong: boolean };

/** The short values under the name of a card. */
export function cardLabels(card: BoardCard, fields: ReadonlySet<string>, notes: CardNote[], today = iso()): CardLabel[] {
  const labels: CardLabel[] = [];
  if (fields.has("priority") && card.priority !== null) {
    labels.push({ id: "priority", icon: "priority", text: priorityName(card.priority - 1), strong: card.priority < 3 && !card.done });
  }
  if (fields.has("date") && card.due) {
    labels.push({ id: "date", icon: card.repeats ? "repeat" : "calendar", text: dayLabel(card.due, card.time), strong: card.due <= today && !card.done });
  }
  if (fields.has("steps") && card.steps > 0) labels.push({ id: "steps", icon: "checklist", text: `${card.stepsDone}/${card.steps}`, strong: false });
  if (fields.has("tags")) labels.push(...card.tags.map((tag) => ({ id: `#${tag}`, text: `#${tag}`, strong: false })));
  for (const { name, kind, standard, values } of notes[0]?.properties ?? []) {
    if (!fields.has(`note.${standard ?? name}`) || kind === "other") continue;
    const value = values.map((one) => (kind === "date" ? dayLabel(one) : one)).join(", ");
    if (!value) continue;
    if (kind === "checkbox") labels.push({ id: `note.${name}`, icon: value === "true" ? "boxDone" : "box", text: propertyTitle(name, standard), strong: false });
    else labels.push({ id: `note.${name}`, icon: propertyIcon(kind, standard), text: value, strong: false });
  }
  return labels;
}

/** Properties worth showing: the ones in use, and those already chosen. */
export function noteFields(known: KnownProperty[], chosen: ReadonlySet<string>): string[] {
  const used = known.filter((property) => property.notes > 0 && property.kind !== "other").slice(0, 10).map((property) => `note.${property.name}`);
  return [...used, ...[...chosen].filter((field) => field.startsWith("note.") && !used.includes(field)).sort()];
}

export class BoardState {
  readonly note: OpenNote;
  readonly columns = signal<ColumnItem[]>([]);
  readonly fields = signal<ReadonlySet<string>>(new Set(USUAL));
  readonly notes = signal<ReadonlyMap<string, CardNote>>(new Map());
  /** Cards without these words are dimmed. */
  readonly query = signal("");
  readonly writing = signal<Writing | null>(null);
  readonly draft = signal("");
  readonly drag = signal<Drag | null>(null);
  readonly #app: AppModel;
  #shown: string | undefined;
  #reading: Promise<void> = Promise.resolve();
  /** Edits run one after another, because each needs the text the previous one left. */
  #edits: Promise<void> = Promise.resolve();
  #undo: { from: string; to: string }[] = [];
  #redo: { from: string; to: string }[] = [];

  constructor(app: AppModel, note: OpenNote) {
    this.#app = app;
    this.note = note;
  }

  /** Follows the file for as long as the board is on screen. */
  follow(): () => void {
    const text = effect(() => { void this.note.loads.value; void this.#app.attempt(() => this.read()); });
    const links = computed(() => [...new Set(this.columns.value.flatMap((column) => column.cards.flatMap((item) => item.card.links)))].sort().join("\n"));
    const notes = effect(() => { void this.#app.lists.value; void this.readNotes(links.value ? links.value.split("\n") : []); });
    return () => { text(); notes(); };
  }

  /** Reads the board again when its text is not the one on screen. */
  read(): Promise<void> {
    const { text } = this.note;
    if (this.#shown !== text) {
      this.#shown = text;
      this.#reading = this.#read(text);
    }
    return this.#reading;
  }

  async #read(text: string): Promise<void> {
    const board = await this.#app.api.readBoard(text);
    if (this.#shown !== text) return;
    const seen = new Map<string, number>();
    const id = (name: string): string => {
      const count = (seen.get(name) ?? 0) + 1;
      seen.set(name, count);
      return `${name}#${count}`;
    };
    this.fields.value = new Set(board.cardFields ?? USUAL);
    this.columns.value = board.columns.map((column, index) => ({
      id: id(`column ${column.title}`), index, title: column.title, completes: column.completes,
      cards: column.cards.map((card, at) => ({ id: id(`card ${card.text}`), column: index, index: at, card })),
    }));
    const writing = this.writing.value;
    const first = this.columns.value[0];
    // The card being written was changed elsewhere: the words stay on screen as a new card.
    if (writing?.kind === "card" && !this.card(writing.id)) this.writing.value = first ? { kind: "newCard", id: first.id } : null;
  }

  async readNotes(targets: string[]): Promise<void> {
    const found = await this.#app.attempt(() => this.#app.api.cardNotes(this.note.path.value, targets));
    if (found) this.notes.value = new Map(found.map((note) => [note.target, note]));
  }

  notesOf(card: BoardCard): CardNote[] { return card.links.flatMap((link) => this.notes.value.get(link) ?? []); }

  matches(item: CardItem): boolean { return this.query.value.split(" ").every((word) => contains(item.card.text, word)); }

  card(id: string): CardItem | undefined { return this.columns.value.flatMap((column) => column.cards).find((item) => item.id === id); }
  column(id: string): ColumnItem | undefined { return this.columns.value.find((column) => column.id === id); }

  // Edits

  apply(edit: BoardEdit): Promise<void> {
    return this.#enqueue(async () => {
      const old = this.note.text;
      const text = await this.#app.api.editBoard(old, edit);
      if (text === old || this.note.text !== old) return;
      this.#undo.push({ from: old, to: text });
      this.#redo = [];
      this.note.write(await this.#app.api.splitNote(text));
      await this.read();
      await this.#app.save(this.note);
    });
  }

  undo(): Promise<void> { return this.#goBack(this.#undo, this.#redo); }
  redo(): Promise<void> { return this.#goBack(this.#redo, this.#undo); }

  #goBack(steps: { from: string; to: string }[], other: { from: string; to: string }[]): Promise<void> {
    return this.#enqueue(async () => {
      const step = steps.pop();
      if (!step) return;
      await this.#app.save(this.note);
      if (this.note.conflict.value || this.note.dirty) return;
      other.push({ from: step.to, to: step.from });
      // Compared with the text the edit made, so a change from outside in the meantime stays.
      this.note.base = step.to;
      this.note.write(await this.#app.api.splitNote(step.from));
      await this.#app.save(this.note);
      await this.read();
    });
  }

  #enqueue(work: () => Promise<void>): Promise<void> {
    this.#edits = this.#edits.then(work).catch(this.#app.report);
    return this.#edits;
  }

  show(field: string, on: boolean): void {
    const fields = new Set(this.fields.value);
    if (on) fields.add(field);
    else fields.delete(field);
    const usual = fields.size === USUAL.length && USUAL.every((name) => fields.has(name));
    void this.apply({ kind: "showFields", fields: usual ? null : [...fields].sort() });
  }

  // Writing in place

  write(writing: Writing): void {
    this.finish();
    this.writing.value = writing;
    this.draft.value = writing.kind === "card" ? this.card(writing.id)?.card.text ?? "" : writing.kind === "title" ? this.column(writing.id)?.title ?? "" : "";
  }

  cancel(): void { [this.writing.value, this.draft.value] = [null, ""]; }

  /** Keeps what was written. Empty text changes nothing. */
  finish(): void {
    const [writing, text] = [this.writing.value, this.draft.value.trim()];
    this.cancel();
    if (!writing || !text) return;
    if (writing.kind === "newColumn") { void this.apply({ kind: "addColumn", title: text }); return; }
    if (writing.kind === "card") {
      const item = this.card(writing.id);
      if (item && item.card.text !== text) void this.apply({ kind: "editCard", column: item.column, card: item.index, text });
      return;
    }
    const column = this.column(writing.id);
    if (!column) return;
    if (writing.kind === "newCard") void this.apply({ kind: "addCard", column: column.index, text });
    else if (column.title !== text) void this.apply({ kind: "renameColumn", column: column.index, title: text });
  }

  /** Keeps the text after Return. A new card is followed by the next one. */
  submit(): void {
    const [writing, more] = [this.writing.value, this.draft.value.trim() !== ""];
    this.finish();
    if (writing?.kind === "newCard" && more) this.writing.value = writing;
  }

  // Cards

  complete({ column, index, card }: CardItem): void { void this.apply({ kind: "completeCard", column, card: index, done: !card.done }); }
  delete({ column, index }: CardItem): void { void this.apply({ kind: "deleteCard", column, card: index }); }
  moveCard({ column, index }: CardItem, toColumn: number, to: number): void { void this.apply({ kind: "moveCard", column, card: index, toColumn, to }); }
  moveColumn({ index }: ColumnItem, to: number): void { void this.apply({ kind: "moveColumn", column: index, to }); }

  /** Where a card goes one step in a direction, if it can. */
  place(item: CardItem, direction: Direction): [column: number, index: number] | undefined {
    const columns = this.columns.value;
    if (direction === "up") return item.index > 0 ? [item.column, item.index - 1] : undefined;
    if (direction === "down") return item.index + 1 < (columns[item.column]?.cards.length ?? 0) ? [item.column, item.index + 1] : undefined;
    const beside = columns[item.column + (direction === "left" ? -1 : 1)];
    return beside && [beside.index, Math.min(item.index, beside.cards.length)];
  }

  move(item: CardItem, direction: Direction): void {
    const to = this.place(item, direction);
    if (to) this.moveCard(item, ...to);
  }

  /** The card next to this one, for moving the focus. */
  neighbour(item: CardItem, direction: Direction): CardItem | undefined {
    const columns = this.columns.value;
    if (direction === "up" || direction === "down") return columns[item.column]?.cards[item.index + (direction === "up" ? -1 : 1)];
    const beside = direction === "left"
      ? columns.slice(0, item.column).findLast((column) => column.cards.length > 0)
      : columns.slice(item.column + 1).find((column) => column.cards.length > 0);
    return beside?.cards[Math.min(item.index, beside.cards.length - 1)];
  }

  async link(item: CardItem, path: string): Promise<void> {
    const target = await this.#app.attempt(() => this.#app.api.linkTarget(path));
    const now = this.card(item.id);
    if (target && now) await this.apply({ kind: "linkCard", column: now.column, card: now.index, target });
  }

  async createNote(item: CardItem): Promise<void> {
    const path = await this.#app.attempt(() => this.#app.api.createNote(this.note.folder, item.card.title || tr("Untitled"), { kind: "ofFolder" }));
    if (!path) return;
    await this.link(item, path);
    await this.#app.reload();
    await this.#app.show(path);
  }

  // Dragging

  /** Columns with the lifted card or column already in its new place, so the others make room for it. */
  readonly arranged = computed((): ColumnItem[] => {
    const [drag, columns] = [this.drag.value, this.columns.value];
    if (!drag) return columns;
    if (drag.kind === "column") {
      const lifted = columns.find((column) => column.id === drag.id);
      const rest = columns.filter((column) => column !== lifted);
      return lifted ? [...rest.slice(0, drag.index), lifted, ...rest.slice(drag.index)] : columns;
    }
    const lifted = columns.flatMap((column) => column.cards).find((item) => item.id === drag.id);
    if (!lifted) return columns;
    return columns.map((column) => {
      const cards = column.cards.filter((item) => item !== lifted);
      return { ...column, cards: column.index === drag.column ? [...cards.slice(0, drag.index), lifted, ...cards.slice(drag.index)] : cards };
    });
  });

  drop(): void {
    const drag = this.drag.value;
    if (!drag) return;
    const card = drag.kind === "card" ? this.card(drag.id) : undefined;
    const column = drag.kind === "column" ? this.column(drag.id) : undefined;
    // The new order stays on screen until the file has it, or everything would jump back for a moment.
    if (card && (card.column !== drag.column || card.index !== drag.index)) this.moveCard(card, drag.column, drag.index);
    else if (column && column.index !== drag.index) this.moveColumn(column, drag.index);
    void this.#edits.then(() => { if (this.drag.value === drag) this.drag.value = null; });
  }
}
