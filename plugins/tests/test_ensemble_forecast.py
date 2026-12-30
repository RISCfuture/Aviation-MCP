import importlib.util
import io
import json
import unittest
from contextlib import redirect_stderr, redirect_stdout
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock
from zoneinfo import ZoneInfo

SCRIPT = (
    Path(__file__).parent.parent
    / "aviation-mcp/skills/ensemble-forecast/scripts/ensemble_forecast.py"
)
spec = importlib.util.spec_from_file_location("ensemble_forecast", SCRIPT)
ensemble = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ensemble)

START = datetime(2026, 11, 7, 12, tzinfo=timezone.utc)
VARIABLES = {variable for variable, _ in ensemble.FIGURES.values()}


def answer(runs, hours=3, **replaced):
    """An Open-Meteo answer in which every variable has the same runs."""
    hourly = {"time": [START.timestamp() + 3600 * hour for hour in range(hours + 1)]}
    for variable in VARIABLES:
        for number, run in enumerate(replaced.get(variable, runs)):
            suffix = f"_member{number:02}" if number else ""
            hourly[variable + suffix] = run
    return {
        "latitude": 40.25,
        "longitude": -105.25,
        "elevation": 1537,
        "hourly": hourly,
    }


class SummaryTests(unittest.TestCase):
    def summarize(self, raw, hours=3, thresholds=None):
        end = START + timedelta(hours=hours)
        return ensemble.summarize(raw["hourly"], START, end, thresholds or {})

    def test_reduces_each_run_before_comparing(self):
        # The peaks fall in different hours, so hourly percentiles would understate them.
        raw = answer([[0, 30, 0, 0], [0, 0, 30, 0], [0, 0, 0, 30]])
        gust = self.summarize(raw)["wind_gust_max_kt"]
        self.assertEqual((gust["p10"], gust["p50"], gust["members"]), (30, 30, 3))

    def test_first_instant_counts_only_for_instantaneous_values(self):
        figures = self.summarize(answer([[100, 1, 2, 3]]))
        middle = {name: figure["p50"] for name, figure in figures.items()}
        self.assertEqual(middle["wind_gust_max_kt"], 3)
        self.assertEqual(middle["precipitation_total_mm"], 6)
        self.assertEqual(middle["wind_speed_max_kt"], 100)
        self.assertEqual(middle["temperature_max_c"], 100)
        self.assertEqual(middle["cloud_cover_mean_percent"], 26.5)

    def test_half_hour_boundaries_take_every_hour_they_touch(self):
        raw = answer([[9, 1, 2, 4]])
        begin, end = START + timedelta(minutes=30), START + timedelta(minutes=150)
        figures = ensemble.summarize(raw["hourly"], begin, end, {})
        self.assertEqual(figures["precipitation_total_mm"]["p50"], 7)
        self.assertEqual(figures["wind_speed_max_kt"]["p50"], 2)
        self.assertEqual(figures["temperature_min_c"]["p50"], 1)

    def test_period_without_an_instant_leaves_those_figures_out(self):
        begin, end = START + timedelta(minutes=10), START + timedelta(minutes=40)
        figures = ensemble.summarize(answer([[0, 5, 0, 0]])["hourly"], begin, end, {})
        self.assertEqual(
            sorted(figures), ["precipitation_total_mm", "wind_gust_max_kt"]
        )

    def test_interpolates_percentiles(self):
        gust = self.summarize(answer([[0, n, n, n] for n in range(5)]))[
            "wind_gust_max_kt"
        ]
        self.assertEqual((gust["p10"], gust["p50"], gust["p90"]), (0.4, 2, 3.6))

    def test_share_counts_runs_that_equal_the_threshold(self):
        raw = answer([[0, n, n, n] for n in (24, 25, 26, 10)])
        gust = self.summarize(raw, thresholds={"wind_gust_max_kt": 25})
        self.assertEqual(gust["wind_gust_max_kt"]["share_at_or_above_threshold"], 0.5)
        self.assertEqual(gust["wind_gust_max_kt"]["runs_at_or_above_threshold"], 2)

    def test_leaves_out_runs_with_a_missing_hour(self):
        raw = answer([[0, 1, 1, 1], [0, 9, None, 9]])
        self.assertEqual(self.summarize(raw)["wind_gust_max_kt"]["members"], 1)

    def test_gives_no_figure_past_the_end_of_the_answer(self):
        self.assertEqual(self.summarize(answer([[0, 1, 1, 1]]), hours=6), {})

    def test_wind_speed_and_gust_columns_stay_apart(self):
        raw = answer([[0, 1, 1, 1]], wind_gusts_10m=[[0, 9, 9, 9]])
        figures = self.summarize(raw)
        self.assertEqual(figures["wind_speed_max_kt"]["maximum"], 1)
        self.assertEqual(figures["wind_gust_max_kt"]["maximum"], 9)


class ForecastTests(unittest.TestCase):
    def test_warns_about_missing_periods_and_runs(self):
        periods = [
            (START, START + timedelta(hours=3)),
            (START + timedelta(hours=3), START + timedelta(hours=6)),
        ]
        record = ensemble.forecast("gefs", answer([[0, 1, 1, 1]]), periods, {})
        self.assertEqual(len(record["warnings"]), 2)

    def test_reports_the_cell_open_meteo_used(self):
        record = ensemble.forecast("gefs", answer([[0]], hours=0), [], {})
        self.assertEqual(
            record["model_cell"], {"latitude": 40.25, "longitude": -105.25}
        )


