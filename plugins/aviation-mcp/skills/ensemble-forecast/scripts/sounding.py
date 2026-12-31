#!/usr/bin/env python3
"""Shows one model run's temperature, dewpoint and wind by height, and can draw it as a skew-T.

Levels are about 1,000 ft apart in GFS and HRRR. This is one forecast, with no measure of how certain
it is: the other two scripts give that. Needs only Python 3.9 and the scripts beside it.
"""

import argparse
import html
import json
import math
import re
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.dont_write_bytecode = True  # Leaves no cache folder inside the installed plugin.

from cloud_levels import ELEVATION_ENDPOINT, FEET, point
from ensemble_forecast import ForecastError, download

ENDPOINT = "https://api.open-meteo.com/v1/forecast"
FINE = [*range(1000, 325, -25), 300]
MODELS = {
    "gfs": ("gfs_global", "NOAA GFS", 15, FINE),
    "hrrr": ("gfs_hrrr", "NOAA HRRR", 2, FINE),
    "ecmwf": (
        "ecmwf_ifs025",
        "ECMWF IFS",
        14,
        [1000, 925, 850, 700, 600, 500, 400, 300],
    ),
}
LEVEL_VARIABLES = (
    "temperature",
    "dew_point",
    "geopotential_height",
    "wind_speed",
    "wind_direction",
    "cloud_cover",
)
SURFACE_VARIABLES = (
    "temperature_2m",
    "dew_point_2m",
    "surface_pressure",
    "wind_speed_10m",
    "wind_direction_10m",
)
ISOTHERMS = (0, 5)
SHEAR_TOP_FT = 18000
NEAR_SATURATION_C = 2
# A level closer to the ground than this may lie inside the model's own, smoother terrain.
SURFACE_MARGIN_FT = 250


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
    parser.add_argument(
        "--models", default="gfs", help="gfs, hrrr (United States, 2 days) or ecmwf"
    )
    parser.add_argument(
        "--cloud", type=float, default=50, help="cloud cover that counts, in percent"
    )
    parser.add_argument(
        "--svg", type=Path, metavar="FOLDER", help="also draw a skew-T for each point"
    )
    parser.add_argument("--json", action="store_true", help="print JSON, not tables")
    options = parser.parse_args(argv)
    options.models = list(dict.fromkeys(options.models.split(",")))
    if not set(options.models) <= set(MODELS):
        parser.error("--models takes gfs, hrrr, ecmwf or several with commas")
    return options


def standard_height(pressure):
    """The standard atmosphere's height in feet for a pressure in hPa."""
    return 145366.45 * (1 - (pressure / 1013.25) ** 0.190284)


def fetch(model, place, ground_m, now):
    """Downloads one point's hour as (surface, levels, cell)."""
    upstream, title, days, every_level = MODELS[model]
    if place["time"] < now - timedelta(hours=1):
        raise ForecastError("the time is in the past.")
    if place["time"] > now + timedelta(days=days):
        raise ForecastError(f"{title} reaches only {days} days ahead.")
    levels = [x for x in every_level if standard_height(x) > ground_m * FEET - 500]
    names = [f"{name}_{level}hPa" for level in levels for name in LEVEL_VARIABLES]
    day = f"{place['time'].astimezone(timezone.utc):%Y-%m-%d}"
    parameters = {
        "latitude": place["latitude"],
        "longitude": place["longitude"],
        "elevation": ground_m,
        "models": upstream,
        "hourly": ",".join([*SURFACE_VARIABLES, *names]),
        "wind_speed_unit": "kn",
        "timeformat": "unixtime",
        "timezone": "GMT",
        "start_date": day,
        "end_date": day,
    }
    raw = download(ENDPOINT, parameters)[0]
    hourly = raw.get("hourly") or {}
    try:
        index = hourly["time"].index(int(place["time"].timestamp()))
    except (KeyError, ValueError) as error:
        raise ForecastError("Open-Meteo's answer does not hold that hour.") from error

    def value(name):
        column = hourly.get(name)
        return None if column is None else column[index]

    return build(value, levels, ground_m), {
        "latitude": raw.get("latitude"),
        "longitude": raw.get("longitude"),
    }


