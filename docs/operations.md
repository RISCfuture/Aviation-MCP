# Operating Aviation MCP

Recoverable source errors produce partial publications with usable records and
persisted diagnostics. Structural failures, invalid cycle metadata, and empty
imports prevent publication. Enabled domains still require effective source data.

## Process roles

- `APP_ROLE=stage` enables offline source parsing commands without opening a
  database connection. Run these in ingestion jobs, not serving processes.
- `APP_ROLE=ingest` uses `INGEST_DATABASE_URL` for migrations, publication and
  purge commands. Its pools retain connections until the bounded job exits,
  keeping the database awake through distribution normalization and publication.
- `APP_ROLE=serve` uses `DATABASE_URL` and exposes `/mcp`, `/health`, `/ready`
  and `/metrics`. This is the default role. Startup refuses a `DATABASE_URL`
  whose role can modify aviation records or create objects in `public`, so a
  serving process needs its database reachable when it boots.

Use separate Fly apps for serving and private ingestion jobs so serving
machines never receive the ingestion credential. Both can use the same image.
The serving role needs read access to aviation source/record/manifest tables,
and read/write access to the weather cache, leases, provider budgets/cooldowns
and admission buckets. It must not own or publish aviation records.
The ingestion role needs migration, publication, purge and table-statistics
maintenance privileges.

`NOTAM_DATABASE_URL` is a separate credential. Its database role must be
read-only; startup checks reject mutation privileges on the queried NOTAM
tables. The Aviation MCP network has a private Flycast address on `notams-db-18`.
The dedicated `aviation_mcp_notams` role can read only `notams` and
`ingestion_state`, with read-only transactions enabled by default.

## Configuration

| Variable | Default / behavior |
| --- | --- |
| `AVIATION_GROUPS` | All domain groups; comma-separated, disabled tools omitted |
| `WEATHER_SOURCES` | `awc,open_meteo` |
| `MCP_ALLOWED_ORIGINS` | `https://aviation-mcp.org` |
| `PORT` | `8080` |
| `MCP_TIMEOUT_SECONDS` | `30`, configurable from 1 to 60 |
| `PUBLIC_RATE_PER_MINUTE` | `60` tool calls per client network (IPv4 address or IPv6 /64), metered in memory |
| `PUBLIC_RATE_BURST` | `20` |
| `PUBLIC_CONCURRENCY` | `2` in-flight `/mcp` requests per client network |
| `CONNECTOR_EGRESS_RANGES` | None; comma-separated CIDR ranges of hosted connectors, each sharing one budget |
| `CONNECTOR_RATE_PER_MINUTE` | `600` per connector range |
| `CONNECTOR_RATE_BURST` | `120` |
| `CONNECTOR_CONCURRENCY` | `24` in-flight `/mcp` requests per connector range |
| `GLOBAL_RATE_PER_MINUTE` | `1200` tool calls across all clients |
| `GLOBAL_RATE_BURST` | `200` |
| `WEATHER_CACHE_SECONDS` | `900` |
| `DATABASE_WAIT_SECONDS` | `15`, bounded database cold-start wait: the aviation pool's acquisition timeout and the window in which transient connection failures are retried. A retry started near the end of the window can still wait for a pooled connection, so keep it at most half of `MCP_TIMEOUT_SECONDS` |
| `OPEN_METEO_ENDPOINT` | `https://api.open-meteo.com/v1/forecast` |
| `OPEN_METEO_API_KEY` | Optional; configure only for the selected endpoint |
| `OPEN_METEO_MINUTE_LIMIT` | `600` locally tracked weighted units |
| `OPEN_METEO_HOUR_LIMIT` | `5000` |
| `OPEN_METEO_DAY_LIMIT` | `10000` |
| `OPEN_METEO_MONTH_LIMIT` | `300000` |
| `SENTRY_DSN` | None; error reporting is disabled when unset. Set in `fly.toml` and the ingestion machine config |
| `SENTRY_ENVIRONMENT` | `development`; `production` on Fly |
| `SENTRY_RELEASE` | The git SHA baked into the image |
| `SENTRY_DATABASE_PATH` | `/tmp/aviation-sentry`, also used when the configured path is unusable; `/data/terrain/sentry` on the serving volume |

Domain groups are `airports`, `navigation`, `airspace`, `procedures`,
`obstacles`, `aircraft`, `weather`, `notams`, `geography`, `status`, `terrain`,
and `performance`.
Enabling `notams` requires its connection URL. A client cannot enable an
operator-disabled weather provider.