class PeriodTests(unittest.TestCase):
    denver = ZoneInfo("America/Denver")

    def local_hours(self, start, days, step):
        periods = ensemble.split(start, start + timedelta(days=days), step, self.denver)
        for before, after in zip(periods, periods[1:]):
            self.assertEqual(before[1], after[0])
        return [period[0].astimezone(self.denver).hour for period in periods]

    def test_splits_at_local_clock_times(self):
        start = datetime(2026, 11, 7, 16, tzinfo=timezone.utc)  # 09:00 in Denver
        self.assertEqual(self.local_hours(start, 1, 6), [9, 12, 18, 0, 6])

    def test_keeps_local_midnight_across_daylight_saving(self):
        start = datetime(2026, 10, 31, 6, tzinfo=timezone.utc)  # midnight in Denver
        periods = ensemble.split(start, start + timedelta(days=3), 24, self.denver)
        lengths = [(end - begin).total_seconds() / 3600 for begin, end in periods]
        self.assertEqual(lengths, [24, 25, 23])

    def test_daily_hours_follow_the_local_clock(self):
        start = datetime(2026, 10, 31, 16, tzinfo=timezone.utc)  # 10:00 in Denver
        end = start + timedelta(days=2)  # 09:00 in Denver, after the clocks change
        periods = ensemble.daily(start, end, (8, 17), self.denver)
        local = [
            tuple(time.astimezone(self.denver).hour for time in period)
            for period in periods
        ]
        self.assertEqual(local, [(10, 17), (8, 17), (8, 9)])

    def test_daily_hours_may_end_at_midnight(self):
        start = datetime(2026, 11, 7, 7, tzinfo=timezone.utc)  # midnight in Denver
        end = start + timedelta(days=1)
        self.assertEqual(
            ensemble.daily(start, end, (0, 24), self.denver), [(start, end)]
        )

    def test_half_hour_zones_fill_every_period(self):
        raw = answer([[1] * 121], hours=120)
        for name in ("Asia/Kolkata", "Australia/Adelaide", "America/St_Johns"):
            zone = ZoneInfo(name)
            for hour in range(24):
                for minute in (0, 30):
                    begin = START + timedelta(hours=hour, minutes=minute)
                    options = mock.Mock(
                        start=begin, until=begin + timedelta(days=2), zone=zone
                    )
                    start, end = ensemble.window(options, START)
                    for periods in (
                        ensemble.split(start, end, 6, zone),
                        ensemble.daily(start, end, (8, 17), zone),
                    ):
                        record = ensemble.forecast("gefs", raw, periods, {})
                        for period in record["periods"]:
                            self.assertEqual(len(period["figures"]), 6, (name, begin))

    def test_zero_keeps_one_period(self):
        self.assertEqual(self.local_hours(START, 2, 0), [5])


class CommandTests(unittest.TestCase):
    def run_main(self, *argv, response=None, error=None):
        out, err = io.StringIO(), io.StringIO()
        fetch = mock.Mock(return_value=response, side_effect=error)
        with (
            mock.patch.object(ensemble, "fetch", fetch),
            redirect_stdout(out),
            redirect_stderr(err),
        ):
            code = ensemble.main(argv)
        return code, out.getvalue(), err.getvalue()

    def test_one_failed_model_keeps_the_other(self):
        def fetch(model, *_):
            if model == "ecmwf":
                raise ensemble.ForecastError("Open-Meteo answered 429.")
            return answer([[0, 1, 1, 1]])

        code, out, err = self.run_main(
            "40", "-105", "--models", "gefs,ecmwf", error=fetch
        )
        self.assertEqual(code, 1)
        self.assertIn("NOAA GEFS", out)
        self.assertIn("ecmwf: Open-Meteo answered 429.", err)

    def test_json_is_valid(self):
        _, out, _ = self.run_main("40", "-105", "--json", response=answer([[0]], 0))
        self.assertEqual(json.loads(out)["results"][0]["model"], "gefs")

    def test_rejects_times_without_an_offset(self):
        with self.assertRaises(SystemExit), redirect_stderr(io.StringIO()):
            ensemble.arguments(["40", "-105", "--from", "2026-11-07T08:00:00"])

    def test_utc_needs_no_time_zone_database(self):
        missing = mock.Mock(side_effect=ensemble.ZoneInfoNotFoundError)
        with (
            mock.patch.object(ensemble, "ZoneInfo", missing),
            mock.patch.object(ensemble, "available_timezones", return_value=set()),
        ):
            self.assertIs(ensemble.arguments(["40", "-105"]).zone, timezone.utc)
            self.assertIs(ensemble.time_zone("UTC"), timezone.utc)
            with self.assertRaisesRegex(ensemble.argparse.ArgumentTypeError, "tzdata"):
                ensemble.time_zone("America/Denver")

    def test_fetches_the_day_that_holds_the_last_hour(self):
        end = datetime(2026, 11, 8, 23, 30, tzinfo=timezone.utc)
        with mock.patch.object(ensemble, "download", return_value=({}, {})) as download:
            ensemble.fetch("gefs", 40, -105, START, end)
        self.assertEqual(download.call_args[0][1]["end_date"], "2026-11-09")

    def test_window_limits(self):
        def window(*argv):
            return ensemble.window(ensemble.arguments(["40", "-105", *argv]), START)

        self.assertEqual(window(), (START, START + timedelta(days=5)))
        for argv in (
            ["--until", "2026-11-23T12:00:00Z"],
            ["--until", "2026-11-07T11:00:00Z"],
            ["--from", "2026-11-01T12:00:00Z"],
        ):
            with self.assertRaises(ensemble.ForecastError):
                window(*argv)


if __name__ == "__main__":
    unittest.main()
