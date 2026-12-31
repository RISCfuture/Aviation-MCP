---
name: ensemble-forecast
description: Show how certain a forecast is, and at what heights cloud is likely, by comparing the 31 to 51 runs of an ensemble model up to 15 days ahead. Use when the user asks how sure or likely the wind, gusts, total cloud, precipitation or temperature are for a flight; is choosing between days past the TAF (about 24 to 30 hours out); or asks days out about cloud by level or height, such as "can I fly under the layer", "where will the cloud be", "cloud bases days out" or "freezing level" along a route; or asks for a sounding, skew-T, inversions or temperature by height. Needs to run bundled Python scripts with internet access.
---

# Ensemble forecast

`get_weather` gives one modeled value past the TAF, with no sign of how certain it is. This skill
runs a script that downloads every run of an ensemble model from Open-Meteo and
reports how far the runs agree. No API key is needed.

| Script | Question it answers |
| --- | --- |
| `scripts/ensemble_forecast.py` | How sure are the wind, gusts, total cloud, precipitation and temperature at one place? |
| `scripts/cloud_levels.py` | At what heights do runs put cloud, freezing and strong wind, at points along a route? |
| `scripts/sounding.py` | What does one forecast show every 1,000 ft or so: damp layers, inversions, 0 and +5 °C, shear? Draws a skew-T |

## Where to run

Run the scripts on the user's computer when you can. A cloud workspace's internet address may be shared,
and can hit Open-Meteo's daily limit even when this user has made few requests.

- **Already on the user's computer:** run the scripts from this skill's folder, as shown below.
- **In a cloud session with `mcp__remote-devices__` tools:**
  1. Check `get_device_info`. If no suitable folder is connected, ask for one with
     `device_request_folder_access`. Use the folder the user prefers, and keep the request narrow.
  2. Copy all the files in `scripts/` into one `ensemble-forecast` folder there with
     `device_commit_files`. They import each other, so keep them together. If copies are already there,
     compare checksums and replace any that differ from this skill's versions.
  3. Run them with `device_bash` from that folder, without the `scripts/` prefix.
  4. A `device_bash` call stops at 180 seconds. For a long route, run `cloud_levels.py` once for each
     model, in separate calls.
  5. To show a skew-T in the chat, fetch the drawing with `device_stage_files`.
- **Otherwise**, including when the computer is offline or the folder request is declined or unanswered:
  run them in the cloud workspace and say so in one line.

If one point times out, rerun that point alone, once. If Open-Meteo answers 429, do not switch to another
machine to get past it: report it, and follow the limits under Quota and privacy.

## Safety

- Planning aid only. For a flight inside TAF range, the TAF and METAR from `get_weather` come first.
- Counts of runs are uncalibrated. Say "6 of 31 runs" or "about 20% of runs", never "a 20% chance".
- No script gives a ceiling, visibility, icing or wind direction, so no crosswind. Say they are
  not covered.
- Cloud % from `ensemble_forecast.py` is sky cover at any height. Never infer heights from it; run
  `cloud_levels.py`.
- `sounding.py` shows one run, so it says nothing about certainty. Past about two days, run
  `cloud_levels.py` for the same points too, and say where they disagree.
- From `cloud_levels.py`, say "cloud at about 10,000 ft in 12 of 31 runs". Never state a ceiling, a
  cloud base, VFR, or that a layer or altitude is clear. Its levels are about 4,000 ft apart over the
  mountains, so a base at 11,500 ft and one at 13,500 ft look the same, and thin layers are missed.
- Open-Meteo approximates cloud at a level from its relative humidity: 50% cloud is about 92 to 94%
  humidity. Say so when the answer turns on it.
- Model cells are 25 to 50 km wide. They smooth out mountain, valley, thunderstorm and
  runway-scale wind, so low spread is not proof of low risk.
- TAFs, the Graphical Forecasts for Aviation and G-AIRMETs replace all of this once they reach the day.
- Never estimate a figure the scripts did not return. Pass on every warning they print.

## Certainty at one place

1. **Place.** Call `get_airport` and take the latitude and longitude from `geometry` (GeoJSON order
   is longitude, latitude).
2. **Time.** Work out the window and the airport's time zone, as in performance-weather-for-time.
   For "daytime", take sunrise and sunset from `get_daylight` and say which hours you used.
3. **Run the script** in this skill's folder. It needs Python 3.9 or later and nothing else:

   ```sh
   python3 scripts/ensemble_forecast.py 40.1644 -105.1636 --zone America/Denver \
     --from 2026-11-07T08:00:00-07:00 --until 2026-11-08T17:00:00-07:00 --hours 08-17
   ```

   | Option | Meaning |
   | --- | --- |
   | `--from`, `--until` | ISO 8601 with an offset; default is now to 5 days later. The limit is 15 days ahead |
   | `--zone` | The airport's time zone, default UTC. On Windows, a named zone needs Python's `tzdata` package; the script says so |
   | `--hours` | One period per day for these local hours, best for comparing days. Replaces `--step` |
   | `--step` | `0` treats the window as one period, best for one flight. `6` (default), `12` or `24` splits it at local clock times, best for seeing when the weather changes; `24` includes the night |
   | `--gust`, `--precip` | Thresholds for the run counts, in knots (25) and mm (0.3). Use the user's own limits |
   | `--models` | `gefs` (default, 31 runs), `ecmwf` (51 runs) or `gefs,ecmwf` |
   | `--json` | Prints JSON instead of tables, with the minimum, maximum and number of runs behind each figure |