The Fly configuration enables all domain groups. Missing datasets degrade their
tools without removing the entire service from readiness. Source parsing gaps
remain visible in query results; enabling a group does not imply complete source
or geometry coverage.

Quota counters are local estimates, not authoritative upstream remaining
quota. Cache hits do not reserve upstream units. Provider failures remain
structured tool errors; public admission failures return HTTP 429. Every `/mcp`
POST holds a concurrency slot while it runs, and each `tools/call` in it draws a
token. A JSON-RPC batch holds at most 10 messages; a request needing more tokens
than a full bucket holds is refused with HTTP 400 `too_many_tool_calls`. Admission
refusals log `budget` (`public`, `connector` or `global`) naming the budget
that was exhausted; it is never sent to the client.

A non-initialize `/mcp` POST whose `MCP-Protocol-Version` header names a version
the server does not implement gets HTTP 400 with JSON-RPC error `-32022`
(`Unsupported protocol version`) and `data.supported` (newest first) and
`data.requested`; the `id` echoes a single request and is `null` for a batch.
`initialize` requests and requests without the header are not checked. The
`Accept` header must list `application/json`, `application/*` or `*/*` without
`q=0`; otherwise the response is HTTP 406.

## Staging and publication

The executable is `aviation-mcp`; the container uses it as its entry point.
These command forms describe the implemented staging interface:

```text
APP_ROLE=stage aviation-mcp stage-nasr CSV-ZIP OUTPUT-JSON
APP_ROLE=stage aviation-mcp stage-cifp EXTRACTED-CIFP OUTPUT-JSON
APP_ROLE=stage aviation-mcp stage-dof EXTRACTED-DOF RELEASE-TIME NEXT-RELEASE-TIME OUTPUT-JSON
APP_ROLE=stage aviation-mcp stage-aircraft DIRECTORY RELEASE PUBLISHED-TIME OUTPUT-JSON
```

All time arguments use ISO 8601 with a timezone. DOF currency dates are not
release dates: use the FAA's published release schedule for the two boundaries.
Aircraft snapshots have no invented expiration date. Record the provenance of
an aircraft release timestamp, especially when only an HTTP modification time
is available instead of a precise publication time.

NASR and CIFP publish independently; both switch cycles at the FAA's 0901Z
changeover, so their effective versions always share a cycle, and a CIFP whose
cycle differs from the effective NASR's is not served. A later import of a
source cycle supersedes the earlier import of that cycle. An import whose content
and parser revision match a published version is recorded as an `unchanged` run
and not republished, because the FAA's CDN serves identical files with differing
`ETag` and `Last-Modified` validators. DOF releases keep
their release-date-midnight boundaries. When a source has no effective
version, `get_data_status` names when it expired and any staged successor.
Queries still answer from the latest lapsed version of that source when no
better-ranked source covers the record, and label it `expired`.

## Source priority and labels

Records are stored per source and composed at query time. Each real-world
entity comes whole from the best-ranked source that has it: a current official
source, then a current community source (fresh before stale), then an expired
official source, then an expired community source. A lower-ranked record that
matches a higher-ranked one by identity key within 5 NM (airports) or 10 NM
(navaids and reporting points) is dropped, and a record with no match is dropped
where a better-tier source is exhaustive for its country and kind (NASR airports
and DOF obstacles for the United States and its territories). Safe, independent
fields (codes, aliases, municipality, country, links) are merged from the other
sources with per-field provenance; runways, positions, elevations, frequencies,
procedures and geometry are never merged. IATA codes are aliases, never identity.

| Source | Authority | Partition | Standing rule |
| --- | --- | --- | --- |
| `nasr`, `cifp`, `dof` | official | none | expired after `effectiveUntil` |
| `aircraft` | official | none | no expiry date |
| `uk_aip`, `uk_obstacles` | official | none | expired after the AIRAC cycle |
| `ofm` (open flightmaps) | community | region | expired after the AIRAC cycle |
| `openaip` | community | country | stale 7 days after its last export |
| `ourairports` | community | none | stale 30 days after its last snapshot |

Every result's `sources` metadata names each source version's authority, status
(`current`, `stale`, `expired` or `next`), `staleSince`, dataset, license and
attribution. Stale is community data older than its threshold; expired is data
past a published effective date. Each partition keeps its current version, any
next version and, only while it has no current version, the latest lapsed
version with its records, so an expired source is a whole-source fallback that
never resurrects entities a current cycle dropped. Pagination cursors bind to
the ranked versions of the query's kinds, so a status flip invalidates them and
an unrelated source publish does not.

