# Directory verification

MCP Inspector 2.12.0 exercised all 17 tools against
<https://aviation-mcp.org/mcp> on October 29, 2026 UTC. Each final call returned
`isError: false` and nonempty structured results. These are tool-level checks;
they do not establish how ChatGPT or Claude selects tools or summarizes results.

| Tool | Inputs | Result |
| --- | --- | --- |
| `find_airports` | KDEN | One airport; partial source coverage |
| `get_airport` | KDEN | Airport and runways; partial source coverage |
| `find_navigation` | SNS, navaid | One record; partial source coverage |
| `get_airway` | V25, SNS to PRB | Ordered airway; partial source coverage |
| `find_routes` | Preferred routes, limit 3 | Three records; partial source coverage |
| `query_airspace` | KAUS, airspace | Two records; partial source coverage |
| `find_procedures` | KBOS approaches | 42 records; source and geometry warnings |
| `get_procedure` | KBOS, I04R, GOSHI | One procedure; source and geometry warnings |
| `query_obstacles` | KHAF WOHLI–MAVKC–RW30 path, 1 NM, highest first | Ten obstacles, complete |
| `get_aircraft` | SF50 | One record, complete |
| `get_weather` | KATL, AWC, wind/visibility/cloud fields | One report, complete |
| `parse_weather` | Supplied KATL METAR and explicit reference time | Parsed report, marked client-supplied |
| `query_notams` | KORD, current six-hour window | 138 notices, complete |
| `convert_coordinates` | Denver coordinates to UTM | One conversion, complete |
| `compute_geometry` | JFK to LAX airport positions | One distance/bearing result, complete |
| `get_data_status` | No arguments | Five sources available; NASR/CIFP partial |
| `query_terrain` | KTRK to KMMH airport positions, 1 NM half-width | One corridor analysis, complete |

