const fs = require("node:fs");
const path = require("node:path");
const {
  latestDofRelease,
  FAA_SOURCES,
  DAILY_SOURCES,
  WEEKLY_SOURCES,
} = require("./ingestion-plan.cjs");

const marker = "<!-- aviation-ingestion-alert -->";
const HOUR = 3_600_000;
/**
 * How long before a published version expires its successor must be staged. DOF has none:
 * the FAA links each DOF only once it is released. Open flightmaps has none either: it posts
 * a cycle's snapshot only around its effective date, so a lapsed cycle is reported as expired.
 */
const SUCCESSOR_LEAD = {
  nasr: 7 * 24 * HOUR,
  cifp: 7 * 24 * HOUR,
  uk_aip: 7 * 24 * HOUR,
  uk_obstacles: 7 * 24 * HOUR,
};
/** The most datasets a coverage problem names before summarizing the rest. */
const LISTED_DATASETS = 5;
/** How long after a scheduled DOF release its absence is expected rather than a problem. */
const DOF_POSTING_GRACE = 24 * HOUR;
/** Sources whose discovery runs as its own check job. */
const CHECKED_SOURCES = [...FAA_SOURCES, ...DAILY_SOURCES, ...WEEKLY_SOURCES];
/** Statuses of data that is still served but needs the owner's attention. */
const LAPSED_STATUSES = new Set(["stale", "expired"]);
/** Release results that need the owner's attention, rather than informational gaps. */
const FAILED_RELEASE_STATUSES = new Set([
  "failure",
  "withheld: incomplete release",
  "publication not confirmed",
  "not validated",
  "pending",
]);
/** Results of releases not yet attempted; upcoming ones are covered by SUCCESSOR_LEAD instead. */
const UNATTEMPTED_RELEASE_STATUSES = new Set(["not validated", "pending"]);
/** Job results that do not indicate a failure for jobs that may legitimately be skipped. */
const OPTIONAL_JOB_RESULTS = new Set(["success", "skipped"]);

/** The current and next published version of each source in the results of get_data_status. */
function publishedVersions(statuses = []) {
  return statuses.flatMap((source) =>
    [source.version, source.nextVersion].filter(Boolean),
  );
}

/** The published version of each dataset of a partitioned source, such as an OpenAIP country. */
function datasetVersions(statuses = []) {
  return statuses.flatMap((source) =>
    (source.datasets ?? []).map((dataset) => dataset.version).filter(Boolean),
  );
}

/**
 * Whether a published version holds a discovered release. A snapshot without an expiry is
 * identified by its cycle alone, because its host may serve identical content under a later
 * Last-Modified time, which ingestion recognizes as already published.
 */
function publishes(version, release) {
  return (
    version.source === release.source &&
    (version.cycle === release.cycle ||
      version.validation?.download?.cycle === release.cycle) &&
    (!release.effectiveUntil ||
      Date.parse(version.effectiveFrom) === Date.parse(release.effectiveFrom))
  );
}

/** Summarize every discovered release, including releases without a completed import. */
function summarizeReleases(releases, reports, now, published = []) {
  return releases.map((release) => {
    const report = reports.find((entry) =>
      entry.downloads.some(
        (download) =>
          download.source === release.source &&
          download.cycle === release.cycle &&
          download.effectiveFrom === release.effectiveFrom,
      ),
    );
    const version = published.find((candidate) =>
      publishes(candidate, release),
    );
    const parseErrors = version?.validation?.parse_errors?.count ?? 0;
    let status = report?.status ?? "not validated";
    if (status === "withheld") status = "withheld: incomplete release";
    if (status === "success") {
      if (!version) status = "publication not confirmed";
      else if (parseErrors > 0) status = "published with gaps";
    }
    return {
      source: release.source,
      cycle: release.cycle,
      effectiveFrom: release.effectiveFrom,
      effectiveUntil: release.effectiveUntil,
      upcoming: Date.parse(release.effectiveFrom) > now,
      status,
      parseErrors,
    };
  });
}

