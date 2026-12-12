"""Run with uv run python -B -m unittest discover -s script/benchmarks -p test_snapshot.py."""

import argparse
import json
import subprocess
import unittest
from unittest.mock import patch

import snapshot


VERSION = (
    "aerospace CLI client version: 1.4 abcdef0123456789\n"
    "AeroSpace.app server version: 1.4 abcdef0123456789"
)


class SnapshotTests(unittest.TestCase):
    def test_ps_times(self):
        self.assertEqual(snapshot.seconds("01:02.25"), 62.25)
        self.assertEqual(snapshot.seconds("02:03:04"), 7384)
        self.assertEqual(snapshot.seconds("2-03:04:05"), 183845)

    def test_mismatched_hash_even_if_same_short_revision(self):
        with patch("snapshot.run", return_value=VERSION[:-1] + "0"):
            with self.assertRaisesRegex(SystemExit, "matching"):
                snapshot.versions()

    def test_invalid_sample_count(self):
        with self.assertRaises(argparse.ArgumentTypeError):
            snapshot.positive_int("0")

    def test_health_rejects_legacy_build_before_requesting_counters(self):
        with patch("snapshot.run", return_value="debug-windows [--window-id]") as query:
            with self.assertRaisesRegex(SystemExit, "lacks"):
                snapshot.health_totals()
            query.assert_called_once_with("aerospace", "debug-windows", "--help")

    def test_health_accepts_only_the_expected_aggregate_counts(self):
        expected = dict.fromkeys(snapshot.HEALTH_KEYS, 2)
        with patch("snapshot.run", side_effect=["[--health]", json.dumps(expected)]):
            self.assertEqual(snapshot.health_totals(), expected)
        for invalid in ({}, {**expected, "title": "private"}, {**expected, "retryBatches": -1},
                        {**expected, "retryBatches": True}):
            with patch("snapshot.run", side_effect=["--health", json.dumps(invalid)]):
                with self.assertRaisesRegex(SystemExit, "Discarding"):
                    snapshot.health_totals()

    def test_timeout(self):
        with patch("snapshot.subprocess.check_output", side_effect=subprocess.TimeoutExpired("ps", 5)):
            with self.assertRaisesRegex(SystemExit, "timed out"):
                snapshot.run("ps")

    def sample(self, pid="123", displays="2", count="7"):
        # One cold call at 500 ms followed by 20 timed calls ranging from 1 to 20 ms.
        ticks = [t for ms in [500, *range(1, 21)] for t in (0, ms * 1_000_000)]
        outputs = [
            "123", VERSION, "2", "7", "00:10.00", "00:10.25 102400 45:00",
            "7", count, *(["7"] * 19), pid, VERSION, displays, "27.0",
        ]
        with patch("snapshot.run", side_effect=outputs), patch("snapshot.time.sleep"), \
                patch("snapshot.time.monotonic", side_effect=[0, 10]), \
                patch("snapshot.time.monotonic_ns", side_effect=ticks):
            return snapshot.snapshot(10, 20)

    def test_measurement_skips_warmup_and_uses_nearest_rank_p95(self):
        result = self.sample()
        self.assertEqual(result["cli_median_ms"], 10.5)
        self.assertEqual(result["cli_p95_ms"], 19)
        self.assertEqual(result["cli_max_ms"], 20)
        self.assertEqual(result["resident_MiB"], 100)
        self.assertEqual(result["cpu_percent_one_core"], 2.5)
        self.assertEqual(result["revision"], "abcdef01")

    def test_discards_changes_during_sample(self):
        for change in ({"pid": "456"}, {"displays": "3"}, {"count": "9"}):
            with self.subTest(change=change), self.assertRaisesRegex(SystemExit, "changed"):
                self.sample(**change)
