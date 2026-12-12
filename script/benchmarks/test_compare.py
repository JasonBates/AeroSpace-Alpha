import contextlib
import io
import unittest
from unittest.mock import patch

import compare


def output(ns):
    return "Test Suite\n" + "".join(
        f"AERO_BENCH {name} {ns}\n" * compare.SAMPLES for name in compare.METRICS
    )


class ComparisonTests(unittest.TestCase):
    def test_rejects_incomplete_duplicate_or_invalid_runs(self):
        complete = output(1234)
        for bad in (complete.rsplit("\n", 2)[0], complete + complete,
                    output(0), output(-1), output("nan"), complete.replace("resize", "other")):
            with self.subTest(last_line=bad.splitlines()[-1]), self.assertRaises(ValueError):
                compare.samples(bad)

    def test_summary_in_milliseconds(self):
        result = compare.stats([i * 1_000_000 for i in range(20, 0, -1)])
        self.assertEqual(result, {"samples": 20, "median_ms": 10.5, "p95_ms": 19, "max_ms": 20})

    def test_alternating_order_and_unrounded_comparison(self):
        order = []

        def swift(path, command, *args):
            if command == "--version":
                return "Swift"
            if command == "test":
                if "--skip-build" in args:
                    order.append(path.name)
                return output(120 if path.name == "baseline" else 90)

        with patch("compare.git", return_value="abc"), patch("compare.prepare"), \
                patch("compare.swift", side_effect=swift), contextlib.redirect_stderr(io.StringIO()):
            result = compare.compare({"baseline": "v1.3", "candidate": "HEAD"}, 2, 1)
        self.assertEqual(order, ["baseline", "candidate", "candidate", "baseline"])
        for metric in result["metrics"].values():
            self.assertEqual(metric["median_change_percent"], -25)
            self.assertEqual(metric["candidate"]["samples"], 120)
