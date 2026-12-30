import io
import json
import sys
import unittest
from contextlib import redirect_stderr, redirect_stdout
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

SCRIPTS = Path(__file__).parent.parent / "aviation-mcp/skills/ensemble-forecast/scripts"
sys.path.insert(0, str(SCRIPTS))
import cloud_levels as clouds

FT = 1 / clouds.FEET
HOUR = datetime(2026, 11, 7, 18, tzinfo=timezone.utc)
PLACE = {"name": "KRTN", "terrain_ft": 8000}
HEIGHTS = {700: 10000, 600: 14000, 500: 18500}


def run(covers, surface=10, temperatures=(4, -4, -20), heights=None):
    heights = heights or HEIGHTS
    values = {"temperature_2m": surface, "freezing_level_height": 12000 * FT}
    for level, cover, temperature in zip(HEIGHTS, covers, temperatures):
        values[f"cloud_cover_{level}hPa"] = cover
        values[f"temperature_{level}hPa"] = temperature
        values[f"geopotential_height_{level}hPa"] = heights[level] * FT
        values[f"wind_speed_{level}hPa"] = 30
    return values


def summarize(runs, terrain=8000, cloud=50, clearance=3000, ground=6000):
    place = {**PLACE, "terrain_ft": terrain}
    return clouds.summarize(runs, list(HEIGHTS), ground * FT, place, cloud, clearance)


def answer(runs):
    """An Open-Meteo answer holding the runs at one hour."""
    hourly = {"time": [int(HOUR.timestamp())]}
    for number, values in enumerate(runs):
        for name, value in values.items():
            hourly[name + (f"_member{number:02}" if number else "")] = [value]
    return {"hourly": hourly}


class LevelTests(unittest.TestCase):
    def test_counts_runs_at_or_above_the_threshold(self):
        record = summarize([run((50, 0, 0)), run((49, 100, 0)), run((90, 60, 0))])
        self.assertEqual([x["runs_with_cloud"] for x in record["levels"]], [2, 2, 0])

    def test_reports_height_from_each_run(self):
        runs = [run((0, 0, 0), heights={**HEIGHTS, 700: h}) for h in (9800, 10000)]
        self.assertEqual(summarize(runs)["levels"][0]["height_ft"]["p50"], 9900)

    def test_leaves_out_levels_under_the_ground(self):
        record = summarize([run((100, 0, 0))], ground=10500)
        self.assertEqual([x["level_hpa"] for x in record["levels"]], [600, 500])

    def test_flags_cloud_too_low_over_terrain_by_each_runs_height(self):
        runs = [run((100, 100, 0), heights={**HEIGHTS, 700: h}) for h in (10900, 11000)]
        low = [x["runs_with_cloud_below_limit"] for x in summarize(runs)["levels"]]
        self.assertEqual(low, [1, 0, 0])

    def test_gives_no_flag_without_terrain(self):
        level = summarize([run((100, 0, 0))], terrain=None)["levels"][0]
        self.assertNotIn("runs_with_cloud_below_limit", level)

    def test_freezing_level_never_lies_under_the_ground(self):
        record = summarize([{**run((0, 0, 0)), "freezing_level_height": -2240}])
        self.assertEqual(record["freezing_level_ft"]["p50"], record["ground_ft"])

    def test_missing_level_is_a_warning_not_clear_sky(self):
        record = summarize([run((None, None, None))])
        self.assertEqual(record["levels"], [])
        self.assertIn("not clear sky", clouds.warnings_for(record, 1)[0])

    def test_warns_when_a_run_is_missing(self):
        record = summarize([run((0, 0, 0)), run((0, None, 0))])
        self.assertIn("fewer than 2 runs", clouds.warnings_for(record, 2)[0])

    def test_skips_quota_for_levels_surely_underground(self):
        self.assertEqual(clouds.useful_levels(6350 * FT), [700, 600, 500])
        self.assertEqual(clouds.useful_levels(5050 * FT), [850, 700, 600, 500])
        self.assertEqual(clouds.useful_levels(0), list(clouds.LEVELS))


