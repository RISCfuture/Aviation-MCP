---
name: takeoff-planning
description: Plan a takeoff with the takeoff_performance tool, for any aircraft aircraft_catalog lists (from the Cessna 152 to the Cirrus SF50 Vision Jet) — ground run, total distance over a 50 ft obstacle or field length, the manual's correction factors, takeoff climb, and margins against TORA and TODA — for a named airport, runway, weight and time. Use for questions like "KOAK 28R in 18 hours at 5800 lb, what's my ground run, total distance and correction factors?", choosing a departure runway by wind, checking a NOTAM-shortened runway or an obstacle off the departure end, or any takeoff distance question, such as "KFTY runway 8 at 3,400 lb in my SR22 with the Hartzell prop, how long is the ground run?".
---

# Takeoff planning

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

- **`aircraft`**, required; see "Choosing the aircraft". If the user has not said which
  aircraft and equipment, ask. Never assume them; the figures differ.
- **`weight_lb`**, required: the takeoff weight. The tool refuses weights above the
  aircraft's maximum takeoff weight, which `aircraft_catalog` lists under `limits`.
- **`airport`** and **`runway`**, or choose the runway as in step 2.
- **Time**: follow the performance-weather-for-time skill to turn "in 18 hours" or
  "tomorrow at 2pm" into an ISO 8601 `time`.
- Optional: `safety_factor` (1–3, default 1) if the user applies a personal factor;
  `model: "regression"` only as described in step 6; `options` for the settings and equipment
  the aircraft's figures depend on, such as `{"flaps": "10"}`; `additional_inputs` where the
  catalogue lists any; and `contamination`, with `surface: "turf"` for wet grass.

## Choosing the aircraft

1. `aircraft_catalog` without arguments lists every `type` with its title. If the user's
   aircraft is not there, say the server has no figures for it. Never use a similar one.
2. With `type`, it lists `configurations` (a manual and its supplements), `airframe_models`
   and `modifications`. Settle on one from the model, serial number and equipment, asking the
   user for what is missing:
   `{"type": "c172", "configuration": "…"}`, or the airframe itself in `airframe_model`,
   `serial_number`, `model_year` and `modifications`, which works when only one manual fits.
3. With that configuration, it describes each phase: `figures`, `options` with values,
   `default` or `required`, and `additional_inputs` with units. `limits` holds the manual's
   limits and `notes` its qualifications.
4. The SF50 and SR22 also take their older objects: `{"type": "sf50", "generation":
   "g2_plus"}` with `g1`, `g2`, `g2_updated_thrust`, `g2_plus` or `g3`, and `{"type": "sr22",
   "hartzell_propeller": false, "turbonormalized": false}`.

When a result has `questions`, the figures they concern have the status `choice_required`. Ask
the user, then call again with the answer in `options` under the question's `option`. Never
choose for them.

## Steps

1. **Runway data.** `get_airport` gives each end's `tora_ft`, `toda_ft`,
   `threshold_elevation_msl_ft`, `heading_true_deg`, surface and remarks (PPR, noise
   abatement, preferred runways). The performance tool reads the same NASR record itself;
   this call is for choosing and explaining.
2. **No runway given?** Call `runway_wind` with `airport` and the `time`
   (performance-weather-for-time converts it). It resolves the reported wind on every runway
   end, most headwind first. Among near-ties prefer the longer TORA and a downhill slope. Show
   the components. Mention that ATC, PPR rules and noise procedures may assign another
   runway.
3. **NOTAMs.** Follow notams-to-performance-inputs for the time window. Collect overrides:
   `available_takeoff_run_ft`, `available_takeoff_distance_ft`, `obstacle_height_ft` and
   `obstacle_distance_ft`, or a closure.
4. **Calculate.**

   ```json
   {"aircraft": {"type": "sf50", "generation": "g2_plus"}, "weight_lb": 5800,
    "airport": "KOAK", "runway": "28R", "time": "2026-11-05T13:00:00Z"}
   ```

   If a NOTAM changes an input, run it a second time with the overrides and report both.
