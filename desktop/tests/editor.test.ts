import { EditorState, Text } from "@codemirror/state";
import { describe, expect, it } from "vitest";
import { difference } from "../src/editor";
import { components, isCalled, matches } from "../src/editor/components";
import { fences, isFenced } from "../src/editor/fences";
import { readLine } from "../src/editor/line";
import { afterReturn, checkboxChange, numberChanges, readItem, shiftedIndent, wrapChange } from "../src/editor/lists";
import { language } from "../src/i18n";

const around = { fenced: false, above: "", below: "" };
/** The text that is left when the signs are hidden. */
const read = (text: string): string => {
  let left = "";
  const { spans } = readLine(text, around);
  for (let at = 0; at < text.length; at++) if (!spans.some((span) => ["marker", "widget", "label"].includes(span.kind) && at >= span.from && at < span.to)) left += text[at];
  return left;
};
const looks = (text: string, name: string): string[] =>
  readLine(text, around).spans.flatMap((span) => (span.kind === "class" && span.name === name ? [text.slice(span.from, span.to)] : []));

describe("a line of Markdown", () => {
  it.each([
    ["## Plan", "Plan"],
    ["Some **bold** and *italic* and ~~old~~ and ==marked==", "Some bold and italic and old and marked"],
    ["snake_case_name and 2*3*4", "snake_case_name and 2*3*4"],
    ["`**not bold**`", "**not bold**"],
    ["See [[Folder/Note#Part|the note]] and [[Other]]", "See the note and Other"],
    ["[site](https://example.com)", "site"],
    ["> [!note] Weather", "Weather"],
    ["- [ ] Call 📅 2026-12-30 🕒 15:00", "Call "],
    ["- [ ] Call ➕ 2026-01-01 🆔 abc", "Call"],
    ["Text <b>is</b> text", "Text <b>is</b> text"],
  ])("%s", (text, expected) => expect(read(text)).toBe(expected));

  it("finds what words are", () => {
    expect(looks("a #travel/city, #książki", "md-tag")).toEqual(["#travel/city", "#książki"]);
    expect(looks("no#tag", "md-tag")).toEqual([]);
    expect(looks("**a** and __b__", "md-bold")).toEqual(["a", "b"]);
  });

  it("shows a task with its date and time in one label", () => {
    const labels = readLine("- [ ] a 🕒 9:30 📅 2026-12-30", around).spans.filter((span) => span.kind === "label");
    expect(labels.map((span) => span.label)).toEqual([{ icon: "calendar", day: "2026-12-30", time: "9:30", quiet: false }]);
  });

  it("leaves code alone", () => {
    expect(readLine("# not a heading", { ...around, fenced: true })).toEqual({ classes: ["md-code"], spans: [] });
  });

  it("indents by tabs and spaces", () => {
    expect(readLine("\t- a", around).classes).toContain("md-lead-4");
    expect(readLine("  - a", around).classes).toContain("md-lead-2");
  });

  it("stays quick on a hostile line", () => {
    const start = performance.now();
    for (const text of ["*".repeat(5000), "[[".repeat(3000), "_a".repeat(3000), "`".repeat(5000), "=".repeat(5000), "- [ ] " + "🔁 a ".repeat(1500)]) readLine(text, around);
    expect(performance.now() - start).toBeLessThan(1500);
  });
});

describe("blocks of code", () => {
  const inside = (state: EditorState): boolean[] => Array.from({ length: state.doc.lines }, (_, at) => isFenced(state, state.doc.line(at + 1).from));
  it("are the same after edits as when read again", () => {
    let state = EditorState.create({ doc: "a\n```\nb\n```\nc\n```\nd", extensions: [fences] });
    expect(inside(state)).toEqual([false, false, true, true, false, false, true]);
    let seed = 7;
    const random = (below: number): number => { seed = (seed * 16807) % 2147483647; return seed % below; };
    for (let step = 0; step < 300; step++) {
      const from = random(state.doc.length + 1);
      const to = Math.min(from + random(6), state.doc.length);
      state = state.update({ changes: { from, to, insert: ["", "x", "\n", "```\n", "\n~~~\n", "`"][random(6)]! } }).state;
      expect(state.field(fences)).toEqual(EditorState.create({ doc: state.doc, extensions: [fences] }).field(fences));
    }
  });
});

