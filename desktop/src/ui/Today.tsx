import { useEffect, useMemo, useState } from "preact/hooks";
import type { QuickTask } from "../api/types";
import { format, iso, label, nextMonday } from "../days";
import { language, tr } from "../i18n";
import type { AppModel } from "../model/app";
import { readTask, type Row, TodayTasks } from "../model/today";
import { Icon } from "./icons";
import { closePopover, type MenuItem, openMenu, openPopover } from "./overlays";
import { EmptyState, Field, IconButton, MainButton, names, Tick } from "./parts";

/** The day changes while the app is open. */
function useToday(app: AppModel): string {
  const [today, setToday] = useState(iso());
  useEffect(() => {
    const timer = setInterval(() => {
      if (iso() === today) return;
      setToday(iso());
      void app.reload();
    }, 30_000);
    return () => clearInterval(timer);
  }, [today]);
  return today;
}

export function Today({ app }: { app: AppModel }) {
  const tasks = useMemo(() => new TodayTasks(app), []);
  const today = useToday(app);
  const rows = tasks.rows.value;
  const group = (title: string, belongs: (due: string) => boolean) => {
    const own = rows.filter((row) => belongs(row.item.task.due ?? ""));
    return own.length > 0 && (
      <section>
        <h3>{title}</h3>
        {own.map((row) => <TaskRow key={row.key} app={app} tasks={tasks} row={row} today={today} />)}
      </section>
    );
  };
  return (
    <main class="content">
      <div class="page"><div class="column today">
        <h1>{tr("Today")}</h1>
        <p class="day">{format(new Date(), { weekday: "long", day: "numeric", month: "long" })}</p>
        <QuickAdd app={app} today={today} />
        {group(tr("Overdue"), (due) => due < today)}
        {group(tr("Today"), (due) => due === today)}
        {group(tr("Next 7 days"), (due) => due > today)}
        {rows.length === 0 && <EmptyState icon="today" title={tr("Nothing is due in the next 7 days")} detail={tr("Add a task above, or a date next to a checkbox in a note.")} />}
      </div></div>
      {!app.message.value && <UndoBar tasks={tasks} />}
    </main>
  );
}

function TaskRow({ app, tasks, row, today }: { app: AppModel; tasks: TodayTasks; row: Row; today: string }) {
  const { task, title } = row.item;
  const done = row.finished !== null;
  const move = (due: string) => (): void => { void tasks.move(row.item, due); };
  const when = task.due && task.due !== today ? label(task.due, task.time) : task.time;
  const menu = (anchor: Element): MenuItem[] => [
    ...(done ? [] : [
      ...(task.due === today ? [] : [{ title: tr("Today"), icon: "today" as const, run: move(today) }]),
      { title: tr("Tomorrow"), icon: "tomorrow" as const, run: move(iso(new Date(), 1)) },
      { title: tr("Next week"), icon: "calendar" as const, run: move(nextMonday()) },
      { title: tr("Pick a date…"), run: () => openPopover(anchor, () => <DatePick day={today} onPick={(day) => { closePopover(); move(day)(); }} />) },
      "line" as const,
    ]),
    { title: tr("Open note"), icon: "note", run: () => void app.openTask(row.item) },
  ];
  return (
    <div class={names("task", done && "finished")} onContextMenu={(event) => openMenu(event, menu(event.currentTarget))}>
      <Tick done={done} label={task.text} onClick={() => void tasks.toggle(row)} />
      <button type="button" class="what" title={tr("Open note")} onClick={() => void app.openTask(row.item)}>
        <span><strong>{task.text}</strong><small>{title}</small></span>
        {task.repeats && <span class="repeats" title={tr("Repeats: {0}", task.repeats)}><Icon name="repeat" size={13} /></span>}
        {when && <time>{when}</time>}
      </button>
      <IconButton small icon="calendar" label={tr("Move")} onClick={(event) => openMenu(event, menu(event.currentTarget as Element))} />
    </div>
  );
}

function DatePick({ day, onPick }: { day: string; onPick: (day: string) => void }) {
  const [picked, setPicked] = useState(day);
  return (
    <div class="date-pick">
      <input type="date" value={picked} aria-label={tr("Date")} onInput={(event) => setPicked(event.currentTarget.value)} />
      <MainButton disabled={!picked} onClick={() => onPick(picked)}>{tr("Move")}</MainButton>
    </div>
  );
}

/** One line of text that becomes a task, with what Noter understood shown before saving. */
function QuickAdd({ app, today }: { app: AppModel; today: string }) {
  const [text, setText] = useState("");
  const [task, setTask] = useState<QuickTask | null>(null);
  const [saving, setSaving] = useState(false);
  useEffect(() => {
    let current = true;
    void readTask(app.api, text, today).then((read) => { if (current) setTask(read); }, app.report);
    return () => { current = false; };
  }, [text, today, language.value]);
  const save = async (): Promise<void> => {
    if (saving) return;
    setSaving(true);
    // Return may come before the answer to the last letter.
    const wanted = await app.attempt(() => readTask(app.api, text, today));
    // The text stays when saving failed, and when the user is already writing the next task.
    if (wanted && (await app.addTask(wanted))) setText((now) => (now === text ? "" : now));
    setSaving(false);
  };
  return (
    <div class="quick-add">
      <label><Icon name="add" size={16} />
        <Field value={text} placeholder={tr("Add a task, for example: Send offer tomorrow 15:00")} aria-label={tr("Add a task")} onInput={setText} onEnter={() => void save()} onEscape={() => setText("")} />
      </label>
      {task && <p><time>{label(task.due, task.time)}</time><span>{task.text}</span><small>{tr("Enter adds it to the note Tasks")}</small></p>}
    </div>
  );
}

function UndoBar({ tasks }: { tasks: TodayTasks }) {
  const notice = tasks.notice.value;
  useEffect(() => {
    if (!notice) return;
    const timer = setTimeout(() => { if (tasks.notice.value === notice) tasks.notice.value = null; }, 6000);
    return () => clearTimeout(timer);
  }, [notice]);
  if (!notice) return null;
  return (
    <div class="toast floating" role="status">
      <span>{notice.text}</span>
      <button type="button" class="text-button" onClick={() => void tasks.undo(notice.id)}>{tr("Undo")}</button>
    </div>
  );
}
