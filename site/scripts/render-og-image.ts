/**
 * Renders `image-sources/og-image.html` to `public/og-image.png` (1200 × 630) with headless
 * Chromium and quantizes it with pngquant.
 *
 * Run with `pnpm og:render`. Requires Chromium (`pnpm exec playwright install chromium`) and
 * `pngquant` on the PATH.
 */
import { execFileSync } from "node:child_process";
import { mkdtemp } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { chromium } from "@playwright/test";

const root = resolve(import.meta.dirname, "..");
const source = pathToFileURL(join(root, "image-sources/og-image.html")).href;
const output = join(root, "public/og-image.png");
const raw = join(await mkdtemp(join(tmpdir(), "og-image-")), "raw.png");

const browser = await chromium.launch();
const page = await browser.newPage({ viewport: { width: 1200, height: 630 } });
await page.goto(source);
await page.evaluate(() => document.fonts.ready);
await page.screenshot({ path: raw });
await browser.close();

execFileSync("pngquant", [
  "--force",
  "--quality=70-95",
  "--output",
  output,
  raw,
]);
console.log(`wrote ${output}`);
