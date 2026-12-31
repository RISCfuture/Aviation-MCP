#!/usr/bin/env python3
"""Shows how far the runs of an ensemble forecast agree at a place, up to 15 days ahead.

Fetches every run from Open-Meteo on this computer's own connection, reduces each run over a period
first (its peak gust, its total precipitation), then compares the runs. Needs only Python 3.9.
"""

import argparse
import json
import math
import sys
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError, available_timezones

ENDPOINT = "https://ensemble-api.open-meteo.com/v1/ensemble"
MODELS = {
    "gefs": ("ncep_gefs_seamless", "NOAA GEFS", 31),
    "ecmwf": ("ecmwf_ifs025_ensemble", "ECMWF IFS ensemble", 51),
}
FIGURES = {
    "wind_speed_max_kt": ("wind_speed_10m", max),
    "wind_gust_max_kt": ("wind_gusts_10m", max),
    "cloud_cover_mean_percent": ("cloud_cover", lambda hours: sum(hours) / len(hours)),
    "precipitation_total_mm": ("precipitation", sum),
    "temperature_min_c": ("temperature_2m", min),
    "temperature_max_c": ("temperature_2m", max),
}
# Values Open-Meteo gives for the hour before their timestamp; the others hold at the timestamp.
PRECEDING_HOUR = {"wind_gusts_10m", "precipitation"}
MAX_DAYS = 15


class ForecastError(Exception):
    """A problem to report to the user in one line."""


def fetch(model, latitude, longitude, start, end):
    """Downloads every run of a model for the UTC days that hold the window."""
    parameters = {
        "latitude": latitude,
        "longitude": longitude,
        "models": MODELS[model][0],
        "hourly": ",".join(sorted({variable for variable, _ in FIGURES.values()})),
        "wind_speed_unit": "kn",
        "timeformat": "unixtime",
        "timezone": "GMT",
        "start_date": f"{start.astimezone(timezone.utc):%Y-%m-%d}",
        "end_date": f"{whole_hour(end, timezone.utc, up=True):%Y-%m-%d}",
    }
    return download(ENDPOINT, parameters)[0]


def download(endpoint, parameters):
    """Returns Open-Meteo's answer and its headers, which tell how much quota is left."""
    url = f"{endpoint}?{urllib.parse.urlencode(parameters, safe=',')}"
    request = urllib.request.Request(url, headers={"User-Agent": "aviation-mcp-plugin"})
    try:
        with urllib.request.urlopen(request, timeout=40) as response:
            return json.load(response), response.headers
    except urllib.error.HTTPError as error:
        try:
            reason = json.load(error).get("reason", "")
        except (ValueError, AttributeError):
            reason = ""
        raise ForecastError(
            f"Open-Meteo answered {error.code}. {reason}".strip()
        ) from error
    except (urllib.error.URLError, TimeoutError) as error:
        reason = getattr(error, "reason", error)
        raise ForecastError(f"Could not reach Open-Meteo: {reason}") from error
    except ValueError as error:
        raise ForecastError("Open-Meteo sent something that is not JSON.") from error


def whole_hour(time, zone, up=False):
    """Moves a time to a whole hour on the zone's clock, and returns it in UTC."""
    time = time.astimezone(timezone.utc)
    hour = time.astimezone(zone).replace(minute=0, second=0, microsecond=0)
    hour = hour.astimezone(timezone.utc)
    return hour + timedelta(hours=1) if up and hour < time else hour


