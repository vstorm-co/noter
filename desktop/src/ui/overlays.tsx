import { signal } from "@preact/signals";
import type { ComponentChildren } from "preact";
import { useEffect, useLayoutEffect, useRef, useState } from "preact/hooks";
import { tr } from "../i18n";
import { Icon, type IconName } from "./icons";
import { MainButton, names } from "./parts";

/// Menus, small windows and questions over the page. Only one of each is open at a time.

export type MenuItem =
  | "line"
  | { title: string; icon?: IconName; checked?: boolean; disabled?: boolean; run: () => void }
  | { title: string; icon?: IconName; items: MenuItem[] };

type Spot = { x: number; y: number };
type OpenMenu = Spot & { items: MenuItem[]; back: HTMLElement | null };
type OpenPopover = { anchor: DOMRect; content: () => ComponentChildren; back: HTMLElement | null };
type Question = { title: string; detail: string; action: string; run: () => void };

const menu = signal<OpenMenu | null>(null);
const popover = signal<OpenPopover | null>(null);
const question = signal<Question | null>(null);

const focused = (): HTMLElement | null => (document.activeElement instanceof HTMLElement ? document.activeElement : null);

/** Opens at the pointer, or below the button that was pressed. */
export function openMenu(event: MouseEvent, items: MenuItem[]): void {
  event.preventDefault();
  event.stopPropagation();
  const button = event.type === "contextmenu" ? null : (event.currentTarget as HTMLElement).getBoundingClientRect();
  // A key opens the menu of a row without a pointer.
  const row = event.type === "contextmenu" && event.clientX === 0 && event.clientY === 0 ? (event.currentTarget as HTMLElement).getBoundingClientRect() : null;
  const spot = button ? { x: button.right, y: button.bottom + 6 } : row ? { x: row.left + 20, y: row.bottom } : { x: event.clientX, y: event.clientY };
  menu.value = { ...spot, items, back: focused() };
}

export function openPopover(anchor: Element, content: () => ComponentChildren): void {
  popover.value = { anchor: anchor.getBoundingClientRect(), content, back: focused() };
}

export function closePopover(): void {
  const back = popover.value?.back;
  popover.value = null;
  back?.focus();
}

export function ask(wanted: Question): void { question.value = wanted; }

/** Whether something is over the page, so that keys belong to it. */
export const isCovered = (): boolean => menu.value !== null || popover.value !== null || question.value !== null;

export function Overlays() {
  return <>{menu.value && <MenuView key={menu.value} open={menu.value} />}{popover.value && <PopoverView open={popover.value} />}{question.value && <QuestionView open={question.value} />}</>;
}

/** Keeps a box inside of the window. */
function place(box: HTMLElement, x: number, y: number, above: number): void {
  const [width, height, edge] = [box.offsetWidth, box.offsetHeight, 8];
  box.style.left = `${Math.max(Math.min(x, innerWidth - width - edge), edge)}px`;
  box.style.top = `${y + height + edge > innerHeight ? Math.max(above - height, edge) : y}px`;
}

function MenuView({ open }: { open: OpenMenu }) {
  const [items, setItems] = useState(open.items);
  const box = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    if (box.current) place(box.current, open.x, open.y, open.y);
    box.current?.focus();
  }, [items]);
  const close = (): void => {
    menu.value = null;
    open.back?.focus();
  };
  const press = (event: KeyboardEvent): void => {
    const buttons = [...(box.current?.querySelectorAll<HTMLButtonElement>("button:enabled") ?? [])];
    const at = buttons.indexOf(document.activeElement as HTMLButtonElement);
    if (event.key === "ArrowDown") buttons[(at + 1) % buttons.length]?.focus();
    else if (event.key === "ArrowUp") buttons[(at <= 0 ? buttons.length : at) - 1]?.focus();
    else if (event.key === "Escape" || event.key === "Tab") close();
    else return;
    event.preventDefault();
    event.stopPropagation();
  };
  return (
    <div class="cover" onPointerDown={(event) => { if (event.target === event.currentTarget) close(); }} onContextMenu={(event) => { event.preventDefault(); close(); }}>
      <div class="menu floating" role="menu" tabIndex={-1} ref={box} onKeyDown={press}>
        {items.map((item, at) => item === "line" ? <hr key={at} /> : (
          <button
            key={at} type="button" role="menuitem" disabled={"disabled" in item && item.disabled}
            onClick={() => { if ("items" in item) setItems(item.items); else { close(); item.run(); } }}
          >
            <span class="menu-icon">{"checked" in item ? item.checked && <Icon name="done" size={14} /> : item.icon && <Icon name={item.icon} size={15} />}</span>
            <span>{item.title}</span>
            {"items" in item && <Icon name="forward" size={13} />}
          </button>
        ))}
      </div>
    </div>
  );
}

function PopoverView({ open }: { open: OpenPopover }) {
  const box = useRef<HTMLDivElement>(null);
  useLayoutEffect(() => {
    if (!box.current) return;
    place(box.current, open.anchor.right - box.current.offsetWidth, open.anchor.bottom + 8, open.anchor.top - 8);
    if (!box.current.contains(document.activeElement)) box.current.focus();
  }, [open]);
  return (
    <div class="cover" onPointerDown={(event) => { if (event.target === event.currentTarget) closePopover(); }}>
      <div class="popover floating" role="dialog" tabIndex={-1} ref={box} onKeyDown={(event) => { if (event.key === "Escape") { event.stopPropagation(); closePopover(); } }}>
        {open.content()}
      </div>
    </div>
  );
}

function QuestionView({ open }: { open: Question }) {
  const dialog = useRef<HTMLDialogElement>(null);
  useEffect(() => { dialog.current?.showModal(); }, []);
  const close = (): void => { question.value = null; };
  return (
    <dialog ref={dialog} class={names("question", "floating")} onClose={close} aria-labelledby="question-title">
      <strong id="question-title">{open.title}</strong>
      <p>{open.detail}</p>
      <div class="buttons">
        <MainButton quiet onClick={close}>{tr("Cancel")}</MainButton>
        <MainButton onClick={() => { close(); open.run(); }}>{open.action}</MainButton>
      </div>
    </dialog>
  );
}
