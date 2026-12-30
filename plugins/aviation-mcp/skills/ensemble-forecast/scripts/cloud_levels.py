#!/usr/bin/env python3
"""Shows at which heights ensemble runs put cloud, freezing and strong wind, for points on a route.

Reads pressure levels, which are thousands of feet apart: it says roughly where cloud is in how many
runs, never a ceiling or a cloud base. Needs only Python 3.9 and the script beside it.
"""

import argparse
import json
import sys
import time
from datetime import datetime, timedelta, timezone

sys.dont_write_bytecode = True  # Leaves no cache folder inside the installed plugin.

from ensemble_forecast import (
    ENDPOINT,
    MAX_DAYS,
    ForecastError,
    download,
    instant,
    percentile,
)

ELEVATION_ENDPOINT = "https://api.open-meteo.com/v1/elevation"
MODELS = {
    "gefs": ("gfs05", "NOAA GEFS 0.5 degree", 31),
    "ecmwf": ("ecmwf_ifs025", "ECMWF IFS ensemble", 51),
}
# Pressure levels in hPa that hold data, with their standard-atmosphere heights in feet.
LEVELS = {1000: 360, 925: 2500, 850: 4780, 700: 9880, 600: 13800, 500: 18290}
WIND_LEVELS = (700, 500)
ISOTHERMS = (0, 5)
FEET = 3.28084


class Pacer:
    """Keeps a long route inside Open-Meteo's allowance for each minute."""

    def __init__(self, sleep=time.sleep, clock=time.time):
        self.sleep, self.clock = sleep, clock
        self.remaining, self.reset = None, 0

    def fetch(self, parameters, cost):
        if self.remaining is not None and cost > self.remaining:
            self.wait(self.reset - self.clock() + 1)
        try:
            raw, headers = download(ENDPOINT, parameters)
        except ForecastError as error:
            if "Minutely" not in str(error):
                raise
            self.wait(61)
            raw, headers = download(ENDPOINT, parameters)
        try:
            self.remaining = float(headers["X-RateLimit-Remaining"])
            self.reset = float(headers["X-RateLimit-Reset"])
        except (KeyError, TypeError, ValueError):
            self.remaining = None
        return raw

    def wait(self, seconds):
        seconds = min(max(seconds, 0), 61)
        print(
            f"Waiting {seconds:.0f} s for Open-Meteo's per-minute limit.",
            file=sys.stderr,
        )
        self.sleep(seconds)


def point(text):
    """Reads NAME,LATITUDE,LONGITUDE,TIME or NAME,LATITUDE,LONGITUDE,TIME,TERRAIN_FT."""
    parts = [part.strip() for part in text.split(",")]
    if len(parts) not in (4, 5):
        raise argparse.ArgumentTypeError(
            f"{text} is not NAME,LATITUDE,LONGITUDE,TIME[,TERRAIN_FT]"
        )
    try:
        latitude, longitude = float(parts[1]), float(parts[2])
        terrain = float(parts[4]) if len(parts) == 5 else None
    except ValueError as error:
        raise argparse.ArgumentTypeError(f"{text} has a bad number") from error
    if not (-90 <= latitude <= 90 and -180 <= longitude <= 180):
        raise argparse.ArgumentTypeError(f"{text} is not on Earth")
    when = instant(parts[3])
    hour = (when + timedelta(minutes=30)).replace(minute=0, second=0, microsecond=0)
    return {
        "name": parts[0],
        "latitude": latitude,
        "longitude": longitude,
        "time": hour,
        "terrain_ft": terrain,
    }


