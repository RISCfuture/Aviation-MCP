# Aviation MCP

Swift 6.4/Vapor aviation server using the official MCP SDK's stateless Streamable
HTTP transport at **<https://aviation-mcp.org/mcp>**.

The server exposes 30 tools for airports, navigation, holding entries,
airspace, procedures, cold temperature altitude corrections, obstacles,
aircraft, weather, G-AIRMETs, SIGMETs and PIREPs, runway wind components,
density altitude and airspeed conversion, NOTAMs, geography, magnetic
variation, daylight and regulatory night, terrain, aircraft performance planning
and source status, plus four deprecated `sf50_*` aliases of the performance tools
that keep their SF50-only arguments and results for older clients until those
clients move.

Performance planning covers the [aircraft in this list](docs/aircraft.md), from
light singles to business jets. The figures come from
[AircraftPerformance](https://github.com/SF50-TOLD/SF50-Performance) and the
packages in [AircraftData](https://github.com/SF50-TOLD/AircraftData), and
`aircraft_catalog` lists each aircraft's manuals, options, inputs and limits.
[docs/performance.md](docs/performance.md) explains what each figure means and
what is not covered.

Airports, navigation, airspace and obstacles combine official FAA and UK AIP data
with community data from OurAirports, OpenAIP (CC BY-NC 4.0) and open flightmaps.
Each record comes from the best-ranked source (current official, current
community, expired official, expired community), and every result labels its
sources with authority, current/stale/expired standing, license and attribution.
Procedures, routes, NOTAMs and obstacle completeness remain U.S.-centric; see
[docs/operations.md](docs/operations.md).
Recoverable parsing errors retain valid records and flag partial coverage.
Complete source coverage and all five original acceptance cases have not yet
been established.

The serving machine suspends and the custom PostgreSQL/PostGIS machine stops
when idle. An October 28, 2026 probe with both machines stopped completed its first MCP
request in 9.94 seconds without retries; the warm request took 0.31 seconds.
These are single measurements, not latency guarantees.

## Linux dependency verification

Install Docker and start its daemon, then run:

```sh
docker pull swift:6.4-noble
scripts/verify-linux-libraries.sh
```

The script builds each pinned library target in a fresh Linux container in
release mode. It checks every library even if one fails and exits nonzero when
any build fails. To check one library, pass its name:

```sh
scripts/verify-linux-libraries.sh SwiftMETAR
```

Evidence is written to `.build/linux-libraries/`: one log per library, a TSV
containing revisions and exit codes, and the resolved container image digest.
Use a distinct `VERIFICATION_OUTPUT` directory for concurrent invocations.
`SWIFT_IMAGE` can select another pre-pulled Swift toolchain image.

GitHub Actions runs all six checks as independent matrix jobs and uploads the
logs even when a build fails. The workflow must pass before source-dependent
features are accepted. These are library build checks, not library test runs.

## Implementation references

- [Progress and decisions](docs/implementation-progress.md)
- [Original acceptance cases and Squawk comparison](docs/acceptance.md)
- [Route string resolution with `resolve_route`](docs/resolve-route.md)
- [On-demand terrain queries and operations](docs/terrain.md)
- [Marketing website and Cloudflare deployment](site/README.md)
