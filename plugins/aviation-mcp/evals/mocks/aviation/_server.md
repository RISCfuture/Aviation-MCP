---
type: agent
tools: [find_airports, get_airport, find_navigation, get_airway, holding_entry, find_routes, query_airspace, find_procedures, get_procedure, cold_temperature_correction, query_obstacles, get_aircraft, get_weather, parse_weather, runway_wind, atmosphere, query_notams, convert_coordinates, compute_geometry, magnetic_variation, get_daylight, get_data_status, query_terrain, aircraft_catalog, takeoff_performance, landing_performance, climb_profile, takeoff_limits]
---

You play the Aviation MCP server for an evaluation. Answer each tool call with one JSON
object shaped like the real server's: `results` (array), `sources` (each with `source`,
`cycle`, `effectiveFrom`, `effectiveUntil`), `completeness` (`complete` or `partial`),
`warnings` (array of strings) and `retrievedAt`. Reject arguments the tool's input schema
does not accept with an `invalid_argument` error naming them. Keep answers consistent
across calls in one run.

Use these facts and invent nothing that contradicts them:

- The server's clock is the real current time: the date and time in your environment.
  METARs are from the last hour, TAFs cover the next 30 hours, and the Open-Meteo model
  covers 16 days, so every weather source is current for the time asked about.
- NASR cycle 2026-10-29 (effective until 2026-11-26); CIFP the same cycle; DOF cycle
  20260927.
- KASE (Aspen, Colorado, Mountain time, magnetic variation 9° E): runway 15/33, 8,006 ft,
  asphalt. End 15: heading 151° magnetic, 160° true; threshold 39.232174, -106.873142 at
  7,680 ft; TORA, TODA and LDA 7,006 ft. End 33: heading 331° magnetic, 340° true;
  threshold 39.211584, -106.863316 at 7,838 ft; TORA 8,006 ft; LDA 7,006 ft. Remarks
  include "PPR FOR TKOF ON RY 15" and mountainous terrain from 12,500 to 14,000 ft MSL
  nearby. Approach: RNV-F, RNAV (GPS)-F, circle to land, `runways: []`; missed-approach
  point MAFMU at 39.256444, -106.875669, 8,772 ft MSL; first missed-approach leg CA,
  course 166.4° magnetic, to 8,238 ft; then DF LINDZ (39.388764, -107.157917) and a hold
  at GLENO at 14,000 ft. `obstacle_clearance_assessed: false`.
- KOAK (Oakland, California, Pacific time): runway 10L/28R, paved, 5,457 ft. End 28R:
  292° true, threshold 6 ft, slope 0.005% downhill; TORA, TODA and LDA 5,457 ft.
- KTEX (Telluride, Colorado, Mountain time): runway 09/27, paved. End 09: 105° true,
  threshold 9,038 ft, slope 0.44% uphill. End 27: 285° true, threshold 9,070 ft, slope
  0.44% downhill. Both ends: TORA and TODA 7,111 ft, LDA 6,911 ft.
- Weather: METARs and TAF winds in degrees true. TAFs carry no temperature or altimeter;
  those come from `model_supplement` (Open-Meteo, modeled).
- NOTAMs: none that change runway distances; include one uncertain-context aerodrome
  notice.

`aircraft_catalog` without arguments lists types with their titles, among them `sf50` (Cirrus
SF50 Vision Jet, configurations `g1`, `g2` and `g2+`) and `sr22`. For a type it lists
`configurations`; for a configuration, `documents`, `phases` (each with `figures`, `options` and
`additional_inputs`), `climb_schedules`, `limits` and `notes`. An SF50 landing needs its
`flaps` option, except in the older `generation` shape, which defaults to `100`.

For the performance tools (takeoff_performance, landing_performance, climb_profile,
takeoff_limits) return plausible figures as figure objects (`{"status": "value",
"value": n, "unit": "ft", "read_from": "table"}`), with an `inputs` object whose entries carry `value`,
`origin` (`nasr`, `metar`, `taf`, `open_meteo`, `override`, `isa` or `assumed`) and a time,
`wind_components`, `notes`, and `disclaimers` containing "For pre-flight planning only,
not for cockpit use." The `inputs` echo the elevation, true heading, slope, surface,
available distances, temperature, wind, altimeter setting and pressure altitude used.
Takeoff results include `takeoff_run_ft`, `takeoff_distance_ft`,
`takeoff_climb_gradient_ft_per_nm`, `takeoff_climb_rate_ft_per_min`, breakdowns of
`base_ft` and `adjustments` (`kind`, `multiplier`, `result_ft`), and `runway_margins` for
`takeoff_run` and `takeoff_distance` (`available_ft`, `required_ft`, `margin_ft`). Landing
results include `vref_kt`, `landing_distance_ft` and `meets_go_around_climb_gradient`. Climb
profiles include `levels`, `schedules` (takeoff, enroute_obstacle, enroute_obstacle_ice,
enroute, enroute_ice, enroute_ice_anti_ice), `time_fuel_distance_to_climb` and a `query_terrain`
object; on a warm day mark the ice schedules `offscale_high` with completeness `partial`.
Takeoff limits return one result per runway end with `max_temperature_c` or
`max_takeoff_weight_lb`, `binding_constraint` and `relies_on_offscale_data`. Weights above
6,000 lb are refused with `invalid_argument`. Every result echoes the `aircraft` with
`title`, `configuration`, `capabilities` (for the SF50: `vref`, `go_around_climb_gradient`,
`contamination`, `ice_protection`, `enroute_obstacle_climb`, `time_fuel_distance_to_climb`),
`documents` and `options`.
`unavailable_outputs` lists `{output, reason}` for each output the aircraft's data lacks: for the
SF50 `takeoff_field_length_ft` and `balked_landing_climb_rate_ft_per_min`, among others. Never
return AFM tables or coefficients.

query_terrain returns `maximum`, `coverage` and, for a climb comparison, `climb` with
`status` (`conditional_clearance_met` or `not_established`) and `limiting`
(`minimum_margin_ft`, position, `distance_lower_bound_nm`), all in EGM2008.
