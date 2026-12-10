const assert = require("node:assert/strict");
const { test } = require("node:test");
const {
  DAILY_SOURCES,
  FAA_SOURCES,
  WEEKLY_SOURCES,
  REGULAR_SCHEDULE,
  RELEASE_WINDOW_SCHEDULE,
  plan,
} = require("./ingestion-plan.cjs");

test("polls frequently only around a scheduled DOF release", () => {
  const scheduledPoll = (time) =>
    plan({
      eventName: "schedule",
      schedule: RELEASE_WINDOW_SCHEDULE,
      now: Date.parse(time),
    });
  const dispatchedPoll = (time) =>
    plan({
      eventName: "workflow_dispatch",
      inputs: { dof_poll: "true" },
      now: Date.parse(time),
    });
  for (const poll of [scheduledPoll, dispatchedPoll]) {
    assert.deepEqual(poll("2026-11-10T12:00:00Z"), {
      check: false,
      ingest: false,
      maintenance: false,
      dofRelease: "",
      dofWindow: "",
      checkSources: "[]",
      ingestSources: "[]",
    });
    for (const time of [
      "2026-11-22T00:00:00Z",
      "2026-11-24T05:00:00Z",
      "2026-12-07T23:00:00Z",
    ])
      assert.deepEqual(poll(time), {
        check: true,
        ingest: true,
        maintenance: false,
        dofRelease: "2026-11-24",
        dofWindow: "2026-11-24",
        checkSources: JSON.stringify(FAA_SOURCES),
        ingestSources: '["navigation","dof","aircraft"]',
      });
    assert.equal(poll("2026-12-08T00:00:00Z").check, false);
  }
});

test("runs maintenance once a day, polls DOF from ingesting runs, and only checks on push or pull request", () => {
  const regular = (time) =>
    plan({
      eventName: "schedule",
      schedule: REGULAR_SCHEDULE,
      now: Date.parse(time),
    });
  assert.equal(regular("2026-11-01T00:40:00Z").maintenance, true);
  assert.equal(regular("2026-11-01T06:40:00Z").maintenance, false);
  assert.equal(regular("2026-11-01T06:40:00Z").ingest, true);
  assert.deepEqual(regular("2026-11-23T06:40:00Z"), {
    check: true,
    ingest: true,
    maintenance: false,
    dofRelease: "",
    dofWindow: "2026-11-24",
    checkSources: JSON.stringify(FAA_SOURCES),
    ingestSources: '["navigation","dof","aircraft"]',
  });
  for (const eventName of ["push", "pull_request"]) {
    assert.deepEqual(
      plan({ eventName, now: Date.parse("2026-11-23T06:40:00Z") }),
      {
        check: true,
        ingest: false,
        maintenance: false,
        dofRelease: "",
        dofWindow: "",
        checkSources: JSON.stringify([
          ...FAA_SOURCES,
          ...DAILY_SOURCES,
          ...WEEKLY_SOURCES,
        ]),
        ingestSources: "[]",
      },
    );
  }
});

test("checks community sources on their own cadence and every source on demand", () => {
  const checked = (eventName, time, extra = {}) =>
    JSON.parse(
      plan({
        eventName,
        schedule: REGULAR_SCHEDULE,
        now: Date.parse(time),
        ...extra,
      }).checkSources,
    );
  const everything = [...FAA_SOURCES, ...DAILY_SOURCES, ...WEEKLY_SOURCES];
  assert.deepEqual(checked("schedule", "2026-11-23T00:40:00Z"), everything);
  assert.deepEqual(checked("schedule", "2026-11-24T00:40:00Z"), [
    ...FAA_SOURCES,
    ...DAILY_SOURCES,
  ]);
  assert.deepEqual(checked("schedule", "2026-11-23T12:40:00Z"), FAA_SOURCES);
  assert.deepEqual(
    checked("workflow_dispatch", "2026-11-24T12:40:00Z"),
    everything,
  );
  assert.deepEqual(
    JSON.parse(
      plan({
        eventName: "schedule",
        schedule: RELEASE_WINDOW_SCHEDULE,
        now: Date.parse("2026-11-23T00:40:00Z"),
      }).checkSources,
    ),
    FAA_SOURCES,
  );
  assert.deepEqual(
    JSON.parse(
      plan({
        eventName: "workflow_dispatch",
        now: Date.parse("2026-11-24T12:40:00Z"),
      }).ingestSources,
    ),
    [
      "navigation",
      "dof",
      "aircraft",
      "openaip",
      "uk_aip",
      "uk_obstacles",
      "ofm",
      "ourairports",
    ],
  );
});
