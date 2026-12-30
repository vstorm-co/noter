import { type Extension, Prec, StateEffect, StateField, type Transaction } from "@codemirror/state";
import { EditorView, keymap, showTooltip, type TooltipView } from "@codemirror/view";
import { tr } from "../i18n";
import { iconElement, type IconName } from "../ui/icons";
import { type Component, components, isCalled, matches } from "./components";
import { isFenced } from "./fences";
import { numberChanges, readItem } from "./lists";

/// The list under the caret: pieces of Markdown after `/`, and notes after `[[`. The text keeps the keyboard.

type Item = { title: string; detail: string; icon: IconName; component?: Component };
/** `from` is the place of the `/`, or of the first letter after `[[`. */
type Menu = { kind: "slash" | "link"; from: number; items: Item[]; selected: number };

const select = StateEffect.define<number>();
const close = StateEffect.define<null>();

export type MenuOptions = {
  /** Names of notes for what was typed. */
  notes: (typed: string) => string[];
  chooseFile: () => void;
};

const slashItems = (typed: string): Item[] =>
  components().filter((component) => matches(component, typed))
    .map((component) => ({ title: component.title, detail: `/${component.words[0]}`, icon: component.icon, component }));

function next(menu: Menu | null, transaction: Transaction, options: MenuOptions): Menu | null {
  for (const effect of transaction.effects) {
    if (effect.is(close)) return null;
    if (effect.is(select) && menu) return { ...menu, selected: effect.value };
  }
  if (!transaction.docChanged && !transaction.selection) return menu;
  const { state } = transaction;
  const caret = state.selection.main;
  if (!caret.empty) return null;
  const line = state.doc.lineAt(caret.head);
  const before = line.text.slice(0, caret.head - line.from);
  const typing = transaction.docChanged && (transaction.isUserEvent("input.type") || transaction.isUserEvent("delete.backward"));
  if (menu?.kind !== "link" && !typing && !menu) return null;

  const link = /\[\[([^[\]|#]*)$/.exec(before);
  if (link && (typing || menu?.kind === "link") && !isFenced(state, line.from)) {
    const items = options.notes(link[1]!).map((title): Item => ({ title, detail: "", icon: "note" }));
    const from = caret.head - link[1]!.length;
    return items.length > 0 ? keep(menu, { kind: "link", from, items, selected: 0 }) : null;
  }
  if (menu?.kind === "slash") {
    const from = transaction.changes.mapPos(menu.from, -1);
    if (caret.head <= from || from < line.from || state.sliceDoc(from, from + 1) !== "/") return null;
    const items = slashItems(state.sliceDoc(from + 1, caret.head));
    return items.length > 0 ? keep(menu, { kind: "slash", from, items, selected: 0 }) : null;
  }
  let typed = "";
  transaction.changes.iterChanges((_, __, ___, ____, inserted) => { typed += inserted.toString(); });
  if (typing && typed === "/" && /(^|[ \t])\/$/.test(before) && !isFenced(state, line.from)) {
    return { kind: "slash", from: caret.head - 1, items: slashItems(""), selected: 0 };
  }
  return null;
}

/** The same choices keep the chosen one. */
function keep(old: Menu | null, menu: Menu): Menu {
  const same = old?.items.length === menu.items.length && old.items.every((item, at) => item.title === menu.items[at]!.title);
  return same ? { ...menu, selected: old.selected } : menu;
}

export function insertMenu(options: MenuOptions): Extension {
  const field = StateField.define<Menu | null>({
    create: () => null,
    update: (menu, transaction) => next(menu, transaction, options),
    provide: (self) => showTooltip.from(self, (menu) => (menu ? { pos: menu.from, create, above: false } : null)),
  });

  const pick = (view: EditorView, at?: number): boolean => {
    const menu = view.state.field(field);
    const item = menu?.items[at ?? menu.selected];
    if (!menu || !item) return false;
    if (item.component) insertComponent(view, item.component, menu.from, options.chooseFile);
    else insertLink(view, item.title, menu.from);
    return true;
  };

  function create(view: EditorView): TooltipView {
    const dom = document.createElement("div");
    dom.className = "insert-menu floating";
    dom.setAttribute("role", "listbox");
    dom.setAttribute("aria-label", tr("Insert"));
    let shown: Item[] | undefined;
    const draw = (menu: Menu | null): void => {
      if (!menu) return;
      if (menu.items !== shown) {
        shown = menu.items;
        dom.replaceChildren(...menu.items.map((item, at) => {
          const row = document.createElement("div");
          row.className = "insert-row";
          row.setAttribute("role", "option");
          const [title, detail] = [document.createElement("span"), document.createElement("span")];
          [title.className, title.textContent, detail.className, detail.textContent] = ["title", item.title, "detail", item.detail];
          row.append(iconElement(item.icon, 16), title, detail);
          row.onmousedown = (event) => { event.preventDefault(); pick(view, at); };
          row.onmousemove = () => { if (view.state.field(field)?.selected !== at) view.dispatch({ effects: select.of(at) }); };
          return row;
        }));
      }
      for (const [at, row] of [...dom.children].entries()) row.setAttribute("aria-selected", String(at === menu.selected));
      dom.children[menu.selected]?.scrollIntoView({ block: "nearest" });
    };
    draw(view.state.field(field));
    return { dom, offset: { x: -12, y: 6 }, update: (update) => draw(update.state.field(field)) };
  }

  const move = (step: number) => (view: EditorView): boolean => {
    const menu = view.state.field(field);
    if (!menu) return false;
    const count = menu.items.length;
    view.dispatch({ effects: select.of((menu.selected + step + count) % count) });
    return true;
  };
  const leave = (view: EditorView): boolean => {
    if (!view.state.field(field)) return false;
    view.dispatch({ effects: close.of(null) });
    return true;
  };

  return [
    field,
    Prec.highest(keymap.of([
      { key: "ArrowDown", run: move(1) }, { key: "ArrowUp", run: move(-1) }, { key: "Escape", run: leave },
      { key: "Enter", run: (view) => pick(view) }, { key: "Tab", run: (view) => pick(view) },
    ])),
    // The whole word and a space insert it without looking at the menu.
    EditorView.inputHandler.of((view, _from, _to, text) => {
      const menu = view.state.field(field);
      if (text !== " " || menu?.kind !== "slash") return false;
      const typed = view.state.sliceDoc(menu.from + 1, view.state.selection.main.head);
      const exact = menu.items.find((item) => item.component && isCalled(item.component, typed))?.component;
      if (!exact) return false;
      insertComponent(view, exact, menu.from, options.chooseFile);
      return true;
    }),
    EditorView.domEventHandlers({ blur: (_, view) => { leave(view); } }),
  ];
}

function insertLink(view: EditorView, title: string, from: number): void {
  const head = view.state.selection.main.head;
  const closed = view.state.sliceDoc(head, head + 2) === "]]";
  view.dispatch({
    changes: { from, to: head, insert: closed ? title : `${title}]]` },
    selection: { anchor: from + title.length + 2 },
    effects: close.of(null), userEvent: "input.complete", scrollIntoView: true,
  });
}

/** `start` is the place of the `/`. */
export function insertComponent(view: EditorView, component: Component, start: number, chooseFile: () => void): void {
  const { state } = view;
  const end = state.selection.main.head;
  const line = state.doc.lineAt(start);
  const { insert } = component;
  switch (insert.kind) {
    case "line": {
      const known = signLength(line.text);
      const length = Math.min(known, start - line.from);
      const item = readItem(line.text);
      const lead = item && readItem(insert.prefix) ? line.text.slice(0, item.indent) : "";
      const text = lead + insert.prefix + line.text.slice(length, start - line.from);
      const change = { changes: { from: line.from, to: end, insert: text }, selection: { anchor: line.from + text.length } };
      const numbers = numberChanges(state.update(change).newDoc, line.number);
      view.dispatch(change, { changes: numbers, sequential: true, userEvent: "input.component", scrollIntoView: true, effects: close.of(null) });
      break;
    }
    case "block": {
      const before = start === line.from ? "" : "\n";
      const after = end < line.to && !insert.text.endsWith("\n") ? "\n" : "";
      const from = start + before.length;
      view.dispatch({
        changes: { from: start, to: end, insert: before + insert.text + after },
        selection: { anchor: from + insert.select[0], head: from + insert.select[1] },
        userEvent: "input.component", scrollIntoView: true, effects: close.of(null),
      });
      break;
    }
    case "text":
      // Counts as typing, so that "[[" opens the list of notes.
      view.dispatch({ changes: { from: start, to: end, insert: insert.text }, selection: { anchor: start + insert.text.length }, userEvent: "input.type", scrollIntoView: true });
      break;
    case "file":
      view.dispatch({ changes: { from: start, to: end }, userEvent: "input.component", effects: close.of(null) });
      chooseFile();
  }
}

/** The length of the sign that already opens a line. */
function signLength(text: string): number {
  return readItem(text)?.length ?? (/^(> |#{1,6} )/.exec(text)?.[0].length ?? 0);
}

