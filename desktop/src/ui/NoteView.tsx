import { useLayoutEffect, useRef, useState } from "preact/hooks";
import { openEditor } from "../editor";
import { tr } from "../i18n";
import { type AppModel, keys } from "../model/app";
import type { OpenNote } from "../model/note";
import { Conflict } from "./Conflict";
import { openMenu } from "./overlays";
import { EmptyState, Group, GrowingField, IconButton } from "./parts";
import { Properties } from "./Properties";
import { fileMenu } from "./Sidebar";

export function NoteView({ app, nonce }: { app: AppModel; nonce: string }) {
  const note = app.note.value;
  if (!note) {
    return (
      <main class="content">
        <EmptyState icon="write" title={tr("Choose a note or create a new one.")} action={{ name: tr("New Note"), run: () => void app.create() }} />
      </main>
    );
  }
  return (
    <main class="content">
      {note.conflict.value
        ? <Conflict app={app} note={note} title="This note was changed in two places" />
        : <Paper key={note} app={app} note={note} nonce={nonce} />}
      <Toolbar app={app} note={note} />
    </main>
  );
}

function Paper({ app, note, nonce }: { app: AppModel; note: OpenNote; nonce: string }) {
  const place = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    if (!place.current) return;
    const editor = openEditor(place.current, app, note, nonce);
    app.editor = editor.handle;
    return () => {
      if (app.editor === editor.handle) app.editor = null;
      editor.close();
    };
  }, []);
  return (
    <div class="page paper">
      <div class="column">
        <Title app={app} note={note} />
        <Properties app={app} note={note} />
        <div ref={place} class="editor" />
        <Backlinks app={app} note={note} />
        <Length note={note} />
      </div>
      {/* A click below the text goes on writing it. */}
      <div class="below" onMouseDown={(event) => { event.preventDefault(); app.editor?.focus(); }} />
    </div>
  );
}

function Title({ app, note }: { app: AppModel; note: OpenNote }) {
  const [title, setTitle] = useState(note.title);
  const path = note.path.value;
  // Before the note is drawn: later it would replace a name that is already being written.
  useLayoutEffect(() => setTitle(note.title), [path]);
  const commit = (): void => {
    const name = title.trim();
    if (!name || name === note.title) setTitle(note.title);
    // After a refused name the old one comes back.
    else void app.rename(note, name).then(() => setTitle(note.title));
  };
  return (
    <GrowingField
      className="title" value={title} label={tr("Title")} onInput={(text) => setTitle(text.replaceAll("\n", " "))} onBlur={commit}
      onKeyDown={(event) => {
        if (event.key === "Enter") { event.preventDefault(); app.editor?.focus(); }
        if (event.key === "Escape") { event.preventDefault(); setTitle(note.title); }
      }}
    />
  );
}

/** How long the note is, from when it was last read or written. */
function Length({ note }: { note: OpenNote }) {
  const info = note.info.value;
  return info && info.words > 0 ? <p class="length">{tr("Words: {0} · Reading: {1} min", info.words, info.minutes)}</p> : null;
}

function Backlinks({ app, note }: { app: AppModel; note: OpenNote }) {
  const links = note.info.value?.backlinks ?? [];
  if (links.length === 0) return null;
  return (
    <section class="backlinks">
      <h3>{tr("Linked from")}</h3>
      {links.map((link, at) => (
        <button type="button" key={at} onClick={() => void app.show(link.path)}><strong>{link.title}</strong><span>{link.sentence}</span></button>
      ))}
    </section>
  );
}

function Toolbar({ app, note }: { app: AppModel; note: OpenNote }) {
  const path = note.path.value;
  return (
    <div class="toolbar">
      {app.noteBeside.value && (
        <Group>
          <IconButton icon="close" label={tr("Close note")} onClick={() => { app.noteBeside.value = false; }} />
          <IconButton icon="expand" label={tr("Show on its own")} onClick={() => app.go({ kind: "all" })} />
        </Group>
      )}
      <span class="space" />
      <Group>
        <IconButton icon="checklist" label={`${tr("Checkbox")} (${keys("Mod+L")})`} onClick={() => app.editor?.toggleCheckbox()} />
        <IconButton icon="type" label={tr("Formatting")} onClick={(event) => openMenu(event, [
          { title: tr("Bold"), run: () => app.editor?.wrap("**") },
          { title: tr("Italic"), run: () => app.editor?.wrap("*") },
          { title: tr("Highlight"), run: () => app.editor?.wrap("==") },
          { title: tr("Code"), run: () => app.editor?.wrap("`") },
        ])} />
      </Group>
      <Group>
        <IconButton icon="history" label={tr("Version history")} active={app.history.value} onClick={() => { app.history.value = !app.history.value; }} />
        <IconButton icon="more" label={tr("More")} onClick={(event) => openMenu(event, [
          { title: tr("Add property"), icon: "add", run: () => { app.addingProperty.value = true; } },
          { title: tr("Find in the note"), icon: "search", run: () => app.editor?.find() },
          ...fileMenu(app, path),
        ])} />
      </Group>
    </div>
  );
}