5. **Obstacles (optional).** `query_obstacles` with `airport`, `runway` and `limit` lists
   the highest DOF obstacles in a 15° departure sector. For one that matters, pass
   `obstacle_height_ft` = its `elevation_msl_ft` minus the departure-end elevation (height
   above the runway, not AGL) and `obstacle_distance_ft` = its distance from the departure
   end in feet (`compute_geometry` distance × 6,076). The result's `obstacle` block gives
   the required gradient, margin and whether it is cleared. For a full departure climb,
   use departure-climb-vs-terrain.
6. **Offscale or not available.** With the default tabular model, conditions outside the
   manual's tables come back as `offscale_high`, `offscale_low` or `not_available`. Report
   that first. Then, if the user wants a number, rerun with `model: "regression"`. A figure
   with `read_from: "equation"` is an extrapolation: give its `uncertainty` (one standard
   deviation) and never call it a figure from the manual. Aircraft without fitted equations
   answer from the tables again.

## Reading the result

- `aircraft` echoes the aircraft with its `title`, `capabilities` and `documents` (title,
  part number, revision, supplement, errata). Name the manuals the figures come from.
- `unavailable_outputs` lists each output the aircraft's data has no figures for, with a
  `reason`. Those outputs are absent from the result; say so and never fill them in.
- `takeoff_run_ft` is the ground run; `takeoff_distance_ft` is the total distance over a
  50 ft obstacle. Some jets give `takeoff_field_length_ft` in their place, and some aircraft add
  accelerate-stop and accelerate-go distances, `speeds` and `limit_weights`. Each is a figure
  object: `{status, value?, uncertainty?, unit, read_from?, data_statuses?, notes?, reason?}`.
- `data_statuses` is present where the source has a reservation about a figure, such as
  `advisory`, `estimated` or `unverified`. Report it with the figure.
- `takeoff_run_breakdown` and `takeoff_distance_breakdown` give `base_ft`, then each
  adjustment's `kind` (headwind, tailwind, uphill slope, downhill slope, unpaved surface,
  contamination, safety factor and others), its `description`, its `multiplier` where it has one,
  and the `result_ft` after it. These are the correction factors; quote them in order. The
  safety factor applies to dry and contaminated distances alike.
- `runway_margins` compares required with available TORA and TODA (`margin_ft`). Without a
  ground run, the total distance is compared with the shorter of the two.
- `takeoff_climb_gradient_ft_per_nm` and `takeoff_climb_rate_ft_per_min` describe the
  initial climb.
- `wind_components` gives headwind or tailwind and crosswind. `notes` flag limits
  (tailwind, elevation, temperature, weight), distances exceeding what is available, inputs
  held at the edge of a table (`input_held`), and a crosswind above the maximum demonstrated
  one, which is a caution and not a limit. A note's `concerns` names the figures it affects.
- `level_runway_length` means that the length leaves out the runway's slope. As a warning, it
  means the slope makes the real distance longer: say so, and never call that margin firm.
  `configuration_note` names an effect the manual states and the figure leaves out; report it.
- `aircraft.options` lists every option used and its `origin`: `override` is the caller's;
  the others are defaults worth stating.

## Pitfalls

- Pressure altitude comes from field elevation and the altimeter. Without an altimeter, the
  result uses field elevation and says so.
- Few manuals correct a takeoff for contamination. Without a correction the result either has
  no figure or gives the dry one with the note `runway_condition_not_applied`. Say that no
  contaminated figure exists; do not borrow landing factors.
- NASR does not record grooved or PFC treatment. Pass `surface` only if the user knows it.
  Turf, dirt and gravel all use the manual's unpaved factor.
- Time, fuel and distance to climb are not takeoff outputs; use departure-climb-vs-terrain.
- The wind fed to the model is the steady wind in degrees true. Gusts appear only in
  warnings.

## Answer format

1. One line: ground run and total distance, against TORA and TODA, with margins.
2. A correction-factor table from the breakdowns.
3. Wind components, climb gradient and rate, and the notes.
4. An inputs table: value, origin, time (NASR cycle, METAR or TAF issue time, model hour).
5. NOTAM effects (baseline versus NOTAM) and any regression rerun.
6. The disclaimers from the result, including "for pre-flight planning only, not for
   cockpit use" and the manuals' configuration notes.