OpenAIP (CC BY-NC 4.0), open flightmaps and NATS publish under their own terms,
which each result's license and attribution fields carry. OpenAIP is ingested
per country with `APP_ROLE=ingest aviation-mcp ingest-openaip [--countries CC,..]`,
and only countries whose export changed are republished.

Before publishing, each staged version is compared with the newest published
version of its source. It is incomplete when a record family failed to parse as
a whole, when a kind the published version had is missing, or when a kind with
at least 100 records drops by more than 10%. In a community chart, controlled
airspace is also counted by itself, from 10 records up, and temporarily reserved
airspace (TRA, TSA and CBA) is not counted, because publishers add and remove it
freely.

What happens to an incomplete release depends on who publishes it:

- A community release is withheld. The run is recorded as `withheld` and exits
  with status 3; the published data stays unchanged and expires on schedule.
- An official release is published, because pilots must use the current official
  cycle. Its `validation.shortfalls` lists what it lacks by record kind, answers
  that search those kinds warn about it, and the alert issue stays open. Later
  cycles are compared with the last complete count, so the warning stays until
  the records return. Check it against the publisher's notices. If the loss is
  ours, fix the importer; if the publisher removed the records, approve the
  count as below. Either way, raise the importer's revision, which imports the
  cycle again. Only an official release of which nothing could be read is
  withheld.

Each source is ingested by its own job, so a problem in one never holds back
another. Runs still marked `staging` after an hour are marked failed when the
next ingestion starts.

A publisher sometimes removes records on purpose. To accept such a release,
confirm the change in the publisher's notices or the state's AIP, then add a
`ReviewedCount` to `ReviewedCount.approved` with the source, dataset, cycle,
record kind (`controlled airspace` for that count) and new count that the run
logged or the alert lists, and a comment naming the notice. Once that image is
deployed, the next scheduled run that checks the source publishes the release.
The approval covers only that exact count: another cycle, another count or a
record family that failed to parse is still withheld. An entry can be deleted
once its release is published, because later releases are compared with that
one.

With the ingestion credential injected into the process environment:

```text
APP_ROLE=ingest aviation-mcp migrate --yes
APP_ROLE=ingest aviation-mcp publish-bundle BUNDLE-JSON
APP_ROLE=ingest aviation-mcp purge
```

Publication inserts the batch, refreshes PostgreSQL statistics, computes source
counts, swaps the manifest and purges obsolete data in one transaction.
Failed transactions leave the active manifest unchanged and record a failed
ingestion run. Each partition retains its current and next versions and, while it
has no current version, its latest lapsed version; purge deletes the rest, and
the retention rule applies on queries even if scheduled maintenance has not run.
Clients must restart pagination cursors whose ranked versions changed. Cursors are authenticated with a key held
only by the serving process, so a restart also expires them, and paging stops
at offset 10,000: a query matching more reports partial completeness and must
be narrowed.

Deployments migrate with the new image before deploying it, and a failed
deployment rolls back to the previous image without reverting the schema. A
release's migrations therefore only add to the schema; a column or index the
code stops using is dropped one release later, once rolling back no longer
returns to an image that needs it. The `aviation_records.supplemental` column
and the `aviation_name` and `aviation_airport` indexes are retained on that
basis and can be dropped in the next release.

The `IdentifierLookupIndex` migration indexes FAA location identifiers stored in
record JSON alongside the primary identifier index. Both branches of identifier
lookups need indexes to avoid scanning and decoding every airport record.
Index maintenance must serialize with publication's `ANALYZE`. The migration
takes the publication advisory lock, replaces an invalid index left by an
interrupted build, and preserves a valid index. Manual recovery uses the same
transaction in `scripts/repair-identifier-index.sql`. It pauses publications;
replacing an invalid index can also block record queries until commit.

Before maintenance through a direct `fly postgres connect` console, temporarily
disable database autostop with
`fly machine update d893031c12de58 --app aviation-mcp-db --autostop=off --yes`.
Direct SSH console activity does not keep Fly Proxy's connection count active.
Restore `--autostop=stop` after the SQL completes, the index reports both
`indisvalid` and `indisready` as true, and public queries have been checked.
Do not run concurrent index creation alongside ingestion: its snapshot wait can
deadlock with the publication transaction's `ANALYZE` lock.