def build(value, levels, ground_m):
    """Returns the profile from the ground up, without levels that are missing or underground."""
    surface = [value(name) for name in SURFACE_VARIABLES]
    if any(x is None for x in surface):
        raise ForecastError("the model has no data for that place and hour.")
    temperature, dewpoint, pressure, speed, direction = surface
    profile = [
        {
            "pressure_hpa": pressure,
            "height_ft": ground_m * FEET,
            "temperature_c": temperature,
            "dewpoint_c": dewpoint,
            "wind_kt": speed,
            "wind_from_true": direction,
            "cloud_percent": None,
        }
    ]
    for level in levels:
        found = [value(f"{name}_{level}hPa") for name in LEVEL_VARIABLES]
        if any(x is None for x in found):
            continue
        height = found[2] * FEET
        lowest = max(ground_m * FEET + SURFACE_MARGIN_FT, profile[-1]["height_ft"])
        if height <= lowest or level >= pressure:
            continue
        profile.append(
            {
                "pressure_hpa": level,
                "height_ft": height,
                "temperature_c": found[0],
                "dewpoint_c": found[1],
                "wind_kt": found[3],
                "wind_from_true": found[4],
                "cloud_percent": min(found[5], 100),
            }
        )
    if len(profile) < 4:
        raise ForecastError("the model has too few levels for that place and hour.")
    return profile


def layers_where(profile, matches):
    """Groups neighbouring levels aloft that match, with the drier levels that bracket each group."""
    layers, group = [], []
    aloft = profile[1:]
    for index, level in enumerate([*aloft, None]):
        if level is not None and matches(level):
            group.append(index)
        elif group:
            first, last = group[0], group[-1]
            layers.append(
                {
                    "lowest_level_ft": aloft[first]["height_ft"],
                    "highest_level_ft": aloft[last]["height_ft"],
                    "drier_below_ft": aloft[first - 1]["height_ft"] if first else None,
                    "drier_above_ft": level["height_ft"] if level else None,
                    "most_cloud_percent": max(aloft[x]["cloud_percent"] for x in group),
                }
            )
            group = []
    return layers


def crossings(profile, threshold):
    """Lists every height where the temperature passes a value, from the ground up."""
    found = []
    for low, high in zip(profile, profile[1:]):
        below, above = low["temperature_c"], high["temperature_c"]
        if (below >= threshold) == (above >= threshold):
            continue
        share = (threshold - below) / (above - below)
        height = low["height_ft"] + share * (high["height_ft"] - low["height_ft"])
        found.append(
            {"height_ft": height, "above": "colder" if above < below else "warmer"}
        )
    return found


def inversions(profile):
    """Finds layers of at least half a degree in which temperature rises with height."""
    found, start = [], 0
    for index in range(1, len(profile) + 1):
        rising = (
            index < len(profile)
            and profile[index]["temperature_c"] > profile[index - 1]["temperature_c"]
        )
        if rising:
            continue
        bottom, top = profile[start], profile[index - 1]
        gain = top["temperature_c"] - bottom["temperature_c"]
        if gain >= 0.5:
            found.append(
                {
                    "bottom_ft": bottom["height_ft"],
                    "top_ft": top["height_ft"],
                    "warming_c": gain,
                }
            )
        start = index
    return found


def components(level):
    angle = math.radians(level["wind_from_true"])
    return level["wind_kt"] * math.sin(angle), level["wind_kt"] * math.cos(angle)


def strongest_shear(profile):
    """Finds the largest change of the wind vector between neighbouring levels aloft."""
    best = None
    for low, high in zip(profile[1:], profile[2:]):
        if high["height_ft"] > SHEAR_TOP_FT:
            break
        change = math.dist(components(low), components(high))
        rate = change / (high["height_ft"] - low["height_ft"]) * 1000
        if best is None or rate > best["kt_per_1000_ft"]:
            best = {
                "bottom_ft": low["height_ft"],
                "top_ft": high["height_ft"],
                "kt_per_1000_ft": rate,
            }
    return best


