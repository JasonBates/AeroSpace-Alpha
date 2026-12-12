"""Time the same simulated window workflows on two trusted local Git revisions."""

import argparse
import hashlib
import json
import math
from pathlib import Path
import platform
import statistics
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
HARNESS = HERE / "WorkflowBenchmark.swift"
METRICS = ("scratch_round_trip", "resize_round_trip")
SAMPLES = 60


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def prepare(directory, revision, harness):
    directory.mkdir()
    with tempfile.TemporaryFile() as archive:
        subprocess.run(["git", "archive", revision], cwd=ROOT, stdout=archive, check=True)
        archive.seek(0)
        subprocess.run(["tar", "-xf", "-"], cwd=directory, stdin=archive, check=True)
    # Alpha 1.3 searches upward for this marker before loading its default config.
    (directory / ".git").mkdir()
    (directory / "Sources/AppBundleTests/WorkflowBenchmark.swift").write_bytes(harness)


def swift(directory, *args):
    # Use the revision's own toolchain and build settings.
    return subprocess.run(
        ["bash", "-c", 'source ./script/setup.sh; swift "$@"', "benchmark", *args],
        cwd=directory, check=True, text=True, stdout=subprocess.PIPE, timeout=1800,
    ).stdout


def samples(output):
    result = {metric: [] for metric in METRICS}
    for line in output.splitlines():
        if not line.startswith("AERO_BENCH "):
            continue
        _, name, value = line.split()
        if name not in result or not value.isdigit() or int(value) <= 0:
            raise ValueError(f"Invalid measurement: {line}")
        result[name].append(int(value))
    for metric, values in result.items():
        if len(values) != SAMPLES:
            raise ValueError(f"Expected {SAMPLES} values for {metric}, got {len(values)}")
    return result


def stats(values):
    ordered = sorted(values)
    return {
        "samples": len(ordered),
        "median_ms": round(statistics.median(ordered) / 1e6, 4),
        "p95_ms": round(ordered[math.ceil(0.95 * len(ordered)) - 1] / 1e6, 4),
        "max_ms": round(ordered[-1] / 1e6, 4),
    }


def compare(refs, rounds, jobs):
    revisions = {k: git("rev-parse", "--verify", "--end-of-options", v + "^{commit}") for k, v in refs.items()}
    harness = HARNESS.read_bytes()
    results = {k: {name: [] for name in METRICS} for k in refs}
    with tempfile.TemporaryDirectory(prefix="aerospace-bench-") as tmp:
        paths = {k: Path(tmp) / k for k in refs}
        versions = {}
        for key, path in paths.items():
            print(f"Building {key} {revisions[key][:8]}", file=sys.stderr)
            prepare(path, revisions[key], harness)
            versions[key] = swift(path, "--version").strip().splitlines()[0]
            # SwiftPM's release build alone can omit testable modules. Build through
            # swift test, also verifying the output before starting measured rounds.
            samples(swift(path, "test", "-c", "release", "--jobs", str(jobs), "--filter", "WorkflowBenchmark"))
        if len(set(versions.values())) != 1:
            raise ValueError(f"Different Swift toolchains: {versions}")
        for i in range(rounds):
            order = list(paths) if i % 2 == 0 else list(reversed(paths))
            for key in order:
                print(f"Round {i + 1}/{rounds} {key}", file=sys.stderr)
                output = swift(paths[key], "test", "--skip-build", "-c", "release", "--filter", "WorkflowBenchmark")
                for metric, values in samples(output).items():
                    results[key][metric].append(values)
    summary = {}
    for metric in METRICS:
        summary[metric] = {}
        medians = {}
        for key in refs:
            runs = results[key][metric]
            values = [n for run in runs for n in run]
            medians[key] = statistics.median(values)
            summary[metric][key] = stats(values)
            summary[metric][key]["round_medians_ms"] = [stats(run)["median_ms"] for run in runs]
        old, new = medians["baseline"], medians["candidate"]
        summary[metric]["median_change_percent"] = round(100 * (new / old - 1), 1)
    return {
        "revisions": revisions, "harness_sha256": hashlib.sha256(harness).hexdigest(),
        "macos": platform.mac_ver()[0], "architecture": platform.machine(),
        "swift": versions["baseline"], "configuration": "release", "rounds": rounds,
        "metrics": summary,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", default="v1.3")
    parser.add_argument("--candidate", default="HEAD")
    parser.add_argument("--rounds", type=int, default=4, help="even count to balance run order")
    parser.add_argument("--jobs", type=int, default=5, help="parallel build jobs")
    args = parser.parse_args()
    if args.rounds < 2 or args.rounds % 2 or args.jobs < 1:
        parser.error("Use a positive even number of rounds and at least one build job.")
    try:
        result = compare({"baseline": args.baseline, "candidate": args.candidate}, args.rounds, args.jobs)
    except subprocess.CalledProcessError as exc:
        if exc.stdout:
            print(exc.stdout[-4000:], file=sys.stderr)
        raise SystemExit(f"{exc.cmd[0]} failed with status {exc.returncode}") from None
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        raise SystemExit(str(exc)) from None
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
