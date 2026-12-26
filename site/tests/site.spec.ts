import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { expect, test, type Page } from "@playwright/test";
import aircraft from "../src/aircraft.json" with { type: "json" };

const stubStyle = {
  version: 8,
  sources: {},
  layers: [
    {
      id: "background",
      type: "background",
      paint: { "background-color": "#07110f" },
    },
  ],
};

/** Serves a minimal map style so the coverage map renders without reaching OpenFreeMap. */
async function stubMapStyle(page: Page) {
  await page.route("https://tiles.openfreemap.org/**", (route) =>
    route.fulfill({ json: stubStyle }),
  );
}

/** Applies the production Content-Security-Policy from public/_headers to the home page. */
async function enforceProductionCsp(page: Page) {
  const headers = await readFile(resolve("public/_headers"), "utf8");
  const policy = /Content-Security-Policy: (.+)/
    .exec(headers)?.[1]
    .split("; ")
    .filter((directive) => directive !== "upgrade-insecure-requests")
    .join("; ");
  if (!policy)
    throw new Error("public/_headers has no Content-Security-Policy");
  await page.route(/\/$/, async (route) => {
    const response = await route.fetch();
    await route.fulfill({
      response,
      headers: { ...response.headers(), "content-security-policy": policy },
    });
  });
}

async function waitForCoverageMap(page: Page) {
  await page.locator("#coverage").scrollIntoViewIfNeeded();
  await expect(page.locator("#coverage-map")).toHaveAttribute(
    "data-map-ready",
    "true",
  );
}

test("shows the endpoint up front, tool questions before setup, and copies both", async ({
  page,
  context,
}) => {
  await context.grantPermissions(["clipboard-read", "clipboard-write"]);
  await page.goto("/");
  const activeLink = page
    .getByRole("navigation", { name: "Main navigation" })
    .locator('a[aria-current="location"]');
  await expect(activeLink).toHaveText("About");
  await page
    .getByRole("region", { name: /^What is/ })
    .getByRole("button", { name: "Copy URL" })
    .click();
  await expect
    .poll(() => page.evaluate(() => navigator.clipboard.readText()))
    .toBe("https://aviation-mcp.org/mcp");
  await page.getByRole("link", { name: "Explore the tools" }).click();
  await expect(activeLink).toHaveText("Tools");
  await expect(page.locator("#question-terrain")).toContainText(
    "Truckee (KTRK) to Mammoth Yosemite (KMMH)",
  );
  await page.getByRole("button", { name: "Copy question: Terrain" }).click();
  await expect
    .poll(() => page.evaluate(() => navigator.clipboard.readText()))
    .toContain("Truckee (KTRK) to Mammoth Yosemite (KMMH)");
  await page
    .getByRole("link", { name: "Connect the server", exact: true })
    .click();
  await expect(
    page.getByRole("heading", { name: "Connect the server" }),
  ).toBeVisible();
  await expect(activeLink).toHaveText("Connect");
  await page
    .getByRole("region", { name: "Connect the server" })
    .getByRole("button", { name: "Copy URL" })
    .click();
  await expect
    .poll(() => page.evaluate(() => navigator.clipboard.readText()))
    .toBe("https://aviation-mcp.org/mcp");
  await expect(
    page.getByRole("link", { name: "OpenAI setup guide" }),
  ).toHaveAttribute("href", /help.openai.com/);
  await expect(
    page.getByRole("link", { name: "Claude setup guide" }),
  ).toHaveAttribute("href", /support.claude.com/);
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= window.innerWidth,
    ),
  ).toBe(true);
  await page
    .getByRole("heading", { name: "Terrain", exact: true })
    .evaluate((heading) =>
      heading.scrollIntoView({ behavior: "instant", block: "start" }),
    );
  await expect(activeLink).toHaveText("Tools");
  await page.getByRole("link", { name: "Aviation MCP home" }).click();
  await expect(activeLink).toHaveText("About");
});

test("keeps core copy and setup usable without JavaScript", async ({
  browser,
  viewport,
}) => {
  const context = await browser.newContext({
    javaScriptEnabled: false,
    viewport,
  });
  const page = await context.newPage();
  await page.goto("/");
  await expect(page.getByRole("heading", { level: 1 })).toHaveText(
    "What isAviation MCP?",
  );
  await expect(page.locator("#endpoint-url")).toHaveText(
    "https://aviation-mcp.org/mcp",
  );
  await expect(page.locator(".tool-question blockquote")).toHaveCount(11);
  await expect(page.locator("#question-terrain")).toContainText(
    "highest terrain",
  );
  expect(
    await page
      .locator("main > section")
      .evaluateAll((sections) => sections.map((section) => section.id)),
  ).toEqual(["about", "tools", "coverage", "connect"]);
  const sources = page.locator("#coverage .source");
  await expect(sources).toHaveCount(8);
  await expect(sources.getByRole("button")).toHaveCount(0);
  await expect(sources.filter({ hasText: "open flightmaps" })).toContainText(
    "Switzerland",
  );
  await expect(sources.filter({ hasText: "OpenAIP" })).toContainText(
    "CC BY-NC 4.0",
  );
  await expect(page.locator("#coverage-map-status")).toContainText(
    "needs JavaScript",
  );
  const legalLinks = page
    .getByRole("navigation", { name: "Legal and support" })
    .getByRole("link");
  await expect(legalLinks).toHaveText(["Support", "Privacy", "Terms"]);
  for (const link of await legalLinks.all()) await expect(link).toBeVisible();
  await context.close();
});

