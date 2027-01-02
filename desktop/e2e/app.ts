import { type ChildProcess, spawn } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { test as base, expect, type Page } from "@playwright/test";

/// The built pages with the real commands of the app, on a folder that exists only for one test.

const PROGRAM = join(import.meta.dirname, "../src-tauri/target/debug/examples", process.platform === "win32" ? "bridge.exe" : "bridge");

export type Notes = {
  folder: string;
  read: (path: string) => string;
  write: (path: string, text: string) => void;
  has: (path: string) => boolean;
};

export type App = { page: Page; notes: Notes; address: string };

function freePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const server = createServer().once("error", reject).listen(0, "127.0.0.1", () => {
      const address = server.address();
      server.close(() => (typeof address === "object" && address ? resolve(address.port) : reject(new Error("no port"))));
    });
  });
}

/** What the window of the app gives to its page. */
function internals(): void {
  const callbacks = new Map<number, (event: unknown) => void>();
  const listeners = new Map<string, number[]>();
  let last = 0;
  const calls: string[] = [];
  const emit = (event: string, payload: unknown): void => { for (const id of listeners.get(event) ?? []) callbacks.get(id)?.({ event, id, payload }); };
  const invoke = async (command: string, args: unknown = {}, options?: { headers?: Record<string, string> }): Promise<unknown> => {
    if (command === "plugin:event|listen") {
      const { event, handler } = args as { event: string; handler: number };
      listeners.set(event, [...(listeners.get(event) ?? []), handler]);
      return handler;
    }
    calls.push(command);
    const raw = args instanceof Uint8Array;
    const answer = await fetch(`/ipc/${command}`, {
      method: "POST",
      headers: raw ? { "content-type": "application/octet-stream", ...options?.headers } : {},
      body: raw ? (args as Uint8Array<ArrayBuffer>) : JSON.stringify(args),
    });
    if (answer.status === 422) throw await answer.json();
    if (!answer.ok) throw new Error(await answer.text());
    return answer.headers.get("content-type") === "application/json" ? answer.json() : answer.arrayBuffer();
  };
  let seen = "0";
  setInterval(() => void fetch("/changes").then((answer) => answer.text()).then((count) => {
    if (count !== seen) emit("notes-changed", null);
    seen = count;
  }, () => undefined), 150);
  Object.assign(window, {
    __TAURI_INTERNALS__: { invoke, transformCallback: (run: (event: unknown) => void) => { callbacks.set(++last, run); return last; } },
    noterTest: { emit, calls },
  });
}

export async function start(page: Page, files: Record<string, string> | null): Promise<App & { stop: () => void }> {
  const root = mkdtempSync(join(tmpdir(), "noter-e2e-"));
  const folder = files ? join(root, "notes") : join(root, "data", "new", "My notes");
  const notes: Notes = {
    folder,
    read: (path) => readFileSync(join(folder, path), "utf8"),
    has: (path) => existsSync(join(folder, path)),
    write: (path, text) => {
      mkdirSync(dirname(join(folder, path)), { recursive: true });
      writeFileSync(join(folder, path), text);
    },
  };
  for (const [path, text] of Object.entries(files ?? {})) notes.write(path, text);
  if (!existsSync(PROGRAM)) throw new Error("Build it first: cargo build --example bridge");
  const port = await freePort();
  const program: ChildProcess = spawn(PROGRAM, [files ? folder : "-", join(root, "data"), String(port)], { stdio: ["ignore", "pipe", "inherit"] });
  await new Promise<void>((resolve, reject) => {
    program.stdout!.once("data", () => resolve());
    program.once("exit", (code) => reject(new Error(`The bridge stopped: ${code}`)));
  });
  await page.addInitScript(internals);
  const address = `http://127.0.0.1:${port}`;
  await page.goto(address);
  // The lists are read, or the first screen is there.
  await page.locator(files && Object.keys(files).length > 0 ? ".note-row" : "h1").first().waitFor();
  return { page, notes, address, stop: () => { program.kill(); rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 }); } };
}

/** A test names its files; `null` starts without a folder. */
export const test = base.extend<{ files: Record<string, string> | null; app: App; noErrors: void }>({
  files: [{}, { option: true }],
  app: async ({ page, files }, use) => {
    const problems: string[] = [];
    page.on("pageerror", (error) => problems.push(String(error)));
    // WebKit says this when a page goes away while `/changes`, which only these tests ask for, is still on its way.
    // The policy for content writes its refusals here. Playwright breaks it in WebKit itself when it takes a picture.
    page.on("console", (message) => { if (message.type() === "error" && !message.text().includes("422") && !(message.text().includes("/changes") && message.text().includes("access control")) && !(process.env["LOOK"] && message.text().includes("stylesheet"))) problems.push(`${message.text()} ${message.location().url}`); });
    const app = await start(page, files);
    await use(app);
    app.stop();
    expect(problems).toEqual([]);
  },
});

export { expect };

/// Both sides change one line of a note: here by typing, and in the file before that is saved.
export async function disagree(page: Page, notes: Notes, path: string, line: string, typed: string, elsewhere: string): Promise<void> {
  let written = false;
  await page.route("**/ipc/save_note", async (route) => {
    if (!written) notes.write(path, notes.read(path).replace(line, elsewhere));
    written = true;
    await route.continue();
  });
  await page.locator(".cm-line", { hasText: line }).click();
  await page.keyboard.press("End");
  await page.keyboard.type(typed);
  await expect(page.locator(".conflict")).toBeVisible();
}