describe("lists", () => {
  it.each([
    ["- a", 3, { kind: "newItem", text: "- ", isNumbered: false }],
    ["  3. a", 6, { kind: "newItem", text: "  4. ", isNumbered: true }],
    ["- [x] done", 10, { kind: "newItem", text: "- [ ] ", isNumbered: false }],
    ["> quote", 7, { kind: "insert", text: "\n> " }],
    ["> ", 2, { kind: "removeStart", length: 2 }],
    ["text", 4, { kind: "plain" }],
  ] as const)("goes on after %s", (line, column, expected) => expect(afterReturn(line, column, false)).toEqual(expected));

  it("ends with an empty item", () => expect(afterReturn("- ", 2, false).kind).toBe("leaveItem"));
  it("keeps the indent of code", () => expect(afterReturn("    x", 5, true)).toEqual({ kind: "insert", text: "\n    " }));

  it("counts again after a change", () => {
    const state = EditorState.create({ doc: "3. a\n3. b\n   7. c\n9. d\n\n5. other" });
    const next = state.update({ changes: numberChanges(state.doc, 2) }).state;
    expect(next.sliceDoc()).toBe("3. a\n4. b\n   1. c\n5. d\n\n5. other");
  });

  it("moves an item under the text above", () => {
    const doc = Text.of(["10. a", "11. b"]);
    expect(shiftedIndent(doc, 2, readItem("11. b")!, true)).toBe(4);
    expect(shiftedIndent(Text.of(["- a", "  - b"]), 2, readItem("  - b")!, false)).toBe(0);
  });

  it.each([["- [ ] a", "- [x] a"], ["- [x] a", "- [ ] a"], ["- a", "- [ ] a"], ["  a", "  - [ ] a"]])("toggles %s", (line, expected) => {
    const { from, to, insert } = checkboxChange(line);
    expect(line.slice(0, from) + insert + line.slice(to)).toBe(expected);
  });

  it.each([
    ["word", 2, 2, "**", "**word**"], ["**word**", 4, 4, "**", "word"], ["**word**", 4, 4, "*", "***word***"], ["a b", 0, 3, "==", "==a b=="],
  ] as const)("marks %s", (text, from, to, mark, expected) => {
    const change = wrapChange(Text.of([text]), from, to, mark);
    expect(text.slice(0, change.from) + change.insert + text.slice(change.to)).toBe(expected);
  });
});

describe("the / menu", () => {
  it("understands both languages without accents", () => {
    language.value = "en";
    const named = (typed: string): string[] => components().filter((component) => matches(component, typed)).map((component) => component.title);
    expect(named("zad")).toEqual(["Task"]);
    expect(named("dzis")).toEqual(["Due today"]);
    expect(named("tab")).toEqual(["Table"]);
    expect(components().filter((component) => isCalled(component, "h1")).map((component) => component.title)).toEqual(["Heading 1"]);
  });
});

describe("a text read again", () => {
  it.each([["abc", "abXc"], ["aaa", "aaaa"], ["", "x"], ["x", ""], ["one\ntwo", "one\nnew\ntwo"]])("%j to %j is one small change", (old, text) => {
    const change = difference(old, text)!;
    expect(old.slice(0, change.from) + change.insert + old.slice(change.to)).toBe(text);
    expect(change.insert.length).toBeLessThanOrEqual(Math.abs(text.length - old.length));
  });
  it("is nothing when they are equal", () => expect(difference("a", "a")).toBeUndefined());
});
