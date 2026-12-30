import type { PropertyKind } from "../api/types";
import { type Text, tr } from "../i18n";
import type { IconName } from "../ui/icons";

const STANDARD: Record<string, Text> = {
  created: "Created", updated: "Updated", tags: "Tags", status: "Status", type: "Type", source: "Source", summary: "Summary", "template-for": "Template for",
};

/** Standard properties are named in the language of the app; the file keeps its own spelling. */
export function propertyTitle(name: string, standard: string | null): string {
  const known = STANDARD[standard ?? name];
  return known ? tr(known) : name;
}

export function propertyIcon(kind: PropertyKind, standard: string | null): IconName {
  if (standard === "tags") return "tag";
  return ({ text: "text", list: "list", date: "calendar", number: "numbers", checkbox: "boxDone", other: "braces" } as const)[kind];
}

/** From 0, the most important. */
export function priorityName(level: number): string {
  return [tr("Highest"), tr("High"), tr("Medium"), tr("Low"), tr("Lowest")][level] ?? "";
}
