import type { ChangeSpec, Text } from "@codemirror/state";

/// The start of a Markdown list line: `- `, `3. `, `- [ ] `.
export type ListItem = {
  indent: number;
  bullet: string;
  number: number | undefined;
  isTask: boolean;
  /** Everything before the text of the item. */
  length: number;
};

export function readItem(line: string): ListItem | undefined {
  const found = /^([ \t]*)([-*+] |\d{1,9}[.)] )(\[[ xX/-]\] )?/.exec(line);
  if (!found) return undefined;
  const [indent, bullet] = [found[1]!.length, found[2]!];
  const number = /^\d/.test(bullet) ? Number.parseInt(bullet, 10) : undefined;
  const isTask = number === undefined && found[3] !== undefined;
  return { indent, bullet, number, isTask, length: indent + bullet.length + (isTask ? 4 : 0) };
}

const numbered = (item: ListItem, value: number): string => `${value}${item.bullet.slice(-2)}`;

/** What the item after this one starts with. */
export function nextItem(item: ListItem, lead: string): string {
  return lead + (item.number === undefined ? item.bullet : numbered(item, item.number + 1)) + (item.isTask ? "[ ] " : "");
}

/// New numbers for a whole list: each level counts on from its first item, and nested levels start at 1.
/// Nothing where the number is already right.
export function renumber(items: (ListItem | undefined)[]): (number | undefined)[] {
  const levels: { indent: number; value: number | undefined }[] = [];
  return items.map((item) => {
    if (!item) return undefined;
    while (levels.length > 0 && levels.at(-1)!.indent > item.indent) levels.pop();
    const last = levels.at(-1);
    const same = last?.indent === item.indent ? last : undefined;
    if (same) levels.pop();
    if (item.number === undefined) {
      levels.push({ indent: item.indent, value: undefined });
      return undefined;
    }
    const value = same ? (same.value === undefined ? item.number : same.value + 1) : last ? 1 : item.number;
    levels.push({ indent: item.indent, value });
    return value === item.number ? undefined : value;
  });
}

/// Corrects the numbers of the list around a line. `doc` already has the change that made it necessary.
export function numberChanges(doc: Text, lineNumber: number): ChangeSpec[] {
  type Row = { from: number; item: ListItem | undefined };
  const read = (at: number): Row | undefined => {
    if (at < 1 || at > doc.lines) return undefined;
    const line = doc.line(at);
    const item = readItem(line.text);
    // A line without a sign continues the item above it when it is moved to the right.
    return item || /^ +\S/.test(line.text) ? { from: line.from, item } : undefined;
  };
  const start = read(lineNumber);
  if (!start) return [];
  const rows = [start];
  for (let at = lineNumber - 1; ; at--) {
    const row = read(at);
    if (!row) break;
    rows.push(row);
  }
  rows.reverse();
  for (let at = lineNumber + 1; ; at++) {
    const row = read(at);
    if (!row) break;
    rows.push(row);
  }
  return renumber(rows.map((row) => row.item)).flatMap((value, at) => {
    const { from, item } = rows[at]!;
    if (value === undefined || !item) return [];
    const start = from + item.indent;
    return [{ from: start, to: start + item.bullet.length - 2, insert: String(value) }];
  });
}

/// Where an item goes when it moves under the text of the item above it, or back to the level of its parent.
export function shiftedIndent(doc: Text, lineNumber: number, item: ListItem, right: boolean): number {
  for (let at = lineNumber - 1; at >= 1; at--) {
    const text = doc.line(at).text;
    if (!text) break;
    const other = readItem(text);
    if (!other) continue;
    if (right && other.indent <= item.indent) return other.indent === item.indent ? other.indent + other.bullet.length : item.indent;
    if (!right && other.indent < item.indent) return other.indent;
  }
  return right ? item.indent : 0;
}

export type Return =
  | { kind: "plain" }
  | { kind: "insert"; text: string }
  /** The quote is empty and ends. */
  | { kind: "removeStart"; length: number }
  /** The item is empty: it goes one level up or out of the list. */
  | { kind: "leaveItem"; item: ListItem }
  | { kind: "newItem"; text: string; isNumbered: boolean };

export function afterReturn(line: string, column: number, isCode: boolean): Return {
  const lead = /^[ \t]*/.exec(line)![0];
  if (isCode) return { kind: "insert", text: `\n${column >= lead.length ? lead : ""}` };
  if (line.startsWith(">") && column > 0) {
    return /^> *$/.test(line) ? { kind: "removeStart", length: line.length } : { kind: "insert", text: "\n> " };
  }
  const item = readItem(line);
  if (!item || column < item.length) return { kind: "plain" };
  if (line.length === item.length) return { kind: "leaveItem", item };
  return { kind: "newItem", text: nextItem(item, lead), isNumbered: item.number !== undefined };
}

/** What makes a line a task, or changes whether it is done. */
export function checkboxChange(line: string): { from: number; to: number; insert: string } {
  const task = /^([ \t]*[-*+] \[)([ xX/-])\] /.exec(line);
  if (task) {
    const at = task[1]!.length;
    return { from: at, to: at + 1, insert: task[2] === " " || task[2] === "/" ? "x" : " " };
  }
  const bullet = /^[ \t]*[-*+] /.exec(line);
  const at = (bullet ?? /^[ \t]*/.exec(line)!)[0].length;
  return { from: at, to: at, insert: bullet ? "[ ] " : "- [ ] " };
}

/** Adds a mark around the selection or the word at the caret, or takes it away. */
export function wrapChange(doc: Text, from: number, to: number, mark: string): { from: number; to: number; insert: string; shift: number } {
  const size = mark.length;
  let [start, end] = [from, to];
  if (from === to) {
    const line = doc.lineAt(from);
    const isWord = (at: number): boolean => /[\p{L}\p{N}]/u.test(line.text.charAt(at - line.from));
    while (start > line.from && isWord(start - 1)) start--;
    while (end < line.to && isWord(end)) end++;
  }
  const inside = doc.sliceString(start, end);
  const isMarked = (first: number, last: number): boolean => {
    if (first < 0 || last > doc.length) return false;
    return doc.sliceString(first, first + size) === mark && doc.sliceString(last - size, last) === mark;
  };
  // "*" also touches the inside of "**", which is another mark.
  const isInBold = mark === "*" && isMarked(start - 2, end + 2) && !isMarked(start - 3, end + 3);
  if (isMarked(start - size, end + size) && !isInBold) return { from: start - size, to: end + size, insert: inside, shift: -size };
  return { from: start, to: end, insert: mark + inside + mark, shift: size };
}
