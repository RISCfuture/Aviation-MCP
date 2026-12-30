const assert = require("node:assert/strict");
const {
  mkdtempSync,
  mkdirSync,
  writeFileSync,
  readFileSync,
  rmSync,
} = require("node:fs");
const { tmpdir } = require("node:os");
const path = require("node:path");
const { spawnSync } = require("node:child_process");
const { test } = require("node:test");
const { FAA_SOURCES } = require("./ingestion-plan.cjs");
const {
  publishedVersions,
  datasetVersions,
  summarizeReleases,
  coverageProblems,
  notify,
} = require("./ingestion-alerts.cjs");

const current = {
  source: "nasr",
  cycle: "2026-10-01",
  effectiveFrom: "2026-10-01T09:01:00Z",
  effectiveUntil: "2026-10-29T09:01:00Z",
};
const next = {
  source: "nasr",
  cycle: "2026-10-29",
  effectiveFrom: "2026-10-29T09:01:00Z",
  effectiveUntil: "2026-11-26T09:01:00Z",
};

test("identifies upcoming releases that failed or were never attempted", () => {
  const dof = {
    source: "dof",
    cycle: "2026-09-29",
    effectiveFrom: "2026-09-29T00:00:00Z",
  };
  const summaries = summarizeReleases(
    [current, next, dof],
    [
      { downloads: [current], status: "failure" },
      { downloads: [dof], status: "success" },
    ],
    Date.parse("2026-10-28T12:00:00Z"),
    [{ ...dof, cycle: "20260927", validation: { download: dof } }],
  );
  assert.deepEqual(
    summaries.map(({ upcoming, status }) => ({ upcoming, status })),
    [
      { upcoming: false, status: "failure" },
      { upcoming: true, status: "not validated" },
      { upcoming: false, status: "success" },
    ],
  );
});

test("confirms snapshots served again under a later time and partitioned releases by their newest dataset", () => {
  const snapshot = {
    source: "aircraft",
    cycle: "FAA-ACD-2025-01-03",
    effectiveFrom: "2025-01-03T16:15:15Z",
  };
  const newestExport = {
    source: "openaip",
    cycle: "2026-12-12T03:53:41Z",
    effectiveFrom: "2026-12-12T03:53:41Z",
  };
  const later = { ...current, effectiveFrom: "2026-10-01T09:02:00Z" };
  const dataset = (country, cycle) => ({
    dataset: country,
    version: { source: "openaip", cycle, effectiveFrom: cycle },
  });
  const statuses = [
    {
      source: "aircraft",
      version: { ...snapshot, effectiveFrom: "2025-01-03T16:14:25Z" },
    },
    {
      source: "openaip",
      version: dataset("AD", "2026-12-12T01:03:50Z").version,
      datasets: [
        dataset("AD", "2026-12-12T01:03:50Z"),
        dataset("XK", "2026-12-12T03:53:41Z"),
      ],
    },
    { source: "nasr", version: current },
  ];
  const summaries = summarizeReleases(
    [snapshot, newestExport, later],
    [snapshot, newestExport, later].map((release) => ({
      downloads: [release],
      status: "success",
    })),
    Date.parse("2026-12-13T12:00:00Z"),
    [...publishedVersions(statuses), ...datasetVersions(statuses)],
  );
  assert.deepEqual(
    summaries.map(({ source, status }) => [source, status]),
    [
      ["aircraft", "success"],
      ["openaip", "success"],
      ["nasr", "publication not confirmed"],
    ],
  );
});

test("attempts each navigation release independently and reports withheld releases", (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), "aviation-ingest-"));
  t.after(() => rmSync(directory, { recursive: true, force: true }));
  mkdirSync(path.join(directory, "checked"));
  mkdirSync(path.join(directory, "scripts"));
  for (const source of ["nasr", "cifp"])
    writeFileSync(
      path.join(directory, "checked", `${source}.json`),
      JSON.stringify(
        [current, next].map((release) => ({ ...release, source })),
      ),
    );
  writeFileSync(
    path.join(directory, "scripts/run-ingestion-job.sh"),
    [
      "#!/usr/bin/env bash",
      "set -euo pipefail",
      `plan=$(jq -rn --arg encoded "$2" '$encoded | @base64d')`,
      `release=$(jq -r '.[0] | "\\(.source)/\\(.cycle)"' <<< "$plan")`,
      "[[ $release == nasr/2026-10-01 ]] && exit 3",
      "[[ $release != cifp/2026-10-01 ]]",
      "",
    ].join("\n"),
    { mode: 0o755 },
  );
  const result = spawnSync(
    "bash",
    [
      path.resolve("scripts/ingest-checked-sources.sh"),
      "navigation",
      "checked",
      "reports/navigation.json",
    ],
    { cwd: directory, encoding: "utf8" },
  );
  assert.equal(result.status, 1, result.stderr);
  const reports = JSON.parse(
    readFileSync(path.join(directory, "reports/navigation.json"), "utf8"),
  );
  assert.deepEqual(
    reports.map((report) => [report.downloads[0].source, report.status]),
    [
      ["nasr", "withheld"],
      ["nasr", "success"],
      ["cifp", "failure"],
      ["cifp", "success"],
    ],
  );
  assert.ok(reports.every((report) => report.downloads.length === 1));
});