The ingestion workflow checks NASR, CIFP, DOF and aircraft independently every
six hours and preloads available next-cycle releases. The first regular run of
each day also checks OpenAIP, UK AIP, UK obstacles and open flightmaps, and the
first run of each Monday checks OurAirports. A second schedule polls
every 20 minutes from two days before each DOF release, on the FAA's 56-day
cadence, until that release is published or two weeks have passed. GitHub
delays and drops scheduled runs, so every ingesting run in that window waits
20 minutes and dispatches the next poll (`dof_poll`) unless the release is
published or another run is already waiting. The newest linked DOF row is a
candidate as soon as the FAA links it; it expires at the next scheduled
release, and discovery fails with a message naming an overdue release. Each
ingest leg fingerprints its checked releases with the ingestion image and
skips dispatch when an earlier run published the identical set; legs run one
at a time. Terrain publication and purge run once a day, and a manual run can
force dispatch.
The standalone Swift checker downloads metadata without database credentials.
When a host rejects HEAD with HTTP 405, 501, or 503, it probes the first byte
with a range GET and preserves the returned validators. It makes up to three
attempts, 15 seconds apart, for each request that times out, loses its
connection, or receives a 5xx response.

Each discovered release is attempted even when an earlier cycle fails. Ingestion
result artifacts record success, failure, or an incomplete attempt for each cycle.
The scheduled and manually dispatched workflow opens an issue assigned to and
mentioning `@RISCfuture` for failed jobs (including terrain and purge), failed,
withheld, incomplete or unconfirmed releases, unavailable sources, and NASR or CIFP
releases expiring within a week with no successor staged. The FAA links each
DOF only once it is released, so a missing DOF is reported only when it is
still unposted a day after its scheduled release. Upcoming releases not yet
attempted and parsing gaps are informational. The issue lists effective dates,
including the published release of any source whose discovery failed, and
links to the workflow and Fly ingestion logs. It gains a comment whenever a problem appears or changes
status, and closes when none remain. GitHub
delivers the assignment and mention notifications according to the user's account
notification settings.

Run `node --test .github/scripts/*.test.cjs` to verify run planning, release
failure isolation and notification/recovery behavior. The workflow runs these
checks before dispatching ingestion.

Ingestion, terrain and purge jobs run the image the serving machines run,
resolved by `scripts/deployed-image.sh` with `FLY_SERVER_API_TOKEN`. Secret
`FLY_INGEST_API_TOKEN` is an `aviation-mcp-ingest` app-scoped deployment token
available only to the step that dispatches machines. `scripts/run-ingestion-job.sh` starts bounded private jobs,
checks their exit status and destroys their machines afterward. Database
credentials are injected by Fly into the ingestion app, not GitHub Actions.
If cleanup fails, the script reports the machine ID for operator removal.

`ingest-sources` verifies download validators and parsed effective dates, records
download provenance, and skips an unchanged release only when its parser
revision and source validators match. Partial releases keep their parser error
counts and bounded diagnostic samples under `validation.parse_errors`, including
record identities, source lines, and fields when available. Query results report
partial completeness when the returned records are affected.
`get_data_status` exposes diagnostics for current and staged next releases.

Invalid records are skipped while valid records continue through normalization.
NASR field errors retain the record and mark unknown fields. Rejected CIFP legs
retain the procedure's remaining legs but withhold its derived geometry to avoid
connecting across omitted legs. NASR route geometry is also withheld when a
reported error may have removed a route element. Partial publication does not
extend source expiration dates.

SwiftNASR's pinned CSV implementation cannot resume after a row error in its
fix, FSS, or coded-departure-route parsers, and silently skips truncated CSV
rows. The server preserves returned records and reports errors it receives;
complete recovery of those rows requires the upstream changes documented in
that package's `AVIATION-MCP-BUGS.md`.

AWC batches retain usable METARs and TAFs when neighboring reports are malformed.
Weather responses expose `parsing_gaps` and partial completeness. A batch with
no usable reports remains unavailable. The workflow applies the retention rule
even after ingestion failure.

The server retries an upstream weather request up to twice, after about 1 s and
2 s, when it gets a 5xx without `Retry-After`, a timeout or a connection error.
Retries do not consume more provider budget. A failure that remains after the
retries is shared for about 10 s; a 429 or any response with `Retry-After` is
not retried and keeps its provider cooldown. Attempts and retries end 2 s
before `MCP_TIMEOUT_SECONDS`, so a slow provider produces an answer that names
it instead of a 504; a failure cut short that way is not shared. Tools that
only compute from weather values, such as `takeoff_performance`, do not fetch
the TAF when a METAR supplies the values.

## Error reporting and logs