test("documents each aircraft in keyboard-operable tabs on an unlisted page", async ({
  page,
  context,
  request,
}) => {
  await context.grantPermissions(["clipboard-read", "clipboard-write"]);
  await page.goto("/performance/");
  await expect(page.locator('meta[name="robots"]')).toHaveAttribute(
    "content",
    "noindex",
  );
  const tabs = page.getByRole("tablist", { name: "Aircraft" });
  const sf50 = tabs.getByRole("tab", { name: "Cirrus SF50" });
  const sr22 = tabs.getByRole("tab", { name: "Cirrus SR22" });
  await expect(sf50).toHaveAttribute("aria-selected", "true");
  await expect(page.getByRole("tabpanel")).toHaveCount(1);
  await expect(page.getByRole("tabpanel")).toContainText("g2_updated_thrust");

  await sf50.focus();
  await page.keyboard.press("ArrowRight");
  await expect(sr22).toBeFocused();
  await expect(sr22).toHaveAttribute("aria-selected", "true");
  await expect(page).toHaveURL(/#sr22$/);
  const panel = page.getByRole("tabpanel", { name: "Cirrus SR22" });
  await expect(panel).toContainText("hartzell_propeller");
  await expect(page.locator("#sf50")).toBeHidden();
  await panel
    .getByRole("button", { name: "Copy question: SR22 takeoff", exact: true })
    .click();
  await expect
    .poll(() => page.evaluate(() => navigator.clipboard.readText()))
    .toContain("Boulder (KBDU)");
  await sr22.focus();
  await page.keyboard.press("Home");
  await expect(sf50).toHaveAttribute("aria-selected", "true");
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= window.innerWidth,
    ),
  ).toBe(true);

  await page.goto("/performance/#sr22");
  await expect(sr22).toHaveAttribute("aria-selected", "true");

  await page.goto("/");
  await expect(page.locator('a[href*="performance"]')).toHaveCount(0);
  const sitemap = await (await request.get("/sitemap.xml")).text();
  expect(sitemap).not.toContain("performance");
});

test("finds an aircraft by any of its names and opens it", async ({ page }) => {
  await page.goto("/performance/");
  const finder = page.getByRole("region", { name: "Find your aircraft" });
  const shown = finder.locator("summary").filter({ visible: true });
  const status = finder.getByRole("status");
  await expect(status).toContainText(`${aircraft.length} aircraft types`);

  const search = finder.getByRole("searchbox", { name: "Name, model or type" });
  await search.fill("piper");
  await expect(finder.getByRole("region")).toHaveCount(1);
  await search.fill("172s");
  await expect(shown).toHaveCount(1);
  await expect(status).toHaveText(`1 of ${aircraft.length} aircraft types`);
  await expect(finder.locator("#aircraft-c172")).toContainText(
    "Has figures for",
  );

  await search.fill("spitfire");
  await expect(shown).toHaveCount(0);
  await expect(finder).toContainText("No supported aircraft matches");

  await page.goto("/performance/#aircraft-sr22");
  await expect(shown).toHaveCount(aircraft.length);
  const sr22 = finder.locator("#aircraft-sr22");
  await expect(sr22).toHaveAttribute("open");
  await expect(sr22).toBeInViewport();
  await sr22.getByRole("link", { name: "See example questions" }).click();
  await expect(
    page.getByRole("tabpanel", { name: "Cirrus SR22" }),
  ).toBeInViewport();
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= window.innerWidth,
    ),
  ).toBe(true);
});

test("shows every aircraft's tools and questions without JavaScript", async ({
  browser,
  viewport,
}) => {
  const context = await browser.newContext({
    javaScriptEnabled: false,
    viewport,
  });
  const page = await context.newPage();
  await page.goto("/performance/");
  const finder = page.getByRole("region", { name: "Find your aircraft" });
  await expect(finder.locator("summary")).toHaveCount(aircraft.length);
  await expect(finder.getByRole("searchbox")).toBeHidden();
  await finder.locator("#aircraft-c152 summary").click();
  await expect(finder.locator("#aircraft-c152")).toContainText(
    aircraft.find(({ type }) => type === "c152")!.manuals[0].partNumber,
  );
  await expect(page.locator("#sf50")).toBeVisible();
  await expect(page.locator("#sr22")).toBeVisible();
  await expect(page.locator(".tool-question blockquote")).toHaveCount(8);
  await expect(
    page.getByRole("navigation", { name: "Aircraft" }).getByRole("link"),
  ).toHaveText(["Cirrus SF50", "Cirrus SR22"]);
  await context.close();
});

