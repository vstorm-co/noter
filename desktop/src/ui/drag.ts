import type { RefObject } from "preact";
import { useEffect } from "preact/hooks";
import type { BoardState, Drag } from "../model/board";

/** A press that moves less than this is a click. */
const START = 5;
/** Near this edge the board scrolls under what is held. */
const EDGE = 48;
const SPEED = 12;

type Held = { picture: HTMLElement; dx: number; dy: number; width: number; height: number };

/// Dragging of cards and columns with the pointer. The place under the held thing opens at once; the file changes on release.
export function useBoardDrag(state: BoardState, board: RefObject<HTMLDivElement | null>): void {
  useEffect(() => {
    const root = board.current;
    if (!root) return;
    let press: { x: number; y: number; source: HTMLElement; kind: "card" | "column"; id: string } | undefined;
    let held: Held | undefined;
    let pointer = { x: 0, y: 0 };
    let frame = 0;

    const down = (event: PointerEvent): void => {
      if (event.button !== 0 || !(event.target instanceof Element) || event.target.closest("button, a, input, textarea") || state.drag.peek()) return;
      const card = event.target.closest<HTMLElement>("[data-card]");
      const header = card ? null : event.target.closest<HTMLElement>("[data-header]");
      const source = card ?? header?.closest<HTMLElement>("[data-column]");
      const id = card?.dataset["card"] ?? header?.dataset["header"];
      if (source && id) press = { x: event.clientX, y: event.clientY, source, kind: card ? "card" : "column", id };
    };

    const lift = (): void => {
      if (!press) return;
      const item = press.kind === "card" ? state.card(press.id) : state.column(press.id);
      if (!item) { press = undefined; return; }
      const box = press.source.getBoundingClientRect();
      const picture = press.source.cloneNode(true) as HTMLElement;
      picture.classList.add("held");
      picture.removeAttribute("data-card");
      picture.removeAttribute("data-column");
      picture.setAttribute("aria-hidden", "true");
      picture.inert = true;
      picture.style.width = `${box.width}px`;
      picture.style.height = `${box.height}px`;
      root.append(picture);
      held = { picture, dx: press.x - box.left, dy: press.y - box.top, width: box.width, height: box.height };
      state.drag.value = { kind: press.kind, id: press.id, column: "column" in item ? item.column : item.index, index: item.index };
      frame = requestAnimationFrame(scroll);
    };

    const move = (event: PointerEvent): void => {
      if (!press) return;
      pointer = { x: event.clientX, y: event.clientY };
      if (!held && Math.hypot(pointer.x - press.x, pointer.y - press.y) < START) return;
      if (!held) lift();
      event.preventDefault();
      follow();
    };

    /** Finds the place under the held thing. Its middle is compared, because the eye follows that. */
    const follow = (): void => {
      const drag = state.drag.peek();
      if (!held || !drag) return;
      const [left, top] = [pointer.x - held.dx, pointer.y - held.dy];
      held.picture.style.transform = `translate(${left}px, ${top}px)`;
      const columns = [...root.querySelectorAll<HTMLElement>("[data-column]")];
      let next: Drag;
      if (drag.kind === "column") {
        const middle = left + held.width / 2;
        next = { ...drag, index: columns.filter((column) => column.dataset["column"] !== drag.id && centre(column, "x") < middle).length };
      } else {
        const at = nearest(columns, pointer.x);
        if (at < 0) return;
        const middle = top + held.height / 2;
        const cards = [...columns[at]!.querySelectorAll<HTMLElement>("[data-card]")].filter((card) => card.dataset["card"] !== drag.id);
        next = { ...drag, column: at, index: cards.filter((card) => centre(card, "y") < middle).length };
      }
      if (next.column !== drag.column || next.index !== drag.index) state.drag.value = next;
    };

    const scroll = (): void => {
      if (!held) return;
      const columns = root.querySelector<HTMLElement>(".columns");
      const cards = [...root.querySelectorAll<HTMLElement>("[data-column]")][state.drag.peek()?.column ?? -1]?.querySelector<HTMLElement>(".cards");
      if (columns) nudge(columns, "x", pointer.x);
      if (cards && state.drag.peek()?.kind === "card") nudge(cards, "y", pointer.y);
      follow();
      frame = requestAnimationFrame(scroll);
    };

    const end = (drop: boolean): void => {
      press = undefined;
      if (!held) return;
      cancelAnimationFrame(frame);
      const { picture } = held;
      held = undefined;
      const drag = state.drag.peek();
      if (drop) state.drop();
      else state.drag.value = null;
      land(picture, drag && root.querySelector<HTMLElement>(`[data-${drag.kind}="${CSS.escape(drag.id)}"]`));
    };
    const up = (): void => end(true);
    const cancel = (): void => end(false);
    const key = (event: KeyboardEvent): void => { if (event.key === "Escape" && held) { event.preventDefault(); cancel(); } };

    root.addEventListener("pointerdown", down);
    addEventListener("pointermove", move);
    addEventListener("pointerup", up);
    addEventListener("pointercancel", cancel);
    addEventListener("keydown", key, true);
    return () => {
      cancel();
      root.removeEventListener("pointerdown", down);
      removeEventListener("pointermove", move);
      removeEventListener("pointerup", up);
      removeEventListener("pointercancel", cancel);
      removeEventListener("keydown", key, true);
    };
  }, []);
}

function centre(element: HTMLElement, side: "x" | "y"): number {
  const box = element.getBoundingClientRect();
  return side === "x" ? box.left + box.width / 2 : box.top + box.height / 2;
}

/** The column at a place, or the closest one. */
function nearest(columns: HTMLElement[], x: number): number {
  const distances = columns.map((column) => {
    const box = column.getBoundingClientRect();
    return Math.max(box.left - x, x - box.right, 0);
  });
  return distances.indexOf(Math.min(...distances));
}

function nudge(scroller: HTMLElement, side: "x" | "y", at: number): void {
  const box = scroller.getBoundingClientRect();
  const [first, last] = side === "x" ? [box.left, box.right] : [box.top, box.bottom];
  const step = at < first + EDGE ? -SPEED : at > last - EDGE ? SPEED : 0;
  if (step === 0) return;
  if (side === "x") scroller.scrollLeft += step;
  else scroller.scrollTop += step;
}

/** The picture flies to the place it was dropped at. */
function land(picture: HTMLElement, home: HTMLElement | null): void {
  if (!home || matchMedia("(prefers-reduced-motion: reduce)").matches) { picture.remove(); return; }
  const box = home.getBoundingClientRect();
  const flight = picture.animate({ transform: `translate(${box.left}px, ${box.top}px)`, boxShadow: "0 0 0 transparent" }, { duration: 160, easing: "ease-out" });
  flight.onfinish = flight.oncancel = () => picture.remove();
}
