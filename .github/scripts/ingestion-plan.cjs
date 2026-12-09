const DAY = 86_400_000;

/** The cron expression of the regular ingestion run. */
const REGULAR_SCHEDULE = "17 */6 * * *";
/**
 * The cron expression of the frequent polling run around DOF releases. GitHub delays and
 * drops scheduled runs, so each polling run also dispatches its successor.
 */
const RELEASE_WINDOW_SCHEDULE = "7,27,47 * * * *";
/** A DOF release date; the FAA releases a DOF every 56 days. */
const DOF_REFERENCE_RELEASE = Date.UTC(2025, 8, 2);
const DOF_CADENCE = 56 * DAY;
/** Polling starts this long before a scheduled DOF release, in case the FAA posts it early. */
const RELEASE_WINDOW_LEAD = 2 * DAY;
/** Polling stops this long after a scheduled DOF release if it is still unpublished. */
const RELEASE_WINDOW_TRAIL = 14 * DAY;
/** Events that only check sources, without dispatching ingestion. */
const CHECK_ONLY_EVENTS = new Set(["push", "pull_request"]);
/** Terrain and purge maintenance run only in the regular run starting before this UTC hour. */
const MAINTENANCE_HOUR = 6;
/** Sources the FAA publishes on its own schedule, checked by every ingesting run. */
const FAA_SOURCES = ["nasr", "cifp", "dof", "aircraft"];
/**
 * Sources checked in the first regular run of each day: OpenAIP refreshes its exports daily, and
 * the AIXM sources change only per AIRAC cycle, which a daily check discovers within a day.
 */
const DAILY_SOURCES = ["openaip", "uk_aip", "uk_obstacles", "ofm"];
/** Sources checked in the first regular run of each week; OurAirports is a weekly snapshot. */
const WEEKLY_SOURCES = ["ourairports"];
/** The weekday of the weekly run, as `Date.getUTCDay` numbers it (Monday). */
const WEEKLY_DAY = 1;
/** Sources whose checked releases are published together by one ingestion job. */
const INGEST_GROUPS = { nasr: "navigation", cifp: "navigation" };

/** Returns the instant of the latest scheduled DOF release at or before `now`. */
function latestDofRelease(now) {
  const cycles = Math.floor((now - DOF_REFERENCE_RELEASE) / DOF_CADENCE);
  return DOF_REFERENCE_RELEASE + cycles * DOF_CADENCE;
}

/** Returns the scheduled DOF release whose polling window contains `now`, as YYYY-MM-DD. */
function dofReleaseWindow(now) {
  const cycles = Math.floor(
    (now - DOF_REFERENCE_RELEASE + RELEASE_WINDOW_LEAD) / DOF_CADENCE,
  );
  const release = DOF_REFERENCE_RELEASE + cycles * DOF_CADENCE;
  if (
    now < release - RELEASE_WINDOW_LEAD ||
    now >= release + RELEASE_WINDOW_TRAIL
  )
    return "";
  return new Date(release).toISOString().slice(0, 10);
}

/** Returns the sources one run checks, which every source is on push, pull request or dispatch. */
function sourcesToCheck({ eventName, schedule, inputs, now }) {
  const everything = [...FAA_SOURCES, ...DAILY_SOURCES, ...WEEKLY_SOURCES];
  if (CHECK_ONLY_EVENTS.has(eventName)) return everything;
  if (eventName === "workflow_dispatch")
    return String(inputs?.dof_poll) === "true" ? FAA_SOURCES : everything;
  if (schedule !== REGULAR_SCHEDULE) return FAA_SOURCES;
  const instant = new Date(now);
  if (instant.getUTCHours() >= MAINTENANCE_HOUR) return FAA_SOURCES;
  return [
    ...FAA_SOURCES,
    ...DAILY_SOURCES,
    ...(instant.getUTCDay() === WEEKLY_DAY ? WEEKLY_SOURCES : []),
  ];
}

/** Returns the ingestion jobs that publish the checked sources. */
function sourcesToIngest(checked) {
  return [...new Set(checked.map((source) => INGEST_GROUPS[source] ?? source))];
}

/**
 * Decides what one workflow run does. `check` discovers releases, `ingest` dispatches
 * unpublished ones and raises alerts, and `maintenance` publishes terrain and purges.
 * A polling run proceeds only while `dofRelease` is unpublished. `dofWindow` names the
 * scheduled DOF release whose polling window contains an ingesting run, so the run can
 * schedule the next poll while that release is unpublished. `checkSources` and `ingestSources`
 * are the JSON arrays of the sources this run checks and of the jobs that publish them.
 */
function plan({ eventName, schedule, inputs, now }) {
  const dofWindow = dofReleaseWindow(now);
  const checkSources = sourcesToCheck({ eventName, schedule, inputs, now });
  const run = (check, ingest, maintenance, dofRelease = "") => ({
    check,
    ingest,
    maintenance,
    dofRelease,
    dofWindow: ingest ? dofWindow : "",
    checkSources: JSON.stringify(check ? checkSources : []),
    ingestSources: JSON.stringify(ingest ? sourcesToIngest(checkSources) : []),
  });
  const pollDofRelease = () =>
    dofWindow ? run(true, true, false, dofWindow) : run(false, false, false);
  if (CHECK_ONLY_EVENTS.has(eventName)) return run(true, false, false);
  if (eventName === "workflow_dispatch")
    return String(inputs?.dof_poll) === "true"
      ? pollDofRelease()
      : run(true, true, true);
  if (schedule === REGULAR_SCHEDULE)
    return run(true, true, new Date(now).getUTCHours() < MAINTENANCE_HOUR);
  if (schedule === RELEASE_WINDOW_SCHEDULE) return pollDofRelease();
  return run(false, false, false);
}

module.exports = {
  FAA_SOURCES,
  DAILY_SOURCES,
  WEEKLY_SOURCES,
  latestDofRelease,
  REGULAR_SCHEDULE,
  RELEASE_WINDOW_SCHEDULE,
  plan,
};