def arguments(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--point",
        dest="points",
        action="append",
        type=point,
        required=True,
        metavar="NAME,LAT,LON,TIME[,TERRAIN_FT]",
        help="repeat for each point; TIME is ISO 8601 with an offset",
    )
    parser.add_argument("--models", default="gefs,ecmwf", help="gefs, ecmwf or both")
    parser.add_argument(
        "--cloud", type=float, default=50, help="cloud cover that counts, in percent"
    )
    parser.add_argument(
        "--clearance-ft",
        type=float,
        default=3000,
        help="flag cloud lower than this above TERRAIN_FT",
    )
    parser.add_argument("--json", action="store_true", help="print JSON, not tables")
    options = parser.parse_args(argv)
    options.models = list(dict.fromkeys(options.models.split(",")))
    if not set(options.models) <= set(MODELS):
        parser.error("--models takes gefs, ecmwf or gefs,ecmwf")
    return options


def check_times(points, now):
    for place in points:
        if place["time"] < now - timedelta(hours=1):
            raise ForecastError(f"{place['name']}: the time is in the past.")
        if place["time"] > now + timedelta(days=MAX_DAYS):
            raise ForecastError(
                f"{place['name']}: ensembles reach {MAX_DAYS} days ahead."
            )


def useful_levels(ground_m):
    """Leaves out levels that are surely underground, which cost quota and mean nothing."""
    return [level for level, feet in LEVELS.items() if feet > ground_m * FEET - 500]


def variables(model, levels):
    names = [
        f"{kind}_{level}hPa"
        for level in levels
        for kind in ("cloud_cover", "geopotential_height", "temperature")
    ]
    names += [f"wind_speed_{level}hPa" for level in WIND_LEVELS if level in levels]
    names.append("temperature_2m")
    if model == "gefs":
        names.append("freezing_level_height")
    return names


def members(raw, names, when):
    """Returns one dictionary of values for each run, at one hour."""
    hourly = raw.get("hourly") or {}
    try:
        index = hourly["time"].index(int(when.timestamp()))
    except (KeyError, ValueError) as error:
        raise ForecastError("Open-Meteo's answer does not hold that hour.") from error
    runs = {}
    for name in names:
        for key, column in hourly.items():
            if key == name or key.startswith(f"{name}_member"):
                runs.setdefault(key[len(name) :], {})[name] = column[index]
    return list(runs.values())


def isotherm(profile, threshold):
    """Finds the highest place where air at or above a temperature lies under colder air.

    Takes (height, temperature) pairs from the ground up. Returns the height, and whether colder air
    lies somewhere below it, as in an inversion. The height is the ground's when the whole profile is
    colder, and None when the top is still warmer.
    """
    if profile[-1][1] >= threshold:
        return None, False
    for (low, warm), (high, cold) in reversed(list(zip(profile, profile[1:]))):
        if warm >= threshold > cold:
            height = low + (high - low) * (warm - threshold) / (warm - cold)
            return height, any(t < threshold for h, t in profile if h < height)
    return profile[0][0], False


def spread(values):
    ordered = sorted(values)
    if not ordered:
        return None
    return {
        "runs": len(ordered),
        "p10": round(percentile(ordered, 0.1)),
        "p50": round(percentile(ordered, 0.5)),
        "p90": round(percentile(ordered, 0.9)),
    }


