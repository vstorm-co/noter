import { computed, signal } from "@preact/signals";
import type { Api } from "../api";
import type { DatedTask, QuickTask, TaskChange } from "../api/types";
import { label } from "../days";
import { tr } from "../i18n";
import type { AppModel } from "./app";

/** Words that say no day take the given one. Nothing without any text. */
export async function readTask(api: Api, text: string, today: string): Promise<QuickTask | null> {
  const phrase = await api.readPhrase(text, today);
  return phrase && { text: phrase.text, due: phrase.due ?? today, time: phrase.time };
}

export type Row = { key: string; item: DatedTask; /** Set when the task was just completed here. */ finished: number | null };
export type Notice = { id: number; text: string };
type Leaving = { id: number; item: DatedTask };

/** A finished task stays for this long, so that a wrong click can be seen and taken back. */
const PAUSE = 1400;

const same = (a: DatedTask, b: DatedTask): boolean => a.path === b.path && a.task.source === b.task.source;
const find = (item: DatedTask, tasks: DatedTask[]): number => {
  const exact = tasks.findIndex((other) => same(item, other) && other.task.line === item.task.line);
  return exact >= 0 ? exact : tasks.findIndex((other) => same(item, other));
};
const compare = (a: string | number, b: string | number): number => (a < b ? -1 : a > b ? 1 : 0);
/** The order of the core, for putting finished rows back where they were. */
const order = (a: DatedTask, b: DatedTask): number =>
  compare(a.task.due ?? "", b.task.due ?? "") || compare(a.task.time ?? "~", b.task.time ?? "~") || compare(a.path, b.path) || compare(a.task.line, b.task.line);

/// Rows of Today, including finished ones that have not left yet.
export class TodayTasks {
  readonly notice = signal<Notice | null>(null);
  readonly #app: AppModel;
  readonly #leaving = signal<Leaving[]>([]);
  /** Changes that can be taken back. Missing while the file is being changed. */
  readonly #changes = new Map<number, TaskChange>();
  #queue: Promise<void> = Promise.resolve();
  #last = 0;

  constructor(app: AppModel) { this.#app = app; }

  readonly rows = computed((): Row[] => {
    const open = [...this.#app.lists.value.tasks];
    for (const { id, item } of this.#leaving.value) {
      // Until the file has changed, the list still has the open task.
      if (this.#changes.has(id)) continue;
      const at = find(item, open);
      if (at >= 0) open.splice(at, 1);
    }
    const all = [
      ...open.map((item) => ({ item, finished: null })),
      ...this.#leaving.value.map(({ id, item }) => ({ item, finished: id })),
    ].sort((a, b) => order(a.item, b.item));
    const seen = new Map<string, number>();
    return all.map((row) => {
      // Not the line number: it moves when a task above repeats.
      const name = `${row.item.path}|${row.item.task.source}`;
      const count = (seen.get(name) ?? 0) + 1;
      seen.set(name, count);
      return { ...row, key: `${name}|${count}` };
    });
  });

  toggle(row: Row): Promise<void> { return row.finished === null ? this.#complete(row.item) : this.undo(row.finished); }

  #complete(item: DatedTask): Promise<void> {
    const id = ++this.#last;
    this.#leaving.value = [...this.#leaving.value, { id, item }];
    return this.#enqueue(async () => {
      const change = await this.#app.complete(this.#current(item));
      if (!change) return this.#leave(id);
      this.#record(change, id, tr("Completed: {0}", item.task.text));
      this.#leaving.value = [...this.#leaving.value];
      setTimeout(() => this.#leave(id), PAUSE);
    });
  }

  move(item: DatedTask, due: string): Promise<void> {
    return this.#enqueue(async () => {
      const change = await this.#app.moveTask(this.#current(item), due);
      if (change) this.#record(change, ++this.#last, `${item.task.text} · ${label(due)}`);
    });
  }

  undo(id: number): Promise<void> {
    return this.#enqueue(async () => {
      const change = this.#changes.get(id);
      if (!change) return;
      this.#changes.delete(id);
      if (await this.#app.undo(change)) this.#shift(change, -change.addedLines);
      this.#leave(id);
      if (this.notice.value?.id === id) this.notice.value = null;
    });
  }

  #leave(id: number): void { this.#leaving.value = this.#leaving.value.filter((row) => row.id !== id); }

  /** Several quick clicks change one note after another, and each needs the line numbers left by the previous one. */
  #enqueue(work: () => Promise<void>): Promise<void> {
    this.#queue = this.#queue.then(work).catch(this.#app.report);
    return this.#queue;
  }

  #current(item: DatedTask): DatedTask {
    const { tasks } = this.#app.lists.value;
    return tasks[find(item, tasks)] ?? item;
  }

  #record(change: TaskChange, id: number, text: string): void {
    this.#shift(change, change.addedLines);
    this.#changes.set(id, change);
    this.notice.value = { id, text };
  }

  #shift(change: TaskChange, lines: number): void {
    if (lines === 0) return;
    for (const [id, other] of this.#changes) {
      if (other.path === change.path && other.line > change.line) this.#changes.set(id, { ...other, line: other.line + lines });
    }
  }
}
