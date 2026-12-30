import { expect, test } from "./app";

/// Writing in a very long note. The limits are loose, because the machines of the tests are slow; the printed numbers say more.

const LINES = 10_000;
const text = Array.from({ length: LINES }, (_, at) => {
  switch (at % 10) {
    case 0: return `## Part ${at / 10}`;
    case 1: return "";
    case 2: return `- [ ] Task ${at} 📅 2026-12-30 🕒 15:00 #tag`;
    case 3: return `- item with **bold** and [[Note ${at}|a link]]`;
    case 4: return "> a quoted line with `code`";
    case 5: return at % 100 === 5 ? "```" : `${at}. numbered`;
    default: return `Ordinary words about something, line ${at}, with *a little* emphasis and ==a mark== at the end of it.`;
  }
}).join("\n");

test.use({ files: { "Long.md": text } });

test("stays quick in 10,000 lines", async ({ app: { page, notes } }, info) => {
  const middle = page.locator(".cm-line", { hasText: "line 5007," });
  await page.locator(".cm-line").first().waitFor();
  // Scrolled in steps, as the heights of lines far away are only guessed.
  await expect(async () => {
    await page.locator(".paper").evaluate((paper) => { paper.scrollTop = paper.scrollHeight / 2; });
    const near = Number(/\d{4}/.exec((await page.locator(".cm-line", { hasText: /line \d{4},/ }).first().textContent())!)![0]);
    await page.locator(".paper").evaluate((paper, by) => { paper.scrollTop += by * 27; }, 5007 - near);
    // The heights settle while the note is still being read, and the line can leave the screen again. Then it is looked for once more.
    await middle.click({ timeout: 1000 });
  }).toPass();
  await page.keyboard.press("End");

  // The time a key press takes until the page is drawn again, measured inside of the page.
  await page.evaluate(() => {
    const times: number[] = [];
    Object.assign(window, { times });
    document.addEventListener("keydown", () => {
      const start = performance.now();
      const channel = new MessageChannel();
      channel.port1.onmessage = () => times.push(performance.now() - start);
      requestAnimationFrame(() => channel.port2.postMessage(null));
    }, true);
    // The part of it that belongs to the editor and not to waiting for the screen.
    const work: number[] = [];
    Object.assign(window, { work });
    let began = 0;
    document.addEventListener("beforeinput", () => { began = performance.now(); }, true);
    new MutationObserver(() => { if (began) work.push(performance.now() - began); began = 0; }).observe(document.querySelector(".cm-content")!, { childList: true, characterData: true, subtree: true });
  });
  const typed = " and here someone goes on writing a sentence or two with **bold** words in it";
  await page.keyboard.type(typed, { delay: 25 });
  await page.keyboard.press("Enter");
  await page.keyboard.type("- a list 📅 2026-12-31 begins", { delay: 25 });
  const [frames, work] = await page.evaluate(() => { const { times, work } = window as unknown as { times: number[]; work: number[] }; return [times, work]; });
  const at = (list: number[], share: number): number => [...list].sort((a, b) => a - b)[Math.floor((list.length - 1) * share)]!;
  const shown = (list: number[]): string => `median ${at(list, 0.5).toFixed(1)} ms, 95% ${at(list, 0.95).toFixed(1)} ms, longest ${at(list, 1).toFixed(1)} ms (${list.length})`;
  console.log(`${info.project.name}: until drawn: ${shown(frames)}; editor: ${shown(work)}`);
  expect(at(frames, 0.5)).toBeLessThan(50);
  expect(await page.locator(".cm-line").count()).toBeLessThan(400);
  await expect.poll(() => notes.read("Long.md")).toContain(typed.trim());
});
