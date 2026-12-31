/// The shapes that commands send and take. `contract.gen.ts`, written by the Rust tests, checks them against the core.

export type Kinded<Kind extends string, Fields = unknown> = { kind: Kind } & Fields;

export type NoteSummary = {
  path: string;
  title: string;
  preview: string;
  modifiedMs: number;
  tags: string[];
  /** False for files that are not UTF-8 or are too large. */
  readable: boolean;
  board: boolean;
  pinned: boolean;
};

export type TagCount = { tag: string; notes: number };
export type FolderTemplate = { folder: string; template: string };

export type PropertyKind = "text" | "list" | "date" | "number" | "checkbox" | "other";
export type Property = { name: string; values: string[]; kind: PropertyKind; standard: string | null };
export type NoteProperties = { properties: Property[]; error: string | null };
export type KnownProperty = { name: string; kind: PropertyKind; notes: number; values: string[] };
export type PropertyEdit =
  | Kinded<"set", { name: string; values: string[]; list: boolean }>
  | Kinded<"rename", { name: string; to: string }>
  | Kinded<"remove", { name: string }>;

/** Named as in the record that the core keeps next to a deleted file. */
export type TrashItem = { id: string; original_path: string; deleted_at_ms: number };

export type Checkbox = {
  line: number;
  text: string;
  done: boolean;
  due: string | null;
  time: string | null;
  repeats: string | null;
  source: string;
};
export type DatedTask = { path: string; title: string; task: Checkbox };
export type QuickPhrase = { text: string; due: string | null; time: string | null };
export type TypedDate = { length: number; text: string };
export type QuickTask = { text: string; due: string; time: string | null };
export type TaskChange = { path: string; line: number; before: string; after: string; addedLines: number };

export type Overview = {
  notes: NoteSummary[];
  folders: string[];
  tags: TagCount[];
  templates: NoteSummary[];
  folderTemplates: FolderTemplate[];
  knownProperties: KnownProperty[];
  trash: TrashItem[];
  tasks: DatedTask[];
};

export type NoteParts = { frontmatter: string; body: string };
export type Backlink = { path: string; title: string; sentence: string };
export type NoteInfo = { tags: string[]; backlinks: Backlink[]; words: number; characters: number; minutes: number };
export type NewNote = Kinded<"ofFolder"> | Kinded<"empty"> | Kinded<"fromTemplate", { path: string }>;
export type RenameReport = { path: string; updatedNotes: string[]; failedNotes: string[] };

export type MergeChunk = Kinded<"agreed", { text: string }> | Kinded<"conflict", { base: string; ours: string; theirs: string }>;
export type SaveOutcome = Kinded<"saved"> | Kinded<"merged", { text: string }> | Kinded<"conflict", { onDisk: string; chunks: MergeChunk[] }>;

export type VersionReason = "edit" | "outsideChange" | "beforeMerge" | "beforeRestore" | "unsaved";
export type Version = { id: number; savedAtMs: number; reason: VersionReason };
export type DiffLine = { kind: "same" | "added" | "removed"; text: string };

export type BoardCard = {
  text: string;
  title: string;
  done: boolean;
  links: string[];
  name: string;
  description: string;
  tags: string[];
  due: string | null;
  time: string | null;
  repeats: string | null;
  /** From 1, the highest, to 5. */
  priority: number | null;
  steps: number;
  stepsDone: number;
};
export type BoardColumn = { title: string; completes: boolean; cards: BoardCard[] };
export type Board = { columns: BoardColumn[]; cardFields: string[] | null };
export type CardNote = { target: string; path: string; preview: string; properties: Property[] };
export type BoardEdit =
  | Kinded<"addColumn", { title: string }>
  | Kinded<"renameColumn", { column: number; title: string }>
  | Kinded<"deleteColumn", { column: number }>
  | Kinded<"moveColumn", { column: number; to: number }>
  | Kinded<"addCard", { column: number; text: string }>
  | Kinded<"editCard", { column: number; card: number; text: string }>
  | Kinded<"moveCard", { column: number; card: number; toColumn: number; to: number }>
  | Kinded<"completeCard", { column: number; card: number; done: boolean }>
  | Kinded<"deleteCard", { column: number; card: number }>
  | Kinded<"linkCard", { column: number; card: number; target: string }>
  | Kinded<"showFields", { fields: string[] | null }>;

export type Settings = {
  vault: string | null;
  language: "en" | "pl";
  theme: "system" | "light" | "dark";
  textSize: number;
  lineWidth: number;
  columnWidth: number;
  sidebarShown: boolean;
  sidebarWidth: number;
  listWidth: number;
  panelWidth: number;
  hiddenParts: string[];
  foldedParts: string[];
  counts: boolean;
  standardProperties: boolean;
  propertiesOpen: boolean;
  capture: boolean;
  shortcut: string;
};

export type Launch = {
  nonce: string;
  settings: Settings;
  folder: string | null;
  problem: Failure | null;
  material: boolean;
  /** `windows`, `linux` or `macos`. */
  system: string;
  captureWorks: boolean;
};

export type Failure =
  | Kinded<"invalidPath" | "notFound" | "alreadyExists" | "notDownloaded" | "notText" | "taskChanged", { path: string }>
  | Kinded<"invalidEdit" | "noFolder" | "linkRefused" | "shortcutTaken">
  | Kinded<"io" | "storage" | "git" | "folderNotCreated" | "system", { detail: string }>
  | Kinded<"unknownRepeat", { rule: string }>
  | Kinded<"invalidDate", { text: string }>;
