import { signal } from "@preact/signals";
import { render } from "preact";
import { useEffect, useState } from "preact/hooks";
import { api, on } from "./api";
import { iso, label } from "./days";
import { tr } from "./i18n";
import { AppModel } from "./model/app";
import { type Capture, readCapture } from "./model/capture";
import { describe } from "./model/failure";
import { followLook } from "./page";
import "./styles/index.css";
import { Choice, GrowingField, MainButton } from "./ui/parts";

/** Grows each time the window opens. */
const opened = signal(0);
const DRAFT = "captureDraft";

function CaptureWindow({ app }: { app: AppModel }) {
  const [text, setText] = useState(localStorage.getItem(DRAFT) ?? "");
  const [asTask, setAsTask] = useState<boolean | null>(null);
  const [capture, setCapture] = useState<Capture | null>(null);
  const [saving, setSaving] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  useEffect(() => {
    localStorage.setItem(DRAFT, text);
    let current = true;
    void readCapture(api, text, asTask, iso()).then((read) => { if (current) setCapture(read); }, (error) => setProblem(describe(error)));
    return () => { current = false; };
  }, [text, asTask, opened.value]);
  useEffect(() => { document.querySelector("textarea")?.focus(); setProblem(null); }, [opened.value]);

  const save = async (): Promise<void> => {
    if (saving) return;
    setSaving(true);
    try {
      const wanted = await readCapture(api, text, asTask, iso());
      if (!wanted) return;
      if (wanted.kind === "task") await api.addTask(wanted.task);
      else if (!(await app.newNote(wanted.title, wanted.text))) { setProblem(app.message.value); return; }
      setText("");
      setAsTask(null);
      await api.hideCapture();
    } catch (error) {
      // The words stay in the window until they are saved.
      setProblem(describe(error));
    } finally {
      setSaving(false);
    }
  };
  return (
    <main class="capture">
      <GrowingField
        focused value={text} label={tr("Quick capture")} placeholder={tr("Write a note, or a task with a date")} onInput={setText}
        onKeyDown={(event) => {
          if (event.key === "Enter" && !event.shiftKey) { event.preventDefault(); void save(); }
          if (event.key === "Escape") { event.preventDefault(); void api.hideCapture(); }
        }}
      />
      <footer>
        <Choice label={tr("Save as")} value={capture ? capture.kind === "task" : asTask ?? false} options={[[false, tr("Note")], [true, tr("Task")]]} onChange={setAsTask} />
        {problem ? <span class="problem">{problem}</span>
          : capture?.kind === "task" ? <span class="accent">{label(capture.task.due, capture.task.time)}</span> : <span>{tr("Shift+Enter for a new line")}</span>}
        <MainButton disabled={!capture || saving} onClick={() => void save()}>{tr("Save")}</MainButton>
      </footer>
    </main>
  );
}

async function start(): Promise<void> {
  const app = new AppModel(api, (await api.launch()).settings);
  followLook(app.settings);
  await on("capture-opened", () => void (async () => {
    // Language and colours may have changed since the last time.
    app.settings.value = (await api.launch()).settings;
    opened.value += 1;
  })());
  render(<CaptureWindow app={app} />, document.getElementById("app")!);
}

void start();
