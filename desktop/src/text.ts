export function fileName(path: string): string {
  return path.slice(path.lastIndexOf("/") + 1);
}

/** The name of a note as the user sees it. */
export function titleOf(path: string): string {
  return fileName(path).replace(/\.md$/i, "");
}

export function folderOf(path: string): string {
  return path.slice(0, Math.max(path.lastIndexOf("/"), 0));
}

/** Without case and accents, so that `dzis` finds `Dziś`. */
export function plain(text: string): string {
  return text.toLowerCase().replaceAll("ł", "l").normalize("NFD").replace(/\p{M}/gu, "");
}

export function contains(text: string, typed: string): boolean {
  return plain(text).includes(plain(typed));
}

export function hasTag(tags: string[], wanted: string): boolean {
  const tag = wanted.toLowerCase();
  return tags.some((own) => own.toLowerCase() === tag || own.toLowerCase().startsWith(`${tag}/`));
}

/** True for a picture that a page can show. */
export function isPicture(name: string): boolean {
  return /\.(png|jpe?g|gif|webp|bmp)$/i.test(name);
}
