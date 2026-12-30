import { effect, type ReadonlySignal } from "@preact/signals";
import type { Settings } from "./api/types";

/** Applies the settings that change how a page looks. */
export function followLook(settings: ReadonlySignal<Settings>): void {
  const dark = matchMedia("(prefers-color-scheme: dark)");
  const root = document.documentElement;
  const apply = (): void => {
    const { theme, language, textSize, lineWidth } = settings.value;
    root.dataset["theme"] = theme === "system" ? (dark.matches ? "dark" : "light") : theme;
    root.lang = language;
    root.style.setProperty("--scale", String(textSize / 16));
    root.style.setProperty("--line-width", `${lineWidth}px`);
  };
  effect(apply);
  dark.addEventListener("change", apply);
  // The menu of the engine offers to go back or to load the page again. Fields keep it for its clipboard and spelling.
  addEventListener("contextmenu", (event) => {
    if (!(event.target instanceof Element) || !event.target.closest("input, textarea, [contenteditable=true]")) event.preventDefault();
  });
  // A file dropped beside the note would replace the whole page.
  for (const name of ["dragover", "drop"] as const) addEventListener(name, (event) => { if (event.dataTransfer?.types.includes("Files")) event.preventDefault(); });
}
