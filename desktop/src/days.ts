import { language, locale, tr } from "./i18n";

/// Days as ISO text in the time zone of the user, the form used in notes and by the core.

const two = (value: number): string => String(value).padStart(2, "0");

export function iso(date = new Date(), adding = 0): string {
  // Noon exists on every day, also when the clocks change.
  const day = new Date(date.getFullYear(), date.getMonth(), date.getDate() + adding, 12);
  return `${String(day.getFullYear()).padStart(4, "0")}-${two(day.getMonth() + 1)}-${two(day.getDate())}`;
}

export function nextMonday(from = new Date()): string {
  return iso(from, ((8 - from.getDay()) % 7) || 7);
}

/** Nothing when there is no such day. */
export function parse(text: string): Date | undefined {
  const parts = /^(\d{4})-(\d{2})-(\d{2})$/.exec(text);
  if (!parts) return undefined;
  const date = new Date(Number(parts[1]), Number(parts[2]) - 1, Number(parts[3]), 12);
  return iso(date) === text ? date : undefined;
}

const formats = new Map<string, Intl.DateTimeFormat>();

/** Making a format takes far longer than using it. */
export function format(date: Date, options: Intl.DateTimeFormatOptions): string {
  const key = language.value + JSON.stringify(options);
  let found = formats.get(key);
  if (!found) formats.set(key, (found = new Intl.DateTimeFormat(locale(), options)));
  return found.format(date);
}

/** "today 15:00", "Friday" or "12 Jan". Text that is not a day stays as it is. */
export function label(day: string, time?: string | null, now = new Date()): string {
  const date = parse(day);
  if (!date) return day;
  const today = new Date(now.getFullYear(), now.getMonth(), now.getDate(), 12);
  const days = Math.round((date.getTime() - today.getTime()) / 86_400_000);
  let name: string;
  if (days === -1) name = tr("yesterday");
  else if (days === 0) name = tr("today");
  else if (days === 1) name = tr("tomorrow");
  else if (days > 1 && days < 7) name = format(date, { weekday: "long" });
  else if (date.getFullYear() === now.getFullYear()) name = format(date, { day: "numeric", month: "short" });
  else name = format(date, { day: "numeric", month: "short", year: "numeric" });
  return time ? `${name} ${time}` : name;
}

/** The hour today, the date before that. */
export function changed(ms: number, now = new Date()): string {
  const date = new Date(ms);
  const day = iso(date);
  if (day === iso(now)) return format(date, { hour: "2-digit", minute: "2-digit" });
  return day === iso(now, -1) ? tr("yesterday") : format(date, { day: "numeric", month: "short" });
}

export function moment(ms: number): string {
  return format(new Date(ms), { day: "numeric", month: "short", year: "numeric", hour: "2-digit", minute: "2-digit" });
}