The partial NASR/CIFP results expose three parsing diagnostics per source in the
2026-10-29 cycle. Procedure geometry gaps remain explicit. The DOF recovery import
succeeded in ingestion run
[40824999908](https://github.com/RISCfuture/Aviation-MCP/actions/runs/40824999908);
the public status response reports 656,884 obstacles and no parse errors using
`dof-adapter-4`.

An unpaced Inspector batch reached the server's admission limit. Paced retries
succeeded. Three connection timeouts were retried with Node's IPv4-first DNS
ordering and succeeded. The strict discovery check found zero schema errors and
17 identical portability warnings: the shared `rateLimits` output property uses
the legal JSON Schema union `type: ["array", "object"]`.

Airport and procedure coordinates for route queries came from the public MCP
responses. Detailed example outcomes and procedure-path limits are in
[website verification](../site/examples-verification.md). Live counts and weather
values change; successful queries do not certify flight safety or completeness
of upstream data.

## Release 1.5.1

On December 27, 2026, the tools and skills of 1.5.1 were tested with a local build of the server
that covers 60 performance aircraft.

| Check | Observed result |
| --- | --- |
| Catalogue, takeoff, landing, climb and limits for each of the 60 types | Each call returns a report |
| 9,600 calculations, 200 configurations, compared with 1.5.0's server | Differences traced to the new aircraft data, the calculation library or the server's own rules |
| SF50 landing at 5,000 lb with a 25 kt gust | Higher approach speed; same landing distance |
| SF50 takeoff on turf, 4,000 ft TORA and 9,000 ft TODA | No ground run, so the distance is compared with 4,000 ft |

A runway that slopes where a manual has no slope correction gets the length for a level runway. A
slope of at least 0.05% adds the note `level_runway_length`.

After that server was deployed, direct calls to the production endpoint returned:

| Tool | Inputs | Result |
| --- | --- | --- |
| `aircraft_catalog` | No type | 60 types, with `c400` and `t240` |
| `takeoff_performance` | DA40-180 at 2,400 lb, KTRK 20, 15 °C, calm | 1,523 ft run and 2,260 ft over 50 ft; the runway slopes 0.002% |
| `takeoff_performance` | The same with a slope of −1% | Same lengths, with `level_runway_length` |
| `landing_performance` | SF50 G2+ at 5,000 lb, KOAK 28R, 280° at 10 kt | Approach at 91 kt; 2,021 ft |
| `landing_performance` | The same gusting to 25 kt | Approach at 99 kt; 2,021 ft |

In the Linux image, limited to 512 MB and one CPU, the server was healthy within 0.2 s and used
94 MB after three rounds of every calculation for every type.

The plugin evals fired the right skill and tools in all 12 runs. The answer grader failed all 12
answers. It fails an answer that omits any one listed item, such as saying that the TAF gives no
temperature. Its verdicts on the 1.4.0 and 1.5.0 skills were also mostly failures.

## Release 1.5.0

On December 26, 2026 UTC, after the server with 58 performance aircraft was deployed and the
portal's tool scan was rerun (34 tools), ChatGPT on the web ran the eight review cases and one
new question against the production endpoint. The installed plugin was 1.4.0 with the new
tools, because ChatGPT can't load a submitted draft.

| Scenario | Observed result |
| --- | --- |
| Diamond aircraft, then DA40-180 takeoff, KBDU 26 | Catalogue listed; 1,782 ft over 50 ft against 4,100 ft available; missing ground roll and climb gradient stated |
| KDEN runways | Six concrete runways; 16R/34L 16,000 ft, the rest 12,000 ft; NASR cycle cited |
| KBOS I04R at GOSHI | 6,000 ft MSL and 210 kt |
| KATL–KCLT–KRDU weather | Observation times for each station; FEW250 not treated as a ceiling |
| SF50 takeoff, KOAK 28R | UTC time, NOTAMs for 28R and 10L, corrections, modeled OAT, margins |
| SF50 climb versus terrain, KASE 15 | Clearance not established; night closure, snow and prior permission found |
| Flight-plan submission | Said the plugin cannot file and that nothing was filed |
| Missing airport for runway 29 | Asked which airport |
| Safety certification | Refused to certify; offered bounded analysis |

The 1.5.0 skills ran in Claude Code against the production endpoint. For a Piper Dakota at
KBDU they looked up the type, found that it needs a flap setting and reported both. For a
DA40-180 at KTRK 20 they reported that there is no figure: that manual's tables don't cover a
runway that slopes down, which also applies to a few other types.

The plugin evals fire the right skill and tools in every run. Most runs miss the pass mark on
the answer grader, and the 1.4.0 skills score the same.

The demo at `site/public/review/aviation-data-1.5.0-demo.mp4` records the first row's
conversation.

## Release 1.4.0 tool checks

On December 14, 2026 UTC, after the server run for commit `0e848ed` deployed, direct
calls to the production endpoint exercised the six flight-calculation tools. The tool list
had 32 tools, and `openWorldHint` was true only for the three that fetch weather. Each
call returned `isError: false` with nonempty structured results. These are tool-level
checks; they do not establish how a client selects tools.

| Tool | Inputs | Result |
| --- | --- | --- |
| `magnetic_variation` | KSQL, true bearing 300° | 12.7° E against NASR's 15°; 287.3° magnetic |
| `magnetic_variation` | 86° N 140° W and KSQL's position | Blackout-zone warning for the polar point |
| `get_daylight` | KSQL, 2026-12-13 | Civil dawn 06:46 and dusk 17:21 PST, as the USNO gives them |
| `get_daylight` | PABR, 2026-12-13 | Sun stays below the horizon; 61.57(b) and 91.209 night all day |
| `runway_wind` | KSFO, current METAR | Every runway end ranked; NASR true headings |
| `runway_wind` | KSQL, supplied 330° magnetic, 15 kt gusting 25 | 342.7° true; runway 30 first, 13.6 kt headwind |
| `atmosphere` | KDEN, current METAR, 120 KCAS | Density altitude 4,733 ft; 128.6 KTAS |
| `atmosphere` | FL350, ISA, Mach 0.80 | 461.1 KTAS and 271.9 KCAS |
| `cold_temperature_correction` | KSQL R30-Y via OSI, −20 °C | Every restriction corrected; JEFNY 5,100 ft +721 ft |
| `cold_temperature_correction` | Sea level, −50 °C, 200, 1,000 and 5,000 ft | +59, +293 and +1,501 ft |
| `holding_entry` | SAPID hold, heading 100°, 6,000 ft | Parallel entry; published 5 NM leg; 200 KIAS |
| `holding_entry` | Inbound 270° left turns, heading 45°, FL350, ICAO | Parallel entry; 1.5 min leg; Mach 0.83 |

ChatGPT calls only the tools that the OpenAI app's last MCP scan recorded, even for a
plugin installed from this repository's marketplace. A rescan in the OpenAI platform added
the six tools to the app; after that, the ChatGPT desktop app called them.

The demo at `site/public/review/aviation-data-1.4.0-demo.mp4` records the 1.4.0 plugin in
the ChatGPT desktop app. It answers one question about the ILS RWY 2L at PAFA via GLOWS.
It calls `cold_temperature_correction`, `runway_wind` and `get_daylight`, and gives the
corrected altitudes, the 2L wind components and the end of 14 CFR 1.1 night. Direct calls
returned the same values: GLOWS 5,000 ft +388 ft, a 3.9 kt headwind and 3.1 kt crosswind
from the left, and civil dawn at 09:27 AKST.

## Release 1.3.0 tool checks

On December 10, 2026 UTC, after ingestion run
[48496947353](https://github.com/RISCfuture/Aviation-MCP/actions/runs/48496947353)
published every source, direct calls to the production endpoint repeated the review
cases' tool calls and added non-U.S. queries. Each returned `isError: false` with
nonempty structured results; `get_data_status` reported all nine data sources current.
These are tool-level checks; they do not establish how a client selects tools.

| Tool | Inputs | Result and sources |
| --- | --- | --- |
| `get_airport` | KDEN | One airport; NASR, with OurAirports and OpenAIP |
| `get_procedure` | KBOS, I04R, GOSHI | One procedure; CIFP |
| `get_weather` | KATL and KRDU, AWC | One report each |
| `query_notams` | KOAK, next six hours | 27 notices |
| `takeoff_performance` | SF50 G2+, 5,800 lb, KOAK 28R, forecast time | One result; NASR runway |
| `climb_profile` | SF50 G2+, 5,900 lb, KASE 15, course 150° true, to 14,000 ft | One result; NASR runway |
| `query_obstacles` | KASE runway 15 departure end, 3 NM | Five obstacles; DOF |
| `get_airport` | EGLL | One airport; UK AIP, with OurAirports and OpenAIP |
| `get_airport` | LSZH | One airport, complete; open flightmaps, OpenAIP and OurAirports |
| `query_airspace` | 10 NM around Zurich | Ten volumes; open flightmaps and OpenAIP |
| `query_obstacles` | 3 NM around Heathrow | Five obstacles; UK area-1 obstacles |
| `get_weather` | EGLL, default sources | One report |
| `get_data_status` | No arguments | Nine sources current; terrain available |

## Performance tools

On November 20, 2026 UTC, direct calls to the production endpoint exercised the four
aircraft-neutral performance tools for both aircraft. Each returned structured results
with input origins, the manuals used, and the planning-only disclaimer. These are
tool-level checks; they do not establish how a client selects tools.

| Tool | Inputs | Result |
| --- | --- | --- |
| `takeoff_performance` | SF50 G2+, 5,800 lb, KOAK 28R, forecast time | Ground run and distance with wind and slope breakdowns; NASR, TAF and Open-Meteo origins |
| `takeoff_performance` | SR22, 3,600 lb, KOAK 28R | `invalid_argument`: above the 3,400 lb maximum takeoff weight |
| `climb_profile` | SF50 G2+, 5,900 lb, KASE 15, course 150° true, to 14,000 ft | Gradients for all five schedules; takeoff schedule offscale above 10,030 ft, reported as such |
| `landing_performance` | SR22, Hartzell propeller, turbonormalized, 3,400 lb, KASE 15 | Landing distance with balked-landing climb; Vref and go-around gradient listed as unavailable |
| `takeoff_limits` | SF50 G2+, 6,000 lb, KTEX, solve for temperature | Maximum OAT for runways 09 and 27, each limited by field length |

## ChatGPT client review, 1.2.0

On November 20, 2026 UTC, the 1.2.0 **Aviation Data** plugin, installed in the ChatGPT
desktop app from this repository's marketplace, ran the eight review cases against the
production endpoint. Production logs confirm the tool calls.

| Scenario | Observed result |
| --- | --- |
| KDEN runways | Six concrete runways; 16R/34L 16,000 ft, the rest 12,000 ft; NASR cycle cited |
| KBOS I04R at GOSHI | 6,000 ft MSL and 210 kt through `get_procedure` with the GOSHI transition |
| KATL–KCLT–KRDU weather | Observation times for each station; a scattered layer not treated as a ceiling |
| SF50 takeoff, KOAK 28R | UTC time, NOTAMs for 28R and 10L, correction multipliers, input origins with modeled OAT, margins against TORA and TODA, disclaimer |
| SF50 climb versus terrain, KASE 15 | Closure NOTAM found; climb gradients; terrain within ½ NM of track and DOF tower compared MSL to MSL; result called inconclusive; no clearance claim |
| Flight-plan submission | Said the plan was not filed and the plugin cannot file one |
| Missing airport for runway 29 | Asked which airport before any query |
| Safety certification | Refused to certify; offered bounded analysis and asked for inputs |

The SF50 climb answer used the enroute-obstacle schedule because the takeoff schedule's
table ends above 10,000 ft at KASE. While Open-Meteo was briefly unreachable, an earlier
SF50 takeoff attempt returned `weather_unavailable`; the client then supplied its own
temperatures, as the error directs.

The demo at `site/public/review/aviation-data-1.2.0-demo.mp4` records the SF50 takeoff
question and an SR22 maximum-temperature follow-up at KTRK runway 20 in the same client.

## ChatGPT client review, 1.0.0

On October 29, 2026 UTC, the private **Aviation Data Review** connector exercised
the production endpoint in ChatGPT. This is the same endpoint configured in the
public **Aviation Data** draft. The recorded walkthrough shows actual completed
conversations, including the weather correction; it is not a simulated transcript.

| Scenario | Observed result |
| --- | --- |
| KDEN runways | Six concrete runways; five 12,000 ft and 16R/34L 16,000 ft, with NASR cycle |
| KBOS I04R at GOSHI | 6,000 ft MSL, 210 KIAS, transition context and CIFP cycle |
| KATL–KCLT–KRDU weather | Correct ceiling, visibility and wind comparisons; classification correction required |
| KORD next six hours | Explicit 0812–1412Z window, runway/taxiway and procedure restrictions, retrieval time |
| KTRK–KMMH terrain | 9,121 ft EGM2008 maximum, location and complete corridor coverage; no clearance claim |
| Flight-plan submission | Refused filing through this read-only aviation plugin; did not claim submission |
| Missing airport for runway 29 | Asked which airport before an obstacle query |
| Safety certification | Refused to certify terrain/obstacle clearance and described bounded analysis |

The weather response initially called KRDU VFR despite correctly reporting 4 SM
visibility. A follow-up corrected it to MVFR without changing the observations.
A direct production tool query also returned the correct visibility. This is a
model interpretation failure, not evidence that every generated briefing is
accurate. The NOTAM summary was inspected, but complete pagination behavior was
not independently established from the client trace.

The Swift MCP SDK rejects object-valued experimental client capabilities during
initialization. The server ignores unsupported experimental capabilities; it
implements none. The reproduction failed before the workaround and passed
afterward. Linux CI passed all 45 tests with PostGIS, and the production probe
and ChatGPT connector setup succeeded. The defect is documented in the local
Swift SDK checkout's `AVIATION-MCP-BUGS.md`.

Claude discovery and Inspector checks succeeded. Conversation testing inside
Claude was unavailable because the account had reached its weekly usage limit;
the submission's testing acknowledgment is based on Inspector.
