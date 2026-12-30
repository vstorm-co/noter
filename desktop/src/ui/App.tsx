import { useEffect } from "preact/hooks";
import type { Launch } from "../api/types";
import { tr } from "../i18n";
import { type AppModel, keys } from "../model/app";
import { Board } from "./Board";
import { History } from "./History";
import { NoteList } from "./NoteList";
import { NoteView } from "./NoteView";
import { isCovered, Overlays } from "./overlays";
import { Palette } from "./Palette";
import { Divider, IconButton, names } from "./parts";
import { Settings } from "./Settings";
import { Sidebar } from "./Sidebar";
import { Today } from "./Today";
import { Trash } from "./Trash";
import { Welcome } from "./Welcome";

export function App({ app, launch }: { app: AppModel; launch: Launch }) {
  useEffect(() => {
    const press = (event: KeyboardEvent): void => shortcut(event, app);
    addEventListener("keydown", press);
    return () => removeEventListener("keydown", press);
  }, []);
  return (
    <>
      {app.folder.value === null ? <Welcome app={app} /> : <Window app={app} launch={launch} />}
      {app.palette.value && <Palette app={app} />}
      <Toast app={app} />
      <Overlays />
    </>
  );
}

function Window({ app, launch }: { app: AppModel; launch: Launch }) {
  const { sidebarShown, sidebarWidth, listWidth, panelWidth } = app.settings.value;
  const place = app.place.value;
  const list = app.hasList.value;
  const note = app.note.value;
  const beside = place.kind === "board" && app.noteBeside.value && note !== null;
  const panel = (label: string) => <Divider trailing label={label} width={panelWidth} range={[320, 760]} onChange={(width) => app.set({ panelWidth: width })} />;
  return (
    <div class={names("window", !sidebarShown && "alone")}>
      {sidebarShown ? (
        <><Sidebar app={app} /><Divider line={false} label={tr("Sidebar")} width={sidebarWidth} range={[186, 336]} onChange={(width) => app.set({ sidebarWidth: width })} /></>
      ) : <div class="show-sidebar"><IconButton icon="sidebar" label={`${tr("Show sidebar")} (${keys("Mod+\\")})`} onClick={() => app.set({ sidebarShown: true })} /></div>}
      {list && <><NoteList app={app} /><Divider label={tr("Notes")} width={listWidth} range={[210, 420]} onChange={(width) => app.set({ listWidth: width })} /></>}
      {list && <NoteView app={app} nonce={launch.nonce} />}
      {place.kind === "today" && <Today app={app} />}
      {place.kind === "trash" && <Trash app={app} />}
      {place.kind === "settings" && <Settings app={app} captureWorks={launch.captureWorks} system={launch.system} />}
      {place.kind === "board" && <Board app={app} />}
      {beside && !app.history.value && <>{panel(tr("Note"))}<div class="beside" style={{ width: `${panelWidth}px` }}><NoteView app={app} nonce={launch.nonce} /></div></>}
      {note && (list || beside) && app.history.value && <>{panel(tr("Version history"))}<History key={note} app={app} note={note} /></>}
    </div>
  );
}

/** Keys that work on every screen. */
function shortcut(event: KeyboardEvent, app: AppModel): void {
  const command = event.ctrlKey || event.metaKey;
  // The engine would load the page again, or print it, as in a browser.
  if (event.key === "F5" || (command && /^[rp]$/i.test(event.key))) { event.preventDefault(); return; }
  if (!command || event.altKey || event.shiftKey || app.folder.value === null || isCovered()) return;
  switch (event.key) {
    case "k": case "K": app.palette.value = !app.palette.value; break;
    case "n": case "N": app.palette.value = false; void app.create(); break;
    case ",": app.go({ kind: "settings" }); break;
    case "\\": app.set({ sidebarShown: !app.settings.value.sidebarShown }); break;
    case "s": case "S": void app.saveNow(); break;
    default: return;
  }
  event.preventDefault();
}

function Toast({ app }: { app: AppModel }) {
  const message = app.message.value;
  useEffect(() => {
    if (!message) return;
    const timer = setTimeout(() => { if (app.message.value === message) app.message.value = null; }, 8000);
    return () => clearTimeout(timer);
  }, [message]);
  if (!message) return null;
  return (
    <div class="toast floating" role="status">
      <span>{message}</span>
      <IconButton icon="close" label={tr("Close message")} onClick={() => { app.message.value = null; }} />
    </div>
  );
}