test("alerts on failures, incomplete official releases and expiry, notifies on changes, and ignores parsing gaps", async (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), "aviation-alert-"));
  const originalDirectory = process.cwd();
  t.after(() => {
    process.chdir(originalDirectory);
    rmSync(directory, { recursive: true, force: true });
  });
  process.chdir(directory);
  mkdirSync("checked");
  mkdirSync("reports");
  const { issues, comments, dependencies } = alertHarness();
  const now = Date.parse("2026-10-20T12:00:00Z");
  const succeeded = {
    CHECK_RESULT: "success",
    IMAGE_RESULT: "success",
    INGEST_RESULT: "success",
    TERRAIN_RESULT: "skipped",
    PURGE_RESULT: "success",
  };
  const failed = { ...succeeded, INGEST_RESULT: "failure" };

  writePublished(coveredStatus(0));
  writeReports([current, next], "failure");
  await notify(dependencies, failed, now);
  await notify(dependencies, failed, now);
  assert.equal(issues.length, 1);
  assert.deepEqual(issues[0].assignees, ["RISCfuture"]);
  assert.match(issues[0].body, /actions\/runs\/123/);
  assert.equal(comments.length, 0);

  writeReports([current, next], "withheld");
  await notify(dependencies, failed, now);
  assert.equal(comments.length, 1);
  assert.match(
    comments[0].body,
    /@RISCfuture.*nasr\/2026-10-29 \(withheld: incomplete release\)/,
  );

  writeReports([current, next], "success");
  const incomplete = coveredStatus(0);
  incomplete[0].nextVersion.validation.shortfalls = {
    fix: ["nasr 2026-10-29: 0 fix records, compared with 9 before."],
  };
  writePublished(incomplete);
  await notify(dependencies, succeeded, now);
  assert.equal(issues[0].state, "open");
  assert.match(
    comments[1].body,
    /nasr\/2026-10-29 \(published incomplete\)/,
  );
  assert.match(issues[0].body, /0 fix records, compared with 9 before/);

  writePublished(coveredStatus(3));
  await notify(dependencies, succeeded, now);
  assert.equal(issues[0].state, "closed");

  writeReports([current], "success");
  writePublished([{ source: "nasr", status: "available", version: current }]);
  await notify(
    dependencies,
    { ...succeeded, TERRAIN_RESULT: "failure" },
    Date.parse("2026-10-25T12:00:00Z"),
  );
  assert.equal(issues.length, 2);
  assert.match(issues[1].body, /nasr\/coverage \| expiring without successor/);
  assert.match(issues[1].body, /job\/terrain \| failure/);
});

