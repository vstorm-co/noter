import { defineConfig } from "vitest/config";

export default defineConfig({
  // Rust writes its errors to the same terminal.
  clearScreen: false,
  server: { port: 1420, strictPort: true, watch: { ignored: ["**/src-tauri/**"] } },
  build: {
    target: ["chrome120", "safari17"],
    // A file inside of the page would need a wider content policy.
    assetsInlineLimit: 0,
    rollupOptions: { input: ["index.html", "capture.html"] },
  },
  test: { include: ["tests/**/*.test.ts"] },
});
