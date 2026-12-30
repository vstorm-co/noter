import { signal } from "@preact/signals";
import type { MergeChunk, NoteInfo, NoteParts, SaveOutcome } from "../api/types";
import { folderOf, titleOf } from "../text";

export type Conflict = { onDisk: string; chunks: MergeChunk[] };

/** The body of an open note. The editor keeps its own form, which becomes text only for a save. */
export type Body = { toString(): string };

/// An open note or board. Properties and body are edited apart; together they are the file.
export class OpenNote {
  readonly path = signal("");
  readonly frontmatter = signal("");
  readonly conflict = signal<Conflict | null>(null);
  readonly info = signal<NoteInfo | null>(null);
  /** Grows when the body changes in any other way than by typing, so the editor has to take it over. */
  readonly loads = signal(0);
  /** The file as last read or written: what a save is compared with. */
  base: string;
  #body: Body;
  #changes = 0;
  #saved = 0;

  constructor(path: string, parts: NoteParts) {
    this.path.value = path;
    this.frontmatter.value = parts.frontmatter;
    this.#body = parts.body;
    this.base = parts.frontmatter + parts.body;
  }

  get body(): Body { return this.#body; }
  get title(): string { return titleOf(this.path.value); }
  get folder(): string { return folderOf(this.path.value); }
  get text(): string { return this.frontmatter.value + this.#body.toString(); }
  /** Whether there is writing that is not in the file. */
  get dirty(): boolean { return this.#changes !== this.#saved; }

  /** Typing in the editor. */
  type(body: Body): void {
    this.#body = body;
    this.#changes += 1;
  }

  /** New writing that does not come from the editor. */
  write(parts: NoteParts): void {
    if (parts.frontmatter !== this.frontmatter.value) this.frontmatter.value = parts.frontmatter;
    this.type(parts.body);
    this.loads.value += 1;
  }

  /** The text of the file. */
  load(parts: NoteParts): void {
    this.write(parts);
    this.base = parts.frontmatter + parts.body;
    this.#saved = this.#changes;
  }

  /** What is being saved, and what to do with the answer. Typing goes on in the meantime. */
  beginSave(): { base: string; text: string; finish: (outcome: SaveOutcome) => "done" | "again" | { merged: string } } {
    const [text, changes] = [this.text, this.#changes];
    return {
      base: this.base,
      text,
      finish: (outcome) => {
        if (outcome.kind === "conflict") {
          this.conflict.value = { onDisk: outcome.onDisk, chunks: outcome.chunks };
          return "done";
        }
        const typed = this.#changes !== changes;
        if (outcome.kind === "merged" && !typed) return { merged: outcome.text };
        // Typed during the save: the next save merges from the text this one was made of.
        this.base = text;
        this.#saved = changes;
        return outcome.kind === "merged" ? "again" : "done";
      },
    };
  }

  /** Continues from what the user chose. The next save is compared with the file they saw. */
  resolve(parts: NoteParts, onDisk: string): void {
    this.write(parts);
    this.base = onDisk;
    this.conflict.value = null;
  }
}

export type Choice = "ours" | "theirs" | "both";

/** The text after choosing whose lines stay in each place. */
export function resolved(chunks: MergeChunk[], choices: ReadonlyMap<number, Choice>): string {
  return chunks.flatMap((chunk, at) => {
    if (chunk.kind === "agreed") return [chunk.text];
    const choice = choices.get(at) ?? "both";
    return choice === "ours" ? [chunk.ours] : choice === "theirs" ? [chunk.theirs] : [chunk.ours, chunk.theirs];
  }).join("\n");
}