/** Summarize the published versions of sources whose discovery produced no results. */
function undiscoveredReleases(published, checked, now, due = CHECKED_SOURCES) {
  return published
    .filter(
      (version) =>
        due.includes(version.source) && !checked.includes(version.source),
    )
    .map((version) => ({
      source: version.source,
      cycle: version.validation?.download?.cycle ?? version.cycle,
      effectiveFrom: version.effectiveFrom,
      effectiveUntil: version.effectiveUntil,
      upcoming: Date.parse(version.effectiveFrom) > now,
      status: "published; discovery failed",
      parseErrors: version.validation?.parse_errors?.count ?? 0,
    }));
}

/** Whether a just-released DOF may still be awaiting its FAA posting. */
function awaitingDofPosting(now) {
  return now - latestDofRelease(now) < DOF_POSTING_GRACE;
}

/** The datasets of a partitioned source whose data has lapsed, or none for other sources. */
function lapsedDatasets(status) {
  return (status.datasets ?? []).filter((dataset) =>
    LAPSED_STATUSES.has(dataset.status),
  );
}

/** Describe lapsed data that is still being served, naming the first few lapsed datasets. */
function lapsedDetail(status) {
  const datasets = lapsedDatasets(status);
  const listed = datasets
    .slice(0, LISTED_DATASETS)
    .map((dataset) => `${dataset.dataset} (${dataset.status})`);
  const more = datasets.length - listed.length;
  const scope = datasets.length
    ? `${datasets.length} dataset(s) lapsed: ${listed.join(", ")}${more > 0 ? `, and ${more} more` : ""}.`
    : `Release ${status.version?.cycle} is ${status.status}.`;
  const cause =
    status.status === "stale"
      ? "Community data was not refreshed within its freshness interval"
      : "The published cycle has lapsed and no replacement has been published";
  return `${cause}; it is still served, labelled ${status.status}. ${scope}`;
}

/** Find sources that are unavailable or lapsed, or that expire soon with no successor staged. */
function coverageProblems(statuses, now) {
  return statuses.flatMap((status) => {
    if (status.source === "dof" && awaitingDofPosting(now)) return [];
    if (status.status === "unavailable")
      return [
        {
          key: `${status.source}/coverage`,
          status: "unavailable",
          detail: status.reason ?? "No effective validated data is published.",
        },
      ];
    if (LAPSED_STATUSES.has(status.status) || lapsedDatasets(status).length)
      return [
        {
          key: `${status.source}/coverage`,
          status: `serving ${LAPSED_STATUSES.has(status.status) ? status.status : lapsedDatasets(status)[0].status} data`,
          detail: lapsedDetail(status),
        },
      ];
    const until = Date.parse(status.version?.effectiveUntil);
    const lead = SUCCESSOR_LEAD[status.source];
    if (
      !lead ||
      Number.isNaN(until) ||
      status.nextVersion ||
      until - now > lead
    )
      return [];
    return [
      {
        key: `${status.source}/coverage`,
        status: "expiring without successor",
        detail: `Release ${status.version.cycle} expires at ${status.version.effectiveUntil} and no replacement is staged; the source is served as expired data from then.`,
      },
    ];
  });
}

/** Find published official releases that lack data, which are served because they are current. */
function shortfallProblems(statuses) {
  return publishedVersions(statuses).flatMap((version) => {
    const details = Object.values(version.validation?.shortfalls ?? {}).flat();
    if (!details.length) return [];
    return [
      {
        key: `${version.source}/${version.cycle}`,
        status: "published incomplete",
        detail: details.join(" "),
      },
    ];
  });
}

/** Whether discovery failed only for a DOF the FAA has not yet posted. */
function awaitingDofDiscovery(checked, now, due = CHECKED_SOURCES) {
  const missing = due.filter((source) => !checked.includes(source));
  return awaitingDofPosting(now) && missing.join() === "dof";
}

