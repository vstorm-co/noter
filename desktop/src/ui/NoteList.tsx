import { useEffect, useRef, useState } from "preact/hooks";
import type { NoteSummary } from "../api/types";
import { changed } from "../days";
import { tr } from "../i18n";
import { type AppModel, keys } from "../model/app";
import { titleOf } from "../text";
import { Icon } from "./icons";
import { type MenuItem, openMenu } from "./overlays";
import { EmptyState, IconButton } from "./parts";
import { fileMenu, NOTE } from "./Sidebar";

const ROW = 63;
/** Rows drawn above and below what is visible, so that fast scrolling shows no gaps. */
const SPARE = 6;

/** Only rows near the visible part are on the page, because a folder can hold thousands of notes. */
export function NoteList({ app }: { app: AppModel }) {
  const notes = app.shown.value;
  const place = app.place.value;
  const scroller = useRef<HTMLDivElement>(null);
  const [view, setView] = useState({ top: 0, height: 800 });
  const measure = (): void => { if (scroller.current) setView({ top: scroller.current.scrollTop, height: scroller.current.clientHeight }); };
  useEffect(() => {
    const observer = new ResizeObserver(measure);
    if (scroller.current) observer.observe(scroller.current);
    return () => observer.disconnect();
  }, [notes.length === 0]);
  useEffect(() => { if (scroller.current) scroller.current.scrollTop = 0; }, [JSON.stringify(place)]);

  const title = place.kind === "folder" ? titleOf(place.folder) : place.kind === "tag" ? `#${place.tag}` : tr("All Notes");
  const first = Math.max(Math.floor(view.top / ROW) - SPARE, 0);
  const shown = notes.slice(first, Math.ceil((view.top + view.height) / ROW) + SPARE);
  const open = app.note.value?.path.value;

  const press = (event: KeyboardEvent): void => {
    const step = event.key === "ArrowDown" ? 1 : event.key === "ArrowUp" ? -1 : 0;
    const at = notes.findIndex((note) => note.path === open);
    const next = step === 0 ? undefined : notes[at + step];
    if (!next || !scroller.current) return;
    event.preventDefault();
    const top = (at + step) * ROW;
    const list = scroller.current;
    if (top < list.scrollTop) list.scrollTop = top;
    else if (top + ROW > list.scrollTop + list.clientHeight) list.scrollTop = top + ROW - list.clientHeight;
    void app.show(next.path).then(() => list.querySelector<HTMLElement>("[aria-current]")?.focus());
  };

  return (
    <section class="note-list" style={{ width: `${app.settings.value.listWidth}px` }} aria-label={title}>
      <header>
        <h2>{title}</h2>
        <IconButton icon="search" label={`${tr("Search")} (${keys("Mod+K")})`} onClick={() => { app.palette.value = true; }} />
        <IconButton icon="add" label={`${tr("New note")} (${keys("Mod+N")})`} onClick={() => void app.create()} />
      </header>
      {notes.length === 0
        ? <EmptyState icon="note" title={tr("No notes here yet.")} action={{ name: tr("New Note"), run: () => void app.create() }} />
        : (
          <div class="scroll" ref={scroller} onScroll={measure} onKeyDown={press}>
            <div style={{ height: `${notes.length * ROW}px`, position: "relative" }}>
              <div style={{ transform: `translateY(${first * ROW}px)` }}>
                {shown.map((note) => <Row key={note.path} app={app} note={note} selected={note.path === open} />)}
              </div>
            </div>
          </div>
        )}
    </section>
  );
}

function Row({ app, note, selected }: { app: AppModel; note: NoteSummary; selected: boolean }) {
  return (
    <button
      type="button" class="note-row" disabled={!note.readable} aria-current={selected || undefined} draggable
      onDragStart={(event) => { event.dataTransfer?.setData(NOTE, note.path); }}
      onClick={() => void app.show(note.path)} onContextMenu={(event) => openMenu(event, noteMenu(app, note))}
    >
      <strong>{note.title}{note.pinned && <span class="pinned" role="img" aria-label={tr("Pinned")}><Icon name="pin" size={11} filled /></span>}</strong>
      <span><time>{changed(note.modifiedMs)}</time>{note.readable ? note.preview : tr("Cannot be opened as text")}</span>
    </button>
  );
}

function noteMenu(app: AppModel, note: NoteSummary): MenuItem[] {
  return [
    { title: note.pinned ? tr("Unpin") : tr("Pin to top"), icon: "pin", run: () => void app.pin(note) },
    {
      title: tr("Move to"), icon: "folder", items: [
        { title: tr("Main folder"), run: () => void app.move(note.path, "") },
        ...app.lists.value.folders.map((folder): MenuItem => ({ title: folder, run: () => void app.move(note.path, folder) })),
      ],
    },
    ...fileMenu(app, note.path),
  ];
}
