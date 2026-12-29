# Aircraft performance tools

`aircraft_catalog`, `takeoff_performance`, `landing_performance`, `climb_profile` and
`takeoff_limits` answer from the packages in
[AircraftData](https://github.com/SF50-TOLD/AircraftData) through
[AircraftPerformance](https://github.com/SF50-TOLD/SF50-Performance). The
[aircraft list](aircraft.md) is written from those packages.

The figures are for pre-flight planning only. No aviation authority or manufacturer has
approved them.

## Naming an aircraft

`aircraft` is an object. `type` names an aircraft of the catalogue, and the other fields say
which of its manuals applies:

- `configuration` names a manual with its supplements.
- `airframe_model`, `serial_number`, `model_year` and `modifications` describe the airframe. They
  are enough by themselves when only one configuration fits; otherwise the call is refused with
  the ones that do.

Two older shapes still work: `{"type": "sf50", "generation": …}` and `{"type": "sr22",
"hartzell_propeller": …, "turbonormalized": …}`. They land with flaps 100 unless told otherwise.

`options` chooses settings and equipment by the names the catalogue lists. For each phase, its
`options` change the main figures, and its `options_for_other_figures` change only something else
the tool shows, such as an approach speed, a limit weight or the climb after a balked landing. One
that is `required` there is needed only for those figures; the main ones don't wait for it. `flaps`
and `air_conditioner` are shorthand for the common ones. `additional_inputs` gives numbers that only
some aircraft need, such as a center of gravity.

When a figure depends on a choice nobody has made, it has the status `choice_required`, and
`questions` holds the option and its values.

## Reading a figure

| Field | Meaning |
| --- | --- |
| `status` | `value`, `uncertain`, `offscale_high`, `offscale_low`, `not_available`, `not_authorized`, `choice_required` or `invalid` |
| `value`, `unit` | The figure in whole units |
| `uncertainty` | One standard deviation, for a figure read from an equation |
| `read_from` | `table` or `equation` |
| `data_statuses` | Only where the source has a reservation, such as `advisory` or `estimated` |
| `notes` | The codes of the result's notes that concern the figure, and `no_figure` where `reason` says it all |
| `reason` | Why there is no value. In a climb profile, `schedules` gives it once for all levels |

Figures are rounded to the nearest unit. Maximum weights and temperatures and a climb's minimum
gradients and rates are rounded down.

A table is interpolated, never extrapolated. An input beyond its edge gives no figure, or the
figure at the edge with the note `input_held`. An equation is fitted to a table and does
extrapolate, with an uncertainty that grows beyond it. `model: "regression"` prefers equations and
falls back to the table for each figure that has none.

Time, fuel and distance to climb include the manual's allowance for air warmer than standard, where
it prints one. Don't add it again. They leave out fuel for start, taxi and takeoff.

`runway_margins` compares each length with the runway. Where there is no ground run to compare,
the takeoff distance is compared with the shorter of TORA and TODA.

`safety_factor` multiplies the takeoff and landing distances, on dry and contaminated runways
alike.

## What is not covered

- **Outputs a manual lacks.** `unavailable_outputs` lists them with a reason.
- **Runway conditions a manual doesn't correct for.** The result has no figure, or has the dry
  one with the note `runway_condition_not_applied`. The dry figure is not safe without that note.
- **Slopes a manual doesn't correct for.** The length is the level runway's, with the note
  `level_runway_length`. It is a warning where the slope makes the real distance longer. A slope
  beyond those the manual corrects for has no figure.
- **Effects a manual states without a correction.** The note `configuration_note` names each
  figure that leaves one out, and the catalogue marks it `left_out_of_figures`.
- **An unpublished go-around answer.** No value for `meets_go_around_climb_gradient` means that
  the manual gives none for that flap setting or ice condition. It is not a "no".
- **Gusts, except in an approach speed.** Runway lengths and climbs use the steady wind, and a gust
  is a warning. An approach speed includes the manual's gust correction where it has one, from the
  reported gust or `wind_gust_kt`. The note `steady_wind_assumed` means that neither was given.
- **Cruise, descent, and weight and balance.**

## Memory

Each package is read when a call first names its aircraft, and stays in memory.
