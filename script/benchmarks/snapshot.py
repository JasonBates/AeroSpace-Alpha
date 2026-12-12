"""Print a local sample of the running AeroSpace server and CLI as JSON.

Keep the display and window counts stable. The CLI timings include launch,
IPC and a read-only count query. They do not measure visible layout latency.
"""

import argparse
import datetime as dt
import json
import math
import platform
import re
import statistics
import subprocess
import time


def run(*args):
    try:
        return subprocess.check_output(
            args, text=True, stderr=subprocess.DEVNULL, timeout=5
        ).strip()
    except FileNotFoundError:
        raise SystemExit(f"Cannot find {args[0]} on PATH.") from None
    except subprocess.TimeoutExpired:
        raise SystemExit(f"{args[0]} timed out after five seconds.") from None
    except subprocess.CalledProcessError:
        raise SystemExit(f"{args[0]} failed. Check that AeroSpace is running.") from None


def seconds(value):
    """macOS ps reports [[days-]hours:]minutes:seconds[.hundredths]."""
    days, _, clock = value.rpartition("-")
    total = 0.0
    for unit in clock.split(":"):
        total = total * 60 + float(unit)
    return total + 86400 * int(days or 0)


def versions():
    ids = re.findall(r"version: (\S+) ([0-9a-f]{8,40})$", run("aerospace", "--version"), re.M)
    if len(ids) != 2 or ids[0] != ids[1]:
        raise SystemExit("Expected matching release versions and revisions for the CLI and server.")
    return ids[0]


def process():
    pid = run("pgrep", "-x", "AeroSpace")
    if not pid.isdigit():
        raise SystemExit("Expected exactly one running AeroSpace server.")
    return pid


def environment():
    return process(), versions(), int(run("aerospace", "list-monitors", "--count"))


def window_count():
    return int(run("aerospace", "list-windows", "--all", "--count"))


HEALTH_KEYS = {
    "completedRefreshes", "cancelledRefreshes", "appRetryRequests",
    "windowRetryRequests", "nativeTabRetryRequests", "retryBatches",
}


def health_totals():
    # Never invoke interactive recording on builds that lack the aggregate-only flag.
    if "--health" not in run("aerospace", "debug-windows", "--help"):
        raise SystemExit("This build lacks debug-windows --health. Omit --health or use Alpha 1.5.")
    value = json.loads(run("aerospace", "debug-windows", "--health"))
    if (not isinstance(value, dict) or value.keys() != HEALTH_KEYS
            or any(type(n) is not int or n < 0 for n in value.values())):
        raise SystemExit("Unexpected health counters. Discarding this sample.")
    return value


def snapshot(duration, samples, health=False):
    pid, build, displays = environment()
    windows = window_count()
    totals = health_totals() if health else None
    # Measure server CPU before the repeated CLI calls can affect the sample.
    start_cpu = seconds(run("ps", "-p", pid, "-o", "time="))
    start = time.monotonic()
    time.sleep(duration)
    end_cpu, rss, elapsed = run("ps", "-p", pid, "-o", "time=,rss=,etime=").split()
    period = time.monotonic() - start

    timings = []
    for i in range(samples + 1):
        if i:
            time.sleep(0.15)
        then = time.monotonic_ns()
        count = window_count()
        ms = (time.monotonic_ns() - then) / 1e6
        if count != windows:
            raise SystemExit("Window count changed. Repeat with a stable workload.")
        if i:  # Exclude the warm-up.
            timings.append(ms)

    if environment() != (pid, build, displays):
        raise SystemExit("Server, revision or display count changed. Repeat the sample.")
    version, revision = build
    report = dict(
        sampled=dt.datetime.now().astimezone().isoformat(timespec="seconds"),
        version=version, revision=revision[:8],
        macos=run("sw_vers", "-productVersion"), architecture=platform.machine(),
        displays=displays, windows_min=windows, windows_max=windows,
        uptime_seconds=int(seconds(elapsed)),
        cpu_sample_seconds=round(period, 2),
        cpu_percent_one_core=round(100 * (seconds(end_cpu) - start_cpu) / period, 2),
        resident_MiB=round(int(rss) / 1024, 1),
        cli_round_trips=samples,
        cli_median_ms=round(statistics.median(timings), 1),
        cli_p95_ms=round(sorted(timings)[math.ceil(samples * 0.95) - 1], 1),
        cli_max_ms=round(max(timings), 1),
    )
    if totals is not None:
        report["refresh_totals_at_start"] = totals
    return report


def positive_int(value):
    number = int(value)
    if number < 1:
        raise argparse.ArgumentTypeError("expected a positive integer")
    return number


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seconds", type=positive_int, default=10, help="CPU sample duration (default 10)")
    parser.add_argument("--samples", type=positive_int, default=30, help="timed CLI calls (default 30)")
    parser.add_argument("--health", action="store_true", help="include cumulative server refresh counters")
    args = parser.parse_args()
    try:
        print(json.dumps(snapshot(args.seconds, args.samples, args.health), indent=2))
    except ValueError:
        parser.error("Unexpected process or CLI output. Check your AeroSpace installation.")


if __name__ == "__main__":
    main()
