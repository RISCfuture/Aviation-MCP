---
name: landing-and-go-around
description: Assess a landing in any aircraft aircraft_catalog lists and whether a go-around, balked landing or missed approach is possible — landing distance against LDA, runway contamination and RwyCC, Vref or approach speed, the manual's go-around or balked landing climb where it has one, and the missed-approach climb versus the required gradient, terrain and obstacles for each approach. Use for questions like "is a go-around possible from KASE runway 15 tomorrow at 2pm?", SF50 landing distance on a wet or snowy runway, "how far do I roll landing my SR22 on wet grass?", "can my SR22 make the missed-approach climb gradient?", or whether the SF50 can make a missed-approach climb gradient. Combines landing_performance, find_procedures, get_procedure, climb_profile, query_terrain and query_obstacles.
---

# Landing and go-around

## Safety

- Planning aid only. Figures from these tools are not approved by the FAA, the aircraft
  manufacturer or any supplement holder and are not for cockpit use; say so whenever you
  report them.
- Never invent, estimate or interpolate a figure the tools did not return. If something is
  missing, name it and the input that would supply it.
- Pass through every non-`value` status (`uncertain`, `offscale_high`, `offscale_low`,
  `not_available`, `not_authorized`, `choice_required`, `invalid`) with its `reason`, every
  warning and any `partial` completeness. Never replace them with a guess.
- Show a figure's notes with the figure. One that says a correction for the runway condition
  is missing means the figure is for a dry runway, which is unsafe to use without that warning.
- List every input with its source and time: `nasr`, `metar`, `taf`, `open_meteo`,
  `override`, `isa` or `assumed`, plus NOTAM numbers and data cycles.

## Inputs to collect

- `aircraft`; ask if unknown, never assume. Take the type and configuration from
  `aircraft_catalog` as takeoff-planning describes under "Choosing the aircraft".
- The **landing** weight (`weight_lb`), not the takeoff weight. The tool refuses weights
  above the aircraft's maximum.
- `airport`, `runway` and the arrival time, converted by performance-weather-for-time.
- `flaps`: one of the settings in the manual's landing figures. An unknown one is refused with
  the list. Add `_ice`, as in `50_ice`, with ice on the airframe or ice protection on, where the
  manual has such figures. Without `flaps`, the result asks for one if there are several; the
  SF50 and SR22's older aircraft objects default to `100`.
- NOTAM inputs from notams-to-performance-inputs: `available_landing_distance_ft`,
  `contamination`, `contamination_depth_in`, `rwycc`. Pass what is reported even if the manual
  may not cover it: the notes then say which figures have no correction for it.
- `wind_gust_kt`, when you override the wind and it gusts. Some manuals add to the approach speed
  for it; the note `steady_wind_assumed` says that no gust was given.
- `vref_additive_kt`, only for an aircraft with a Vref. It is refused without one.

## Steps

1. **Landing.** Call `landing_performance`:

   ```json
   {"aircraft": {"type": "sf50", "generation": "g2"}, "weight_lb": 5400, "airport": "KASE",
    "runway": "15", "time": "2026-11-05T21:00:00Z"}
   ```

   Read `landing_run_ft`, `landing_distance_ft` (from 50 ft), the breakdowns and
   `runway_margins`, or `landing_field_length_ft` for a jet that gives it, and what else the
   aircraft's data has:
   - `vref_kt` or `approach_speed_kt`. Never supply a speed the result lacks.
   - `meets_go_around_climb_gradient`, the manual's go-around gradient check at these
     conditions. False means it is not met. Without a value it is **not published** for this
     flap setting or ice condition, which is not a "no": say a go-around is not established by
     the manual, and continue to show the missed-approach picture.
   - `balked_landing_climb_gradient_ft_per_nm` and `balked_landing_climb_rate_ft_per_min`, the
     manual's go-around or balked landing climb. Use them where there is no gradient check.
   Anything the data does not have is absent and listed in `unavailable_outputs`.
   A length without a value for a runway condition code means the manual publishes none for that
   code. Never put the dry figure in its place.
   The note `level_runway_length` means that a length leaves out the runway's slope. As a
   warning, it means the slope makes the real distance longer: say so beside the margin.
2. **Approaches.** Call `find_procedures` with `airport` and `procedure_type: "approach"`.
   Call it without `runway` as well: circling approaches list no runway (`runways: []`,
   `landing: "circle_to_land"`), yet they may be how you reach runway 15. If the result
   warns of CIFP parse errors, say approaches may be missing.
