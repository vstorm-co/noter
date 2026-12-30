import { isolateHistory } from "@codemirror/commands";
import type { Extension } from "@codemirror/state";
import { EditorView, type ViewUpdate } from "@codemirror/view";
import type { TypedDate } from "../api/types";
import { isFenced } from "./fences";

/** Where the word with `@` ended that was just finished with a space, a new line or a sign. */
function finishedWord(update: ViewUpdate): { to: number; word: string } | undefined {
  if (!update.transactions.some((transaction) => transaction.isUserEvent("input.type"))) return undefined;
  let end = -1;
  update.changes.iterChanges((_, __, from, ___, inserted) => { if (end < 0 && /^[\s,.;:!?)]/.test(inserted.sliceString(0, 1, "\n"))) end = from; });
  if (end < 0) return undefined;
  const line = update.state.doc.lineAt(end);
  const word = /@\S+$/.exec(line.text.slice(0, end - line.from))?.[0];
  return word && !isFenced(update.state, line.from) ? { to: end, word } : undefined;
}

/// Turns `@tomorrow` into the date once the word has ended. Undo brings the word back and leaves what was typed after it.
export function typedDates(read: (line: string, column: number) => Promise<TypedDate | null>): Extension {
  // The core answers a moment later, and the text before the word may have become longer until then.
  const waiting = new Set<{ to: number; word: string }>();
  return EditorView.updateListener.of((update) => {
    if (!update.docChanged) return;
    for (const place of waiting) place.to = update.changes.mapPos(place.to, -1);
    const found = finishedWord(update);
    if (!found) return;
    const line = update.state.doc.lineAt(found.to);
    waiting.add(found);
    void read(line.text, found.to - line.from).then((date) => {
      waiting.delete(found);
      const { to, word } = found;
      // Without the word the writer has already changed their mind.
      if (!date || update.view.state.sliceDoc(to - word.length, to) !== word) return;
      update.view.dispatch({ changes: { from: to - date.length, to, insert: date.text }, annotations: isolateHistory.of("full"), userEvent: "input.date" });
    });
  });
}
