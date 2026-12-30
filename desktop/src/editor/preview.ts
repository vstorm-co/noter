import { type EditorState, type Extension, type Range, StateEffect } from "@codemirror/state";
import { Decoration, type DecorationSet, EditorView, ViewPlugin, type ViewUpdate, WidgetType } from "@codemirror/view";
import { label as dayLabel } from "../days";
import { language, tr } from "../i18n";
import type { LinkTarget } from "../model/app";
import type { Pictures } from "../model/pictures";
import { priorityName } from "../model/properties";
import { iconElement, type IconName } from "../ui/icons";
import { isFenced } from "./fences";
import { type Label, type Line, readLine, type Span } from "./line";

/// Draws Markdown as it will look. Only lines on screen are read, and the text itself never changes.

/** Asks for the lines on screen to be drawn again, for example when a picture arrived. */
export const redraw = StateEffect.define<null>();

class BoxWidget extends WidgetType {
  constructor(readonly state: "open" | "done" | "bullet") { super(); }
  override eq(other: BoxWidget): boolean { return other.state === this.state; }
  override toDOM(): HTMLElement {
    const place = document.createElement("span");
    place.className = `md-widget md-${this.state}`;
    if (this.state === "bullet") return place;
    const box = document.createElement("span");
    box.className = "tick";
    box.setAttribute("role", "checkbox");
    box.setAttribute("aria-checked", String(this.state === "done"));
    box.setAttribute("aria-label", this.state === "done" ? tr("Completed") : tr("Open task"));
    if (this.state === "done") box.append(iconElement("done", 11));
    place.append(box);
    return place;
  }
  override ignoreEvent(): boolean { return false; }
}

function describe(label: Label): { icon: IconName; text: string } {
  switch (label.icon) {
    case "priority": return { icon: "priority", text: priorityName(label.level) };
    case "clock":
    case "repeat":
    case "duration": return { icon: label.icon, text: label.text };
    default: return { icon: label.icon, text: dayLabel(label.day, label.time) };
  }
}

class LabelWidget extends WidgetType {
  readonly icon: IconName;
  readonly text: string;
  constructor(readonly label: Label) {
    super();
    ({ icon: this.icon, text: this.text } = describe(label));
  }
  override eq(other: LabelWidget): boolean {
    return other.icon === this.icon && other.text === this.text && other.label.quiet === this.label.quiet;
  }
  override toDOM(): HTMLElement {
    const place = document.createElement("span");
    place.className = this.label.quiet ? "md-label quiet" : "md-label";
    place.append(iconElement(this.icon, 13, this.label.icon === "priority" && !this.label.quiet), this.text);
    return place;
  }
  override ignoreEvent(): boolean { return false; }
}

class PictureWidget extends WidgetType {
  constructor(readonly target: LinkTarget, readonly from: string, readonly round: number, readonly pictures: Pictures) { super(); }
  override eq(other: PictureWidget): boolean {
    return other.target.name === this.target.name && other.target.wiki === this.target.wiki && other.from === this.from && other.round === this.round;
  }
  override toDOM(view: EditorView): HTMLElement {
    const place = document.createElement("span");
    place.className = "md-picture";
    place.dataset["link"] = JSON.stringify(this.target);
    void this.pictures.find(this.from, this.target.name, this.target.wiki).then((address) => {
      if (!address) return;
      const picture = document.createElement("img");
      picture.alt = this.target.name;
      picture.onload = () => view.requestMeasure();
      // A file with a wrong name can hold anything.
      picture.onerror = () => picture.remove();
      picture.src = address;
      place.append(picture);
    });
    return place;
  }
  override ignoreEvent(): boolean { return false; }
}

const marks = new Map<string, Decoration>();
function mark(name: string): Decoration {
  let found = marks.get(name);
  if (!found) marks.set(name, (found = Decoration.mark({ class: name })));
  return found;
}
const lines = new Map<string, Decoration>();
function lineLook(classes: string[]): Decoration {
  const name = classes.join(" ");
  let found = lines.get(name);
  if (!found) lines.set(name, (found = Decoration.line({ class: name })));
  return found;
}
const hidden = Decoration.replace({});
const sign = Decoration.mark({ class: "md-sign" });
const boxes = {
  open: Decoration.replace({ widget: new BoxWidget("open") }),
  done: Decoration.replace({ widget: new BoxWidget("done") }),
  bullet: Decoration.replace({ widget: new BoxWidget("bullet") }),
};

