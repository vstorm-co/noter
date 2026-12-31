import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import type * as t from "./types";

/// Everything the pages can ask of the app. The rules are in the core; these are only typed calls.
export const api = {
  launch: () => invoke<t.Launch>("launch"),
  chooseVault: () => invoke<string | null>("choose_vault"),
  createVault: (name: string) => invoke<string | null>("create_vault", { name }),
  saveSettings: (settings: t.Settings) => invoke<void>("save_settings", { settings }),
  /** `saved` is false when something could not be saved, and the window then stays. */
  closeWindow: (saved: boolean, quit: boolean) => invoke<void>("close_window", { saved, quit }),
  hideCapture: () => invoke<void>("hide_capture"),

  /** Tasks up to and with the day `until`. */
  overview: (until: string) => invoke<t.Overview>("overview", { until }),
  refresh: () => invoke<string[]>("refresh"),
  search: (query: string, limit: number) => invoke<t.NoteSummary[]>("search", { query, limit }),
  setPinned: (path: string, pinned: boolean) => invoke<void>("set_pinned", { path, pinned }),
  createFolder: (path: string) => invoke<void>("create_folder", { path }),
  setFolderTemplate: (folder: string, template: string | null) => invoke<void>("set_folder_template", { folder, template }),

  readNote: (path: string) => invoke<t.NoteParts>("read_note", { path }),
  splitNote: (text: string) => invoke<t.NoteParts>("split_note", { text }),
  noteInfo: (path: string) => invoke<t.NoteInfo>("note_info", { path }),
  saveNote: (path: string, base: string, text: string) => invoke<t.SaveOutcome>("save_note", { path, base, text }),
  createNote: (folder: string, title: string, start: t.NewNote) => invoke<string>("create_note", { folder, title, start }),
  renameNote: (path: string, folder: string, title: string) => invoke<t.RenameReport>("rename_note", { path, folder, title }),
  deleteNote: (path: string) => invoke<void>("delete_note", { path }),
  versions: (path: string) => invoke<t.Version[]>("versions", { path }),
  versionDiff: (path: string, id: number) => invoke<t.DiffLine[]>("version_diff", { path, id }),
  restoreVersion: (path: string, id: number) => invoke<void>("restore_version", { path, id }),

  trashText: (id: string) => invoke<string>("trash_text", { id }),
  restoreTrash: (id: string) => invoke<string>("restore_trash", { id }),
  deleteForever: (id: string) => invoke<void>("delete_forever", { id }),

  readProperties: (text: string) => invoke<t.NoteProperties>("read_properties", { text }),
  editProperty: (text: string, edit: t.PropertyEdit) => invoke<string>("edit_property", { text, edit }),
  firstValue: (path: string, name: string) => invoke<string[]>("first_value", { path, name }),

  resolveLink: (from: string, target: string, wiki: boolean) => invoke<string | null>("resolve_link", { from, target, wiki }),
  linkTarget: (path: string) => invoke<string>("link_target", { path }),
  addAttachment: (name: string, data: Uint8Array) => invoke<string>("add_attachment", data, { headers: { name: encodeURIComponent(name) } }),
  picture: (from: string, target: string, wiki: boolean) => invoke<ArrayBuffer>("picture", { from, target, wiki }),
  openFile: (path: string) => invoke<void>("open_file", { path }),
  reveal: (path: string) => invoke<void>("reveal", { path }),
  openLink: (url: string) => invoke<void>("open_link", { url }),

  readPhrase: (input: string, today: string) => invoke<t.QuickPhrase | null>("read_phrase", { input, today }),
  readTypedDate: (line: string, column: number, today: string) => invoke<t.TypedDate | null>("read_typed_date", { line, column, today }),
  addTask: (task: t.QuickTask) => invoke<string>("add_task", { task }),
  completeTask: (path: string, line: number, source: string, today: string) =>
    invoke<t.TaskChange>("complete_task", { path, line, source, today }),
  moveTask: (path: string, line: number, source: string, due: string) => invoke<t.TaskChange>("move_task", { path, line, source, due }),
  undoTask: (change: t.TaskChange) => invoke<void>("undo_task", { change }),

  readBoard: (text: string) => invoke<t.Board>("read_board", { text }),
  editBoard: (text: string, edit: t.BoardEdit) => invoke<string>("edit_board", { text, edit }),
  createBoard: (folder: string, title: string, columns: string[]) => invoke<string>("create_board", { folder, title, columns }),
  cardNotes: (from: string, targets: string[]) => invoke<t.CardNote[]>("card_notes", { from, targets }),
};

export type Api = typeof api;

type Events = {
  "notes-changed": null;
  /** True when the whole app is about to quit, false when only the window closes. */
  "close-requested": boolean;
  "capture-opened": null;
  failure: t.Failure;
};

export function on<Name extends keyof Events>(name: Name, run: (payload: Events[Name]) => void): Promise<() => void> {
  return listen<Events[Name]>(name, (event) => run(event.payload));
}