/** Find workflow jobs that failed. */
function jobProblems(environment, excused = new Set()) {
  const results = {
    check: [environment.CHECK_RESULT, false],
    image: [environment.IMAGE_RESULT, false],
    ingest: [environment.INGEST_RESULT, false],
    terrain: [environment.TERRAIN_RESULT, true],
    purge: [environment.PURGE_RESULT, true],
  };
  return Object.entries(results)
    .filter(([job]) => !excused.has(job))
    .filter(([, [result, optional]]) =>
      optional
        ? !OPTIONAL_JOB_RESULTS.has(result ?? "skipped")
        : result !== "success",
    )
    .map(([job, [result]]) => ({
      key: `job/${job}`,
      status: result ?? "missing",
      detail: `The ${job} job did not succeed.`,
    }));
}

/** List everything that needs the owner's attention; parsing gaps alone are informational. */
function problems({
  releases,
  checked = [],
  due = CHECKED_SOURCES,
  statuses,
  environment,
  now,
}) {
  const releaseProblems = releases
    .filter((release) => FAILED_RELEASE_STATUSES.has(release.status))
    .filter(
      (release) =>
        !(release.upcoming && UNATTEMPTED_RELEASE_STATUSES.has(release.status)),
    )
    .map((release) => ({
      key: `${release.source}/${release.cycle}`,
      status: release.status,
      detail: `${release.upcoming ? "Upcoming" : "Current"} release effective ${release.effectiveFrom}.`,
    }));
  const discovery = releases.length
    ? []
    : [
        {
          key: "releases",
          status: "none discovered",
          detail: "No source releases were discovered.",
        },
      ];
  const coverage = statuses
    ? [...coverageProblems(statuses, now), ...shortfallProblems(statuses)]
    : [
        {
          key: "coverage",
          status: "unverified",
          detail: "Published source status could not be read.",
        },
      ];
  const excused = new Set(
    awaitingDofDiscovery(checked, now, due) ? ["check"] : [],
  );
  return [
    ...jobProblems(environment, excused),
    ...discovery,
    ...releaseProblems,
    ...coverage,
  ];
}

/** Read the JSON arrays produced by source discovery and ingestion jobs. */
function readArrays(directory) {
  if (!fs.existsSync(directory)) return [];
  return fs
    .readdirSync(directory)
    .filter((name) => name.endsWith(".json"))
    .flatMap((name) =>
      JSON.parse(fs.readFileSync(path.join(directory, name), "utf8")),
    );
}

/** Name the sources whose discovery produced results. */
function checkedSources(directory) {
  if (!fs.existsSync(directory)) return [];
  return fs
    .readdirSync(directory)
    .filter((name) => name.endsWith(".json"))
    .map((name) => path.basename(name, ".json"));
}

/** Name the sources this run was due to check, from the run's plan; all of them when unset. */
function dueSources(environment) {
  return environment.DUE_SOURCES
    ? JSON.parse(environment.DUE_SOURCES)
    : CHECKED_SOURCES;
}

/** Read the per-source results of get_data_status, or undefined when they are unavailable. */
function readStatuses(core) {
  try {
    return JSON.parse(fs.readFileSync("published-status.json", "utf8")).result
      .structuredContent.results;
  } catch {
    core.warning("Published source status could not be verified.");
    return undefined;
  }
}

