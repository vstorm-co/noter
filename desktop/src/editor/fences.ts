import { type EditorState, StateField, type Text } from "@codemirror/state";
import { isFence } from "./line";

function scan(doc: Text, from: number, to: number): number[] {
  const found: number[] = [];
  for (let line = doc.lineAt(from); ; line = doc.line(line.number + 1)) {
    if (isFence(line.text)) found.push(line.from);
    if (line.to >= to) return found;
  }
}

/// Where the lines are that open or close a block of code. Kept between edits, so that a key press reads only the lines
/// it changed and not the note from its start.
export const fences = StateField.define<readonly number[]>({
  create: (state) => scan(state.doc, 0, state.doc.length),
  update(old, transaction) {
    if (!transaction.docChanged) return old;
    const before = transaction.startState.doc;
    const after = transaction.newDoc;
    const gone: [number, number][] = [];
    const added = new Set<number>();
    transaction.changes.iterChangedRanges((fromA, toA, fromB, toB) => {
      gone.push([before.lineAt(fromA).from, before.lineAt(toA).to]);
      for (const at of scan(after, fromB, toB)) added.add(at);
    });
    const kept = old.filter((at) => !gone.some(([from, to]) => at >= from && at <= to)).map((at) => transaction.changes.mapPos(at));
    if (added.size === 0) return kept;
    for (const at of kept) added.add(at);
    return [...added].sort((a, b) => a - b);
  },
});

/** Whether a line that starts here is inside a block of code. The line that closes the block counts as inside. */
export function isFenced(state: EditorState, lineStart: number): boolean {
  const all = state.field(fences);
  let [low, high] = [0, all.length];
  while (low < high) {
    const middle = (low + high) >> 1;
    if (all[middle]! < lineStart) low = middle + 1;
    else high = middle;
  }
  return low % 2 === 1;
}
