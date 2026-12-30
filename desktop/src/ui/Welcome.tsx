import { tr } from "../i18n";
import type { AppModel } from "../model/app";
import icon from "../../icon.svg";
import { Icon, type IconName } from "./icons";
import { Choice } from "./parts";

/** The first screen: a new folder, or one that already holds notes. */
export function Welcome({ app }: { app: AppModel }) {
  return (
    <main class="welcome">
      <img src={icon} alt="" width={92} height={92} />
      <h1>{tr("Welcome to Noter")}</h1>
      <p>{tr("Your notes are ordinary Markdown files in a folder you choose. They stay yours and open in any editor.")}</p>
      <WayIn icon="addFolder" title={tr("Start with a new folder")} detail={tr("With a short note that shows the basics")} run={() => void app.createVault()} />
      <WayIn icon="folder" title={tr("Open a folder with notes")} detail={tr("Also from Obsidian. Noter moves nothing and renames nothing.")} run={() => void app.chooseVault()} />
      <Choice label={tr("Language")} value={app.settings.value.language} options={LANGUAGES} onChange={(language) => app.set({ language })} />
    </main>
  );
}

export const LANGUAGES = [["en", "English"], ["pl", "Polski"]] as const;

function WayIn({ icon: name, title, detail, run }: { icon: IconName; title: string; detail: string; run: () => void }) {
  return (
    <button type="button" class="way-in" onClick={run}>
      <span class="accent"><Icon name={name} size={24} /></span>
      <span><strong>{title}</strong><small>{detail}</small></span>
      <Icon name="forward" size={16} />
    </button>
  );
}
