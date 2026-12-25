import { resolve } from "node:path";
import { defineConfig } from "vite";
import { aircraftList } from "./scripts/aircraft-list.ts";

export default defineConfig({
  plugins: [aircraftList()],
  build: {
    chunkSizeWarningLimit: 1200,
    rollupOptions: {
      input: {
        main: resolve(import.meta.dirname, "index.html"),
        performance: resolve(import.meta.dirname, "performance/index.html"),
      },
    },
  },
});
