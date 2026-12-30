import type { LinkTarget } from "../model/app";

/// How one line of Markdown looks. The same rules as in the Mac app; the text itself never changes.

export type Span =
  | { from: number; to: number; kind: "class"; name: string }
  /** Signs that disappear while the caret is in another line. */
  | { from: number; to: number; kind: "marker" }
  /** The box of a task or a dot, shown until the caret is inside. */
  | { from: number; to: number; kind: "widget"; widget: "open" | "done" | "bullet" }
  | { from: number; to: number; kind: "link"; target: LinkTarget }
  | { from: number; to: number; kind: "picture"; target: LinkTarget; alone: boolean }
  /** A short label instead of a date, rule or priority. */
  | { from: number; to: number; kind: "label"; label: Label };

export type Label =
  | { icon: "calendar" | "departure" | "done" | "cancelled"; day: string; time?: string | undefined; quiet: boolean }
  | { icon: "clock" | "repeat" | "duration"; text: string; quiet: boolean }
  | { icon: "priority"; level: number; quiet: boolean };

export type Line = { classes: string[]; spans: Span[] };

/** What a line is, apart from its own text. */
export type Around = { fenced: boolean; above: string; below: string | undefined };

export const isFence = (text: string): boolean => /^[ \t]*(```|~~~)/.test(text);
/** Emoji with an optional sign that asks for their coloured form. */
const COLOURED = "\\uFE0F?";

const HEADING = /^(#{1,6})[ \t]+/;
const TASK = /^([ \t]*)[-*+] \[([ xX/-])\] /;
const BULLET = /^([ \t]*)[-*+] /;
const NUMBER = /^([ \t]*)(\d+)[.)] /;
const QUOTE = /^>[ \t]?(?:\[!\w+\][+-]?[ \t]?)?/;
const CODE = /`[^`]+`/g;
const BOLD = /(\*\*|__)(?=\S)(.+?)(?<=\S)\1/g;
const ITALIC = /(?<![*\w])\*(?=[^\s*])[^*]+?(?<=[^\s*])\*(?!\*)|(?<![_\w])_(?=[^\s_])[^_]+?(?<=[^\s_])_(?![_\w])/g;
const STRIKE = /~~(?=\S).+?(?<=\S)~~/g;
const MARK = /==(?=\S).+?(?<=\S)==/g;
const WIKI = /(!?\[\[)([^[\]|#]+)((?:#[^[\]|]*)?)(\|)?([^[\]]*)(\]\])/g;
const INLINE = /(!?\[)([^[\]]*)(\]\()([^()\s]+)(\))/g;
const TAG = /(?:^|(?<=[\s(]))#[\p{L}\p{N}_][\p{L}\p{N}_/-]*/gu;
const REPEATS = new RegExp(`🔁${COLOURED} ?([\\p{L}\\p{N}](?:[\\p{L}\\p{N}, ]*[\\p{L}\\p{N}])?)`, "gu");
const FIELD = new RegExp(` ?([✅❌🛫⌛➕🆔])${COLOURED} ?([\\p{L}\\p{N}:-]+)`, "gu");
const DATE = /(?:🕒 ?(\d{1,2}:\d{2}) ?)?📅 ?(\d{4}-\d{2}-\d{2})(?: 🕒 ?(\d{1,2}:\d{2}))?/gu;
const TIME = /🕒 ?(\d{1,2}:\d{2})/gu;
const PRIORITY = /[🔺⏫🔼🔽⏬]/gu;
/** From the most important, in the order of the core. */
const PRIORITIES = ["🔺", "⏫", "🔼", "🔽", "⏬"];

const plainLine = (classes: string[]): Line => ({ classes, spans: [] });

export function readLine(text: string, around: Around): Line {
  if (isFence(text)) {
    const spans: Span[] = text ? [{ from: 0, to: text.length, kind: "marker" }] : [];
    return { classes: ["md-code", around.fenced ? "md-fence-end" : "md-fence-start"], spans };
  }
  if (around.fenced) return plainLine(["md-code"]);
  if (/^[ \t\r]*$/.test(text)) return plainLine(["md-blank"]);
  if (/^[ \t]*([-*_])[ \t]*(\1[ \t]*){2,}\r?$/.test(text)) {
    return { classes: ["md-rule"], spans: [{ from: 0, to: text.length, kind: "marker" }] };
  }

  const line = plainLine([]);
  const content = text.trimStart();
  const first = content[0];
  if (first === "|") line.classes.push("md-table");
  else if (first === "#") heading(text, around, line);
  else if (first === ">") quote(text, around, line);
  else if (first === "-" || first === "*" || first === "+") item(text, line);
  else number(text, line);
  inline(text, line);
  return line;
}

function heading(text: string, around: Around, line: Line): void {
  const found = HEADING.exec(text);
  if (!found) return;
  line.classes.push(`md-h${Math.min(found[1]!.length, 3)}`);
  // At the end of the note the next line is about to be written, and should not move then.
  if (around.below !== undefined && around.below.trim() === "") line.classes.push("md-apart");
  line.spans.push({ from: 0, to: found[0].length, kind: "marker" });
}

function quote(text: string, around: Around, line: Line): void {
  const found = QUOTE.exec(text);
  if (!found) return;
  line.classes.push("md-quote");
  if (!around.above.startsWith(">")) line.classes.push("md-quote-start");
  if (!around.below?.startsWith(">")) line.classes.push("md-quote-end");
  line.spans.push({ from: 0, to: found[0].length, kind: "marker" });
}

/** A deeper level than this looks the same; it is too deep to read anyway. */
export const DEEPEST = 24;

function lead(text: string, length: number, line: Line): void {
  let width = 0;
  for (let at = 0; at < length; at++) width += text[at] === "\t" ? 4 : 1;
  line.classes.push("md-item", `md-lead-${Math.min(width, DEEPEST)}`);
  if (length > 0) line.spans.push({ from: 0, to: length, kind: "class", name: "md-lead" });
}

function item(text: string, line: Line): void {
  const task = TASK.exec(text);
  const found = task ?? BULLET.exec(text);
  if (!found) return;
  const start = found[1]!.length;
  lead(text, start, line);
  if (!task) {
    line.spans.push({ from: start, to: found[0].length, kind: "widget", widget: "bullet" });
    return;
  }
  const done = /[xX-]/.test(task[2]!);
  line.classes.push("md-task");
  line.spans.push({ from: start, to: found[0].length, kind: "widget", widget: done ? "done" : "open" });
  if (done && text.length > found[0].length) line.spans.push({ from: found[0].length, to: text.length, kind: "class", name: "md-finished" });
  taskFields(text, line);
}

function number(text: string, line: Line): void {
  const found = NUMBER.exec(text);
  if (!found) return;
  const start = found[1]!.length;
  lead(text, start, line);
  line.classes.push(`md-digits-${Math.min(found[2]!.length, 4)}`);
  line.spans.push({ from: start, to: found[0].length, kind: "class", name: "md-number" });
}

/** The fields of the Tasks and Planner plugins, apart from the date. */
function taskFields(text: string, line: Line): void {
  // Most tasks have none, and these are the slowest patterns.
  if (!/[^\x00-\u2000]/.test(text)) return;
  const show = (from: number, to: number, label: Label): void => { line.spans.push({ from, to, kind: "label", label }); };
  for (const found of text.matchAll(PRIORITY)) {
    const level = PRIORITIES.indexOf(found[0]);
    show(found.index, found.index + found[0].length, { icon: "priority", level, quiet: level > 1 });
  }
  const dates = [...text.matchAll(DATE)].map((date) => [date.index, date.index + date[0].length] as const);
  for (const found of text.matchAll(TIME)) {
    // A time next to a date is a part of its label.
    if (dates.some(([from, to]) => found.index >= from && found.index < to)) continue;
    show(found.index, found.index + found[0].length, { icon: "clock", text: found[1]!, quiet: false });
  }
  for (const found of text.matchAll(FIELD)) {
    const [whole, sign, value] = [found[0], found[1]!, found[2]!];
    const [start, end] = [found.index + whole.indexOf(sign), found.index + whole.length];
    // The day a task was written and its number are for programs.
    if (sign === "➕" || sign === "🆔") line.spans.push({ from: found.index, to: end, kind: "marker" });
    else if (sign === "⌛") show(start, end, { icon: "duration", text: value, quiet: true });
    else if (/^\d{4}-\d{2}-\d{2}$/.test(value)) {
      show(start, end, { icon: sign === "✅" ? "done" : sign === "❌" ? "cancelled" : "departure", day: value, quiet: true });
    }
  }
}

function inline(text: string, line: Line): void {
  const code: [number, number][] = [];
  const free = (from: number, to: number): boolean => !code.some(([start, end]) => from < end && start < to);
  const mark = (from: number, to: number): void => { if (to > from) line.spans.push({ from, to, kind: "marker" }); };
  const all = (pattern: RegExp, hint: string): RegExpExecArray[] =>
    text.includes(hint) ? [...text.matchAll(pattern)].filter((found) => free(found.index, found.index + found[0].length)) : [];
  /** Text between two signs of the same length. */
  const between = (found: RegExpExecArray, sign: number, name: string): void => {
    const end = found.index + found[0].length;
    line.spans.push({ from: found.index + sign, to: end - sign, kind: "class", name });
    mark(found.index, found.index + sign);
    mark(end - sign, end);
  };

  for (const found of all(CODE, "`")) {
    code.push([found.index, found.index + found[0].length]);
    line.spans.push({ from: found.index, to: found.index + found[0].length, kind: "class", name: "md-inline-code" });
    mark(found.index, found.index + 1);
    mark(found.index + found[0].length - 1, found.index + found[0].length);
  }
  for (const found of all(BOLD, text.includes("**") ? "**" : "__")) between(found, 2, "md-bold");
  for (const found of all(ITALIC, text.includes("*") ? "*" : "_")) between(found, 1, "md-italic");
  for (const found of all(STRIKE, "~~")) between(found, 2, "md-strike");
  for (const found of all(MARK, "==")) between(found, 2, "md-mark");
  for (const found of all(TAG, "#")) line.spans.push({ from: found.index, to: found.index + found[0].length, kind: "class", name: "md-tag" });
  for (const found of all(DATE, "📅")) {
    const label: Label = { icon: "calendar", day: found[2]!, time: found[3] ?? found[1], quiet: false };
    line.spans.push({ from: found.index, to: found.index + found[0].length, kind: "label", label });
  }
  for (const found of all(REPEATS, "🔁")) {
    line.spans.push({ from: found.index, to: found.index + found[0].length, kind: "label", label: { icon: "repeat", text: found[1]!, quiet: false } });
  }
  for (const found of all(WIKI, "[[")) {
    const target = { name: found[2]!.trim(), wiki: true };
    const [open, name, heading, bar] = [found[1]!, found[2]!, found[3]!, found[4] ?? ""];
    link(text, found, target, open.startsWith("!"), line);
    // Only the other name of a link is read, when it has one.
    mark(found.index, found.index + open.length + (bar ? name.length + heading.length + 1 : 0));
    mark(found.index + found[0].length - 2, found.index + found[0].length);
  }
  for (const found of all(INLINE, "](")) {
    link(text, found, { name: decoded(found[4]!), wiki: false }, found[1]!.startsWith("!"), line);
    const shown = found.index + found[1]!.length;
    mark(found.index, shown);
    mark(shown + found[2]!.length, found.index + found[0].length);
  }
}

function link(text: string, found: RegExpExecArray, target: LinkTarget, embed: boolean, line: Line): void {
  const place = { from: found.index, to: found.index + found[0].length };
  line.spans.push({ ...place, kind: "link", target });
  if (embed) line.spans.push({ ...place, kind: "picture", target, alone: text.trim() === found[0] });
}

function decoded(address: string): string {
  try { return decodeURIComponent(address); } catch { return address; }
}