def summarize(runs, levels, ground_m, place, cloud, clearance_ft):
    """Compares the runs at one point and hour."""
    terrain = place["terrain_ft"]
    limit = None if terrain is None else terrain + clearance_ft
    records = []
    for level in levels:
        pairs = [
            (run[f"geopotential_height_{level}hPa"], run[f"cloud_cover_{level}hPa"])
            for run in runs
            if run.get(f"geopotential_height_{level}hPa") is not None
            and run.get(f"cloud_cover_{level}hPa") is not None
        ]
        heights = spread([height * FEET for height, _ in pairs])
        if heights is None or heights["p50"] <= ground_m * FEET:
            continue
        cloudy = [height * FEET for height, cover in pairs if cover >= cloud]
        record = {
            "level_hpa": level,
            "height_ft": heights,
            "runs_with_cloud": len(cloudy),
        }
        if limit is not None:
            record["runs_with_cloud_below_limit"] = sum(h < limit for h in cloudy)
        records.append(record)

    isotherms = {}
    for threshold in ISOTHERMS:
        found = []
        for run in runs:
            profile = [(ground_m, run.get("temperature_2m"))] + [
                (run.get(f"geopotential_height_{x}hPa"), run.get(f"temperature_{x}hPa"))
                for x in levels
            ]
            if any(value is None for pair in profile for value in pair):
                continue
            profile = profile[:1] + [pair for pair in profile[1:] if pair[0] > ground_m]
            found.append(isotherm(profile, threshold))
        placed = [(height, under) for height, under in found if height is not None]
        isotherms[str(threshold)] = {
            "height_ft": spread([height * FEET for height, _ in placed]),
            "runs_colder_from_the_ground_up": sum(h == ground_m for h, _ in placed),
            "runs_with_colder_air_below": sum(under for _, under in placed),
            "runs_warmer_at_every_level": len(found) - len(placed),
        }

    def values(name):
        return spread([run[name] for run in runs if run.get(name) is not None])

    # Open-Meteo extrapolates the freezing level below the terrain, where it describes no air.
    freezing = [
        max(run["freezing_level_height"], ground_m) * FEET
        for run in runs
        if run.get("freezing_level_height") is not None
    ]

    return {
        "ground_ft": round(ground_m * FEET),
        "flag_below_ft": limit,
        "levels": records,
        "isotherms_c": isotherms,
        "freezing_level_ft": spread(freezing),
        "wind_kt": {str(x): values(f"wind_speed_{x}hPa") for x in WIND_LEVELS},
    }


def warnings_for(record, expected):
    counts = [level["height_ft"]["runs"] for level in record["levels"]]
    counts += [wind["runs"] for wind in record["wind_kt"].values() if wind]
    counts += [
        (found["height_ft"] or {"runs": 0})["runs"]
        + found["runs_warmer_at_every_level"]
        for found in record["isotherms_c"].values()
    ]
    warnings = []
    if not record["levels"]:
        warnings.append("no cloud by level. That is missing data, not clear sky.")
    elif min(counts) < expected:
        warnings.append(f"some figures use fewer than {expected} runs.")
    for threshold, found in record["isotherms_c"].items():
        if found["runs_warmer_at_every_level"]:
            warnings.append(
                f"{found['runs_warmer_at_every_level']} runs are {threshold} C or warmer at "
                "every level read, so they are left out of that height."
            )
    return warnings


def triple(figure, ground_ft=None):
    if not figure:
        return "-"
    return " / ".join(
        "ground"
        if ground_ft is not None and figure[key] <= ground_ft
        else f"{figure[key]:,}"
        for key in ("p10", "p50", "p90")
    )


def tables(title, total, records, options):
    flagged = any(place["terrain_ft"] is not None for place, _ in records)
    header = (
        f"| Point | Level | Height ft MSL | Runs with cloud >= {options.cloud:g}% |"
    )
    lines = [f"{title}: {total} runs", ""]
    lines.append(header + (" Of those, too low over terrain |" if flagged else ""))
    lines.append("| --- " * (5 if flagged else 4) + "|")
    for place, record in records:
        label = f"{place['name']} {place['time']:%a %d %b %H:%M}"
        label += f", ground {record['ground_ft']:,} ft"
        for level in reversed(record["levels"]):
            cells = [
                label,
                f"{level['level_hpa']} hPa",
                triple(level["height_ft"]),
                f"{level['runs_with_cloud']} of {level['height_ft']['runs']}",
            ]
            if flagged:
                low = level.get("runs_with_cloud_below_limit")
                limit = record["flag_below_ft"]
                cells.append(
                    "no terrain given"
                    if low is None
                    else f"**{low}** below {limit:,.0f} ft"
                    if low
                    else f"none below {limit:,.0f} ft"
                )
            lines.append(f"| {' | '.join(cells)} |")
    columns = (
        "| Point | GEFS freezing level ft | 0 C ft | +5 C ft | Runs under +5 C from the ground up "
        "| Runs with air under +5 C below that height | 700 hPa wind kt | 500 hPa wind kt |"
    )
    lines += ["", columns, "| --- " * 8 + "|"]
    for place, record in records:
        ground, five = record["ground_ft"], record["isotherms_c"]["5"]
        cells = [
            place["name"],
            triple(record["freezing_level_ft"], ground),
            triple(record["isotherms_c"]["0"]["height_ft"], ground),
            triple(five["height_ft"], ground),
            str(five["runs_colder_from_the_ground_up"]),
            str(five["runs_with_colder_air_below"]),
            triple(record["wind_kt"]["700"]),
            triple(record["wind_kt"]["500"]),
        ]
        lines.append(f"| {' | '.join(cells)} |")
    return "\n".join(lines)


