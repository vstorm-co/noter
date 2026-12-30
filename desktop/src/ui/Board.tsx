import { useEffect, useMemo, useRef, useState } from "preact/hooks";
import { tr } from "../i18n";
import type { AppModel } from "../model/app";
import { BoardState, type CardItem, cardLabels, type ColumnItem, type Direction, noteFields, OWN_FIELDS } from "../model/board";
import type { OpenNote } from "../model/note";
import { propertyTitle } from "../model/properties";
import { contains } from "../text";
import { Conflict } from "./Conflict";
import { useBoardDrag } from "./drag";
import { Icon, type IconName } from "./icons";
import { InlineText } from "./InlineText";
import { ask, closePopover, type MenuItem, openMenu, openPopover } from "./overlays";
import { Choice, Field, Group, GrowingField, IconButton, names, Pill, Switch, Tick } from "./parts";
import { fileMenu } from "./Sidebar";

export function Board({ app }: { app: AppModel }) {
  const note = app.board.value;
  if (!note) return <main class="content" />;
  return (
    <main class="content">
      {note.conflict.value ? <Conflict app={app} note={note} title="This board was changed in two places" /> : <Columns key={note} app={app} note={note} />}
    </main>
  );
}

function Columns({ app, note }: { app: AppModel; note: OpenNote }) {
  const state = useMemo(() => new BoardState(app, note), []);
  const board = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const stop = state.follow();
    return () => { state.finish(); stop(); };
  }, []);
  useBoardDrag(state, board);
  const press = (event: KeyboardEvent): void => {
    if (!(event.ctrlKey || event.metaKey) || event.target instanceof HTMLInputElement || event.target instanceof HTMLTextAreaElement) return;
    const key = event.key.toLowerCase();
    if (key !== "z" && key !== "y") return;
    event.preventDefault();
    void (key === "y" || event.shiftKey ? state.redo() : state.undo());
  };
  return (
    <div class="board" ref={board} onKeyDown={press} tabIndex={-1}>
      <Header app={app} state={state} />
      <div class="columns">
        {state.arranged.value.map((column) => <Column key={column.id} app={app} state={state} column={column} />)}
        <div class="new-column">
          {state.writing.value?.kind === "newColumn" ? <WriteField state={state} label={tr("Column name")} />
            : <button type="button" class="add" onClick={() => state.write({ kind: "newColumn" })}><Icon name="add" size={15} />{tr("Add column")}</button>}
        </div>
      </div>
    </div>
  );
}

function Header({ app, state }: { app: AppModel; state: BoardState }) {
  const { note } = state;
  const [title, setTitle] = useState(note.title);
  const [searching, setSearching] = useState(false);
  const path = note.path.value;
  useEffect(() => setTitle(note.title), [path]);
  const rename = (): void => {
    const name = title.trim();
    if (!name || name === note.title) setTitle(note.title);
    else void app.rename(note, name).then(() => setTitle(note.title));
  };
  const endSearch = (): void => { state.query.value = ""; setSearching(false); };
  return (
    <header class="board-header">
      <Field class="board-title" value={title} aria-label={tr("Title")} onInput={setTitle} onEnter={() => (document.activeElement as HTMLElement).blur()} onEscape={() => setTitle(note.title)} onBlur={rename} />
      <Group>
        {searching
          ? <><Field focused class="board-search" value={state.query.value} placeholder={tr("Find on the board")} aria-label={tr("Find on the board")} onInput={(text) => { state.query.value = text; }} onEscape={endSearch} />
            <IconButton icon="close" label={tr("End the search")} onClick={endSearch} /></>
          : <IconButton icon="search" label={tr("Find on the board")} onClick={() => setSearching(true)} />}
        <IconButton icon="fields" label={tr("What cards show")} onClick={(event) => openPopover(event.currentTarget as Element, () => <Fields app={app} state={state} />)} />
        <IconButton icon="addColumn" label={tr("Add column")} onClick={() => state.write({ kind: "newColumn" })} />
        <IconButton icon="more" label={tr("More")} onClick={(event) => openMenu(event, fileMenu(app, path))} />
      </Group>
    </header>
  );
}