def summarize(profile, cloud):
    return {
        "levels": profile,
        "cloud_layers": layers_where(profile, lambda x: x["cloud_percent"] >= cloud),
        "nearly_saturated_layers": layers_where(
            profile,
            lambda x: x["temperature_c"] - x["dewpoint_c"] <= NEAR_SATURATION_C,
        ),
        "crossings_c": {str(x): crossings(profile, x) for x in ISOTHERMS},
        "inversions": inversions(profile),
        "strongest_shear": strongest_shear(profile),
    }


def feet(height):
    return f"{round(height, -2):,.0f}"


def describe_layers(layers):
    if not layers:
        return "no level reaches it"
    parts = []
    for layer in layers:
        low, high = feet(layer["lowest_level_ft"]), feet(layer["highest_level_ft"])
        below, above = layer["drier_below_ft"], layer["drier_above_ft"]
        text = low if low == high else f"{low} to {high}"
        lower = "no drier level below" if below is None else f"drier at {feet(below)}"
        upper = "no drier level above" if above is None else f"drier at {feet(above)}"
        parts.append(f"{text} ({lower}, {upper})")
    return "; ".join(parts)


def describe_crossings(found, profile, threshold):
    warm = profile[0]["temperature_c"] >= threshold
    if not found:
        return "warmer at every level" if warm else "colder from the ground up"
    text = "; ".join(f"{feet(x['height_ft'])}, {x['above']} above" for x in found)
    return text if warm else f"colder at the ground; {text}"


def report(place, record):
    profile = record["levels"]
    warming = "; ".join(
        f"{feet(x['bottom_ft'])} to {feet(x['top_ft'])}, +{x['warming_c']:.1f} C"
        for x in record["inversions"]
    )
    shear = record["strongest_shear"]
    heading = f"{place['name']} {place['time']:%a %d %b %H:%M}, ground {feet(profile[0]['height_ft'])} ft"
    if place["terrain_ft"] is not None:
        heading += f", terrain {feet(place['terrain_ft'])} ft"
    lines = [heading, "", "| Heights in ft MSL | |", "| --- | --- |"]
    lines.append(f"| Levels with cloud | {describe_layers(record['cloud_layers'])} |")
    damp = describe_layers(record["nearly_saturated_layers"])
    lines.append(f"| Dewpoint within {NEAR_SATURATION_C} C | {damp} |")
    for threshold in reversed(ISOTHERMS):
        found = record["crossings_c"][str(threshold)]
        text = describe_crossings(found, profile, threshold)
        lines.append(f"| {threshold:+d} C | {text} |".replace("+0 C", "0 C"))
    lines.append(f"| Inversions | {warming or 'none of 0.5 C or more'} |")
    if shear:
        lines.append(
            f"| Strongest wind shear aloft, to 18,000 | {shear['kt_per_1000_ft']:.0f} kt per 1,000 ft, "
            f"{feet(shear['bottom_ft'])} to {feet(shear['top_ft'])} |"
        )
    lines += [
        "",
        "| Height ft | Temp C | Dewpoint C | Cloud % | Wind |",
        "| --- | --- | --- | --- | --- |",
    ]
    for level in profile:
        if level["height_ft"] > SHEAR_TOP_FT:
            break
        cloud = level["cloud_percent"]
        # A direction of 0 is written 360, and rounding must not give 360 twice over.
        direction = round(level["wind_from_true"] / 10) * 10 % 360 or 360
        lines.append(
            f"| {feet(level['height_ft'])} | {level['temperature_c']:.0f} | {level['dewpoint_c']:.0f} "
            f"| {'-' if cloud is None else f'{cloud:.0f}'} | {direction:03d} at {level['wind_kt']:.0f} |"
        )
    return "\n".join(lines).replace("| -0 |", "| 0 |")


# Drawing. Pressure runs up a logarithmic axis, and temperature lines lean to the right.
WIDTH, HEIGHT = 760, 800
LEFT, RIGHT, TOP, BOTTOM = 70, 640, 64, 730
BOTTOM_HPA, TOP_HPA = 1050, 300
COLDEST, WARMEST = -30, 50
LEAN = 0.75


