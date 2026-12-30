import type { Api } from "../api";
import type { QuickTask } from "../api/types";
import { readTask } from "./today";

/** What the typed text would become. */
export type Capture = { kind: "task"; task: QuickTask } | { kind: "note"; title: string; text: string };

/** A longer first line is a text and not a name. */
const NAME = 60;

/** The first line names a note. A date in a single line makes it a task, unless the user chose otherwise. */
export async function readCapture(api: Api, typed: string, asTask: boolean | null, today: string): Promise<Capture | null> {
  const text = typed.trim();
  if (!text) return null;
  const [first = "", ...rest] = text.split("\n");
  if (asTask !== false && rest.length === 0) {
    const phrase = await api.readPhrase(text, today);
    const task = asTask === true || phrase?.due || phrase?.time ? await readTask(api, text, today) : null;
    if (task) return { kind: "task", task };
  }
  const name = first.trim();
  if (name.length <= NAME) {
    const body = rest.join("\n").replace(/^\n+|\n+$/g, "");
    return { kind: "note", title: name, text: body && `${body}\n` };
  }
  const start = [...name].slice(0, NAME).join("");
  return { kind: "note", title: start.includes(" ") ? start.slice(0, start.lastIndexOf(" ")) : start, text: `${text}\n` };
}
