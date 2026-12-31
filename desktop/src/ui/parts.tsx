import type { ComponentChildren, RefObject } from "preact";
import { useEffect, useLayoutEffect, useRef } from "preact/hooks";
import { Icon, type IconName } from "./icons";

export type Children = { children?: ComponentChildren };

/** Joins class names and leaves out those that do not apply. */
export const names = (...all: (string | false | null | undefined)[]): string => all.filter(Boolean).join(" ");

type IconButtonProps = { icon: IconName; label: string; active?: boolean; small?: boolean; onClick: (event: MouseEvent) => void };

export function IconButton({ icon, label, active = false, small = false, onClick }: IconButtonProps) {
  return (
    <button type="button" class={names("icon-button", small && "small")} title={label} aria-label={label} aria-pressed={active || undefined} onClick={onClick}>
      <Icon name={icon} size={small ? 14 : 17} />
    </button>
  );
}

type MainButtonProps = Children & { quiet?: boolean; disabled?: boolean; onClick: () => void };

export function MainButton({ quiet = false, disabled = false, onClick, children }: MainButtonProps) {
  return <button type="button" class={names("main-button", quiet && "quiet")} disabled={disabled} onClick={onClick}>{children}</button>;
}

/** Buttons that float over a page. */
export function Group({ children }: Children) {
  return <div class="group floating">{children}</div>;
}

type ChoiceProps<Value> = { label: string; value: Value; options: readonly (readonly [Value, string])[]; wide?: boolean; onChange: (value: Value) => void };

/** A few options side by side. Arrow keys move between them, as in any group of radio buttons. */
export function Choice<Value extends string | number | boolean>({ label, value, options, wide = false, onChange }: ChoiceProps<Value>) {
  const at = Math.max(options.findIndex(([option]) => option === value), 0);
  const press = (event: KeyboardEvent): void => {
    const step = event.key === "ArrowRight" ? 1 : event.key === "ArrowLeft" ? -1 : 0;
    const next = step === 0 ? undefined : options[(at + step + options.length) % options.length];
    if (!next) return;
    event.preventDefault();
    onChange(next[0]);
    const buttons = (event.currentTarget as HTMLElement).querySelectorAll("button");
    buttons[(at + step + options.length) % options.length]?.focus();
  };
  return (
    <div class={names("choice", wide && "wide")} role="radiogroup" aria-label={label} onKeyDown={press}>
      {options.map(([option, name]) => (
        <button key={String(option)} type="button" role="radio" aria-checked={option === value} tabIndex={option === value ? 0 : -1} onClick={() => onChange(option)}>{name}</button>
      ))}
    </div>
  );
}

type SelectProps<Value extends string> = { label: string; value: Value; options: readonly (readonly [Value, string])[]; onChange: (value: Value) => void };

/** One of several options, in the menu of the system. */
export function Select<Value extends string>({ label, value, options, onChange }: SelectProps<Value>) {
  return (
    <span class="select">
      <select aria-label={label} value={value} onChange={(event) => { const next = options[event.currentTarget.selectedIndex]; if (next) onChange(next[0]); }}>
        {options.map(([option, name]) => <option key={option} value={option}>{name}</option>)}
      </select>
      <Icon name="down" size={12} />
    </span>
  );
}

export function Switch({ label, on, onChange }: { label: string; on: boolean; onChange: (on: boolean) => void }) {
  return <button type="button" class="switch" role="switch" aria-checked={on} aria-label={label} onClick={() => onChange(!on)}><span /></button>;
}

type EmptyProps = { icon: IconName; title: string; detail?: string; action?: { name: string; run: () => void } };

export function EmptyState({ icon, title, detail, action }: EmptyProps) {
  return (
    <div class="empty">
      <Icon name={icon} size={30} />
      <strong>{title}</strong>
      {detail && <p>{detail}</p>}
      {action && <MainButton quiet onClick={action.run}>{action.name}</MainButton>}
    </div>
  );
}

export function Pill({ icon, text, strong = false, filled = false }: { icon?: IconName | undefined; text: string; strong?: boolean; filled?: boolean }) {
  return <span class={names("pill", strong && "strong")}>{icon && <Icon name={icon} size={11} filled={filled} />}<span>{text}</span></span>;
}

