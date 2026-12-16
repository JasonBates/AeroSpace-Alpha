# Measuring AeroSpace Alpha

Run from the repository root on macOS with the project's build tools and `uv`.
Use Xcode's developer directory if the Command Line Tools are selected.
Both commands print JSON and run once. Save reports outside the checkout.

## Compare two revisions without switching the running app

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  uv run python -B script/benchmarks/compare.py --baseline v1.3 --candidate HEAD > ../comparison.json
```

Use trusted local commits. The script builds each revision's sources in a temporary
directory and runs its Swift test code. The first build can take several minutes.
Uncommitted application changes are excluded. Both builds receive the same
[benchmark](WorkflowBenchmark.swift) from this checkout. The report identifies
the commits, benchmark hash, OS, architecture and Swift version.

Seven simulated windows share two displays and a scratch workspace.

- `scratch_round_trip` visits the player, checks planning, revisits the player,
  then returns to work. The test checks focus at each stop.
- `resize_round_trip` widens the editor by 100 points and shrinks it again.

Both must restore the starting layout. Timings include command parsing, simulated
layout and checks within the sequence. They exclude CLI startup, real Accessibility
calls and display updates. Use a native trial to check perceived latency.

After one unmeasured test run per build, each run discards five warm-up pairs and times 60 pairs. Four rounds alternate
which build goes first, giving 240 timings per workflow per revision.
`--rounds` takes a positive even number. `--jobs` limits build parallelism.
Negative median change means less time. Check the individual round medians
for consistency and repeat surprising results on a quiet machine. The 95th
percentile (p95) is the first value at or above 95% of sorted observations.

## Sample the installed build

```sh
uv run python -B script/benchmarks/snapshot.py --seconds 10 --samples 30 > ../snapshot.json
```

Keep the workload stable. The script measures CPU time as a percentage of
one core, then samples resident memory. It discards one warm-up query before
timing repeated `aerospace list-windows --all --count` calls, including process
launch and communication with the server. It rejects changes it observes in
the server process, version, display count or window count.

Compare samples on the same machine with similar activity and uptime. A single
reading cannot establish a memory leak or a speed improvement. The report
includes counts and build details and omits app names, titles and window IDs.

## Refresh counters in Alpha 1.5

Use `aerospace debug-windows --health` for one local JSON reading, or add
`--health` to `snapshot.py` to include the totals at the start of a sample.
The option leaves window recording alone. The sampler checks for support
before requesting counters. Without the option it also works on older builds.

Compare readings during the same server run. Totals start over when the app
restarts. Compare cancelled and completed full refreshes, and separate retry
requests for app lists, windows and native tabs. One stalled app can request
many retries. A single timer can batch several requests or become unnecessary
if an ordinary refresh succeeds first. These are aggregate counts, with no
per-app breakdown or automatic upload.

Run the reporting tests with `uv run python -B -m unittest discover -s script/benchmarks`.

## Compare the focused-window border renderers

Run `script/benchmarks/border.sh` on a Mac with a logged-in desktop and
local Git history through Alpha commit `c81759e7`. The script compiles the
original SwiftUI panel from that commit alongside the current checkout’s
Core Animation panel. Both run in one optimized process. Its windows are
transparent and ignore clicks. No running window manager is needed.

The benchmark samples each panel’s own backing store on the first screen.
It checks stroke widths, transparent centres, opacity and inset, and reports
the summed absolute alpha difference in one corner in fully opaque pixels.
Run on both standard and Retina screens to compare display scales.

Each timing includes the panel update, pending layout and display work, and
a Core Animation flush. The new panel also pays for the display lookup for
a constant width. Six rounds alternate order and discard 20 warm-ups before
130 measurements per renderer. The switch case alternates window positions,
sizes and corner radii. The benchmark excludes reading other windows,
per-monitor configuration matching and waiting for pixels to reach the
display. These are panel update costs, not end-to-end focus latency.
