import type { IconName } from "../ui/icons";
import { iso } from "../days";
import { tr } from "../i18n";
import { plain } from "../text";

/// A piece of Markdown that can be picked after typing `/`.
export type Component = {
  title: string;
  icon: IconName;
  /** The first word is the one shown in the menu. They work in both languages. */
  words: string[];
  insert:
    /** Turns the current line into something else, keeping its text. */
    | { kind: "line"; prefix: string }
    /** Lines of their own; the part between `select` is there to type over. */
    | { kind: "block"; text: string; select: [number, number] }
    | { kind: "text"; text: string }
    | { kind: "file" };
};

export function components(): Component[] {
  const column = tr("Column");
  const due = (days: number): Component["insert"] => ({ kind: "text", text: `📅 ${iso(new Date(), days)} ` });
  const line = (prefix: string): Component["insert"] => ({ kind: "line", prefix });
  return [
    { title: tr("Task"), icon: "task", words: ["task", "zadanie", "todo", "checkbox"], insert: line("- [ ] ") },
    { title: tr("List"), icon: "list", words: ["list", "lista", "bullet", "punkt"], insert: line("- ") },
    { title: tr("Numbered list"), icon: "numbers", words: ["number", "numerowana", "1", "ol"], insert: line("1. ") },
    { title: tr("Heading 1"), icon: "heading1", words: ["h1", "nagłówek 1", "heading 1"], insert: line("# ") },
    { title: tr("Heading 2"), icon: "heading2", words: ["h2", "nagłówek 2", "heading 2"], insert: line("## ") },
    { title: tr("Heading 3"), icon: "heading3", words: ["h3", "nagłówek 3", "heading 3"], insert: line("### ") },
    { title: tr("Quote"), icon: "quote", words: ["quote", "cytat"], insert: line("> ") },
    { title: tr("Callout"), icon: "callout", words: ["note", "uwaga", "callout"], insert: line("> [!note] ") },
    { title: tr("Code"), icon: "code", words: ["code", "kod"], insert: { kind: "block", text: "```\n\n```", select: [4, 4] } },
    {
      title: tr("Table"), icon: "table", words: ["table", "tabela"],
      insert: { kind: "block", text: `| ${column} | ${column} |\n| --- | --- |\n|  |  |`, select: [2, 2 + column.length] },
    },
    { title: tr("Divider"), icon: "divider", words: ["line", "linia", "divider", "hr"], insert: { kind: "block", text: "***\n", select: [4, 4] } },
    { title: tr("Due today"), icon: "calendar", words: ["today", "dziś", "termin dziś"], insert: due(0) },
    { title: tr("Due tomorrow"), icon: "tomorrow", words: ["tomorrow", "jutro", "termin jutro"], insert: due(1) },
    { title: tr("Link to a note"), icon: "link", words: ["link", "notatka"], insert: { kind: "text", text: "[[" } },
    { title: tr("Picture or file"), icon: "picture", words: ["image", "zdjęcie", "obraz", "plik", "pdf", "file"], insert: { kind: "file" } },
  ];
}

export const matches = (component: Component, typed: string): boolean => component.words.some((word) => plain(word).startsWith(plain(typed)));
export const isCalled = (component: Component, typed: string): boolean => component.words.some((word) => plain(word) === plain(typed));