function issueBody({ problems: found, releases, run, environment }) {
  const problemRows = found.map(
    (problem) => `| ${problem.key} | ${problem.status} | ${problem.detail} |`,
  );
  const releaseRows = releases.map(
    (release) =>
      `| ${release.source} | ${release.cycle} | ${release.upcoming ? "Upcoming" : "Current/latest"} | ${release.effectiveFrom} | ${release.effectiveUntil ?? "—"} | ${release.status} | ${release.parseErrors} |`,
  );
  const fingerprint = found
    .map((problem) => `${problem.key}:${problem.status}`)
    .sort();
  return [
    marker,
    "@RISCfuture Aviation data needs attention: an ingestion step failed, a release was withheld or lacks data, or a source is unavailable or about to expire without a replacement.",
    "The service serves the best data it has: current official data first, then current community data, then expired data, each answer labelled with its source's status. A source with no data at all is reported as unavailable; a stale or expired source keeps serving, labelled, until its replacement is published.",
    `[Inspect the workflow run](${run}) · [Fly ingestion logs](https://fly.io/apps/aviation-mcp-ingest/monitoring)`,
    `Source discovery: **${environment.CHECK_RESULT}**. Serving image: **${environment.IMAGE_RESULT}**. Ingestion: **${environment.INGEST_RESULT}**. Terrain: **${environment.TERRAIN_RESULT}**. Purge: **${environment.PURGE_RESULT}**.`,
    [
      "| Problem | Status | Detail |",
      "| --- | --- | --- |",
      ...problemRows,
    ].join("\n"),
    [
      "| Source | Cycle | Timing | Effective from (UTC) | Effective until (UTC) | Result | Parse errors |",
      "| --- | --- | --- | --- | --- | --- | --- |",
      ...releaseRows,
    ].join("\n"),
    "A withheld community release was incomplete compared with the published release (a failed record family or a large drop in records) and was not published; the published release keeps serving, and is labelled expired once its cycle lapses. An official release is published even when it is incomplete, because its cycle is the current one; answers say which records it may lack. Check it against the publisher's notices, then fix the importer if the loss is ours. Parsing gaps in published releases are informational and do not keep this issue open; inspect get_data_status for parser diagnostics.",
    "This issue updates on each run, notifies when a new problem appears or an existing one changes, and closes when no problems remain.",
    `<!-- problems:${JSON.stringify(fingerprint)} -->`,
  ].join("\n\n");
}

/** Maintain one problem issue, notify when problems appear or change, and close it after recovery. */
async function notify(
  { github, context, core },
  environment = process.env,
  now = Date.now(),
) {
  const statuses = readStatuses(core);
  const published = publishedVersions(statuses);
  const releases = summarizeReleases(
    readArrays("checked"),
    readArrays("reports"),
    now,
    [...published, ...datasetVersions(statuses)],
  );
  const checked = checkedSources("checked");
  const due = dueSources(environment);
  const found = problems({
    releases,
    checked,
    due,
    statuses,
    environment,
    now,
  });
  const repository = context.repo;
  const issues = await github.paginate(github.rest.issues.listForRepo, {
    ...repository,
    state: "open",
    creator: "github-actions[bot]",
    per_page: 100,
  });
  const existing = issues.find(
    (issue) => !issue.pull_request && issue.body?.includes(marker),
  );
  if (!found.length) {
    if (existing)
      await github.rest.issues.update({
        ...repository,
        issue_number: existing.number,
        state: "closed",
        state_reason: "completed",
      });
    core.info(
      "Every discovered release is published and every source is covered.",
    );
    return;
  }

  const run = `${context.serverUrl}/${repository.owner}/${repository.repo}/actions/runs/${context.runId}`;
  const body = issueBody({
    problems: found,
    releases: [
      ...releases,
      ...undiscoveredReleases(published, checked, now, due),
    ],
    run,
    environment,
  });
  const title = "Aviation data unavailable, withheld, or failing to ingest";
  if (existing) {
    const previous = JSON.parse(
      existing.body.match(/<!-- problems:(.*?) -->/)?.[1] ?? "[]",
    );
    const changed = found.filter(
      (problem) => !previous.includes(`${problem.key}:${problem.status}`),
    );
    if (changed.length)
      await github.rest.issues.createComment({
        ...repository,
        issue_number: existing.number,
        body: `@RISCfuture New or changed problems: ${changed.map((problem) => `${problem.key} (${problem.status})`).join(", ")}. [Run](${run}).`,
      });
    await github.rest.issues.update({
      ...repository,
      issue_number: existing.number,
      title,
      body,
    });
  } else {
    await github.rest.issues.create({
      ...repository,
      title,
      body,
      assignees: ["RISCfuture"],
    });
  }
  core.warning(`Aviation data needs attention: ${run}`);
}

module.exports = {
  publishedVersions,
  datasetVersions,
  summarizeReleases,
  coverageProblems,
  jobProblems,
  notify,
};
