import { resolve } from "node:path";
import { defineConfig } from "vite";

export default defineConfig({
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
