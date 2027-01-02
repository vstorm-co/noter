import type { Page } from "@playwright/test";
import { disagree, expect, test } from "./app";
import { sample } from "./sample";

const editor = (page: Page) => page.locator(".cm-content");
const show = async (page: Page, title: string): Promise<void> => {
  await page.locator(".note-row", { has: page.locator("strong", { hasText: title }) }).click();
  await expect(page.getByRole("textbox", { name: "Title" })).toHaveValue(title);
};

test.describe("first screen", () => {
  test.use({ files: null });
  test("makes a folder with a note that can be ticked", async ({ app: { page, notes } }) => {
    await page.getByRole("combobox", { name: "Language" }).selectOption("pl");
    await expect(page.getByRole("heading")).toHaveText("Witaj w Noterze");
    await page.getByRole("combobox", { name: "Język" }).selectOption("en");
    await page.getByRole("button", { name: /Start with a new folder/ }).click();
    await page.getByRole("checkbox", { name: "Open task" }).first().click();
    await expect.poll(() => notes.read("Start here.md")).toContain("- [x] Tick this box");
  });
});

test.describe("notes", () => {
  test.use({ files: sample() });

  test("saves what is typed and joins it with a change from outside", async ({ app: { page, notes } }) => {
    await show(page, "Bread");
    await page.locator(".cm-line", { hasText: "Flour," }).click();
    await page.keyboard.press("End");
    await page.keyboard.type(" Slowly.");
    await expect.poll(() => notes.read("Recipes/Bread.md")).toContain("salt and time. Slowly.");
    notes.write("Recipes/Bread.md", notes.read("Recipes/Bread.md").replace("10 g salt", "12 g salt"));
    await expect(editor(page)).toContainText("12 g salt");
    await expect(editor(page)).toContainText("Slowly.");
  });

  test("turns a word after @ into the date, and undo brings it back", async ({ app: { page, notes } }) => {
    const day = (adding: number): Promise<string> => page.evaluate((days) => { const d = new Date(); d.setDate(d.getDate() + days); return [d.getFullYear(), d.getMonth() + 1, d.getDate()].map((part) => String(part).padStart(2, "0")).join("-"); }, adding);
    await show(page, "Bread");
    await page.locator(".cm-line", { hasText: "Flour," }).click();
    await page.keyboard.press("End");
    await page.keyboard.type(" From @today to @jutro, a@today");
    await expect.poll(() => notes.read("Recipes/Bread.md")).toContain(`From ${await day(0)} to ${await day(1)}, a@today`);
    await page.keyboard.press("Enter");
    await page.keyboard.type("- [ ] Bake @tomorrow");
    await page.keyboard.press("Enter");
    await expect.poll(() => notes.read("Recipes/Bread.md")).toContain(`- [ ] Bake 📅 ${await day(1)}\n- [ ] `);
    await page.keyboard.press("ControlOrMeta+z");
    await expect.poll(() => notes.read("Recipes/Bread.md")).toContain("- [ ] Bake @tomorrow\n- [ ] ");
  });

  test("asks when two changes do not fit, and loses neither", async ({ app: { page, notes } }) => {
    await show(page, "Bread");
    await disagree(page, notes, "Recipes/Bread.md", "500 g flour", " wholemeal", "550 g flour");
    await expect(page.getByRole("heading", { name: "This note was changed in two places" })).toBeVisible();
    expect(notes.read("Recipes/Bread.md")).toContain("550 g flour");
    await expect(page.getByRole("button", { name: "Save" })).toBeDisabled();
    await page.getByRole("button", { name: "Keep Both" }).click();
    await page.getByRole("button", { name: "Save" }).click();
    await expect.poll(() => notes.read("Recipes/Bread.md")).toContain("500 g flour wholemeal\n- 550 g flour");
    await expect(editor(page)).toContainText("wholemeal");
  });

  test("keeps a name that is written in the same moment as the note opens", async ({ app: { page, notes } }) => {
    await show(page, "Bread");
    // A slow computer draws the note late. What is typed before that must stay.
    await page.evaluate(() => {
      new MutationObserver((_, watching) => {
        const field = document.querySelector<HTMLTextAreaElement>("textarea.title");
        if (!field || field.value !== "Places to see") return;
        watching.disconnect();
        field.value = "Places";
        field.dispatchEvent(new Event("input", { bubbles: true }));
      }).observe(document.body, { childList: true, subtree: true });
    });
    await page.locator(".note-row", { has: page.locator("strong", { hasText: "Places to see" }) }).click();
    await page.waitForTimeout(300);
    await expect(page.getByRole("textbox", { name: "Title" })).toHaveValue("Places");
    await page.getByRole("textbox", { name: "Title" }).press("Enter");
    await expect.poll(() => notes.has("Places.md")).toBe(true);
  });

  test("creates, renames with links, moves, deletes and restores", async ({ app: { page, notes } }) => {
    await page.getByRole("button", { name: /^New note/ }).click();
    await expect(page.getByRole("textbox", { name: "Title" })).toHaveValue("Untitled");
    await expect(editor(page)).toBeFocused();
    await page.keyboard.type("First line");
    await expect.poll(() => notes.has("Untitled.md") && notes.read("Untitled.md")).toContain("First line");

    await show(page, "Places to see");
    await page.getByRole("textbox", { name: "Title" }).fill("Places");
    await page.keyboard.press("Enter");
    await expect.poll(() => notes.has("Places.md")).toBe(true);
    await expect.poll(() => notes.read("Trip to Lisbon.md")).toContain("[[Places]]");
    await expect(page.locator(".note-row strong", { hasText: "Places" })).toHaveText("Places");

    await page.locator(".note-row", { has: page.locator("strong", { hasText: "Places" }) }).click({ button: "right" });
    await page.getByRole("menuitem", { name: "Move to", exact: true }).click();
    await page.getByRole("menuitem", { name: "Work" }).click();
    await expect.poll(() => notes.has("Work/Places.md")).toBe(true);

    await page.locator(".note-row", { has: page.locator("strong", { hasText: "Places" }) }).click({ button: "right" });
    await page.getByRole("menuitem", { name: "Move to Trash" }).click();
    await expect.poll(() => notes.has("Work/Places.md")).toBe(false);
    await page.getByRole("button", { name: /^Trash/ }).click();
    await page.getByRole("button", { name: "Restore" }).click();
    await expect.poll(() => notes.has("Work/Places.md")).toBe(true);
    await expect(page.getByRole("textbox", { name: "Title" })).toHaveValue("Places");
  });

  test("moves a note dropped on a folder", async ({ app: { page, notes } }) => {
    await page.locator(".note-row", { hasText: "Reading list" }).dragTo(page.getByRole("button", { name: /^Recipes/ }));
    await expect.poll(() => notes.has("Recipes/Reading list.md")).toBe(true);
  });

  test("hides signs away from the caret and continues lists", async ({ app: { page, notes } }) => {
    await show(page, "Trip to Lisbon");
    const heading = page.locator(".cm-line", { hasText: "Before we go" });
    await expect(heading).toHaveText("Before we go");
    await heading.click();
    await expect(heading).toHaveText("## Before we go");

    await show(page, "Bread");
    await page.locator(".cm-line", { hasText: "10 g salt" }).click();
    await page.keyboard.press("End");
    await page.keyboard.press("Enter");
    await page.keyboard.type("yeast");
    await page.keyboard.press("Enter");
    await page.keyboard.press("Tab");
    await page.keyboard.type("fresh");
    await page.keyboard.press("Enter");
    await page.keyboard.press("Enter");
    await page.keyboard.press("Enter");
    await page.keyboard.type("/zad");
    await expect(page.getByRole("option")).toHaveText(["Task/task"]);
    await page.keyboard.press("Enter");
    await page.keyboard.type("bake");
    await expect.poll(() => notes.read("Recipes/Bread.md")).toContain("- 10 g salt\n- yeast\n  - fresh\n- [ ] bake");
    await page.keyboard.press("ControlOrMeta+z");
    await expect(editor(page)).not.toContainText("bake");
  });

  test("links notes from the menu and opens them", async ({ app: { page, notes } }) => {
    await show(page, "Bread");
    await page.locator(".cm-line", { hasText: "Flour," }).click();
    await page.keyboard.press("End");
    await page.keyboard.type(" [[weekl");
    await page.keyboard.press("Enter");
    await expect.poll(() => notes.read("Recipes/Bread.md")).toContain("[[Weekly review]]");
    await page.locator(".cm-line", { hasText: "500 g" }).click();
    await page.locator(".md-link", { hasText: "Weekly review" }).click();
    await expect(page.getByRole("textbox", { name: "Title" })).toHaveValue("Weekly review");
    await page.locator(".backlinks button", { hasText: "Bread" }).click();
    await expect(page.getByRole("textbox", { name: "Title" })).toHaveValue("Bread");
  });

  test("finds text, tags and words in a note", async ({ app: { page } }) => {
    await page.keyboard.press("ControlOrMeta+k");
    await expect(page.getByRole("combobox")).toBeFocused();
    await page.keyboard.type("miradouro");
    await expect(page.getByRole("option").first()).toContainText("Places to see");
    await page.keyboard.press("Enter");
    await expect(page.getByRole("textbox", { name: "Title" })).toHaveValue("Places to see");
    await page.getByRole("button", { name: /^books/ }).click();
    await expect(page.locator(".note-row")).toHaveCount(1);
    await editor(page).click();
    await page.keyboard.press("ControlOrMeta+f");
    await page.keyboard.type("factory");
    await expect(page.locator(".cm-searchMatch")).toHaveCount(1);
  });

  test("edits properties and goes back to a version", async ({ app: { page, notes } }) => {
    await show(page, "Reading list");
    await page.getByRole("button", { name: "Edit properties" }).click();
    await page.getByRole("textbox", { name: "Tags" }).fill("trav");
    await page.getByRole("button", { name: "travel", exact: true }).click();
    await expect.poll(() => notes.read("Reading list.md")).toMatch(/books[\s\S]*travel[\s\S]*---/);
    await page.getByRole("button", { name: "Add property" }).click();
    await page.getByRole("textbox", { name: "Name of the property" }).fill("rating");
    await page.keyboard.press("Enter");
    await page.getByRole("textbox", { name: "rating" }).fill("5");
    await page.keyboard.press("Enter");
    await expect.poll(() => notes.read("Reading list.md")).toContain("rating: 5");
    await page.getByRole("button", { name: "Version history" }).click();
    await expect(page.locator(".diff-line.added", { hasText: "rating" }).first()).toBeVisible();
    await page.locator(".versions button").last().click();
    await page.getByRole("button", { name: "Restore" }).click();
    await expect.poll(() => notes.read("Reading list.md")).not.toContain("rating");
  });

  test("shows a picture and never runs what a note holds", async ({ app: { page, notes } }) => {
    const pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==";
    notes.write("Bad.md", "<img src=x onerror=\"document.title='run'\"> <script>document.title='run'</script>\n\n[click](javascript:document.title='run')\n\n![[dot.png]]\n\n![out](https://example.com/a.png)\n");
    const outside: string[] = [];
    page.on("request", (request) => { if (!/^(http:\/\/127\.0\.0\.1|blob:)/.test(request.url())) outside.push(request.url()); });
    const { writeFileSync } = await import("node:fs");
    writeFileSync(`${notes.folder}/dot.png`, Buffer.from(pixel, "base64"));
    await show(page, "Bad");
    await expect(page.locator(".md-picture img")).toHaveCount(1);
    await expect(page.locator(".md-picture img")).toHaveAttribute("src", /^blob:/);
    await expect(editor(page)).toContainText("<script>");
    await page.locator(".md-link", { hasText: "click" }).click();
    await expect(page.getByRole("status")).toContainText("only web pages and mail");
    expect(await page.title()).toBe("Noter");
    expect(outside).toEqual([]);
  });

  test("remembers settings", async ({ app: { page } }) => {
    await page.getByRole("button", { name: "Settings" }).click();
    await page.getByRole("combobox", { name: "Language" }).selectOption("pl");
    await page.getByRole("radio", { name: "Wygląd" }).click();
    await page.getByRole("radio", { name: "Ciemny" }).click();
    await page.getByRole("slider", { name: "Wielkość tekstu" }).fill("20");
    await page.waitForTimeout(600);
    await page.reload();
    await expect(page.getByRole("button", { name: /^Dziś/ })).toBeVisible();
    await expect(page.locator("html")).toHaveAttribute("data-theme", "dark");
    expect(await page.locator(".cm-scroller").evaluate((text) => getComputedStyle(text).fontSize)).toBe("20px");
  });

  test("saves before the window closes", async ({ app: { page, notes } }) => {
    await show(page, "Bread");
    await page.locator(".cm-line", { hasText: "Flour," }).click();
    await page.keyboard.press("End");
    await page.keyboard.type(" Last words");
    await page.route("**/ipc/close_window", async (route) => {
      expect(notes.read("Recipes/Bread.md")).toContain("Last words");
      expect(route.request().postDataJSON()).toEqual({ saved: true, quit: false });
      await route.fulfill({ contentType: "application/json", body: "null" });
    });
    const closed = page.waitForResponse("**/ipc/close_window");
    await page.evaluate(() => (window as unknown as { noterTest: { emit: (name: string, payload: unknown) => void } }).noterTest.emit("close-requested", false));
    await closed;
  });
});

