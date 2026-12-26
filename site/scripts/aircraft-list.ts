import type { Plugin } from "vite";
import aircraft from "../src/aircraft.json" with { type: "json" };
import { matchesAircraft } from "../src/aircraft-search.ts";

type Aircraft = (typeof aircraft)[number];

const placeholder = "<!-- aircraft-list -->";
const countPlaceholder = "<!-- aircraft-count -->";

/** Makers whose name is more than a title's first word. */
const longMakers = ["Grumman American"];

/** Types with example questions further down the page, by the id of their tab. */
const examples = new Set(["sf50", "sr22"]);

/** Every kind of figure, in the order the fullest aircraft lists them. */
const kinds = aircraft
  .map(({ figures }) => figures)
  .sort((one, other) => other.length - one.length)
  .reduce((known, figures) => [
    ...known,
    ...figures.filter((figure) => !known.includes(figure)),
  ]);

const escape = (text: string) =>
  text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll('"', "&quot;");

const maker = ({ title }: Aircraft) =>
  longMakers.find((name) => title.startsWith(name)) ?? title.split(" ")[0];

const sentence = (text: string) => text[0].toUpperCase() + text.slice(1);

const list = (items: string[]) =>
  `<ul>${items.map((item) => `<li>${item}</li>`).join("")}</ul>`;

const manual = ({
  title,
  partNumber,
  revision,
  isSupplement,
}: Aircraft["manuals"][number]) =>
  `<div class="manual">${escape(title)}${isSupplement ? " <em>(supplement)</em>" : ""}
  <span class="manual-number">${escape([partNumber, revision].filter(Boolean).join(", "))}</span></div>`;

const group = (heading: string, className: string, body: string) =>
  `<div class="${className}"><h4>${heading}</h4>${body}</div>`;

/**
 * The airframe models worth naming beside a title: those it doesn't name itself, unless another
 * type covers the same ones and they'd tell the two apart no better.
 */
function modelsBeyondTitle({ type, title, models }: Aircraft) {
  const isShared = aircraft.some(
    (other) => other.type !== type && other.models.join() === models.join(),
  );
  return isShared
    ? []
    : models.filter((model) => !matchesAircraft([title], model));
}

function details({ type, models, configurations, manuals, figures }: Aircraft) {
  const missing = kinds.filter((kind) => !figures.includes(kind));
  return `<div class="aircraft-facts">
  ${group("Has figures for", "has-figures", list(figures.map(sentence)))}
  ${missing.length ? group("Has none for", "lacks-figures", list(missing.map(sentence))) : ""}
  ${group("Airframe models", "models", `<p>${escape(models.join(", "))}</p>`)}
  ${group("Type for the tools", "type", `<p><code>${escape(type)}</code></p>`)}
  ${examples.has(type) ? `<p><a class="examples-link" href="#${type}">See example questions</a></p>` : ""}
</div>
${group(
  configurations === 1
    ? "Manual"
    : `Manuals, in ${configurations} combinations`,
  "manuals",
  list(manuals.map(manual)),
)}`;
}

function entry(item: Aircraft) {
  const { title, type, models } = item;
  const names = [title, type, ...models].join("|");
  const name = title.slice(maker(item).length).trim();
  const others = modelsBeyondTitle(item).join(", ");
  return `<details class="aircraft-entry" id="aircraft-${type}" data-names="${escape(names)}">
  <summary><h3><span class="sr-only">${escape(maker(item))} </span>${escape(name)}</h3>${others ? ` <span class="entry-models">${escape(others)}</span>` : ""}</summary>
  <div class="aircraft-details">${details(item)}</div>
</details>`;
}

const section = (name: string, entries: Aircraft[]) =>
  `<section class="maker" aria-label="${escape(name)}">
  <p class="maker-name">${escape(name)}</p>
  <div class="maker-aircraft">${entries.map(entry).join("\n")}</div>
</section>`;

const index = () =>
  [...new Set(aircraft.map(maker))]
    .map((name) =>
      section(
        name,
        aircraft.filter((item) => maker(item) === name),
      ),
    )
    .join("\n");

/** Fills a page's aircraft index and count from the list the server's tests write. */
export function aircraftList(): Plugin {
  return {
    name: "aircraft-list",
    transformIndexHtml: (html) =>
      html
        .replace(placeholder, index)
        .replaceAll(countPlaceholder, String(aircraft.length)),
  };
}
