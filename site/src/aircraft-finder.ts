import { matchesAircraft } from "./aircraft-search";

/** Filters the aircraft index as the search is typed, and opens an aircraft its link names. */
function enhanceFinder(finder: HTMLElement) {
  const form = finder.querySelector<HTMLFormElement>(".aircraft-search");
  const search = form?.querySelector("input");
  const status = finder.querySelector<HTMLElement>(".aircraft-status");
  const empty = finder.querySelector<HTMLElement>(".aircraft-none");
  if (!form || !search || !status || !empty) return;

  const makers = [...finder.querySelectorAll<HTMLElement>(".maker")];
  const entries = [
    ...finder.querySelectorAll<HTMLDetailsElement>(".aircraft-entry"),
  ];
  const initialStatus = status.textContent;

  function filter(text: string) {
    for (const entry of entries)
      entry.hidden = !matchesAircraft(
        (entry.dataset.names ?? "").split("|"),
        text,
      );
    for (const maker of makers)
      maker.hidden = !maker.querySelector(".aircraft-entry:not([hidden])");

    const shown = entries.filter((entry) => !entry.hidden);
    if (shown.length === 1) shown[0].open = true;
    return shown.length;
  }

  function update() {
    const count = filter(search!.value);
    empty!.hidden = count > 0;
    status!.textContent = search!.value.trim()
      ? `${count} of ${entries.length} aircraft types`
      : initialStatus;
  }

  function openLinked() {
    const linked = entries.find((entry) => `#${entry.id}` === location.hash);
    if (!linked) return;
    search!.value = "";
    update();
    linked.open = true;
    linked.scrollIntoView();
  }

  form.hidden = false;
  form.addEventListener("submit", (event) => event.preventDefault());
  search.addEventListener("input", update);
  window.addEventListener("hashchange", openLinked);
  update();
  openLinked();
}

for (const finder of document.querySelectorAll<HTMLElement>(".aircraft-finder"))
  enhanceFinder(finder);
