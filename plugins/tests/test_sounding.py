import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock
from xml.etree import ElementTree

SCRIPTS = Path(__file__).parent.parent / "aviation-mcp/skills/ensemble-forecast/scripts"
sys.path.insert(0, str(SCRIPTS))
import sounding

HOUR = datetime(2026, 11, 7, 18, tzinfo=timezone.utc)
GROUND_FT = 1000


def level(height, temperature, spread=10, cloud=0, wind=(270, 20)):
    return {
        "pressure_hpa": 1013 - height / 40,
        "height_ft": height,
        "temperature_c": temperature,
        "dewpoint_c": temperature - spread,
        "wind_from_true": wind[0],
        "wind_kt": wind[1],
        "cloud_percent": cloud,
    }


def answer(levels, surface_pressure=977):
    """An Open-Meteo answer with one hour and these {pressure: (feet, temperature, cloud)}."""
    hourly = {
        "time": [int(HOUR.timestamp())],
        "temperature_2m": [10],
        "dew_point_2m": [0],
        "surface_pressure": [surface_pressure],
        "wind_speed_10m": [5],
        "wind_direction_10m": [180],
    }
    for pressure, (height, temperature, cloud) in levels.items():
        values = (temperature, temperature - 1, height / sounding.FEET, 30, 270, cloud)
        for name, value in zip(sounding.LEVEL_VARIABLES, values):
            hourly[f"{name}_{pressure}hPa"] = [value]
    return {"latitude": 40.1, "longitude": -105.1, "hourly": hourly}


LEVELS = {
    1000: (400, 14, 0),
    975: (1100, 13, 0),
    900: (3200, 4, 0),
    850: (4800, 6, 60),
    700: (9900, -4, 101),
    500: (18300, -20, 0),
}


class LayerTests(unittest.TestCase):
    def cloud(self, *covers):
        profile = [level(0, 9, cloud=None)]
        profile += [
            level(1000 * n, 5, cloud=cover) for n, cover in enumerate(covers, 1)
        ]
        return sounding.layers_where(profile, lambda x: x["cloud_percent"] >= 50)

    def test_brackets_a_layer_with_the_drier_levels(self):
        (layer,) = self.cloud(0, 50, 90, 49)
        self.assertEqual(
            (layer["lowest_level_ft"], layer["highest_level_ft"]), (2000, 3000)
        )
        self.assertEqual(
            (layer["drier_below_ft"], layer["drier_above_ft"]), (1000, 4000)
        )
        self.assertEqual(layer["most_cloud_percent"], 90)

    def test_open_ends_have_no_bracket(self):
        first, last = self.cloud(80, 0, 80)
        self.assertIsNone(first["drier_below_ft"])
        self.assertIsNone(last["drier_above_ft"])

    def test_names_damp_layers_that_miss_the_cloud_threshold(self):
        profile = [level(0, 9), level(1000, 7), level(2000, 5, spread=1, cloud=49)]
        record = sounding.summarize(profile, 50)
        self.assertEqual(record["cloud_layers"], [])
        self.assertEqual(record["nearly_saturated_layers"][0]["lowest_level_ft"], 2000)


class TemperatureTests(unittest.TestCase):
    profile = (level(0, 2), level(1000, 8), level(2000, 4), level(3000, -4))

    def test_lists_every_crossing(self):
        found = sounding.crossings(self.profile, 5)
        self.assertEqual([x["above"] for x in found], ["warmer", "colder"])
        self.assertEqual([x["height_ft"] for x in found], [500, 1750])

    def test_says_when_nothing_crosses(self):
        for value, text in (
            (-9, "warmer at every level"),
            (9, "colder from the ground"),
        ):
            words = sounding.describe_crossings([], self.profile, value)
            self.assertIn(text, words)

    def test_finds_inversions_of_half_a_degree(self):
        (found,) = sounding.inversions(self.profile)
        self.assertEqual((found["bottom_ft"], found["top_ft"]), (0, 1000))
        self.assertEqual(found["warming_c"], 6)
        slight = [level(0, 2), level(1000, 2.4), level(2000, 0)]
        self.assertEqual(sounding.inversions(slight), [])

    def test_shear_is_the_change_of_the_wind_vector(self):
        winds = ((0, 9), (270, 20), (90, 20), (90, 90))
        heights = (0, 2000, 4000, 19000)
        profile = [level(h, 0, wind=w) for h, w in zip(heights, winds)]
        shear = sounding.strongest_shear(profile)
        self.assertAlmostEqual(shear["kt_per_1000_ft"], 20)


class CommandTests(unittest.TestCase):
    def run_main(self, *extra, raw=None, name="KLMO"):
        def download(endpoint, _):
            if endpoint == sounding.ELEVATION_ENDPOINT:
                return {"elevation": [GROUND_FT / sounding.FEET]}, {}
            return raw or answer(LEVELS), {}

        out, err = io.StringIO(), io.StringIO()
        argv = [f"--point={name},40.1,-105.1,{HOUR.isoformat()},8000", *extra]
        with (
            mock.patch.object(sounding, "download", download),
            mock.patch.object(sounding, "datetime", wraps=datetime) as clock,
            redirect_stdout(out),
            redirect_stderr(err),
        ):
            clock.now.return_value = HOUR
            code = sounding.main(argv)
        return code, out.getvalue(), err.getvalue()

    def test_drops_levels_in_or_near_the_ground_and_caps_cloud(self):
        record = json.loads(self.run_main("--json")[1])["results"][0]
        heights = [round(x["height_ft"]) for x in record["levels"]]
        self.assertEqual(heights, [1000, 3200, 4800, 9900, 18300])
        self.assertEqual(record["cloud_layers"][0]["most_cloud_percent"], 100)

    def test_table_names_layers_and_limits(self):
        code, out, _ = self.run_main()
        self.assertEqual(code, 0)
        self.assertIn("4,800 to 9,900 (drier at 3,200, drier at 18,300)", out)
        self.assertIn("no measure of certainty", out)

    def test_missing_model_data_is_an_error(self):
        code, _, err = self.run_main(raw=answer(LEVELS, surface_pressure=None))
        self.assertEqual(code, 1)
        self.assertIn("no data", err)

    def test_draws_valid_svg_and_keeps_names_inside_the_folder(self):
        with tempfile.TemporaryDirectory() as folder:
            self.run_main("--svg", folder, name="../<A&B>")
            (file,) = Path(folder).iterdir()
            text = "".join(ElementTree.parse(file).getroot().itertext())
        self.assertIn("../<A&B>", text)

    def test_model_range(self):
        place = {"time": HOUR + timedelta(days=3), "latitude": 1, "longitude": 1}
        with self.assertRaisesRegex(sounding.ForecastError, "only 2 days"):
            sounding.fetch("hrrr", place, 0, HOUR)


class DrawingTests(unittest.TestCase):
    def test_adiabats(self):
        self.assertAlmostEqual(sounding.dry_adiabat(20, 1000), 20)
        self.assertAlmostEqual(sounding.dry_adiabat(20, 500), -32.7, delta=0.2)
        self.assertEqual(sounding.moist_adiabat(20, [1000]), [20])
        # A saturated parcel cools more slowly than a dry one.
        self.assertGreater(sounding.moist_adiabat(20, [500])[0], -15)

    def test_barb_counts(self):
        full = sounding.barb(0, 0, 65, 270, False)
        self.assertEqual(full.count("Z"), 1)
        self.assertEqual(full.count("M") - 1, 3)  # shaft, one full barb, one half barb
        self.assertIn("circle", sounding.barb(0, 0, 2, 270, False))


if __name__ == "__main__":
    unittest.main()
