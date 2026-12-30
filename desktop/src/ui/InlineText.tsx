import type { ComponentChildren } from "preact";
import { type Line, readLine, type Span } from "../editor/line";
import { label as dayLabel } from "../days";
import type { LinkTarget } from "../model/app";
import { Icon } from "./icons";

const SIGNS = { open: "○ ", done: "✓ ", bullet: "• " };

/** Another way to write a date on a card, used by the Kanban plugin. */
const common = (text: string): string => text
  .replaceAll("<br>", "\n")
  .replace(/@\{(\d{4}-\d{2}-\d{2})\}(?: ?@@\{(\d{1,2}:\d{2})\})?/g, (_, day: string, time?: string) => `📅 ${day}${time ? ` 🕒 ${time}` : ""}`);

/// Text of a card as a reader sees it: links work, dates are short, signs are hidden. It reads lines like the editor does.
/// The name of a card is one line of plain words, so a sign at its start stays as it is.
export function InlineText({ text, isName = false, onOpen }: { text: string; isName?: boolean; onOpen: (target: LinkTarget) => void }) {
  const lines = common(text).split("\n");
  return <>{lines.map((line, at) => <span key={at}>{at > 0 && <br />}{shown(line, readLine(line, { fenced: false, above: "", below: "" }), isName && at === 0, onOpen)}</span>)}</>;
}

function shown(text: string, line: Line, isName: boolean, onOpen: (target: LinkTarget) => void): ComponentChildren[] {
  // Without them nothing would be left to read of a line like "***".
  if (line.classes.includes("md-rule") || line.classes.includes("md-code")) return [text];
  const spans = isName ? line.spans.filter((span) => span.kind !== "widget" && !(span.kind === "marker" && span.from === 0 && line.classes.length > 0)) : line.spans;
  const cuts = [...new Set([0, text.length, ...spans.flatMap((span) => [span.from, span.to])])].sort((a, b) => a - b);
  const parts: ComponentChildren[] = [];
  for (const [at, from] of cuts.slice(0, -1).entries()) {
    const to = cuts[at + 1]!;
    const over = spans.filter((span) => span.from <= from && span.to >= to);
    if (over.some((span) => span.kind === "marker")) continue;
    parts.push(part(text.slice(from, to), from, over, onOpen));
  }
  return parts;
}

function part(text: string, from: number, over: Span[], onOpen: (target: LinkTarget) => void): ComponentChildren {
  for (const span of over) {
    if (span.kind === "widget") return span.from === from ? SIGNS[span.widget] : null;
    if (span.kind === "label") {
      if (span.from !== from) return null;
      const { label } = span;
      if (!("day" in label)) return text;
      return <span class="md-label"><Icon name="calendar" size={12} />{dayLabel(label.day, label.time)}</span>;
    }
  }
  const classes = over.flatMap((span) => (span.kind === "class" ? [span.name] : [])).join(" ");
  const link = over.find((span) => span.kind === "link");
  if (link) return <a class={`md-link ${classes}`} href="#" onClick={(event) => { event.preventDefault(); event.stopPropagation(); onOpen(link.target); }}>{text}</a>;
  return classes ? <span class={classes}>{text}</span> : text;
}