test.describe("tasks and boards", () => {
  test.use({ files: sample() });

  test("adds a task by typing, completes it, takes it back and moves it", async ({ app: { page, notes } }) => {
    await page.getByRole("button", { name: /^Today/ }).click();
    await page.getByRole("textbox", { name: "Add a task" }).fill("Water the plants tomorrow 15:00");
    await page.keyboard.press("Enter");
    await expect.poll(() => notes.read("Tasks.md")).toMatch(/- \[ \] Water the plants .*15:00/);
    const row = page.locator(".task", { hasText: "Water the plants" });
    await row.getByRole("checkbox").click();
    await expect.poll(() => notes.read("Tasks.md")).toContain("- [x] Water the plants");
    await page.getByRole("button", { name: "Undo" }).click();
    await expect.poll(() => notes.read("Tasks.md")).toContain("- [ ] Water the plants");
    await row.hover();
    await row.getByRole("button", { name: "Move" }).click();
    await page.getByRole("menuitem", { name: "Today" }).click();
    await expect(page.locator(".today section", { hasText: "Send the offer" }).locator(".task", { hasText: "Water the plants" })).toBeVisible();
  });

  test("drags cards and columns", async ({ app: { page, notes } }) => {
    // Room for three columns, as a drag has to begin on the screen.
    await page.setViewportSize({ width: 1500, height: 780 });
    await page.getByRole("button", { name: "Website", exact: true }).click();
    const drag = async (from: string, to: string): Promise<void> => {
      const [start, end] = [await page.locator(from).boundingBox(), await page.locator(to).boundingBox()];
      await page.mouse.move(start!.x + start!.width - 40, start!.y + 14);
      await page.mouse.down();
      await page.mouse.move(end!.x + end!.width - 40, end!.y - 4, { steps: 12 });
      await page.mouse.up();
    };
    await drag('.card:has-text("Choose photographs")', '.card:has-text("Move the domain")');
    await expect.poll(() => notes.read("Website.md")).toMatch(/\*\*Complete\*\*\n- \[x\] Choose photographs ⏫\n- \[x\] Move the domain/);
    await expect(page.locator(".held")).toHaveCount(0);
    await drag('[data-column*="Done"] > header', '[data-column*="To do"] > header');
    await expect.poll(() => notes.read("Website.md")).toMatch(/## Done[\s\S]*## To do[\s\S]*## In progress/);
    await page.locator(".board").press("ControlOrMeta+z");
    await expect.poll(() => notes.read("Website.md")).toMatch(/## To do[\s\S]*## In progress[\s\S]*## Done/);
  });

  test("writes cards and opens a linked note beside the board", async ({ app: { page, notes } }) => {
    await page.getByRole("button", { name: "Website", exact: true }).click();
    await page.locator(".board-column", { hasText: "In progress" }).locator(".add").click();
    await expect(page.getByRole("textbox", { name: "New card" })).toBeFocused();
    await page.keyboard.type("Second card");
    await page.keyboard.press("Enter");
    await page.keyboard.type("Third card");
    await page.keyboard.press("Enter");
    await page.keyboard.press("Escape");
    await expect.poll(() => notes.read("Website.md")).toMatch(/Second card\n- \[ \] Third card/);
    await page.locator(".card", { hasText: "Second card" }).dblclick();
    await expect(page.getByRole("textbox", { name: "Edit card" })).toBeFocused();
    await page.keyboard.type(" changed");
    await page.keyboard.press("Enter");
    await expect.poll(() => notes.read("Website.md")).toContain("Second card changed");
    await page.locator(".card a", { hasText: "the trip" }).click();
    await expect(page.locator(".beside").getByRole("textbox", { name: "Title" })).toHaveValue("Trip to Lisbon");
    await expect(page.locator(".card").first()).toBeVisible();
  });
});

test.describe("quick capture", () => {
  test.use({ files: sample() });
  test("saves a task or a note", async ({ app: { page, notes, address } }) => {
    await page.route("**/ipc/hide_capture", (route) => route.fulfill({ contentType: "application/json", body: "null" }));
    await page.goto(`${address}/capture.html`);
    await expect(page.getByRole("textbox")).toBeFocused();
    await page.keyboard.type("Buy stamps tomorrow");
    await expect(page.getByRole("radio", { name: "Task" })).toHaveAttribute("aria-checked", "true");
    await page.keyboard.press("Enter");
    await expect.poll(() => notes.read("Tasks.md")).toContain("Buy stamps 📅");
    await expect(page.getByRole("textbox")).toHaveValue("");
    await page.keyboard.type("An idea");
    await page.keyboard.press("Shift+Enter");
    await page.keyboard.type("with more words");
    await page.keyboard.press("Enter");
    await expect.poll(() => notes.has("An idea.md") && notes.read("An idea.md")).toContain("with more words");
  });
});
