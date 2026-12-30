import type { Failure } from "../api/types";
import { tr } from "../i18n";
import { titleOf } from "../text";

/** Commands fail with a value of the app. Anything else is a mistake in a page and is shown as it is. */
export function isFailure(error: unknown): error is Failure {
  return typeof error === "object" && error !== null && "kind" in error;
}

export function describe(error: unknown): string {
  if (!isFailure(error)) return String(error);
  switch (error.kind) {
    case "invalidPath": return tr("This name cannot be used.");
    case "invalidEdit": return tr("This change does not fit the file. Nothing was edited.");
    case "notFound": return tr("Not found: {0}", error.path);
    case "alreadyExists": return tr("This name already exists: {0}", titleOf(error.path));
    case "notDownloaded": return tr("“{0}” is not on this device yet. Try again when it is downloaded.", titleOf(error.path));
    case "notText": return tr("This file cannot be opened as text. It was not changed.");
    case "io": return tr("File error: {0}", error.detail);
    case "storage": return tr("Database error on this computer: {0}", error.detail);
    case "taskChanged": return tr("The task has changed in “{0}”. Nothing was edited. Check it and try again.", titleOf(error.path));
    case "unknownRepeat": return tr("Noter does not understand the repeat rule “{0}”, so the task was left as it is.", error.rule);
    case "invalidDate": return tr("There is no such day: {0}", error.text);
    case "git": return `Git: ${error.detail}`;
    case "noFolder": return tr("Choose a notes folder in Noter first.");
    case "folderNotCreated": return tr("The folder could not be created: {0}", error.detail);
    case "linkRefused": return tr("Notes open only web pages and mail.");
    case "shortcutTaken": return tr("Another app already uses these keys. Choose different ones.");
    case "system": return error.detail;
  }
}
