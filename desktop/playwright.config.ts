import { defineConfig, devices } from "@playwright/test";

export default defineConfig({
  testDir: "e2e",
  outputDir: "e2e/results",
  fullyParallel: true,
  forbidOnly: Boolean(process.env["CI"]),
  // Machines that build other things at the same time are slow.
  timeout: 60_000,
  expect: { timeout: 15_000 },
  reporter: "list",
  use: { viewport: { width: 1180, height: 780 }, trace: "retain-on-failure" },
  // The engines of the app: WebView2 on Windows, WebKit on Linux and macOS.
  projects: [
    { name: "chromium", use: { ...devices["Desktop Chrome"], viewport: { width: 1180, height: 780 } } },
    { name: "webkit", use: { ...devices["Desktop Safari"], viewport: { width: 1180, height: 780 } } },
  ],
});
