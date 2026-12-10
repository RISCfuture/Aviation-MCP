import { coverageSources, countriesOf, type CoverageSource } from "./sources";
import type { CoverageMap } from "./map";

const section = document.querySelector<HTMLElement>("[data-coverage]");
const mapElement = document.getElementById("coverage-map");
const status = document.getElementById("coverage-map-status");

/** Which list item is previewed by hover, focused by keyboard, or pinned by a click or tap. */
const interaction: { hovered?: string; focused?: string; pinned?: string } = {};
let map: CoverageMap | undefined;

function activeSource(): CoverageSource | undefined {
  const id = interaction.pinned ?? interaction.hovered ?? interaction.focused;
  return coverageSources.find((source) => source.id === id);
}

/** Reflects the active source on the section for the map, the list, and tests. */
function render() {
  const source = activeSource();
  const codes = source && map ? countriesOf(source, map.countries) : [];
  if (source) section?.setAttribute("data-highlighted-source", source.id);
  else section?.removeAttribute("data-highlighted-source");
  if (source)
    section?.setAttribute("data-highlighted-countries", codes.join(","));
  else section?.removeAttribute("data-highlighted-countries");
  for (const item of section?.querySelectorAll<HTMLElement>("[data-source]") ??
    []) {
    item.classList.toggle("is-active", item.dataset.source === source?.id);
    item
      .querySelector("button")
      ?.setAttribute(
        "aria-pressed",
        String(item.dataset.source === interaction.pinned),
      );
  }
  map?.highlight(source && codes.length ? codes : null, source?.authority);
}

/** Replaces each source heading's text with a button, so the controls exist only with scripting. */
const narrowLayout = window.matchMedia("(width <= 1100px)");

/** Scrolls `item` below the pinned map and legend, which cover the top of the page when narrow. */
function revealBelowMap(item: HTMLElement) {
  const figure = section?.querySelector<HTMLElement>(".coverage-figure");
  if (!narrowLayout.matches || !figure) return;
  if (item.getBoundingClientRect().top < figure.getBoundingClientRect().bottom)
    item.scrollIntoView({ block: "start" });
}

/** Publishes the pinned map block's height so list items can scroll clear of it. */
function trackFigureHeight() {
  const figure = section?.querySelector<HTMLElement>(".coverage-figure");
  if (!figure) return;
  new ResizeObserver(() =>
    section?.style.setProperty("--figure-height", `${figure.offsetHeight}px`),
  ).observe(figure);
}

function enhanceItem(item: HTMLElement) {
  const id = item.dataset.source ?? "";
  const heading = item.querySelector("h3");
  if (!heading) return;
  const button = document.createElement("button");
  button.type = "button";
  button.className = "source-button";
  button.setAttribute("aria-pressed", "false");
  button.textContent = heading.textContent;
  heading.replaceChildren(button);

  item.addEventListener("pointerenter", (event) => {
    if (event.pointerType !== "touch") interaction.hovered = id;
    render();
  });
  item.addEventListener("pointerleave", () => {
    interaction.hovered = undefined;
    render();
  });
  button.addEventListener("focus", () => {
    interaction.focused = id;
    revealBelowMap(item);
    render();
  });
  button.addEventListener("blur", () => {
    interaction.focused = undefined;
    render();
  });
  button.addEventListener("click", () => {
    interaction.pinned = interaction.pinned === id ? undefined : id;
    revealBelowMap(item);
    render();
  });
}

function enhanceList() {
  trackFigureHeight();
  for (const item of section?.querySelectorAll<HTMLElement>("[data-source]") ??
    [])
    enhanceItem(item);
  section?.addEventListener("keydown", (event) => {
    if (event.key !== "Escape" || !interaction.pinned) return;
    interaction.pinned = undefined;
    render();
  });
}

async function loadMap(container: HTMLElement) {
  try {
    const { createCoverageMap } = await import("./map");
    map = await createCoverageMap(container);
    status?.remove();
    container.setAttribute("data-map-ready", "true");
    render();
  } catch {
    if (status)
      status.textContent =
        "The map could not be loaded. The list shows what each source covers.";
  }
}

function loadWhenNear(container: HTMLElement) {
  if (!("IntersectionObserver" in window)) return void loadMap(container);
  const observer = new IntersectionObserver(
    (entries) => {
      if (!entries.some((entry) => entry.isIntersecting)) return;
      observer.disconnect();
      void loadMap(container);
    },
    { rootMargin: "600px 0px" },
  );
  observer.observe(container);
}

if (section && mapElement) {
  enhanceList();
  loadWhenNear(mapElement);
}