/** Chooses what the cards of this board show. */
function Fields({ app, state }: { app: AppModel; state: BoardState }) {
  const fields = state.fields.value;
  const row = (field: string, name: string, icon: IconName) => (
    <div class="field-row" key={field}><Icon name={icon} size={14} /><span>{name}</span><Switch label={name} on={fields.has(field)} onChange={(on) => state.show(field, on)} /></div>
  );
  return (
    <div class="fields">
      <h4>{tr("On the cards")}</h4>
      {Object.entries(OWN_FIELDS).map(([field, [name, icon]]) => row(field, tr(name), icon))}
      <h4>{tr("From the linked note")}</h4>
      {row("preview", tr("Beginning of the text"), "note")}
      {noteFields(app.lists.value.knownProperties, fields).map((field) => row(field, propertyTitle(field.slice(5), null), "label"))}
      <h4>{tr("Column width")}</h4>
      <Choice wide label={tr("Column width")} value={app.settings.value.columnWidth} options={[[230, tr("Narrow")], [270, tr("Normal")], [340, tr("Wide")]]} onChange={(columnWidth) => app.set({ columnWidth })} />
    </div>
  );
}

/** Writing in place. Return keeps the text, Escape leaves it, Shift-Return starts a new line. */
function WriteField({ state, label }: { state: BoardState; label: string }) {
  return (
    <GrowingField
      focused className="write" value={state.draft.value} label={label} placeholder={label} onInput={(text) => { state.draft.value = text; }} onBlur={() => state.finish()}
      onKeyDown={(event) => {
        if (event.key === "Enter" && !event.shiftKey) { event.preventDefault(); state.submit(); }
        if (event.key === "Escape") { event.preventDefault(); event.stopPropagation(); state.cancel(); }
      }}
    />
  );
}

function Column({ app, state, column }: { app: AppModel; state: BoardState; column: ColumnItem }) {
  const writing = state.writing.value;
  const add = (): void => state.write({ kind: "newCard", id: column.id });
  const last = state.columns.value.length - 1;
  const cards = useRef<HTMLDivElement>(null);
  const isAdding = writing?.kind === "newCard" && writing.id === column.id;
  useEffect(() => { if (isAdding && cards.current) cards.current.scrollTop = cards.current.scrollHeight; }, [isAdding, column.cards.length]);
  const menu: MenuItem[] = [
    { title: tr("Add card"), icon: "add", run: add },
    { title: tr("Rename"), run: () => state.write({ kind: "title", id: column.id }) },
    "line",
    { title: tr("Move left"), disabled: column.index === 0, run: () => state.moveColumn(column, column.index - 1) },
    { title: tr("Move right"), disabled: column.index === last, run: () => state.moveColumn(column, column.index + 1) },
    "line",
    { title: tr("Delete column"), icon: "trash", run: () => {
      const remove = (): void => { void state.apply({ kind: "deleteColumn", column: column.index }); };
      if (column.cards.length === 0) remove();
      else ask({ title: tr("Delete this column and its cards?"), detail: tr("“{0}” has cards: {1}.", column.title, column.cards.length), action: tr("Delete"), run: remove });
    } },
  ];
  return (
    <section class={names("board-column", state.drag.value?.id === column.id && "lifted")} data-column={column.id} style={{ width: `${app.settings.value.columnWidth}px` }} aria-label={column.title}>
      <header data-header={column.id} onContextMenu={(event) => openMenu(event, menu)} onDblClick={() => state.write({ kind: "title", id: column.id })}>
        {writing?.kind === "title" && writing.id === column.id ? <WriteField state={state} label={tr("Column name")} /> : (
          <>{column.completes && <span class="quiet" title={tr("Cards here are done")}><Icon name="task" size={14} /></span>}<h3>{column.title}</h3><span class="number">{column.cards.length}</span></>
        )}
        <span class="space" />
        <IconButton small icon="add" label={tr("Add card")} onClick={add} />
        <IconButton small icon="more" label={tr("Column actions")} onClick={(event) => openMenu(event, menu)} />
      </header>
      <div class="cards" ref={cards}>
        {column.cards.map((item) => <Card key={item.id} app={app} state={state} item={item} />)}
        {isAdding && <div class="card writing"><WriteField state={state} label={tr("New card")} /></div>}
      </div>
      <button type="button" class="add" onClick={add}><Icon name="add" size={15} />{tr("Add card")}</button>
    </section>
  );
}

const ARROWS: Record<string, Direction> = { ArrowUp: "up", ArrowDown: "down", ArrowLeft: "left", ArrowRight: "right" };

