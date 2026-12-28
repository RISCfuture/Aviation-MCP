---
name: ensemble-forecast
description: Show how certain a weather forecast is by comparing the 31 to 51 runs of an ensemble model, up to 15 days ahead. Use when the user asks how sure, likely or reliable the wind, gusts, clouds, precipitation or temperature are for a flight; asks for the odds of gusts or precipitation above a limit; is choosing between days for a trip past the TAF (about 24 to 30 hours out); or when a single modeled value from get_weather needs a sense of its spread. Needs to run a bundled Python script with internet access.
---

# Ensemble forecast

`get_weather` gives one modeled value past the TAF, with no sign of how certain it is. This skill
runs a script on the user's side that downloads every run of an ensemble model from Open-Meteo and
reports how far the runs agree. No API key is needed.

## Safety

- Planning aid only. For a flight inside TAF range, the TAF and METAR from `get_weather` come first.
- Counts of runs are uncalibrated. Say "6 of 31 runs" or "about 20% of runs", never "a 20% chance".
- The script gives no ceiling, visibility, icing or wind direction, so no crosswind. Say they are not
  covered. Cloud % is sky cover at any height; never infer ceilings or VFR conditions from it.
- Model cells are about 25 km wide or more. They smooth out mountain, valley, thunderstorm and
  runway-scale wind, so low spread is not proof of low risk.
- Never estimate a figure the script did not return. Pass on every warning it prints.

## Steps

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
   | `--hours` | One period per day for these local hours, best for comparing days. Replaces `--step` |
   | `--step` | `0` treats the window as one period, best for one flight. `6` (default), `12` or `24` splits it at local clock times, best for seeing when the weather changes; `24` includes the night |
   | `--gust`, `--precip` | Thresholds for the run counts, in knots (25) and mm (0.3). Use the user's own limits |
   | `--models` | `gefs` (default, 31 runs), `ecmwf` (51 runs) or `gefs,ecmwf` |
   | `--json` | Prints JSON instead of tables, with the minimum, maximum and number of runs behind each figure |

4. **Compare models** with `--models gefs,ecmwf` when the decision is close or several days out. Never
   average or pool them. Disagreement between them is itself uncertainty.

If the script can't run (no shell, no Python 3 or no internet access), say so and offer the single
modeled value from `get_weather`, labeled as having no certainty information. The script is the only source of these figures: do not open Open-Meteo or any other forecast site in a
browser, fetch the address with a web tool, or read values off a page or chart instead.

The request goes from the user's computer straight to Open-Meteo with the coordinates and dates, and
counts against the free allowance of that internet address: 10,000 units a day for non-commercial
use. Fifteen days cost about 17 units from GEFS and about 27 from ECMWF. If Open-Meteo answers 429,
wait as it says and do not retry in a loop.

## Reading the result

- Triples are p10/p50/p90 across runs: 10% of runs fall below the first and 10% above the last.
- Each run is reduced over the period first, then the runs are compared. The gust figure is therefore
  each run's peak gust in the period.
- A narrow triple means the runs agree. A wide one, or a count well away from none or all of the runs,
  means the outcome is unsettled. One option can be clearly better than another and
  still be unsettled; say both.

## Answer format

1. The answer in one or two sentences: settled or unsettled, and which figure decides it. Do
   not name a weather system or cause; the script reports none.
2. A table for the periods that matter, in local time, with p10/p50/p90 and run counts.
3. Where the models disagree, if both ran.
4. What this does not cover: ceiling, visibility, icing, wind direction and local effects.
5. When to look again. Point to the TAF once the flight is in its range, or to a
   nearby airport's when this one has none.
6. Source: Open-Meteo, the model names, the number of runs and the retrieval time.