def main(argv=None):
    options = arguments(argv)
    now = datetime.now(timezone.utc)
    check_times(options.points, now)
    places = {
        "latitude": ",".join(str(place["latitude"]) for place in options.points),
        "longitude": ",".join(str(place["longitude"]) for place in options.points),
    }
    grounds = download(ELEVATION_ENDPOINT, places)[0].get("elevation") or []
    if len(grounds) != len(options.points):
        raise ForecastError("Open-Meteo gave no ground elevation for the points.")

    pacer, results, failures = Pacer(), [], []
    for model in options.models:
        upstream, title, total = MODELS[model]
        records, warnings = [], []
        for place, ground in zip(options.points, grounds):
            levels = useful_levels(ground)
            names = variables(model, levels)
            day = f"{place['time'].astimezone(timezone.utc):%Y-%m-%d}"
            parameters = {
                "latitude": place["latitude"],
                "longitude": place["longitude"],
                "elevation": ground,
                "models": upstream,
                "hourly": ",".join(names),
                "wind_speed_unit": "kn",
                "timeformat": "unixtime",
                "timezone": "GMT",
                "start_date": day,
                "end_date": day,
            }
            try:
                raw = pacer.fetch(parameters, len(names) * total / 10)
                runs = members(raw, names, place["time"])
            except ForecastError as error:
                failures.append(f"{model} {place['name']}: {error}")
                continue
            record = summarize(
                runs, levels, ground, place, options.cloud, options.clearance_ft
            )
            found = warnings_for(record, total)
            warnings += [f"{place['name']}: {warning}" for warning in found]
            records.append((place, record))
        results.append((model, title, total, records, warnings))

    if options.json:
        answer = {
            "retrieved_at": now,
            "cloud_threshold_percent": options.cloud,
            "results": [
                {
                    "model": model,
                    "title": title,
                    "members": total,
                    "points": [{**place, **record} for place, record in records],
                    "warnings": warnings,
                }
                for model, title, total, records, warnings in results
            ],
            "errors": failures,
        }
        print(json.dumps(answer, indent=2, default=lambda value: value.isoformat()))
    elif any(records for _, _, _, records, _ in results):
        print(
            f"Cloud, temperature and wind by level. Retrieved {now:%Y-%m-%d %H:%MZ}. "
            "Triples are p10 / p50 / p90 across runs."
        )
        for _, title, total, records, warnings in results:
            if records:
                print(f"\n{tables(title, total, records, options)}")
            for warning in warnings:
                print(f"Warning: {warning}")
        print(
            "\nOpen-Meteo approximates cloud at a level from its relative humidity. "
            "Levels are thousands of feet apart, so cloud between them is not seen. No cloud at a "
            "level does not mean clear, and nothing here is a ceiling or a cloud base.\n"
            "Wind is only a proxy for mountain wave and mechanical turbulence, not a turbulence "
            "forecast.\nCounts of runs are uncalibrated, not probabilities. Planning aid only. "
            "Weather data by Open-Meteo (https://open-meteo.com/), CC BY 4.0, summarized here."
        )
    for failure in failures:
        print(f"Error: {failure}", file=sys.stderr)
    return 1 if failures else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ForecastError as error:
        sys.exit(f"Error: {error}")
