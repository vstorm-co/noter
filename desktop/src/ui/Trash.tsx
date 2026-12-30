import { useEffect, useState } from "preact/hooks";
import { moment } from "../days";
import { tr } from "../i18n";
import type { AppModel } from "../model/app";
import { titleOf } from "../text";
import { ask } from "./overlays";
import { EmptyState, IconButton, MainButton } from "./parts";

export function Trash({ app }: { app: AppModel }) {
  const { trash } = app.lists.value;
  const [open, setOpen] = useState<string | null>(null);
  const [text, setText] = useState("");
  const item = trash.find((other) => other.id === open);
  useEffect(() => {
    setText("");
    if (!item) return;
    if (!item.original_path.toLowerCase().endsWith(".md")) { setText(tr("Only notes have a preview.")); return; }
    let current = true;
    void app.attempt(() => app.api.trashText(item.id)).then((found) => { if (current && found !== undefined) setText(found); });
    return () => { current = false; };
  }, [item?.id]);
  return (
    <main class="content"><div class="page"><div class="column trash">
      <h1>{tr("Trash")}</h1>
      {trash.length === 0 && <EmptyState icon="trash" title={tr("The Trash is empty")} detail={tr("Deleted notes wait here until you remove them for good.")} />}
      {trash.map(({ id, original_path, deleted_at_ms }) => (
        <div key={id} class="trash-item">
          <button type="button" class="what" aria-expanded={open === id} onClick={() => setOpen(open === id ? null : id)}>
            <strong>{titleOf(original_path)}</strong><small>{tr("Deleted {0}", moment(deleted_at_ms))}</small>
          </button>
          <MainButton quiet onClick={() => void app.putBack(id)}>{tr("Restore")}</MainButton>
          <IconButton icon="trash" label={tr("Delete Forever")} onClick={() => ask({
            title: tr("Delete forever?"), detail: tr("“{0}” will leave the Trash and cannot be restored.", titleOf(original_path)),
            action: tr("Delete Forever"), run: () => void app.deleteForever(id),
          })} />
          {open === id && text && <pre>{text.split("\n").slice(0, 30).join("\n")}</pre>}
        </div>
      ))}
    </div></div></main>
  );
}
