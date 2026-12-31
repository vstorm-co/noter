import { h } from "preact";
import {
  Braces, Calendar, CalendarClock, Check, ChevronDown, ChevronRight, ChevronUp, CircleAlert, CircleCheck, CircleX, Clock, Code,
  Columns3, Ellipsis, FilePlus, FileText, Flag, Folder, FolderPlus, Hash, Heading1, Heading2, Heading3, Hourglass, Image, Link, List,
  ListChecks, ListOrdered, Maximize2, Minus, PanelLeft, Pin, PlaneTakeoff, Plus, Repeat, RotateCcwClock, Search, Settings, SlidersHorizontal,
  Square, SquareCheckBig, SquareKanban, SquarePen, Sun, Table, Tag, TextAlignStart, TextQuote, Trash, Type, X, type IconNode,
} from "lucide";

const icons = {
  add: Plus, addColumn: Columns3, addFolder: FolderPlus, board: SquareKanban, box: Square, boxDone: SquareCheckBig, braces: Braces,
  calendar: Calendar, callout: CircleAlert, cancelled: CircleX, checklist: ListChecks, clock: Clock, close: X, code: Code,
  departure: PlaneTakeoff, divider: Minus, done: Check, down: ChevronDown, duration: Hourglass, expand: Maximize2, fields: SlidersHorizontal,
  folder: Folder, forward: ChevronRight, heading1: Heading1, heading2: Heading2, heading3: Heading3, history: RotateCcwClock, link: Link,
  list: List, more: Ellipsis, note: FileText, numbers: ListOrdered, picture: Image, pin: Pin, priority: Flag, quote: TextQuote, repeat: Repeat,
  search: Search, settings: Settings, sidebar: PanelLeft, table: Table, tag: Hash, label: Tag, task: CircleCheck, template: FilePlus,
  text: TextAlignStart, today: Sun, tomorrow: CalendarClock, trash: Trash, type: Type, up: ChevronUp, write: SquarePen,
} satisfies Record<string, IconNode>;

export type IconName = keyof typeof icons;

export function Icon({ name, size = 16, filled = false }: { name: IconName; size?: number; filled?: boolean }) {
  return (
    <svg class="icon" viewBox="0 0 24 24" width={size} height={size} fill={filled ? "currentColor" : "none"} aria-hidden="true">
      {icons[name].map(([shape, attributes], at) => h(shape, { key: at, ...attributes }))}
    </svg>
  );
}

/** The same picture for places that are not drawn by Preact, such as the text of a note. */
export function iconElement(name: IconName, size: number, filled = false): SVGSVGElement {
  const space = "http://www.w3.org/2000/svg";
  const svg = document.createElementNS(space, "svg");
  const attributes = { class: "icon", viewBox: "0 0 24 24", width: size, height: size, fill: filled ? "currentColor" : "none", "aria-hidden": "true" };
  for (const [key, value] of Object.entries(attributes)) svg.setAttribute(key, String(value));
  for (const [shape, own] of icons[name]) {
    const part = document.createElementNS(space, shape);
    for (const [key, value] of Object.entries(own)) if (value !== undefined) part.setAttribute(key, String(value));
    svg.append(part);
  }
  return svg;
}