function Card({ app, state, item }: { app: AppModel; state: BoardState; item: CardItem }) {
  const { card, id } = item;
  const fields = state.fields.value;
  const writing = state.writing.value;
  const own = useRef<HTMLDivElement>(null);
  if (writing?.kind === "card" && writing.id === id) return <div class="card writing"><WriteField state={state} label={tr("Edit card")} /></div>;
  const from = state.note.path.value;
  const notes = state.notesOf(card);
  const open = (target: { name: string; wiki: boolean }): void => { void app.open(target, from); };
  const edit = (): void => state.write({ kind: "card", id });
  const focus = (other: string): void => { requestAnimationFrame(() => own.current?.closest(".board")?.querySelector<HTMLElement>(`[data-card="${CSS.escape(other)}"]`)?.focus()); };
  const step = (name: string, direction: Direction): MenuItem => ({ title: name, disabled: !state.place(item, direction), run: () => state.move(item, direction) });
  const menu: MenuItem[] = [
    { title: card.done ? tr("Mark as not done") : tr("Mark as done"), icon: "task", run: () => state.complete(item) },
    { title: tr("Edit"), icon: "write", run: edit },
    "line",
    ...card.links.map((name): MenuItem => ({ title: tr("Open {0}", name), icon: "note", run: () => open({ name, wiki: true }) })),
    { title: tr("Create a note from the card"), run: () => void state.createNote(item) },
    { title: tr("Link a note…"), icon: "link", run: () => { if (own.current) openPopover(own.current, () => <NotePicker app={app} onPick={(path) => { closePopover(); void state.link(item, path); }} />); } },
    "line",
    step(tr("Move left"), "left"), step(tr("Move right"), "right"), step(tr("Move up"), "up"), step(tr("Move down"), "down"),
    "line",
    { title: tr("Delete"), icon: "trash", run: () => state.delete(item) },
  ];
  const press = (event: KeyboardEvent): void => {
    if (event.target !== event.currentTarget) return;
    const direction = ARROWS[event.key];
    if (direction && (event.ctrlKey || event.metaKey)) { state.move(item, direction); focus(id); }
    else if (direction) { const next = state.neighbour(item, direction); if (next) focus(next.id); }
    else if (event.key === "Enter") edit();
    else if (event.key === " ") state.complete(item);
    else if (event.key === "Delete" || event.key === "Backspace") state.delete(item);
    else return;
    event.preventDefault();
  };
  const preview = fields.has("preview") ? notes.find((note) => note.preview)?.preview : undefined;
  const labels = cardLabels(card, fields, notes);
  return (
    <div
      ref={own} class={names("card", card.done && "finished", state.drag.value?.id === id && "lifted", !state.matches(item) && "dimmed")} data-card={id}
      tabIndex={0} role="group" aria-label={card.title} onDblClick={edit} onKeyDown={press} onContextMenu={(event) => openMenu(event, menu)}
    >
      {fields.has("checkbox") && <Tick done={card.done} label={card.done ? tr("Mark as not done") : tr("Mark as done")} onClick={() => state.complete(item)} />}
      <div class="card-text">
        <p><InlineText text={card.name} isName onOpen={open} /></p>
        {fields.has("description") && card.description && <p class="description"><InlineText text={card.description} onOpen={open} /></p>}
        {preview && <blockquote>{preview}</blockquote>}
        {labels.length > 0 && <div class="pills">{labels.map(({ id: key, icon, text, strong }) => <Pill key={key} icon={icon} text={text} strong={strong} filled={icon === "priority" && strong} />)}</div>}
      </div>
    </div>
  );
}

function NotePicker({ app, onPick }: { app: AppModel; onPick: (path: string) => void }) {
  const [query, setQuery] = useState("");
  const found = app.notes.value.filter((note) => contains(note.title, query)).slice(0, 8);
  return (
    <div class="note-picker">
      <Field focused value={query} placeholder={tr("Find a note")} aria-label={tr("Find a note")} onInput={setQuery} onEnter={() => { if (found[0]) onPick(found[0].path); }} />
      {found.map((note) => <button type="button" key={note.path} onClick={() => onPick(note.path)}>{note.title}</button>)}
      {found.length === 0 && <p>{tr("No such note.")}</p>}
    </div>
  );
}