export function Tick({ done, label, onClick }: { done: boolean; label: string; onClick: () => void }) {
  return (
    <button type="button" class="tick-button" role="checkbox" aria-checked={done} aria-label={label} onClick={onClick}>
      <span class="tick" aria-checked={done}>{done && <Icon name="done" size={11} />}</span>
    </button>
  );
}

type FieldProps = {
  value: string;
  class?: string;
  placeholder?: string;
  role?: "combobox";
  "aria-label"?: string;
  "aria-expanded"?: boolean;
  "aria-controls"?: string;
  "aria-activedescendant"?: string;
  onFocus?: () => void;
  onBlur?: () => void;
  onKeyDown?: (event: KeyboardEvent) => void;
  onInput: (text: string) => void;
  onEnter?: () => void;
  onEscape?: () => void;
  focused?: boolean;
  inputRef?: RefObject<HTMLInputElement | null>;
};

/** One line of text. */
export function Field({ onInput, onEnter, onEscape, focused = false, inputRef, onKeyDown, ...rest }: FieldProps) {
  const own = useRef<HTMLInputElement>(null);
  const ref = inputRef ?? own;
  useLayoutEffect(() => { if (focused) ref.current?.focus(); }, [focused]);
  return (
    <input
      ref={ref} type="text" spellcheck={false} autocomplete="off" {...rest}
      onInput={(event) => onInput(event.currentTarget.value)}
      onKeyDown={(event) => {
        // The key that ends the writing of a letter, as in Japanese, is not meant for the field.
        if (event.isComposing) return;
        if (event.key === "Enter" && onEnter) { event.preventDefault(); onEnter(); }
        else if (event.key === "Escape" && onEscape) { event.preventDefault(); event.stopPropagation(); onEscape(); }
        else onKeyDown?.(event);
      }}
    />
  );
}

/** Several lines in a field that is as tall as its text. */
export function GrowingField({ value, onInput, onKeyDown, onBlur, label, placeholder, focused = false, className }: {
  value: string; onInput: (text: string) => void; onKeyDown?: (event: KeyboardEvent) => void; onBlur?: () => void;
  label: string; placeholder?: string; focused?: boolean; className?: string;
}) {
  const ref = useRef<HTMLTextAreaElement>(null);
  useLayoutEffect(() => {
    const field = ref.current;
    if (!field) return;
    field.style.height = "0";
    field.style.height = `${field.scrollHeight}px`;
  });
  useEffect(() => {
    const field = ref.current;
    if (!focused || !field) return;
    field.focus();
    field.setSelectionRange(field.value.length, field.value.length);
  }, [focused]);
  return (
    <textarea
      ref={ref} class={names("growing", className)} rows={1} value={value} aria-label={label} placeholder={placeholder}
      onInput={(event) => onInput(event.currentTarget.value)}
      onKeyDown={(event) => { if (!event.isComposing) onKeyDown?.(event); }}
      onBlur={() => onBlur?.()}
    />
  );
}

/** Drags the border between two columns. Arrow keys work too. */
export function Divider({ width, range, trailing = false, line = true, label, onChange }: {
  width: number; range: readonly [number, number]; trailing?: boolean; line?: boolean; label: string; onChange: (width: number) => void;
}) {
  const set = (wanted: number): void => onChange(Math.round(Math.min(Math.max(wanted, range[0]), range[1])));
  return (
    <div
      class={names("divider", line && "line")} role="separator" aria-orientation="vertical" aria-label={label} tabIndex={0}
      aria-valuenow={width} aria-valuemin={range[0]} aria-valuemax={range[1]}
      onKeyDown={(event) => {
        const step = event.key === "ArrowLeft" ? -16 : event.key === "ArrowRight" ? 16 : 0;
        if (step !== 0) { event.preventDefault(); set(width + (trailing ? -step : step)); }
      }}
      onPointerDown={(event) => {
        const handle = event.currentTarget;
        const start = event.clientX;
        handle.setPointerCapture(event.pointerId);
        handle.onpointermove = (move) => set(width + (move.clientX - start) * (trailing ? -1 : 1));
        handle.onlostpointercapture = () => { handle.onpointermove = null; };
        event.preventDefault();
      }}
    />
  );
}