class IsothermTests(unittest.TestCase):
    def test_interpolates_between_levels(self):
        profile = [(2000, 12), (3000, 4), (4000, -4)]
        self.assertEqual(clouds.isotherm(profile, 0), (3500, False))
        self.assertEqual(clouds.isotherm(profile, 5), (2875, False))

    def test_takes_the_highest_crossing_and_reports_colder_air_below(self):
        inversion = [(1000, 0), (2000, 8), (3000, 2)]
        self.assertEqual(clouds.isotherm(inversion, 5), (2500, True))

    def test_colder_from_the_ground_up(self):
        self.assertEqual(clouds.isotherm([(1000, 3), (2000, -3)], 5), (1000, False))

    def test_warm_at_the_top_has_no_height(self):
        self.assertEqual(clouds.isotherm([(1000, 9), (2000, 6)], 5), (None, False))

    def test_summary_counts_each_kind_of_run(self):
        runs = [
            run((0, 0, 0)),
            run((0, 0, 0), surface=2),
            run((0, 0, 0), surface=2, temperatures=(8, -4, -20)),
        ]
        five = summarize(runs)["isotherms_c"]["5"]
        self.assertEqual(five["runs_colder_from_the_ground_up"], 1)
        self.assertEqual(five["runs_with_colder_air_below"], 1)

    def test_ignores_temperatures_under_the_ground(self):
        # 700 hPa lies under this ground, and its warmth must not count.
        found = summarize(
            [run((0, 0, 0), surface=1, temperatures=(20, -4, -20))], ground=10500
        )["isotherms_c"]["5"]
        self.assertEqual(found["runs_colder_from_the_ground_up"], 1)


class PointTests(unittest.TestCase):
    def test_reads_a_point(self):
        place = clouds.point("KRTN,36.74,-104.50,2027-01-01T11:40-07:00,8014")
        self.assertEqual(place["time"].isoformat(), "2027-01-01T12:00:00-07:00")
        self.assertEqual(place["terrain_ft"], 8014)

    def test_rejects_bad_points(self):
        for text in (
            "KRTN,36.74,-104.50",
            "KRTN,96.74,-104.50,2027-01-01T11:00-07:00",
            "KRTN,36.74,-104.50,2027-01-01T11:00",
            "KRTN,north,-104.50,2027-01-01T11:00-07:00",
        ):
            with self.assertRaises(clouds.argparse.ArgumentTypeError):
                clouds.point(text)

    def test_rejects_times_out_of_range(self):
        for days in (-1, 16):
            with self.assertRaises(clouds.ForecastError):
                place = {"name": "X", "time": HOUR + timedelta(days=days)}
                clouds.check_times([place], HOUR)


class PacerTests(unittest.TestCase):
    def test_waits_for_the_next_minute_when_quota_is_short(self):
        sleep = mock.Mock()
        pacer = clouds.Pacer(sleep, lambda: 1000)
        headers = {"X-RateLimit-Remaining": "50", "X-RateLimit-Reset": "1020"}
        with (
            mock.patch.object(clouds, "download", return_value=({}, headers)),
            redirect_stderr(io.StringIO()),
        ):
            pacer.fetch({}, 60)
            sleep.assert_not_called()
            pacer.fetch({}, 60)
        sleep.assert_called_once_with(21)

    def test_retries_a_minute_limit_once_and_nothing_else(self):
        for reason, calls in (("Minutely limit exceeded", 2), ("Daily limit", 1)):
            download = mock.Mock(side_effect=clouds.ForecastError(reason))
            with (
                mock.patch.object(clouds, "download", download),
                redirect_stderr(io.StringIO()),
                self.assertRaises(clouds.ForecastError),
            ):
                clouds.Pacer(mock.Mock()).fetch({}, 60)
            self.assertEqual(download.call_count, calls)


class CommandTests(unittest.TestCase):
    def run_main(self, *extra, fail=()):
        def download(endpoint, parameters):
            if endpoint == clouds.ELEVATION_ENDPOINT:
                return {"elevation": [6350 * FT] * 2}, {}
            if parameters["models"] in fail:
                raise clouds.ForecastError("Open-Meteo answered 500.")
            return answer([run((100, 0, 0)), run((0, 0, 0))]), {}

        out, err = io.StringIO(), io.StringIO()
        points = [
            f"--point={name},36.7,-104.5,{HOUR.isoformat()},8014" for name in "AB"
        ]
        with (
            mock.patch.object(clouds, "download", download),
            mock.patch.object(clouds, "check_times"),
            redirect_stdout(out),
            redirect_stderr(err),
        ):
            code = clouds.main([*points, *extra])
        return code, out.getvalue(), err.getvalue()

    def test_puts_the_route_in_one_table_for_each_model(self):
        code, out, _ = self.run_main()
        self.assertEqual((code, out.count("| Point | Level |")), (0, 2))
        self.assertIn("**1** below 11,014 ft", out)
        self.assertIn("proxy", out)

    def test_one_failed_model_keeps_the_other(self):
        code, out, err = self.run_main(fail=("gfs05",))
        self.assertEqual(code, 1)
        self.assertIn("ECMWF", out)
        self.assertIn("gefs A: Open-Meteo answered 500.", err)

    def test_json_keeps_models_apart(self):
        results = json.loads(self.run_main("--json")[1])["results"]
        self.assertEqual([x["model"] for x in results], ["gefs", "ecmwf"])


if __name__ == "__main__":
    unittest.main()