4. **Compare models** with `--models gefs,ecmwf` when the decision is close or several days out. Never
   average or pool them. Disagreement between them is itself uncertainty.

## Cloud, freezing and wind by height

1. **Points.** List the airports and high terrain along the route, each with the time the flight passes
   it. For terrain, call `query_terrain` for the leg on either side of a point, one call at a time
   (parallel calls wait for each other and can fail as busy), split legs that come back partial, and use the higher maximum.
2. **Run the script** with one `--point NAME,LATITUDE,LONGITUDE,TIME,TERRAIN_FT` for each. The terrain is
   optional. The route comes back as one table for each model:

   ```sh
   python3 scripts/cloud_levels.py \
     --point KRTN,36.7424,-104.5017,2026-11-07T11:00-07:00,8014 \
     --point KCOS,38.8058,-104.7008,2026-11-07T12:00-07:00,8014
   ```

   | Option | Meaning |
   | --- | --- |
   | `--cloud` | Cloud cover at a level that counts as cloud, in percent (50) |
   | `--clearance-ft` | Counts runs with cloud lower than this above the terrain (3000: 2,000 over mountains and 1,000 below cloud) |
   | `--models` | `gefs`, `ecmwf` or `gefs,ecmwf` (default) |
   | `--json` | Prints JSON instead of tables |

3. **Read it.**
   - Heights are ft MSL. Levels under the ground are left out.
   - "None below" means no run put enough cloud at a level that low. It does not mean there is room:
     cloud can sit between levels.
   - The +5 °C height is the highest place each run cools through +5 °C. When runs have air under +5 °C
     below that height, an inversion hides colder air underneath, so do not call the air below it warm.
     "ground" means the run is colder than that from the ground up.
   - Wind at 700 and 500 hPa (about 10,000 and 18,000 ft) is only a proxy for mountain wave and
     mechanical turbulence. Call it that; it is not a turbulence forecast.

A five-point route through `cloud_levels.py` with both models costs about 875 units at sea level and about 500 over ground above
5,300 ft, which has fewer levels. Open-Meteo allows 600 a minute, so the script may pause for up to a
minute at a time. It says so when it does.

## Sounding and skew-T

1. Take the points as for `cloud_levels.py`; `--point` has the same form.
2. Run it, with `--svg` when the user wants to see a skew-T, and show them the drawing:

   ```sh
   python3 scripts/sounding.py --svg soundings \
     --point KRTN,36.7424,-104.5017,2026-11-07T11:00-07:00,8014
   ```

   | Option | Meaning |
   | --- | --- |
   | `--models` | `gfs` (default, 15 days), `hrrr` (United States, 2 days; prefer it when it reaches) or `ecmwf` (coarse levels) |
   | `--cloud` | Cloud cover at a level that counts as cloud, in percent (50) |
   | `--svg` | Folder for one skew-T drawing per point |
   | `--json` | Prints JSON instead of tables, with every level to 300 hPa |

3. Read it.
   - Heights are ft MSL. A layer runs from its lowest to its highest level, with the drier levels on
     either side in brackets. Its edges are somewhere between, so never call them a base or a top.
   - A layer with the dewpoint within 2 °C but under the cloud threshold can still hold cloud. Name it.
   - Every height where the temperature passes 0 or +5 °C is listed. More than one means an inversion.
   - Inversions and shear are clues to stable layers, mountain wave and turbulence, not a forecast of
     them.

With `gfs` or `hrrr` a point costs about 18 units at sea level and 14 over high ground.

## If a script can't run

If the script can't run (no shell, no Python 3 or no internet access), say so and offer the single
modeled value from `get_weather`, labeled as having no certainty information. The scripts are the only source of these figures: do not open Open-Meteo or any other forecast site in a
browser, fetch the address with a web tool, or read values off a page or chart instead.

## Quota and privacy

The request goes from the machine that runs the script straight to Open-Meteo with the coordinates
and dates, and counts against the free allowance of that internet address: 10,000 units a day for non-commercial
use. Fifteen days cost about 17 units from GEFS and about 27 from ECMWF. If Open-Meteo answers 429,
wait as it says and do not retry in a loop.

## Reading the certainty table

- Triples are p10/p50/p90 across runs: 10% of runs fall below the first and 10% above the last.
- Each run is reduced over the period first, then the runs are compared. The gust figure is therefore
  each run's peak gust in the period.
- Wind, cloud and temperature include both ends of the period. Gusts and precipitation cover whole UTC
  hours, so in a half-hour time zone they reach up to 30 minutes past each end.
- A narrow triple means the runs agree. A wide one, or a count well away from none or all of the runs,
  means the outcome is unsettled. One option can be clearly better than another and
  still be unsettled; say both.

## Answer format

1. The answer in one or two sentences: settled or unsettled, and which figure decides it. Do
   not name a weather system or cause; the script reports none.
2. A table for the periods that matter, in local time, with p10/p50/p90 and run counts.
3. Where the models disagree, if both ran.
4. What this does not cover: ceiling, cloud base, visibility, icing, wind direction and local effects.
5. When to look again. Point to the TAF once the flight is in its range, or to a
   nearby airport's when this one has none.
6. Source: Open-Meteo, the model names, the number of runs and the retrieval time.