/** Reading a line again is slower than remembering it, and most lines stay the same while one is written. */
const known = new Map<string, Line>();
const REMEMBERED = 3000;
/** Patterns are for lines a person writes. A longer one, such as a picture in base64, is shown as plain text. */
const LONGEST = 20_000;

function lineAt(state: EditorState, number: number): Line {
  const { doc } = state;
  const { text, from } = doc.line(number);
  if (text.length > LONGEST) return { classes: [], spans: [] };
  const fenced = isFenced(state, from);
  const above = number > 1 ? doc.line(number - 1).text : "";
  const below = number < doc.lines ? doc.line(number + 1).text : undefined;
  const around = `${fenced ? 1 : 0}${above.startsWith(">") ? 1 : 0}${below === undefined ? 0 : below.startsWith(">") ? 1 : below.trim() === "" ? 2 : 3}`;
  const key = around + text;
  let line = known.get(key);
  if (!line) {
    if (known.size >= REMEMBERED) known.clear();
    known.set(key, (line = readLine(text, { fenced, above, below })));
  }
  return line;
}

export function preview(options: { pictures: Pictures; path: () => string }): Extension {
  /** The line that shows its signs, or 0 while the keyboard is elsewhere. */
  const activeLine = (view: EditorView): number => (view.hasFocus ? view.state.doc.lineAt(view.state.selection.main.head).number : 0);

  function build(view: EditorView, active: number): DecorationSet {
    const { state } = view;
    const found: Range<Decoration>[] = [];
    const head = state.selection.main.head;
    let last = 0;
    for (const visible of view.visibleRanges) {
      const end = state.doc.lineAt(visible.to).number;
      for (let number = Math.max(state.doc.lineAt(visible.from).number, last + 1); number <= end; number++) {
        last = number;
        const { from, to } = state.doc.line(number);
        const line = lineAt(state, number);
        const classes = number === active ? [...line.classes, "md-active"] : line.classes;
        if (classes.length > 0) found.push(lineLook(classes).range(from));
        for (const span of line.spans) add(span, from, to, number === active, head, found);
      }
    }
    return Decoration.set(found, true);
  }

  function add(span: Span, start: number, lineEnd: number, active: boolean, head: number, found: Range<Decoration>[]): void {
    const [from, to] = [start + span.from, start + span.to];
    switch (span.kind) {
      case "class": found.push(mark(span.name).range(from, to)); break;
      case "marker": found.push((active ? sign : hidden).range(from, to)); break;
      case "widget":
        if (active && head > from && head < to) found.push(sign.range(from, to));
        else found.push(boxes[span.widget].range(from, to));
        break;
      case "label":
        if (active) found.push(mark(span.label.quiet ? "md-field quiet" : "md-field").range(from, to));
        else found.push(Decoration.replace({ widget: new LabelWidget(span.label) }).range(from, to));
        break;
      case "link":
        found.push(Decoration.mark({ class: "md-link", attributes: { "data-link": JSON.stringify(span.target) } }).range(from, to));
        break;
      case "picture": {
        const widget = new PictureWidget(span.target, options.path(), options.pictures.round.peek(), options.pictures);
        found.push(Decoration.widget({ widget, side: 1 }).range(lineEnd));
      }
    }
  }

  return ViewPlugin.fromClass(
    class {
      decorations: DecorationSet;
      active: number;
      inside: boolean;
      readonly stop: (() => void)[];

      constructor(readonly view: EditorView) {
        this.active = activeLine(view);
        this.inside = false;
        this.decorations = build(view, this.active);
        const again = (): void => { queueMicrotask(() => view.dispatch({ effects: redraw.of(null) })); };
        let first = true;
        // Labels are words, so they follow the language.
        this.stop = [options.pictures.round, language].map((signal) => (signal as typeof options.pictures.round).subscribe(() => { if (!first) again(); }));
        first = false;
      }

      update(update: ViewUpdate): void {
        const active = activeLine(update.view);
        const asked = update.transactions.some((transaction) => transaction.effects.some((effect) => effect.is(redraw)));
        const moved = update.selectionSet && active > 0;
        if (!update.docChanged && !update.viewportChanged && active === this.active && !moved && !asked) return;
        this.active = active;
        this.decorations = build(update.view, active);
      }

      destroy(): void { for (const stop of this.stop) stop(); }
    },
    { decorations: (plugin) => plugin.decorations },
  );
}