test("lists published DOF coverage when its discovery fails, waits a day for a released DOF, and ignores unattempted upcoming releases", async (t) => {
  const directory = mkdtempSync(path.join(tmpdir(), "aviation-alert-"));
  const originalDirectory = process.cwd();
  t.after(() => {
    process.chdir(originalDirectory);
    rmSync(directory, { recursive: true, force: true });
  });
  process.chdir(directory);
  mkdirSync("checked");
  mkdirSync("reports");
  const { issues, dependencies } = alertHarness();
  const following = {
    source: "nasr",
    cycle: "2026-11-26",
    effectiveFrom: "2026-11-26T09:01:00Z",
    effectiveUntil: "2026-12-24T09:01:00Z",
  };
  writeFileSync("checked/nasr.json", JSON.stringify([next, following]));
  writeFileSync("checked/cifp.json", "[]");
  writeFileSync("checked/aircraft.json", "[]");
  writeFileSync(
    "reports/navigation.json",
    JSON.stringify([{ downloads: [next], status: "success" }]),
  );
  const nasr = {
    source: "nasr",
    status: "available",
    version: next,
    nextVersion: following,
  };
  const dofDownload = {
    source: "dof",
    cycle: "2026-09-29",
    effectiveFrom: "2026-09-29T00:00:00Z",
    effectiveUntil: "2026-11-24T00:00:00Z",
  };
  writePublished([
    nasr,
    {
      source: "dof",
      status: "available",
      version: {
        ...dofDownload,
        cycle: "20260927",
        validation: { download: dofDownload },
      },
    },
  ]);
  const dofUnposted = {
    DUE_SOURCES: JSON.stringify(FAA_SOURCES),
    CHECK_RESULT: "failure",
    IMAGE_RESULT: "success",
    INGEST_RESULT: "success",
    TERRAIN_RESULT: "skipped",
    PURGE_RESULT: "skipped",
  };

  await notify(dependencies, dofUnposted, Date.parse("2026-11-23T14:00:00Z"));
  assert.equal(issues.length, 1);
  assert.match(
    issues[0].body,
    /\| dof \| 2026-09-29 \| Current\/latest \| 2026-09-29T00:00:00Z \| 2026-11-24T00:00:00Z \| published; discovery failed \|/,
  );

  writePublished([
    nasr,
    {
      source: "dof",
      status: "unavailable",
      reason: "dof release 20260927 expired.",
    },
  ]);
  await notify(dependencies, dofUnposted, Date.parse("2026-11-24T06:00:00Z"));
  assert.equal(issues[0].state, "closed");

  await notify(dependencies, dofUnposted, Date.parse("2026-11-25T06:00:00Z"));
  assert.equal(issues.length, 2);
  assert.match(issues[1].body, /dof\/coverage \| unavailable/);
  assert.match(issues[1].body, /job\/check \| failure/);
  assert.doesNotMatch(issues[1].body, /nasr\/2026-11-26 \|/);
});

function writeReports(releases, status) {
  writeFileSync("checked/nasr.json", JSON.stringify(releases));
  writeFileSync(
    "reports/navigation.json",
    JSON.stringify(
      releases.map((release) => ({ downloads: [release], status })),
    ),
  );
}

function writePublished(results) {
  writeFileSync(
    "published-status.json",
    JSON.stringify({ result: { structuredContent: { results } } }),
  );
}

function coveredStatus(parseErrors) {
  return [
    {
      source: "nasr",
      status: "available",
      version: current,
      nextVersion: {
        ...next,
        validation: { parse_errors: { count: parseErrors } },
      },
    },
  ];
}

function alertHarness() {
  const issues = [];
  const comments = [];
  const api = {
    listForRepo() {},
    async create(issue) {
      issues.push({ ...issue, number: issues.length + 1, state: "open" });
    },
    async update(update) {
      Object.assign(
        issues.find((issue) => issue.number === update.issue_number),
        update,
      );
    },
    async createComment(comment) {
      comments.push(comment);
    },
  };
  const dependencies = {
    github: {
      rest: { issues: api },
      paginate: async () => issues.filter((issue) => issue.state === "open"),
    },
    context: {
      repo: { owner: "RISCfuture", repo: "Aviation-MCP" },
      serverUrl: "https://github.com",
      runId: 123,
    },
    core: { info() {}, warning() {} },
  };
  return { issues, comments, dependencies };
}

test("reports stale community data and expired official data that is still served", () => {
  const now = Date.parse("2026-10-20T12:00:00Z");
  const lapsed = coverageProblems(
    [
      { source: "nasr", status: "expired", version: current },
      {
        source: "openaip",
        status: "current",
        version: { cycle: "2026-10-19" },
        datasets: [
          { dataset: "ch", status: "stale" },
          { dataset: "de", status: "current" },
        ],
      },
      {
        source: "ourairports",
        status: "stale",
        version: { cycle: "2026-09-01" },
      },
      {
        source: "ofm",
        status: "current",
        datasets: [{ dataset: "ed", status: "expired" }],
      },
      {
        source: "uk_aip",
        status: "current",
        version: { ...current, effectiveUntil: "2026-10-25T00:00:00Z" },
      },
    ],
    now,
  );
  assert.deepEqual(
    lapsed.map(({ key, status }) => [key, status]),
    [
      ["nasr/coverage", "serving expired data"],
      ["openaip/coverage", "serving stale data"],
      ["ourairports/coverage", "serving stale data"],
      ["ofm/coverage", "serving expired data"],
      ["uk_aip/coverage", "expiring without successor"],
    ],
  );
  assert.match(lapsed[1].detail, /1 dataset\(s\) lapsed: ch \(stale\)/);
});
