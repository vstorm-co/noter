import { useEffect, useState } from "preact/hooks";
import type { DiffLine, Version, VersionReason } from "../api/types";
import { moment } from "../days";
import { type Text, tr } from "../i18n";
import type { AppModel } from "../model/app";
import type { OpenNote } from "../model/note";
import { IconButton, MainButton, names } from "./parts";

const REASONS: Record<VersionReason, Text> = {
  edit: "edit", outsideChange: "change from outside the app", beforeMerge: "before a merge", beforeRestore: "before a restore", unsaved: "not saved because of a conflict",
};

export function History({ app, note }: { app: AppModel; note: OpenNote }) {
  const [versions, setVersions] = useState<Version[] | null>(null);
  const [chosen, setChosen] = useState<number | null>(null);
  const [lines, setLines] = useState<DiffLine[]>([]);
  const path = note.path.value;
  const lists = app.lists.value;
  const selected = versions?.find((version) => version.id === chosen) ?? versions?.[0];

  useEffect(() => {
    let current = true;
    void app.attempt(() => app.api.versions(path)).then((found) => { if (current && found) setVersions(found); });
    return () => { current = false; };
  }, [path, lists]);
  useEffect(() => {
    if (!selected) return;
    let current = true;
    void app.attempt(() => app.api.versionDiff(path, selected.id)).then((found) => { if (current && found) setLines(found); });
    return () => { current = false; };
  }, [path, lists, selected?.id]);

  return (
    <aside class="panel" style={{ width: `${app.settings.value.panelWidth}px` }} aria-label={tr("Version history")}>
      <header><h2>{tr("Version history")}</h2><IconButton icon="close" label={tr("Close panel")} onClick={() => { app.history.value = false; }} /></header>
      {versions?.length === 0 && <p class="quiet">{tr("Earlier versions appear after the first change to this note.")}</p>}
      {selected && (
        <>
          <div class="versions">
            {versions?.map((version) => (
              <button type="button" key={version.id} aria-current={version === selected || undefined} onClick={() => setChosen(version.id)}>
                <span>{moment(version.savedAtMs)}</span><small>{tr(REASONS[version.reason])}</small>
              </button>
            ))}
          </div>
          <div class="compare">
            <span>{tr("What changed since this version")}</span>
            <MainButton disabled={lines.every((line) => line.kind === "same")} onClick={() => void app.restoreVersion(note, selected.id)}>{tr("Restore")}</MainButton>
          </div>
          <Difference lines={lines} />
        </>
      )}
    </aside>
  );
}

/** Long unchanged parts are folded: only two lines around each change stay. */
export function folded(lines: DiffLine[]): (DiffLine | number)[] {
  const near = new Set<number>();
  for (const [at, line] of lines.entries()) if (line.kind !== "same") for (let i = at - 2; i <= at + 2; i++) near.add(i);
  const rows: (DiffLine | number)[] = [];
  let skipped = 0;
  for (const [at, line] of lines.entries()) {
    if (!near.has(at)) { skipped++; continue; }
    if (skipped > 0) rows.push(skipped);
    skipped = 0;
    rows.push(line);
  }
  return skipped > 0 && rows.length > 0 ? [...rows, skipped] : rows;
}

function Difference({ lines }: { lines: DiffLine[] }) {
  const signs = { added: ["+", "Added"], removed: ["−", "Removed"], same: ["", "Unchanged"] } as const;
  return (
    <div class="difference">
      {folded(lines).map((row, at) => typeof row === "number" ? <small key={at}>{tr("Unchanged lines: {0}", row)}</small> : (
        <div key={at} class={names("diff-line", row.kind)}><span aria-label={tr(signs[row.kind][1])}>{signs[row.kind][0]}</span><span>{row.text || "\u00a0"}</span></div>
      ))}
    </div>
  );
}
