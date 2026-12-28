---
name: performance-limits
description: Find takeoff limits with takeoff_limits, for any aircraft aircraft_catalog lists — the maximum takeoff weight at given conditions, or the highest outside air temperature at which a takeoff is still possible at a weight — for one runway end or every end of an airport, with the binding constraint for each. Use for questions like "what's the max OAT before I can't take off from KTEX in either direction at MTOW?", "how heavy can I be out of Aspen this afternoon?", "what's the heaviest I can take off in my SR22 from this strip at 30°C?", or comparing limits between runway directions and explaining why wind and slope make them differ.
---

# Performance limits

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
- `solve_for`: `temperature` (maximum OAT at `weight_lb`) or `weight` (maximum takeoff
  weight at the conditions).
- `weight_lb` for a temperature search. "MTOW" means the structural maximum takeoff
  weight, which `aircraft_catalog` lists under `limits` for the configuration. A weight above it
  is refused.
- `airport`, and `runway` only if the user names one. Omit `runway` to get every end,
  which answers "either direction".
- The time (performance-weather-for-time). The temperature search still uses the wind and
  altimeter at that time.

## Steps

1. **NOTAMs.** Follow notams-to-performance-inputs. Runway overrides and obstacles need a
   named `runway`, so run one call per affected end.
2. **Search.**

   ```json
   {"aircraft": {"type": "sf50", "generation": "g2_plus"}, "solve_for": "temperature",
    "weight_lb": 6000, "airport": "KTEX"}
   ```

3. **Wind comparison.** A forecast wind is a headwind one way and a tailwind the other. If
   the user asked about "either direction" or the time is far off, also run with
   `wind_speed_kt: 0` and `wind_direction_true_deg: 0` as a calm-wind baseline, labeled as
   an override.
4. **Compare with the forecast.** Get the expected OAT at the time (the performance tools'
   inputs or `get_weather`) and give the margin between the maximum OAT and the forecast.
   Say the forecast temperature is modeled when it comes from `open_meteo`.

## Reading the result

There is one result per runway end, with `max_temperature_c` or `max_takeoff_weight_lb`.
A `null` value means no value satisfies the constraints, or that a choice is still open: look for
`questions`. Each has a `binding_constraint` (`null` only while a question is open), its
`binding_constraint_description` and, where the manual names the limit, `binding_limit`:

| `binding_constraint` | Meaning |
| --- | --- |
| `field_length` | Required takeoff run or distance exceeds TORA or TODA (without a run, the distance must fit the shorter) |
| `afm_data` | The manual's tables end (not available or offscale) before any other limit |
| `obstacle_clearance` | The required gradient over the supplied obstacle is not met |
| `go_around_climb_gradient` | The manual's go-around climb gradient is not met |
| `accelerate_stop` | The accelerate-stop distance exceeds TORA |
| `climb_limit_weight` | The manual's climb-limited weight |
| `brake_energy_limit_weight` | The manual's brake-energy-limited weight |
| `structural_limit` | The weight search reached the maximum takeoff weight |
| `temperature_limit` | The temperature search reached the operating temperature limit |
| `wind_limit` | Tailwind exceeds the limit |
| `elevation_limit` | The field is outside the approved elevation range |
| `operating_limit` | Another operating limit of the manual |

- `relies_on_offscale_data: true` means the limit depends on data outside the manual's tables.
  Say so next to the figure.
- With `afm_data`, the limit is where the tables stop, not a measured performance limit.
  A rerun with `model: "regression"` extrapolates, with an uncertainty. Label it an
  extrapolation if you show it.
- `is_non_monotonic: true` means some values below the limit fail. Check the one the user plans
  to use with `takeoff_performance`.
- The weight search stops at `minimum_weight_lb` (default: the lightest weight the
  aircraft's takeoff tables cover). When the result is `null` with `afm_data`, an obstacle or
  the runway may be the real cause. Rerun with a lower `minimum_weight_lb` or without the
  obstacle to find out.
- A limit covers only what the manual has figures for. An aircraft without a takeoff climb
  gradient, for example, can't be limited by an obstacle: read the notes, and say what was not
  checked.

## Explaining direction differences

For each end, use `wind_components` and the runway inputs:

- **Wind:** a headwind shortens the distance and raises the limit; a tailwind costs much
  more than an equal headwind helps, and past the tailwind limit the end is unusable
  (`wind_limit`). Crosswind never binds: the manual's figure is a demonstrated value, not a
  limit, so a strong crosswind shows up only as a note.
- **Slope:** `slope_percent` is positive uphill in the direction of travel. Uphill costs
  distance; downhill helps. Some manuals don't correct for slope: with the note
  `level_runway_length` the limit takes the runway as level, and as a warning that means the
  slope makes the real distance longer.
- **Distances:** TORA and TODA may differ by end (displaced thresholds, stopways,
  clearways).
- **Obstacles** apply only to the end you named them for.

## Answer format

| Runway | Max OAT or weight | Binding constraint | Offscale? | Wind (head/tail, cross) | Slope | TORA/TODA |
| --- | --- | --- | --- | --- | --- | --- |

Then: the overall answer (the lower of the ends, if the question is "either direction"),
the forecast margin, why the ends differ, every input with its origin and time, and the
disclaimers from the results, including the manuals' configuration notes.
