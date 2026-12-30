import { defaultKeymap, history, historyKeymap } from "@codemirror/commands";
import { openSearchPanel, search, searchKeymap } from "@codemirror/search";
import { Annotation, EditorState, Text, Transaction } from "@codemirror/state";
import { EditorView, keymap, tooltips } from "@codemirror/view";
import { effect } from "@preact/signals";
import { language, tr } from "../i18n";
import type { AppModel, EditorHandle, LinkTarget } from "../model/app";
import type { OpenNote } from "../model/note";
import { contains } from "../text";
import { markdownKeys, toggleCheckbox, wrap } from "./commands";
import { typedDates } from "./dates";
import { fences } from "./fences";
import { insertMenu } from "./menu";
import { preview } from "./preview";

/** The change came from the file and not from typing. */
const fromFile = Annotation.define<true>();

/// Joins the open note with an editor. The text goes to the note as the editor keeps it; it becomes one string only for a save.
export function openEditor(parent: HTMLElement, app: AppModel, note: OpenNote, nonce: string): { handle: EditorHandle; view: EditorView; close: () => void } {
  const body = note.body.toString();
  // A file written on Windows keeps its line ends. With both kinds in it, the extra sign stays in the text as it is.
  const lineEnd = /\r\n/.test(body) && !/(^|[^\r])\n/.test(body) ? "\r\n" : "\n";
  const read = (text: string): Text => Text.of(text.split(lineEnd));
  const written = (doc: Text) => ({ toString: () => doc.sliceString(0, doc.length, lineEnd) });

  const view: EditorView = new EditorView({
    parent,
    state: EditorState.create({
      doc: read(body),
      extensions: [
        EditorView.cspNonce.of(nonce),
        EditorView.lineWrapping,
        EditorView.contentAttributes.of({ "aria-label": tr("Note text"), spellcheck: "true" }),
        history(),
        fences,
        insertMenu({
          notes: (typed) => app.lists.value.notes.map((other) => other.title).filter((title) => contains(title, typed)).slice(0, 12),
          chooseFile: () => chooseFiles(app),
        }),
        typedDates((line, column) => app.typedDate(line, column)),
        preview({ pictures: app.pictures, path: () => note.path.value }),
        search({ top: true }),
        EditorState.phrases.of(language.value === "pl" ? phrases() : {}),
        tooltips({ parent: document.body }),
        keymap.of([...markdownKeys, ...searchKeymap, ...historyKeymap, ...defaultKeymap]),
        EditorView.updateListener.of((update) => {
          if (!update.docChanged || update.transactions.every((transaction) => transaction.annotation(fromFile))) return;
          note.type(written(update.state.doc));
          app.scheduleSave();
        }),
        EditorView.domEventHandlers({
          mousedown: (event, target) => press(event, target, app, note),
          paste: (event) => {
            const data = event.clipboardData;
            if (!data || data.files.length === 0 || data.types.includes("text/plain")) return false;
            void app.attach([...data.files].map(named));
            return true;
          },
          drop: (event, target) => {
            const files = [...(event.dataTransfer?.files ?? [])];
            if (files.length === 0) return false;
            const at = target.posAtCoords({ x: event.clientX, y: event.clientY });
            if (at !== null) target.dispatch({ selection: { anchor: at } });
            void app.attach(files);
            return true;
          },
        }),
      ],
    }),
  });

  let loads = note.loads.peek();
  const stop = effect(() => {
    if (note.loads.value === loads) return;
    loads = note.loads.value;
    const text = note.body.toString().split(lineEnd).join("\n");
    const change = difference(view.state.sliceDoc(), text);
    if (change) view.dispatch({ changes: change, annotations: [fromFile.of(true), Transaction.addToHistory.of(false)] });
  });

  const handle: EditorHandle = {
    focus: () => view.focus(),
    insert: (text) => { view.dispatch(view.state.replaceSelection(text), { scrollIntoView: true, userEvent: "input.paste" }); view.focus(); },
    toggleCheckbox: () => { toggleCheckbox(view); view.focus(); },
    wrap: (mark) => { wrap(mark)(view); view.focus(); },
    find: () => { openSearchPanel(view); },
    revealLine: (number) => {
      const line = view.state.doc.line(Math.min(Math.max(number + 1, 1), view.state.doc.lines));
      view.dispatch({ selection: { anchor: line.to }, effects: EditorView.scrollIntoView(line.from, { y: "center" }) });
      view.focus();
    },
  };
  return { handle, view, close: () => { stop(); view.destroy(); } };
}

/** The smallest single change between two texts, so that the caret and the rest of the note stay where they are. */
export function difference(old: string, text: string): { from: number; to: number; insert: string } | undefined {
  if (old === text) return undefined;
  const shorter = Math.min(old.length, text.length);
  let start = 0;
  while (start < shorter && old.charCodeAt(start) === text.charCodeAt(start)) start++;
  let end = 0;
  while (end < shorter - start && old.charCodeAt(old.length - 1 - end) === text.charCodeAt(text.length - 1 - end)) end++;
  return { from: start, to: old.length - end, insert: text.slice(start, text.length - end) };
}

/** Boxes and links work with one click. In the line being written a link needs the command key, because a click places the caret. */
function press(event: MouseEvent, view: EditorView, app: AppModel, note: OpenNote): boolean {
  if (event.button !== 0 || event.detail !== 1 || !(event.target instanceof Element)) return false;
  const box = event.target.closest(".md-open, .md-done");
  if (box) {
    toggleCheckbox(view, view.posAtDOM(box));
    event.preventDefault();
    return true;
  }
  const link = event.target.closest<HTMLElement>("[data-link]");
  if (!link) return false;
  const active = view.hasFocus && link.closest(".md-active") !== null;
  if (active && !event.ctrlKey && !event.metaKey) return false;
  event.preventDefault();
  void app.open(JSON.parse(link.dataset["link"]!) as LinkTarget, note.path.value);
  return true;
}

function chooseFiles(app: AppModel): void {
  const input = document.createElement("input");
  [input.type, input.multiple] = ["file", true];
  input.onchange = () => void app.attach([...(input.files ?? [])]);
  input.click();
}

/** A picture from the clipboard has no name of its own. */
function named(file: File): File {
  if (!/^image\.\w+$/.test(file.name)) return file;
  const now = new Date();
  const two = (value: number): string => String(value).padStart(2, "0");
  const day = `${now.getFullYear()}-${two(now.getMonth() + 1)}-${two(now.getDate())}`;
  const name = tr("Image {0}.png", `${day} ${two(now.getHours())}.${two(now.getMinutes())}.${two(now.getSeconds())}`);
  return new File([file], name.replace(/png$/, file.name.split(".").at(-1)!), { type: file.type });
}

/** The words of the search panel, which CodeMirror writes in English. */
const phrases = (): Record<string, string> => ({
  Find: tr("Find"), Replace: tr("Replace"), next: tr("next"), previous: tr("previous"), all: tr("all"), "match case": tr("match case"),
  regexp: tr("pattern"), "by word": tr("whole words"), replace: tr("replace"), "replace all": tr("replace all"), close: tr("close"),
});