test.describe("coverage map", () => {
  test("highlights a source's countries on hover, focus, and click", async ({
    page,
  }) => {
    await stubMapStyle(page);
    await page.goto("/");
    await waitForCoverageMap(page);
    const coverage = page.locator("#coverage");
    const highlighted = () =>
      coverage
        .getAttribute("data-highlighted-countries")
        .then((value) => (value ?? "").split(",").filter(Boolean));
    await expect(coverage).not.toHaveAttribute("data-highlighted-source", /.*/);

    const flightmaps = page.getByRole("button", { name: "open flightmaps" });
    await flightmaps.hover();
    await expect(coverage).toHaveAttribute("data-highlighted-source", "ofm");
    expect(await highlighted()).toEqual(
      expect.arrayContaining(["AT", "BE", "LU", "ZA"]),
    );
    expect(await highlighted()).not.toContain("US");
    await page.mouse.move(0, 0);
    await expect(coverage).not.toHaveAttribute("data-highlighted-source", /.*/);

    await page.getByRole("button", { name: "NATS UK AIP" }).focus();
    await expect(coverage).toHaveAttribute("data-highlighted-source", "uk-aip");
    expect(await highlighted()).toEqual(
      expect.arrayContaining(["GB", "JE", "GG", "IM"]),
    );

    await page.getByRole("button", { name: "OurAirports" }).click();
    await page.mouse.move(0, 0);
    await expect(coverage).toHaveAttribute(
      "data-highlighted-source",
      "ourairports",
    );
    expect((await highlighted()).length).toBeGreaterThan(200);
    await expect(
      page.getByRole("button", { name: "OurAirports" }),
    ).toHaveAttribute("aria-pressed", "true");
    await page.keyboard.press("Escape");
    await page.getByRole("button", { name: "OurAirports" }).blur();
    await expect(coverage).not.toHaveAttribute("data-highlighted-source", /.*/);
  });

  test("keeps the map in view while the list scrolls", async ({ page }) => {
    await stubMapStyle(page);
    await page.goto("/");
    await waitForCoverageMap(page);
    await page
      .locator('#coverage [data-source="ourairports"]')
      .evaluate((item) =>
        item.scrollIntoView({ behavior: "instant", block: "end" }),
      );
    await expect(page.locator("#coverage-map")).toBeInViewport({ ratio: 1 });
  });

  test("scrolls a tapped source clear of the pinned map", async ({
    page,
    viewport,
  }) => {
    test.skip(
      (viewport?.width ?? 0) > 1100,
      "the map is pinned only when narrow",
    );
    await stubMapStyle(page);
    await page.goto("/");
    await waitForCoverageMap(page);
    const item = page.locator('#coverage [data-source="openaip"]');
    await item.evaluate((element) =>
      element.scrollIntoView({ behavior: "instant", block: "start" }),
    );
    await item.getByRole("button").click();
    await expect
      .poll(async () => {
        const figure = await page.locator(".coverage-figure").boundingBox();
        const heading = await item.getByRole("heading").boundingBox();
        return heading!.y >= figure!.y + figure!.height;
      })
      .toBe(true);
  });

  test("loads its map without Content-Security-Policy violations", async ({
    page,
  }) => {
    const problems: string[] = [];
    page.on("console", (message) => {
      if (message.type() === "error") problems.push(message.text());
    });
    page.on("pageerror", (error) => problems.push(error.message));
    await page.addInitScript(() =>
      document.addEventListener("securitypolicyviolation", (event) =>
        console.error(`CSP ${event.violatedDirective} ${event.blockedURI}`),
      ),
    );
    await stubMapStyle(page);
    await enforceProductionCsp(page);
    await page.goto("/");
    await waitForCoverageMap(page);
    expect(problems).toEqual([]);
  });

  test("stacks the map above the list on narrow screens only", async ({
    page,
    viewport,
  }) => {
    await page.goto("/");
    const layout = page.locator("#coverage .coverage-layout");
    const columns = await layout.evaluate(
      (element) =>
        getComputedStyle(element).gridTemplateColumns.split(" ").length,
    );
    const narrow = (viewport?.width ?? 0) <= 1100;
    expect(columns).toBe(narrow ? 1 : 2);
    const map = await page.locator("#coverage-map").boundingBox();
    const list = await page.locator("#coverage .source-list").boundingBox();
    if (narrow) expect(map!.y + map!.height).toBeLessThanOrEqual(list!.y);
    else expect(map!.x + map!.width).toBeLessThanOrEqual(list!.x);
  });
});
