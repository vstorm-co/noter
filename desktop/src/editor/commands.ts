import type { ChangeSpec, EditorState, TransactionSpec } from "@codemirror/state";
import type { Command, EditorView, KeyBinding } from "@codemirror/view";
import { isFenced } from "./fences";
import { afterReturn, checkboxChange, type ListItem, numberChanges, readItem, shiftedIndent, wrapChange } from "./lists";

/** Makes a change and corrects the numbers of the list around the caret with it, so that one undo takes both back. */
function dispatchInList(view: EditorView, spec: TransactionSpec, userEvent: string, at?: (state: EditorState) => number): void {
  const { state } = view.state.update(spec);
  const line = at?.(state) ?? state.doc.lineAt(state.selection.main.head).number;
  view.dispatch(spec, { changes: numberChanges(state.doc, line), sequential: true, userEvent, scrollIntoView: true });
}

function caretItem(state: EditorState): { item: ListItem; from: number; number: number; column: number } | undefined {
  const caret = state.selection.main;
  const line = state.doc.lineAt(caret.head);
  const item = caret.empty && !isFenced(state, line.from) ? readItem(line.text) : undefined;
  return item && { item, from: line.from, number: line.number, column: caret.head - line.from };
}

/** Moves the item under the text of the item above it, or back to the level of its parent. */
function shift(view: EditorView, right: boolean): boolean {
  const { state } = view;
  const line = state.doc.lineAt(state.selection.main.head);
  const item = readItem(line.text);
  if (!item || (!right && item.indent === 0)) return false;
  const indent = shiftedIndent(state.doc, line.number, item, right);
  if (indent === item.indent) return right;
  dispatchInList(view, { changes: { from: line.from, to: line.from + item.indent, insert: " ".repeat(indent) } }, "input.indent");
  return true;
}

function removeSign(view: EditorView, item: ListItem, from: number, number: number): void {
  // The items below may now be a list of their own.
  dispatchInList(view, { changes: { from, to: from + item.length } }, "delete.backward", (state) => Math.min(number + 1, state.doc.lines));
}

const onReturn: Command = (view) => {
  const { state } = view;
  const caret = state.selection.main;
  const line = state.doc.lineAt(caret.from);
  const insert = (text: string): TransactionSpec => ({ changes: { from: caret.from, to: caret.to, insert: text }, selection: { anchor: caret.from + text.length } });
  const action = caret.empty ? afterReturn(line.text, caret.from - line.from, isFenced(state, line.from)) : ({ kind: "plain" } as const);
  switch (action.kind) {
    case "plain": view.dispatch(insert("\n"), { userEvent: "input.type", scrollIntoView: true }); break;
    case "insert": view.dispatch(insert(action.text), { userEvent: "input.type", scrollIntoView: true }); break;
    case "removeStart": view.dispatch({ changes: { from: line.from, to: line.from + action.length }, userEvent: "delete" }); break;
    case "leaveItem": if (!shift(view, false)) removeSign(view, action.item, line.from, line.number); break;
    case "newItem":
      if (action.isNumbered) dispatchInList(view, insert(`\n${action.text}`), "input.type");
      else view.dispatch(insert(`\n${action.text}`), { userEvent: "input.type", scrollIntoView: true });
  }
  return true;
};

/** A new line that still belongs to the item. */
const onShiftReturn: Command = (view) => {
  const { from, to } = view.state.selection.main;
  const item = readItem(view.state.doc.lineAt(from).text);
  const text = `\n${" ".repeat(item ? item.indent + item.bullet.length : 0)}`;
  view.dispatch({ changes: { from, to, insert: text }, selection: { anchor: from + text.length }, userEvent: "input.type", scrollIntoView: true });
  return true;
};

/** The sign of an item looks like one letter, so one key removes it. */
const onBackspace: Command = (view) => {
  const found = caretItem(view.state);
  if (!found || found.column !== found.item.length) return false;
  if (!shift(view, false)) removeSign(view, found.item, found.from, found.number);
  return true;
};

const onTab: Command = (view) => {
  if (readItem(view.state.doc.lineAt(view.state.selection.main.head).text)) return shift(view, true);
  view.dispatch(view.state.replaceSelection("\t"), { userEvent: "input.type", scrollIntoView: true });
  return true;
};

export const toggleCheckbox = (view: EditorView, at = view.state.selection.main.head): boolean => {
  const line = view.state.doc.lineAt(at);
  const change = checkboxChange(line.text);
  const spec: ChangeSpec = { from: line.from + change.from, to: line.from + change.to, insert: change.insert };
  // A caret at the start of the line stays before the text, not before the sign.
  const selection = view.state.selection.map(view.state.changes(spec), 1);
  view.dispatch({ changes: spec, selection, userEvent: "input.checkbox" });
  return true;
};

export const wrap = (mark: string): Command => (view) => {
  const { from, to } = view.state.selection.main;
  const change = wrapChange(view.state.doc, from, to, mark);
  view.dispatch({
    changes: { from: change.from, to: change.to, insert: change.insert },
    selection: { anchor: from + change.shift, head: to + change.shift }, userEvent: "input.format",
  });
  return true;
};

export const markdownKeys: KeyBinding[] = [
  { key: "Enter", run: onReturn, shift: onShiftReturn },
  { key: "Backspace", run: onBackspace },
  { key: "Tab", run: onTab, shift: (view) => { shift(view, false); return true; } },
  { key: "Mod-b", run: wrap("**") },
  { key: "Mod-i", run: wrap("*") },
  { key: "Mod-l", run: (view) => toggleCheckbox(view) },
];
