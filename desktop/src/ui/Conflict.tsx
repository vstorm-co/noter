import { useState } from "preact/hooks";
import { type Text, tr } from "../i18n";
import type { AppModel } from "../model/app";
import { type Choice, type OpenNote, resolved } from "../model/note";
import { Icon } from "./icons";
import { MainButton } from "./parts";

/** Lets the user choose what stays where two changes do not fit together. */
export function Conflict({ app, note, title }: { app: AppModel; note: OpenNote; title: Text }) {
  const [choices, setChoices] = useState<ReadonlyMap<number, Choice>>(new Map());
  const chunks = note.conflict.value?.chunks ?? [];
  const left = chunks.filter((chunk, at) => chunk.kind === "conflict" && !choices.has(at)).length;
  const choose = (at: number, choice: Choice): void => setChoices(new Map(choices).set(at, choice));
  const option = (at: number, choice: "ours" | "theirs", text: string) => {
    const chosen = choices.get(at) === choice || choices.get(at) === "both";
    return (
      <button type="button" class="side" aria-pressed={chosen} onClick={() => choose(at, choice)}>
        <span class="tick" aria-checked={chosen}>{chosen && <Icon name="done" size={11} />}</span>
        <span><small>{choice === "ours" ? tr("Yours") : tr("From disk")}</small>{text || <em>{tr("deleted text")}</em>}</span>
      </button>
    );
  };
  return (
    <div class="page"><div class="column conflict">
      <h2>{tr(title)}</h2>
      <p>{tr("Choose what stays. Your version is also saved in the history.")}</p>
      {chunks.map((chunk, at) => chunk.kind === "agreed" ? <pre key={at}>{chunk.text.split("\n").slice(-3).join("\n")}</pre> : (
        <div class="sides" key={at}>
          {option(at, "ours", chunk.ours)}
          {option(at, "theirs", chunk.theirs)}
          <MainButton quiet={choices.get(at) !== "both"} onClick={() => choose(at, "both")}>{tr("Keep Both")}</MainButton>
        </div>
      ))}
      <div class="buttons">
        <MainButton disabled={left > 0} onClick={() => void app.resolve(note, resolved(chunks, choices))}>{tr("Save")}</MainButton>
        {left > 0 && <span>{tr("Left to choose: {0}", left)}</span>}
      </div>
    </div></div>
  );
}