def split(start, end, step, zone):
    """Divides a window at local clock times (00, 06, 12, 18 for 6 hours)."""
    if step == 0:
        return [(start, end)]
    periods = []
    while start < end:
        local = start.astimezone(zone)
        midnight = local.replace(hour=0, minute=0, second=0, microsecond=0, tzinfo=None)
        boundary = midnight + timedelta(hours=(local.hour // step + 1) * step)
        until = min(boundary.replace(tzinfo=zone).astimezone(timezone.utc), end)
        periods.append((start, until))
        start = until
    return periods


def daily(start, end, hours, zone):
    """Takes the same local hours of every day, cut to the window."""
    first, last = hours
    day = start.astimezone(zone).replace(tzinfo=None, minute=0, second=0, microsecond=0)
    day = day.replace(hour=0)
    periods = []
    while day.replace(tzinfo=zone) < end:
        begin, until = (
            (day + timedelta(hours=hour)).replace(tzinfo=zone).astimezone(timezone.utc)
            for hour in (first, last)
        )
        if max(begin, start) < min(until, end):
            periods.append((max(begin, start), min(until, end)))
        day += timedelta(days=1)
    return periods


def percentile(ordered, fraction):
    position = fraction * (len(ordered) - 1)
    low = math.floor(position)
    high = min(low + 1, len(ordered) - 1)
    return ordered[low] + (ordered[high] - ordered[low]) * (position - low)


def summarize(hourly, start, end, thresholds):
    """Compares the runs over one period.

    Takes instantaneous values from the first instant to the last. Gusts and precipitation describe
    the hour before their timestamp, so it takes every such hour that overlaps the period. A run with
    a missing hour is left out of that figure.
    """
    first, last = start.timestamp() / 3600, end.timestamp() / 3600
    instants = range(math.ceil(first), math.floor(last) + 1)
    preceding = range(math.floor(first) + 1, math.ceil(last) + 1)
    positions = {time / 3600: index for index, time in enumerate(hourly["time"])}
    figures = {}
    for name, (variable, reduce) in FIGURES.items():
        expected = preceding if variable in PRECEDING_HOUR else instants
        hours = [positions[hour] for hour in expected if hour in positions]
        if not hours or len(hours) < len(expected):
            continue
        runs = [
            column
            for key, column in hourly.items()
            if key == variable or key.startswith(f"{variable}_member")
        ]
        complete = [
            [run[index] for index in hours]
            for run in runs
            if all(run[index] is not None for index in hours)
        ]
        if not complete:
            continue
        values = sorted(reduce(run) for run in complete)
        figure = {
            "members": len(values),
            "minimum": round(values[0], 1),
            "p10": round(percentile(values, 0.1), 1),
            "p50": round(percentile(values, 0.5), 1),
            "p90": round(percentile(values, 0.9), 1),
            "maximum": round(values[-1], 1),
        }
        if name in thresholds:
            reaching = sum(value >= thresholds[name] for value in values)
            figure["threshold"] = thresholds[name]
            figure["runs_at_or_above_threshold"] = reaching
            figure["share_at_or_above_threshold"] = round(reaching / len(values), 2)
        figures[name] = figure
    return figures


def forecast(model, raw, periods, thresholds):
    """Builds one model's record from Open-Meteo's answer."""
    hourly = raw.get("hourly") or {}
    if "time" not in hourly:
        raise ForecastError("Open-Meteo's answer has no hourly forecast.")
    _, title, members = MODELS[model]
    warnings, records = [], []
    for start, end in periods:
        figures = summarize(hourly, start, end, thresholds)
        records.append({"from": start, "until": end, "figures": figures})
    if any(len(record["figures"]) < len(FIGURES) for record in records):
        warnings.append(
            f"{title} does not cover every period. Blanks are missing, not zero."
        )
    if any(
        f["members"] < members for record in records for f in record["figures"].values()
    ):
        warnings.append(f"Some {title} figures use fewer than its {members} runs.")
    return {
        "model": model,
        "title": title,
        "members": members,
        "model_cell": {"latitude": raw["latitude"], "longitude": raw["longitude"]},
        "elevation_m": raw["elevation"],
        "periods": records,
        "warnings": warnings,
    }


def spread(figure, places=0):
    if not figure:
        return "-"
    # Adding zero turns -0.0 into 0.0.
    return "/".join(
        f"{round(figure[key], places) + 0.0:.{places}f}"
        for key in ("p10", "p50", "p90")
    )


def share(figure):
    if not figure:
        return "-"
    return f"{figure['runs_at_or_above_threshold']} of {figure['members']}"


def table(record, zone, gust_limit, precipitation_limit):
    cell = record["model_cell"]
    heading = (
        f"{record['title']}: {record['members']} runs, model cell {cell['latitude']}, "
        f"{cell['longitude']}, temperatures adjusted to {record['elevation_m']:.0f} m"
    )
    columns = (
        f"| Period | Wind kt | Gust kt | Runs with gust >= {gust_limit:g} kt | Cloud % "
        f"| Precip mm | Runs with precip >= {precipitation_limit:g} mm | Low C | High C |"
    )
    lines = [heading, "", columns, "| --- " * 9 + "|"]
    for period in record["periods"]:
        figures = period["figures"]
        start, end = period["from"].astimezone(zone), period["until"].astimezone(zone)
        gust = figures.get("wind_gust_max_kt")
        precipitation = figures.get("precipitation_total_mm")
        cells = [
            f"{start:%a %d %b %H:%M} to {end:%a %H:%M}",
            spread(figures.get("wind_speed_max_kt")),
            spread(gust),
            share(gust),
            spread(figures.get("cloud_cover_mean_percent")),
            spread(precipitation, 1),
            share(precipitation),
            spread(figures.get("temperature_min_c")),
            spread(figures.get("temperature_max_c")),
        ]
        lines.append(f"| {' | '.join(cells)} |")
    return "\n".join(lines + [f"Warning: {warning}" for warning in record["warnings"]])


def instant(text):
    """Reads an ISO 8601 time that has an offset."""
    try:
        value = datetime.fromisoformat(text.replace("Z", "+00:00"))
    except ValueError as error:
        raise argparse.ArgumentTypeError(f"{text} is not an ISO 8601 time") from error
    if value.tzinfo is None:
        raise argparse.ArgumentTypeError(f"{text} needs a UTC offset, such as -07:00")
    return value


def daily_hours(text):
    try:
        first, last = (int(part) for part in text.split("-"))
    except ValueError as error:
        raise argparse.ArgumentTypeError(f"{text} is not like 08-17") from error
    if not 0 <= first < last <= 24:
        raise argparse.ArgumentTypeError(f"{text} must rise within 00-24")
    return first, last


def time_zone(name):
    if name.upper() == "UTC":
        return timezone.utc
    try:
        return ZoneInfo(name)
    except (ZoneInfoNotFoundError, ValueError, OSError) as error:
        if not available_timezones():
            raise argparse.ArgumentTypeError(
                f"cannot load {name}: this Python has no time zone database, as is usual on "
                "Windows. Install the tzdata package (python -m pip install tzdata) or use UTC"
            ) from error
        raise argparse.ArgumentTypeError(f"unknown time zone {name}") from error


def bounded(limit):
    def number(text):
        value = float(text)
        if not -limit <= value <= limit:
            raise argparse.ArgumentTypeError(f"{text} is outside -{limit} to {limit}")
        return value

    return number


def arguments(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "latitude", type=bounded(90), help="decimal degrees, north positive"
    )
    parser.add_argument(
        "longitude", type=bounded(180), help="decimal degrees, east positive"
    )
    parser.add_argument(
        "--from", dest="start", type=instant, help="ISO 8601, default now"
    )
    parser.add_argument(
        "--until", type=instant, help="ISO 8601, default 5 days after the start"
    )
    parser.add_argument(
        "--zone",
        type=time_zone,
        default=timezone.utc,
        help="such as America/Denver, default UTC",
    )
    parser.add_argument(
        "--step",
        type=int,
        choices=[0, 6, 12, 24],
        default=6,
        help="hours per period, split at local clock times; 0 treats the window as one period",
    )
    parser.add_argument(
        "--hours",
        type=daily_hours,
        help="one period per day for these local hours, such as 08-17; replaces --step",
    )
    parser.add_argument("--models", default="gefs", help="gefs, ecmwf or gefs,ecmwf")
    parser.add_argument(
        "--gust", type=float, default=25, help="gust threshold in knots"
    )
    parser.add_argument(
        "--precip", type=float, default=0.3, help="precipitation threshold in mm"
    )
    parser.add_argument(
        "--json", action="store_true", help="print JSON instead of tables"
    )
    options = parser.parse_args(argv)
    options.models = list(dict.fromkeys(options.models.split(",")))
    if not set(options.models) <= set(MODELS):
        parser.error("--models takes gefs, ecmwf or gefs,ecmwf")
    return options


def window(options, now):
    """Returns the window in UTC, widened to whole hours on the zone's clock."""
    start = whole_hour(options.start or now, options.zone)
    end = whole_hour(options.until or start + timedelta(days=5), options.zone, up=True)
    if end <= start:
        raise ForecastError("--until must be after --from.")
    if start < now - timedelta(days=1):
        raise ForecastError("This tool is for forecasts; --from is in the past.")
    if end > now + timedelta(days=MAX_DAYS):
        raise ForecastError(
            f"Ensembles reach {MAX_DAYS} days ahead; --until is later than that."
        )
    return start, end


def main(argv=None):
    options = arguments(argv)
    now = datetime.now(timezone.utc)
    start, end = window(options, now)
    if options.hours:
        periods = daily(start, end, options.hours, options.zone)
        if not periods:
            raise ForecastError("The window holds none of those --hours.")
    else:
        periods = split(start, end, options.step, options.zone)
    thresholds = {
        "wind_gust_max_kt": options.gust,
        "precipitation_total_mm": options.precip,
    }
    records, failures = [], []
    for model in options.models:
        try:
            raw = fetch(model, options.latitude, options.longitude, start, end)
            records.append(forecast(model, raw, periods, thresholds))
        except ForecastError as error:
            failures.append(f"{model}: {error}")
    if options.json:
        answer = {"retrieved_at": now, "results": records, "errors": failures}
        print(json.dumps(answer, indent=2, default=lambda time: time.isoformat()))
    elif records:
        print(
            f"Ensemble spread at {options.latitude}, {options.longitude}. Times in {options.zone}. "
            f"Retrieved {now:%Y-%m-%d %H:%MZ}.\nTriples are p10/p50/p90 across runs."
        )
        for record in records:
            print(f"\n{table(record, options.zone, options.gust, options.precip)}")
        print(
            "\nCounts of runs are uncalibrated, not probabilities. No ceiling, visibility, "
            "icing or wind direction.\nPlanning aid only. Weather data by Open-Meteo (https://open-meteo.com/), "
            "CC BY 4.0, summarized here."
        )
    for failure in failures:
        print(f"Error: {failure}", file=sys.stderr)
    return 1 if failures else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ForecastError as error:
        sys.exit(f"Error: {error}")