Defects are reported to Sentry (organization `timcodes`, project `aviation-mcp`):
unexpected tool failures, thrown errors that become HTTP 500 or above, fatal
startup errors other than an incomplete release, and crashes from signals or
traps. A reported tool failure still returns `service_failure` to the client.
Expected outcomes are not reported: invalid input, unavailable or expired data,
expired cursors, weather and terrain failures, cancellation, gateway timeouts and
overload, an incomplete release, database connectivity failures, and source or
download problems (`StorageError.sourceRejected`). Events never carry
`EDGE_PROXY_SECRET`, client headers, database URLs, cursors or client addresses.
A failed connection attempt is retried, and so is a transaction whose
connection died before `BEGIN` completed, since nothing has run by then. A
read-only transaction, begun as `BEGIN READ ONLY`, is also replayed after a
connection loss at any point. A transaction that can write is never replayed
once it has begun. Retries back off from half a second to a steady two seconds
and start for up to `DATABASE_WAIT_SECONDS`, which outlasts the aviation
database waking from autostop: it refuses connections, then drops the first
ones it accepts.

A tool call that still cannot reach a database (a pool acquisition timeout, a
connection the server closed or refused, or a server shutting down or starting
up) returns `temporarily_unavailable` with a `retryAt` a few seconds ahead,
and is not reported. Its tool call log line has outcome
`temporarily_unavailable`, so database wake-ups are visible in the logs.

Crash reporting uses sentry-native's `inproc` backend, built into the Docker
image only through the `Sentry` package trait, so macOS and CI test builds do
not need it. A crash stores an event of frames and modules, with no memory, and
the next `sentry_init` sends it. Serving crashes are sent when Fly restarts the
machine, from `SENTRY_DATABASE_PATH` on the volume. Ingestion crashes are sent
by `/app/run-job`, which runs `aviation-mcp sentry-flush` (bounded to 15
seconds) after an abnormal exit with status above 128.

The Dockerfile's `symbols` stage exports the split debug file. The `Server`
workflow creates the Sentry release, sets its commits, uploads the debug files,
then finalizes the release and records the production deploy after the
cold-start check. These steps never block a deploy. They use the repository
secret `SENTRY_AUTH_TOKEN`, an organization token with the `org:ci` scope.

Each tool call logs one `info` line, `tool call`, with `tool`, `outcome`,
`completeness`, `duration_ms`, `result_count`, `fly_request_id`, `jsonrpc_id`
and `arguments`. Arguments omit the cursor and are limited to 1024 bytes; a
reported tool failure carries the same arguments and request IDs. HTTP
rejections log `request rejected` at `notice` with `status`, `path`,
`fly_request_id` and `reason`: the error's reason, the JSON-RPC `error.message`,
or an admission body's `error`, without control characters and limited to 200
bytes. Admission refusals also log `budget`. Find a call with:

```text
fly logs -a aviation-mcp-server | grep <fly_request_id>
```

To verify reporting end to end, run the ingest-role checks against the deployed
image:

```bash
export FLY_API_TOKEN=$(fly auth token)
export AVIATION_INGEST_IMAGE=$(scripts/deployed-image.sh)
scripts/run-ingestion-job.sh sentry-check          # handled event; exits 0
scripts/run-ingestion-job.sh sentry-check --trap   # crash; exits nonzero
```

Sentry should show both events under the deployed release, and the crash's top
`aviation-mcp` frames should name Swift functions.

## Verification and deployment files

`Dockerfile` builds the Swift executable and resource bundles into a non-root
Swift runtime image. `fly.toml` targets `aviation-mcp-server` in the Aviation MCP
organization and uses `/ready` for serving health checks. `/ready` requires
working database queries. Missing effective datasets return HTTP 200 with
`data_status: degraded` and `unavailable_sources`, keeping unaffected tools and
source status reachable. Tools requiring a source with no version at all return an
unavailable result. Expired data is served, labelled `expired`, only where no
better-ranked source answers. Readiness does not establish
source semantic parity or full geometry coverage.

The GitHub workflows build all six pinned aviation libraries independently,
build/test the server against PostGIS, check formatting and supporting files,
and smoke-test the image: it migrates a fresh PostGIS database, serves `/ready`
under a role granted by `scripts/database-privileges.sql`, and refuses to serve
with the migrating role. The integration tests require
`TEST_DATABASE_URL` and reset the entire `public` schema: use a disposable test
database only.

The public repository is `RISCfuture/Aviation-MCP`. The deployed endpoint is
`https://aviation-mcp.org/mcp`, with tools from the enabled groups in
`fly.toml`.
A Cloudflare Worker serves the website and proxies MCP traffic to Fly. The custom PostgreSQL 18/PostGIS database has a 10 GB encrypted
volume. Apply `scripts/database-privileges.sql` after running migrations with
the ingestion role to grant the serving role only its required table privileges.
