import { sample } from "./sample";
import { expect, test } from "./app";

/// Pictures of the main screens, for looking at them. Run with `LOOK=<folder> npm run e2e -- look`.

const folder = process.env["LOOK"];
test.skip(!folder, "Pictures are made only when asked for");
test.use({ files: sample(), deviceScaleFactor: 2 });

for (const theme of ["light", "dark"] as const) {
  test(theme, async ({ app: { page } }, info) => {
    await page.emulateMedia({ colorScheme: theme });
    const shot = (name: string): Promise<unknown> => page.screenshot({ caret: "initial", path: `${folder}/${info.project.name}-${theme}-${name}.png` });
    await page.getByRole("button", { name: /^Trip to Lisbon/ }).first().click();
    await expect(page.locator(".cm-content")).toContainText("early spring");
    await page.waitForTimeout(300);
    await shot("note");
    await page.locator(".paper").evaluate((paper) => { paper.scrollTop = 500; });
    await page.waitForTimeout(200);
    await shot("note-below");
    await page.locator(".paper").evaluate((paper) => { paper.scrollTop = 0; });
    await page.locator(".cm-line", { hasText: "Four days" }).click();
    await page.keyboard.press("End");
    await page.keyboard.press("Enter");
    await page.keyboard.type("/");
    await shot("insert");
    await page.keyboard.press("Escape");
    await page.keyboard.press("Backspace");
    await page.keyboard.press("Backspace");
    await page.getByRole("button", { name: "Edit properties" }).click();
    await page.getByRole("button", { name: "Version history" }).click();
    await page.waitForTimeout(700);
    await shot("properties-history");
    await page.getByRole("button", { name: "Close panel" }).click();
    await page.keyboard.press("ControlOrMeta+k");
    await page.keyboard.type("re");
    await page.waitForTimeout(200);
    await shot("palette");
    await page.keyboard.press("Escape");
    await page.getByRole("button", { name: /^Today/ }).click();
    await page.getByRole("textbox", { name: "Add a task" }).fill("Send offer tomorrow 15:00");
    await page.waitForTimeout(200);
    await shot("today");
    await page.getByRole("button", { name: "Website", exact: true }).click();
    await expect(page.locator(".card").first()).toBeVisible();
    await page.waitForTimeout(200);
    await shot("board");
    await page.getByRole("button", { name: "What cards show" }).click();
    await shot("board-fields");
    await page.keyboard.press("Escape");
    await page.getByRole("button", { name: "Settings" }).click();
    await shot("settings");
    await page.getByRole("radio", { name: "Appearance" }).click();
    await shot("settings-appearance");
  });
}

test.describe("first screen", () => {
  test.use({ files: null });
  test("welcome", async ({ app: { page } }, info) => {
    await expect(page.getByRole("heading")).toBeVisible();
    await page.screenshot({ caret: "initial", path: `${folder}/${info.project.name}-light-welcome.png` });
    await page.getByRole("button", { name: /new folder/ }).click();
    await expect(page.locator(".cm-content")).toContainText("Click anywhere");
    await page.waitForTimeout(300);
    await page.screenshot({ caret: "initial", path: `${folder}/${info.project.name}-light-first-note.png` });
  });
});
