import type { ComponentChildren } from "preact";
import { useState } from "preact/hooks";
import { iso } from "../days";
import { type Text, tr } from "../i18n";
import { type AppModel, keys, type Place, samePlace } from "../model/app";
import { titleOf } from "../text";
import { Icon, type IconName } from "./icons";
import { type MenuItem, openMenu } from "./overlays";
import { Field, IconButton, names } from "./parts";

export const PARTS = { boards: ["Boards", "board"], folders: ["Folders", "folder"], tags: ["Tags", "tag"] } as const satisfies Record<string, readonly [Text, IconName]>;
export type Part = keyof typeof PARTS;

const without = (list: string[], item: string): string[] => list.filter((other) => other !== item);

export function Sidebar({ app }: { app: AppModel }) {
  const { folders, tags, tasks, trash, notes } = app.lists.value;
  const today = iso();
  const place = app.place.value;
  const row = (title: string, icon: IconName, to: Place, count = 0, depth = 0, menu?: MenuItem[]) => (
    <Row app={app} key={title + JSON.stringify(to)} title={title} icon={icon} to={to} count={count} depth={depth} selected={samePlace(place, to)} menu={menu} />
  );
  return (
    <nav class="sidebar" style={{ width: `${app.settings.value.sidebarWidth}px` }}>
      <div class="sidebar-panel">
        <div class="sidebar-top">
          <IconButton icon="sidebar" label={`${tr("Hide sidebar")} (${keys("Mod+\\")})`} onClick={() => app.set({ sidebarShown: false })} />
        </div>
        <div class="sidebar-scroll">
          {row(tr("Today"), "today", { kind: "today" }, tasks.filter((item) => (item.task.due ?? "") <= today).length)}
          {row(tr("All Notes"), "note", { kind: "all" }, app.notes.value.length, 0, templateMenu(app, ""))}
          <Section app={app} part="boards" add={[tr("New board"), tr("Board name"), (name) => void app.createBoard(name)]}>
            {app.boards.value.map((board) => row(board.title, "board", { kind: "board", path: board.path }, 0, 0, fileMenu(app, board.path)))}
          </Section>
          <Section app={app} part="folders" add={[tr("New folder"), tr("Folder name"), (name) => void app.createFolder(name)]}>
            {folders.filter((folder) => folder !== "attachments").map((folder) => row(
              titleOf(folder), "folder", { kind: "folder", folder },
              notes.filter((note) => !note.board && note.path.startsWith(`${folder}/`)).length, folder.split("/").length - 1, folderMenu(app, folder),
            ))}
          </Section>
          {tags.length > 0 && <Section app={app} part="tags">{tags.map(({ tag, notes: count }) => row(tag, "tag", { kind: "tag", tag }, count))}</Section>}
        </div>
        <div class="sidebar-bottom">
          {row(tr("Trash"), "trash", { kind: "trash" }, trash.length)}
          {row(tr("Settings"), "settings", { kind: "settings" })}
        </div>
      </div>
    </nav>
  );
}

function folderMenu(app: AppModel, folder: string): MenuItem[] {
  return [
    { title: tr("New Note"), run: () => { app.go({ kind: "folder", folder }); void app.create(); } },
    ...(folder === "templates" ? [] : templateMenu(app, folder)),
    "line",
    { title: tr("Show in folder"), run: () => void app.attempt(() => app.api.reveal(folder)) },
  ];
}

export function fileMenu(app: AppModel, path: string): MenuItem[] {
  return [
    { title: tr("Show in folder"), run: () => void app.attempt(() => app.api.reveal(path)) },
    "line",
    { title: tr("Move to Trash"), icon: "trash", run: () => void app.trash(path) },
  ];
}

/** Chooses what new notes in a folder start with. */
function templateMenu(app: AppModel, folder: string): MenuItem[] {
  const chosen = app.lists.value.folderTemplates.find((item) => item.folder === folder)?.template ?? null;
  return [{
    title: folder ? tr("Template for new notes") : tr("Template for all new notes"), icon: "template",
    items: [
      { title: tr("None"), checked: chosen === null, run: () => void app.setTemplate(folder, null) },
      ...app.lists.value.templates.map((template): MenuItem => ({
        title: template.title, checked: chosen === template.path, run: () => void app.setTemplate(folder, template.path),
      })),
      "line",
      { title: tr("New template…"), run: () => void app.createTemplate(folder) },
    ],
  }];
}

type RowProps = { app: AppModel; title: string; icon: IconName; to: Place; count: number; depth: number; selected: boolean; menu: MenuItem[] | undefined };

function Row({ app, title, icon, to, count, depth, selected, menu }: RowProps) {
  const [over, setOver] = useState(false);
  // A note dropped on a folder moves there.
  const drop = to.kind === "folder" ? {
    onDragOver: (event: DragEvent) => { if (event.dataTransfer?.types.includes(NOTE)) { event.preventDefault(); setOver(true); } },
    onDragLeave: () => setOver(false),
    onDrop: (event: DragEvent) => {
      setOver(false);
      const path = event.dataTransfer?.getData(NOTE);
      if (path) { event.preventDefault(); void app.move(path, to.folder); }
    },
  } : {};
  return (
    <button
      type="button" class={names("row", over && "over")} aria-current={selected ? "page" : undefined} style={{ paddingLeft: `${9 + depth * 14}px` }} {...drop}
      onClick={() => app.go(to)} onContextMenu={menu && ((event) => openMenu(event, menu))}
    >
      <Icon name={icon} size={16} /><span class="name">{title}</span>
      {app.settings.value.counts && count > 0 && <span class="count">{count}</span>}
    </button>
  );
}

/** What a dragged note is called on its way. */
export const NOTE = "application/x-noter-note";

type SectionProps = { app: AppModel; part: Part; add?: [label: string, prompt: string, run: (name: string) => void]; children: ComponentChildren };

function Section({ app, part, add, children }: SectionProps) {
  const [name, setName] = useState<string | null>(null);
  const { hiddenParts, foldedParts } = app.settings.value;
  if (hiddenParts.includes(part)) return null;
  const folded = foldedParts.includes(part);
  const title = tr(PARTS[part][0]);
  const fold = (next: boolean): void => app.set({ foldedParts: next ? [...without(foldedParts, part), part] : without(foldedParts, part) });
  const menu: MenuItem[] = [{ title: tr("Hide “{0}”", title), run: () => app.set({ hiddenParts: [...hiddenParts, part] }) }];
  return (
    <section>
      <div class="section-head" onContextMenu={(event) => openMenu(event, menu)}>
        <button type="button" class={names("fold", folded && "folded")} aria-expanded={!folded} onClick={() => fold(!folded)}>{title}<Icon name="down" size={12} /></button>
        {add && <IconButton small icon="add" label={add[0]} onClick={() => { fold(false); setName(""); }} />}
      </div>
      {!folded && children}
      {add && name !== null && (
        <Field
          class="new-name" focused value={name} placeholder={add[1]} aria-label={add[1]} onInput={setName}
          onEnter={() => { setName(null); add[2](name); }} onEscape={() => setName(null)} onBlur={() => setName(null)}
        />
      )}
    </section>
  );
}
