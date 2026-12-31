import type { ComponentChildren } from "preact";
import { useEffect, useState } from "preact/hooks";
import { tr } from "../i18n";
import { type AppModel, keys } from "../model/app";
import { titleOf } from "../text";
import { Choice, Group, IconButton, MainButton, Select, Switch } from "./parts";
import { type Part, PARTS } from "./Sidebar";
import { LANGUAGES } from "./Welcome";

type Tab = "general" | "appearance" | "sidebar";

export function Settings({ app, captureWorks, system }: { app: AppModel; captureWorks: boolean; system: string }) {
  const [tab, setTab] = useState<Tab>("general");
  useEffect(() => {
    const press = (event: KeyboardEvent): void => { if (event.key === "Escape" && !event.defaultPrevented) app.closeSettings(); };
    addEventListener("keydown", press);
    return () => removeEventListener("keydown", press);
  }, []);
  return (
    <main class="content">
      <div class="page"><div class="column settings">
        <h1>{tr("Settings")}</h1>
        <Choice wide label={tr("Settings")} value={tab} options={[["general", tr("General")], ["appearance", tr("Appearance")], ["sidebar", tr("Sidebar")]]} onChange={setTab} />
        {tab === "general" && <General app={app} captureWorks={captureWorks} system={system} />}
        {tab === "appearance" && <Appearance app={app} />}
        {tab === "sidebar" && <SidebarSettings app={app} />}
      </div></div>
      <div class="toolbar"><span class="space" /><Group><IconButton icon="close" label={tr("Close settings")} onClick={() => app.closeSettings()} /></Group></div>
    </main>
  );
}

function Card({ title, note, children }: { title?: string; note?: string; children: ComponentChildren }) {
  return <section class="settings-card">{title && <h2>{title}</h2>}<div>{children}</div>{note && <p>{note}</p>}</section>;
}

function Row({ title, detail, children }: { title: string; detail?: string | undefined; children: ComponentChildren }) {
  return <div class="settings-row"><div><span>{title}</span>{detail && <small>{detail}</small>}</div>{children}</div>;
}

function SwitchRow({ title, detail, on, onChange }: { title: string; detail?: string; on: boolean; onChange: (on: boolean) => void }) {
  return <Row title={title} detail={detail}><Switch label={title} on={on} onChange={onChange} /></Row>;
}

function General({ app, captureWorks, system }: { app: AppModel; captureWorks: boolean; system: string }) {
  const settings = app.settings.value;
  const stays = system === "linux" ? {} : { note: tr("Noter then stays next to the clock after its window is closed.") };
  return (
    <>
      <Card><Row title={tr("Language")}><Select label={tr("Language")} value={settings.language} options={LANGUAGES} onChange={(language) => app.set({ language })} /></Row></Card>
      <Card>
        <Row title={tr("Notes folder")} detail={app.folder.value ?? undefined}><MainButton quiet onClick={() => void app.chooseVault()}>{tr("Change…")}</MainButton></Row>
      </Card>
      {captureWorks ? (
        <Card title={tr("Quick capture")} {...stays}>
          <SwitchRow title={tr("Capture from any app")} detail={tr("A small window for a note or a task, over whatever you are doing")} on={settings.capture} onChange={(capture) => app.set({ capture })} />
          {settings.capture && <Row title={tr("Shortcut")}><ShortcutField app={app} /></Row>}
        </Card>
      ) : <Card title={tr("Quick capture")}><Row title={tr("Not available in this session")} detail={tr("Wayland does not let an app receive keys pressed in another one.")}>{null}</Row></Card>}
      <Card title={tr("New notes")} note={tr("Right-click a folder in the sidebar to choose its template.")}>
        <SwitchRow title={tr("Standard properties")} detail={tr("Adds created, updated and tags. The updated date then follows your edits.")} on={settings.standardProperties} onChange={(standardProperties) => app.set({ standardProperties })} />
        {app.lists.value.folderTemplates.map(({ folder, template }) => (
          <Row key={folder} title={folder || tr("All folders")} detail={tr("Template: {0}", titleOf(template))}><MainButton quiet onClick={() => void app.setTemplate(folder, null)}>{tr("Remove")}</MainButton></Row>
        ))}
      </Card>
    </>
  );
}

/** Waits for the next keys with a modifier. */
function ShortcutField({ app }: { app: AppModel }) {
  const [listening, setListening] = useState(false);
  const { shortcut } = app.settings.value;
  useEffect(() => {
    if (!listening) return;
    const press = (event: KeyboardEvent): void => {
      event.preventDefault();
      event.stopPropagation();
      if (event.key === "Escape") { setListening(false); return; }
      const signs = [event.ctrlKey && "Control", event.altKey && "Alt", event.shiftKey && "Shift", event.metaKey && "Super"].filter((sign) => sign !== false);
      // Shift alone would take a letter away from every app.
      if (!/^(Key[A-Z]|Digit\d|F\d+|Space)$/.test(event.code) || signs.every((sign) => sign === "Shift")) return;
      setListening(false);
      app.set({ shortcut: [...signs, event.code].join("+") });
      // The system may refuse keys that another app has.
      void app.writeSettings().then((written) => { if (!written) app.set({ shortcut }); });
    };
    addEventListener("keydown", press, true);
    return () => removeEventListener("keydown", press, true);
  }, [listening]);
  return <MainButton quiet onClick={() => setListening(!listening)}>{listening ? tr("Press new keys…") : keys(shortcut)}</MainButton>;
}

function Appearance({ app }: { app: AppModel }) {
  const { theme, textSize, lineWidth } = app.settings.value;
  const slider = (label: string, value: number, min: number, max: number, step: number, set: (value: number) => void) => (
    <Row title={label}><input type="range" aria-label={label} min={min} max={max} step={step} value={value} onInput={(event) => set(event.currentTarget.valueAsNumber)} /><output>{value}</output></Row>
  );
  return (
    <>
      <Card><Row title={tr("Theme")}><Choice label={tr("Theme")} value={theme} options={[["system", tr("Same as system")], ["light", tr("Light")], ["dark", tr("Dark")]]} onChange={(next) => app.set({ theme: next })} /></Row></Card>
      <Card title={tr("Editor")}>
        {slider(tr("Text size"), textSize, 13, 22, 1, (size) => app.set({ textSize: size }))}
        {slider(tr("Line width"), lineWidth, 460, 900, 20, (width) => app.set({ lineWidth: width }))}
      </Card>
      <Card><div class="sample"><h2>{tr("This is how you write")}</h2><p>{tr("Click anywhere and write. Noter saves by itself.")}</p></div></Card>
    </>
  );
}

function SidebarSettings({ app }: { app: AppModel }) {
  const { hiddenParts, counts } = app.settings.value;
  const show = (part: Part, on: boolean): void => app.set({ hiddenParts: [...hiddenParts.filter((other) => other !== part), ...(on ? [] : [part])] });
  return (
    <>
      <Card title={tr("Show in the sidebar")} note={tr("Click the name of a section in the sidebar to fold it. Hidden sections stay in your notes and in search.")}>
        {(Object.keys(PARTS) as Part[]).map((part) => <SwitchRow key={part} title={tr(PARTS[part][0])} on={!hiddenParts.includes(part)} onChange={(on) => show(part, on)} />)}
      </Card>
      <Card><SwitchRow title={tr("Counts")} detail={tr("The number of notes and tasks next to each name")} on={counts} onChange={(on) => app.set({ counts: on })} /></Card>
    </>
  );
}