def across_down(temperature, pressure):
    down = math.log(pressure / TOP_HPA) / math.log(BOTTOM_HPA / TOP_HPA)
    y = TOP + down * (BOTTOM - TOP)
    x = LEFT + (temperature - COLDEST) / (WARMEST - COLDEST) * (RIGHT - LEFT)
    return x + LEAN * (BOTTOM - y), y


def path(points, style):
    text = " ".join(f"{x:.1f},{y:.1f}" for x, y in points)
    return f'<polyline points="{text}" fill="none" {style}/>'


def dry_adiabat(theta_c, pressure):
    return (theta_c + 273.15) * (pressure / 1000) ** 0.2857 - 273.15


def moist_adiabat(start_c, pressures):
    """Follows a saturated parcel that is at start_c at 1000 hPa, in small pressure steps."""

    def slope(kelvin, pressure):
        vapor = 6.112 * math.exp(17.67 * (kelvin - 273.15) / (kelvin - 29.65))
        ratio = 0.622 * vapor / (pressure - vapor)
        top = 287.05 * kelvin + 2.501e6 * ratio
        bottom = 1004 + 2.501e6**2 * ratio * 0.622 / (287.05 * kelvin**2)
        return top / bottom / pressure

    found = []
    for target in pressures:
        kelvin, pressure = start_c + 273.15, 1000.0
        steps = max(1, round(abs(target - pressure) / 5))
        change = (target - pressure) / steps
        for _ in range(steps):
            middle = kelvin + slope(kelvin, pressure) * change / 2
            kelvin += slope(middle, pressure + change / 2) * change
            pressure += change
        found.append(kelvin - 273.15)
    return found


def barb(x, y, speed, direction, southern):
    """Draws a wind barb whose shaft points to where the wind comes from."""
    left = round(speed / 5) * 5
    if left == 0:
        return f'<circle cx="{x}" cy="{y:.1f}" r="3" fill="none" stroke="#333"/>'
    angle = math.radians(direction)
    along = math.sin(angle), -math.cos(angle)
    turn = angle + math.radians(-90 if southern else 90)
    side = math.sin(turn), -math.cos(turn)

    def at(distance, out=0.0, lean=0.0):
        return (
            f"{x + along[0] * (distance + lean) + side[0] * out:.1f},"
            f"{y + along[1] * (distance + lean) + side[1] * out:.1f}"
        )

    parts, place = [f"M{at(0)} L{at(30)}"], 30.0
    flags = ""
    while left >= 50:
        flags += f"M{at(place)} L{at(place - 3, 10)} L{at(place - 6)} Z "
        place, left = place - 8, left - 50
    if place == 30 and left == 5:
        place = 26
    while left >= 10:
        parts.append(f"M{at(place)} L{at(place, 10, 3)}")
        place, left = place - 4, left - 10
    if left:
        parts.append(f"M{at(place)} L{at(place, 5, 1.5)}")
    drawn = (
        f'<path d="{" ".join(parts)}" fill="none" stroke="#333" stroke-width="1.2"/>'
    )
    return drawn + (f'<path d="{flags}" fill="#333"/>' if flags else "")


def pressure_at(profile, height):
    """Reads the pressure at a height between two levels, or None outside the profile."""
    for low, high in zip(profile, profile[1:]):
        if low["height_ft"] <= height <= high["height_ft"]:
            share = (height - low["height_ft"]) / (high["height_ft"] - low["height_ft"])
            return (
                low["pressure_hpa"]
                * (high["pressure_hpa"] / low["pressure_hpa"]) ** share
            )
    return None


