import { signal } from "@preact/signals";
import type { Api } from "../api";
import { isPicture } from "../text";

const KINDS: Record<string, string> = { png: "image/png", gif: "image/gif", webp: "image/webp", bmp: "image/bmp" };

/// Pictures of notes as addresses that a page can show. The bytes come from the core, which checks where the file is.
export class Pictures {
  /** Grows when the pictures may have changed on disk. */
  readonly round = signal(0);
  readonly #api: Api;
  #missing = new Set<string>();
  #known = new Map<string, Promise<string | null>>();

  constructor(api: Api) { this.#api = api; }

  find(from: string, target: string, wiki: boolean): Promise<string | null> {
    if (!isPicture(target)) return Promise.resolve(null);
    const key = JSON.stringify([from, target, wiki]);
    let found = this.#known.get(key);
    if (!found) this.#known.set(key, (found = this.#load(key, from, target, wiki)));
    return found;
  }

  async #load(key: string, from: string, target: string, wiki: boolean): Promise<string | null> {
    try {
      const bytes = await this.#api.picture(from, target, wiki);
      const kind = KINDS[target.slice(target.lastIndexOf(".") + 1).toLowerCase()] ?? "image/jpeg";
      return URL.createObjectURL(new Blob([bytes], { type: kind }));
    } catch {
      // The note shows its text instead, where a wrong name can be corrected.
      this.#missing.add(key);
      return null;
    }
  }

  /** Looks again for pictures that were not there: a sync may bring them after the note. */
  retry(): void {
    if (this.#missing.size === 0) return;
    for (const key of this.#missing) this.#known.delete(key);
    this.#missing.clear();
    this.round.value += 1;
  }

  clear(): void {
    const old = this.#known;
    this.#missing.clear();
    if (old.size === 0) return;
    this.#known = new Map();
    this.round.value += 1;
    // Later, when the new ones have taken their place on screen.
    setTimeout(() => {
      for (const picture of old.values()) void picture.then((address) => { if (address) URL.revokeObjectURL(address); });
    }, 5000);
  }
}
