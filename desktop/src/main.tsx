import { render } from "preact";
import { api, on } from "./api";
import { AppModel } from "./model/app";
import { followLook } from "./page";
import "./styles/index.css";
import { App } from "./ui/App";

/** Pressing close again within this time after a failed save means that the user wants to leave anyway. */
const INSISTS = 8000;

async function start(): Promise<void> {
  const launch = await api.launch();
  const app = new AppModel(api, launch.settings, launch.captureWorks);
  followLook(app.settings);
  document.documentElement.dataset["material"] = String(launch.material);

  let refused = 0;
  await Promise.all([
    on("notes-changed", () => void app.refresh()),
    on("failure", app.report),
    on("close-requested", (quit) => void (async () => {
      const saved = (await Promise.all([app.settled(), app.writeSettings()])).every(Boolean);
      const leaves = saved || Date.now() - refused < INSISTS;
      if (!leaves) refused = Date.now();
      await app.attempt(() => api.closeWindow(leaves, quit));
    })()),
  ]);
  // The window may close without asking, and other programs may read the file.
  addEventListener("blur", () => void app.saveNow());
  document.addEventListener("visibilitychange", () => { if (document.hidden) void app.saveNow(); });
  // Some folders, such as network drives, do not tell about changes.
  addEventListener("focus", () => void app.refresh());

  render(<App app={app} launch={launch} />, document.getElementById("app")!);
  if (launch.problem) app.report(launch.problem);
  if (launch.folder) {
    await app.opened(launch.folder);
    await app.openFirst();
  }
}

void start();