def skew_t(title, place, record, cloud):
    profile = record["levels"]
    curve = list(range(BOTTOM_HPA, TOP_HPA - 1, -25))
    shapes = []
    for layer in record["cloud_layers"]:
        inside = [
            x["pressure_hpa"]
            for x in profile[1:]
            if layer["lowest_level_ft"] <= x["height_ft"] <= layer["highest_level_ft"]
        ]
        top, bottom = (
            across_down(0, inside[-1])[1] - 5,
            across_down(0, inside[0])[1] + 5,
        )
        shapes.append(
            f'<rect x="{LEFT}" y="{top:.1f}" width="{RIGHT - LEFT}" height="{bottom - top:.1f}" '
            'fill="#8fa3b8" opacity="0.35"/>'
        )
    for theta in range(-30, 150, 10):
        line = [across_down(dry_adiabat(theta, p), p) for p in curve]
        shapes.append(path(line, 'stroke="#d9a066" stroke-width="0.6"'))
    for start in range(-20, 36, 5):
        line = [across_down(t, p) for t, p in zip(moist_adiabat(start, curve), curve)]
        shapes.append(
            path(line, 'stroke="#6aa886" stroke-width="0.6" stroke-dasharray="4 3"')
        )
    for temperature in range(-110, 41, 10):
        line = [across_down(temperature, BOTTOM_HPA), across_down(temperature, TOP_HPA)]
        shapes.append(path(line, 'stroke="#c4c9cf" stroke-width="0.8"'))
    for temperature, color in ((0, "#1f6fd1"), (5, "#7a3fc0")):
        line = [across_down(temperature, BOTTOM_HPA), across_down(temperature, TOP_HPA)]
        shapes.append(path(line, f'stroke="{color}" stroke-width="1.6"'))
    ground = across_down(0, profile[0]["pressure_hpa"])[1]
    if ground < BOTTOM:
        shapes.append(
            f'<rect x="{LEFT}" y="{ground:.1f}" width="{RIGHT - LEFT}" '
            f'height="{BOTTOM - ground:.1f}" fill="#b9a88f" opacity="0.6"/>'
        )
    terrain = place["terrain_ft"] and pressure_at(profile, place["terrain_ft"])
    if terrain:
        y = across_down(0, terrain)[1]
        line = [(LEFT, y), (RIGHT, y)]
        shapes.append(
            path(line, 'stroke="#7a5230" stroke-width="2" stroke-dasharray="8 4"')
        )
    for name, color in (("dewpoint_c", "#15803d"), ("temperature_c", "#c81e1e")):
        line = [across_down(x[name], x["pressure_hpa"]) for x in profile]
        shapes.append(path(line, f'stroke="{color}" stroke-width="2.6"'))

    labels = []
    for thousands in range(0, 31, 2):
        pressure = pressure_at(profile, thousands * 1000)
        if pressure:
            y = across_down(0, pressure)[1]
            labels.append(
                path([(LEFT - 5, y), (RIGHT, y)], 'stroke="#9aa1a9" stroke-width="0.5"')
            )
            labels.append(
                f'<text x="{LEFT - 9}" y="{y + 4:.1f}" text-anchor="end">{thousands * 1000:,}</text>'
            )
    if terrain:
        y = across_down(0, terrain)[1]
        labels.append(
            f'<text x="{RIGHT - 6}" y="{y - 5:.1f}" text-anchor="end" fill="#7a5230">'
            f"terrain {place['terrain_ft']:,.0f}</text>"
        )
    for temperature in range(COLDEST, WARMEST + 1, 10):
        x = across_down(temperature, BOTTOM_HPA)[0]
        labels.append(
            f'<text x="{x:.1f}" y="{BOTTOM + 17}" text-anchor="middle">{temperature}</text>'
        )
    last = None
    for level in profile:
        y = across_down(0, level["pressure_hpa"])[1]
        if last is None or last - y >= 17:
            labels.append(
                barb(
                    RIGHT + 50,
                    y,
                    level["wind_kt"],
                    level["wind_from_true"],
                    place["latitude"] < 0,
                )
            )
            last = y
    name = html.escape(f"{place['name']}, {place['time']:%a %d %b %Y %H:%M %z}")
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {WIDTH} {HEIGHT}" font-family="Helvetica, Arial, sans-serif" font-size="12" fill="#222">
<rect width="{WIDTH}" height="{HEIGHT}" fill="#fff"/>
<text x="{LEFT}" y="26" font-size="18" font-weight="bold">{name}</text>
<text x="{LEFT}" y="46">{html.escape(title)}: one run, not a certainty. Shaded: levels with cloud &gt;= {cloud:g}%</text>
<clipPath id="plot"><rect x="{LEFT}" y="{TOP}" width="{RIGHT - LEFT}" height="{BOTTOM - TOP}"/></clipPath>
<g clip-path="url(#plot)">
{chr(10).join(shapes)}
</g>
<rect x="{LEFT}" y="{TOP}" width="{RIGHT - LEFT}" height="{BOTTOM - TOP}" fill="none" stroke="#555"/>
{chr(10).join(labels)}
<text x="{LEFT}" y="{TOP - 6}" text-anchor="end">ft MSL</text>
<text x="{RIGHT + 50}" y="{TOP - 6}" text-anchor="middle">wind kt</text>
<text x="{LEFT}" y="{BOTTOM + 38}"><tspan fill="#c81e1e" font-weight="bold">Temperature</tspan>  <tspan fill="#15803d" font-weight="bold">Dewpoint</tspan>  <tspan fill="#1f6fd1" font-weight="bold">0 C</tspan>  <tspan fill="#7a3fc0" font-weight="bold">+5 C</tspan>  <tspan fill="#b97a35">dry adiabats</tspan>  <tspan fill="#3f8a62">moist adiabats</tspan></text>
<text x="{LEFT}" y="{BOTTOM + 56}" fill="#555">Planning aid only. Weather data by Open-Meteo (https://open-meteo.com/), CC BY 4.0, plotted here.</text>
</svg>
"""


def save(folder, model, title, place, record, cloud):
    name = re.sub(r"[^A-Za-z0-9-]+", "-", place["name"]).strip("-") or "point"
    file = folder / f"skewt-{name}-{place['time']:%Y%m%dT%H%M}-{model}.svg"
    try:
        folder.mkdir(parents=True, exist_ok=True)
        file.write_text(skew_t(title, place, record, cloud), encoding="utf-8")
    except OSError as error:
        raise ForecastError(f"could not save the drawing: {error}") from error
    return str(file)


def main(argv=None):
    options = arguments(argv)
    now = datetime.now(timezone.utc)
    places = {
        "latitude": ",".join(str(place["latitude"]) for place in options.points),
        "longitude": ",".join(str(place["longitude"]) for place in options.points),
    }
    grounds = download(ELEVATION_ENDPOINT, places)[0].get("elevation") or []
    if len(grounds) != len(options.points):
        raise ForecastError("Open-Meteo gave no ground elevation for the points.")

    results, failures = [], []
    for model in options.models:
        title = MODELS[model][1]
        for place, ground in zip(options.points, grounds):
            try:
                profile, cell = fetch(model, place, ground, now)
                record = {"model": model, "title": title, "model_cell": cell, **place}
                record.update(summarize(profile, options.cloud))
                results.append((place, record))
                if options.svg:
                    record["drawing"] = save(
                        options.svg, model, title, place, record, options.cloud
                    )
            except ForecastError as error:
                failures.append(f"{model} {place['name']}: {error}")

    if options.json:
        answer = {
            "retrieved_at": now,
            "cloud_threshold_percent": options.cloud,
            "results": [record for _, record in results],
            "errors": failures,
        }
        print(json.dumps(answer, indent=2, default=lambda value: value.isoformat()))
    elif results:
        print(
            f"Forecast soundings. Retrieved {now:%Y-%m-%d %H:%MZ}. "
            f"Cloud counts from {options.cloud:g}% cover."
        )
        for place, record in results:
            cell = record["model_cell"]
            print(
                f"\n{record['title']}, model cell {cell['latitude']:.2f}, {cell['longitude']:.2f}. "
                f"{report(place, record)}"
            )
            if "drawing" in record:
                print(f"\nSkew-T: {record['drawing']}")
        print(
            "\nOne model run, with no measure of certainty. Open-Meteo approximates cloud at a level from "
            "its relative humidity.\nHeights are of levels, not cloud bases or tops, and thin layers "
            "between levels are missed. No icing or turbulence forecast.\nPlanning aid only. "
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
