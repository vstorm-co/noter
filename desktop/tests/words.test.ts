import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import * as days from "../src/days";
import { language, tr } from "../src/i18n";
import polish from "../src/pl.json";
import { contains, folderOf, hasTag, titleOf } from "../src/text";

const root = join(import.meta.dirname, "..");
const sources = (folder: string): string => readdirSync(join(root, folder), { recursive: true, encoding: "utf8" })
  .filter((name) => /\.(tsx?|rs)$/.test(name)).map((name) => readFileSync(join(root, folder, name), "utf8")).join("\n");

describe("the table of translations", () => {
  // TypeScript refuses a text without a translation. This finds the ones nobody uses any more.
  it("has no text that is not used", () => {
    const code = sources("src") + sources("src-tauri/src");
    expect(Object.keys(polish).filter((text) => !code.includes(JSON.stringify(text)))).toEqual([]);
  });
  it("keeps the values", () => {
    const values = (text: string): string[] => (text.match(/\{\d\}/g) ?? []).sort();
    for (const [english, translated] of Object.entries(polish)) expect(values(translated), english).toEqual(values(english));
  });
  it("puts values where they belong", () => {
    language.value = "pl";
    expect(tr("Left to choose: {0}", 3)).toContain("3");
    language.value = "en";
    expect(tr("Left to choose: {0}", 3)).toBe("Left to choose: 3");
  });
});

describe("days", () => {
  const now = new Date(2026, 11, 30, 23, 30);
  it("move over months, years and changes of the clock", () => {
    expect(days.iso(now, 2)).toBe("2027-01-01");
    expect(days.iso(new Date(2026, 2, 28, 1), 1)).toBe("2026-03-29");
    expect(days.nextMonday(now)).toBe("2027-01-04");
    expect(days.nextMonday(new Date(2027, 0, 4))).toBe("2027-01-11");
  });
  it.each([
    ["2026-12-30", "15:00", "today 15:00"], ["2026-12-31", null, "tomorrow"], ["2026-12-29", null, "yesterday"], ["2027-01-02", null, "Saturday"],
    ["2026-11-02", null, "2 Nov"], ["2027-02-02", null, "2 Feb 2027"], ["2026-02-30", null, "2026-02-30"],
  ])("%s %s is %s", (day, time, expected) => expect(days.label(day, time, now)).toBe(expected));
});

describe("names", () => {
  it("come from paths", () => {
    expect([titleOf("a/b.c.md"), folderOf("a/b/c.md"), folderOf("c.md")]).toEqual(["b.c", "a/b", ""]);
  });
  it("are found without case and accents", () => {
    expect(contains("Żółta Łódź", "zolta lodz")).toBe(true);
    expect([hasTag(["Work/Plan"], "work"), hasTag(["workshop"], "work")]).toEqual([true, false]);
  });
});