3. **Missed approach.** For each approach, call `get_procedure` with `airport` and
   `identifier` (such as `RNV-F`).
   - The missed-approach point is the leg with `is_missed_approach_point: true`; note its
     `position` and `altitude_constraint`.
   - `missed_approach_legs` give the path: `CA` (course to an altitude), `DF` and `TF`
     (to a fix), `HM` (the hold). Courses are `reference: "magnetic"`.
   - `obstacle_clearance_assessed: false` means the server did not assess the procedure.
4. **Required gradient.** CIFP does not carry chart notes. The standard missed-approach
   climb is **200 ft/NM** unless the chart publishes a higher one. Ask the user for the
   chart's figure, or state that you used 200 ft/NM and that a published higher gradient
   replaces it. A NOTAM can also change it.
5. **Course in true.** Missed-approach course true = magnetic + east variation, taking
   the variation from a runway end in `get_airport` as `heading_true_deg −
   heading_magnetic_deg`.
6. **Climb.** Call `climb_profile` with the landing weight, `airport`, `runway`,
   `time`, `course_true_deg` (the initial missed-approach course in true) and
   `top_altitude_ft` (the highest missed-approach altitude constraint, usually the hold).
   - The tool has no go-around configuration. The `takeoff` schedule is the closest proxy for
     the initial climb, or `enroute` where the manual has no takeoff climb; the SF50's
     `enroute_obstacle` applies later. Say which you used.
   - Compare the balked landing climb from step 1, where there is one, with the required
     gradient as well.
   - Use that schedule's `minimum_ground_gradient_ft_per_nm`. A headwind on the
     missed-approach course raises the ground gradient; a tailwind lowers it. The `levels`
     array gives gradients per 1,000 ft if the requirement applies only up to an altitude.
   - `bands_without_gradient` and non-`value` statuses mean the manual's data does not cover
     part of the climb. The ice schedules are often offscale on a warm day; report that, but
     it does not affect the non-ice verdict.
7. **Terrain.** Call `query_terrain`:
   - `route`: the missed-approach point, then the fix positions along the missed approach.
     For a `CA` leg, project the point where the altitude is reached with
     `compute_geometry` (`operation: "destination"`, `course_true_deg`, `distance_nm` =
     altitude to gain ÷ gradient). At most 20 points.
   - `half_width_nm`: up to 2. The corridor is not a TERPS surface.
   - `starting_altitude_ft`: the altitude at the missed-approach point (the DA or MDA when
     the user gives it, otherwise the CIFP altitude there).
   - `gradient_ft_per_nm`: the climb profile's ground gradient, rounded down.
   - `clearance_ft`: state your choice; use 0 for a bare terrain comparison.
   - `vertical_datum`: `EGM2008`. Charted MSL altitudes are close to EGM2008 heights in the
     U.S. but not identical; treat margins of a few tens of feet as inconclusive.
   - `climb.status` is `conditional_clearance_met` or `not_established`. The latter is
     inconclusive, not proof of a conflict. Report `limiting.minimum_margin_ft`, its
     position, and any coverage gaps.
8. **Obstacles.** Call `query_obstacles` with `procedure_id` (the `id` from
   `find_procedures`) and a `radius_nm`, or with a `route` along the missed approach.
   Compare each obstacle's `elevation_msl_ft` with the altitude the climb gives at its
   distance (starting altitude + gradient × distance).

## Verdict per approach

| Approach | Required (source) | Ground gradient (schedule) | Margin | Terrain | Obstacles | NOTAMs | Verdict |
| --- | --- | --- | --- | --- | --- | --- | --- |
| RNAV (GPS)-F | 200 ft/NM (standard; chart not checked) | `<n>` ft/NM (takeoff) | `<n>` ft/NM | `conditional_clearance_met` | `<list>` | `<ids>` | Meets on these inputs |

Use only "meets on these inputs", "does not meet" or "not established". Never call a
go-around safe or certified.

## Answer format

1. Landing: landing distance against LDA with margin, contamination effect, the approach
   speed, and the go-around check or balked landing climb. Note any `unavailable_outputs`.
2. The per-approach verdict table.
3. Inputs with origin and time; NOTAMs applied and uncertain.
4. The disclaimers from the results, including the manuals' configuration notes, and the
   aircraft's `documents`.
