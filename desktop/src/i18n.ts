import { signal } from "@preact/signals";
import type { Settings } from "./api/types";
import polish from "./pl.json";

export type Text = keyof typeof polish;

export const language = signal<Settings["language"]>("en");
export const locale = (): string => (language.value === "pl" ? "pl-PL" : "en-GB");

/// Text for the user. The English text is its own key; `{0}` is replaced by the first value.
export function tr(text: Text, ...values: (string | number)[]): string {
  const shown: string = language.value === "pl" ? polish[text] : text;
  return values.length === 0 ? shown : shown.replace(/\{(\d)\}/g, (_, at: string) => String(values[Number(at)] ?? ""));
}
