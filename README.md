# Airspace

A native Zig simulator for drone delivery networks. Watch a fleet cross London, change how orders are dispatched, and compare the results with the original [SpatialOS dissertation](https://github.com/paulbalaji/drone-sim) and [paper](https://doi.org/10.1145/3306309.3306339).

![Two university hubs dispatch drones around five restricted areas in central London. Live network totals run along the bottom.](docs/preview.png)

## Run locally

Tested on Apple Silicon with Zig 0.16.0 and raylib 6.2. The map and historical results work offline.

```sh
brew install raylib
python3 -m pip install --target .tools/v16 ziglang==0.16.0
export PATH="$PWD/.tools/v16/ziglang:$PATH"
zig build run -Doptimize=ReleaseFast -Draylib="$(brew --prefix raylib)"
```

With Zig 0.16.0 already on PATH, skip the Python and export steps. Headless commands only need Zig.

```sh
zig build test --summary all
zig build compare -Doptimize=ReleaseFast > results.csv
zig build bench -Doptimize=ReleaseFast
```

## Explore the network

The viewer opens 20 simulated minutes into the two-controller run. Press **R** to start at zero with the current settings. Policy changes affect future decisions and keep existing counters.

| Control | Action |
| --- | --- |
| Left drag, right drag, scroll | Pan, orbit, zoom |
| Hover over an aircraft | Inspect its route, payload, charge and altitude |
| Space, L, H | Pause, toggle routes, recenter |
| G or click a bottom chart | Open charts |
| Sidebar | Change scheduler, demand or scenario |
| Esc | Quit |

**Live** shows totals across the network. Click **All hubs** to cycle individual controllers. The client samples every ten simulated seconds and keeps the latest hour. Hover over a graph to inspect any sample.

![Live network load and profit](docs/live.png)

**Original logs** shows [359 minutes of the original small London experiments](docs/history.md). The client combines both controllers and weights averages by their denominators. The three historic runs used different order streams.

![Recorded SpatialOS profit and evicted potential for FCFS, SJF and LLV](docs/history.png)

**Simulate** runs six policies from zero against the same seeded orders. Toggle lines in the legend and switch between load, profit and timing. This comparison runs independently of the map controls.

![Simulated wait, delivery and flight times across six policies](docs/policies.png)

## What changes with the scheduler?

In the [sample Zig run](docs/comparison.csv), SJF completed the most orders. Rate earned the most profit but dropped 43 more orders than SJF. Mean times cover completed orders only, so read them alongside drops. Orders still queued or outbound at minute 359 remain open.

| Policy | Delivered | Dropped | Mean delivery (s) | Profit (GBP) |
| --- | ---: | ---: | ---: | ---: |
| FCFS | 1,689 | 216 | 597.59 | 4,185.12 |
| SJF | 1,785 | 124 | 260.51 | 4,609.41 |
| LLV | 1,762 | 145 | 475.38 | 4,637.00 |
| Split | 1,773 | 136 | 345.47 | 4,676.94 |
| Rate | 1,742 | 167 | 210.28 | 4,896.97 |
| HRRN | 1,702 | 207 | 586.80 | 4,207.93 |

Each row uses 1,959 requests, seed 42 and the same 30 aircraft. The CSV also includes triple demand and per-controller results. See [model assumptions and scheduler research](docs/model.md) for the differences from the dissertation.

## Stress test

Switch to **3,000 drones** for five depots, 128 mapped destinations, varying payloads and finite charging pads. Change the wind in the sidebar and watch the charging queue. The map starts 150 simulated seconds into this scenario.

![Three thousand drones in the five-hub scenario with charging queues and a Westminster exclusion zone](docs/stress.png)

The [headless benchmark](src/bench.zig) times 1,200 quarter-second ticks after 600 warm-up ticks. It uses FCFS, calm conditions and one expected request per aircraft per minute. These are medians of three local runs on an Apple M5 Pro with Zig 0.16.0 ReleaseFast. They include counting airborne drones each tick and exclude rendering, initialisation and CSV output.

| Fleet | Mean airborne (rounded down) | Wall time for 300 simulated seconds (ms) | Time per tick (µs) |
| ---: | ---: | ---: | ---: |
| 60 | 27 | 1.19 | 0.99 |
| 1,000 | 473 | 24.02 | 20.02 |
| 3,000 | 1,388 | 75.58 | 62.98 |
| 6,000 | 2,778 | 191.70 | 159.75 |

## Origins and licensing

The dissertation built on the [AATC group project](https://github.com/samuknet/aatc-visualiser) by Sam Wood, Jan Matas, Galina Peycheva, Andrea Janoscikova, David Cattle and Paul Balaji. Its flight paths and shaded exclusion volumes inspired this viewer.

Code is [MIT licensed](LICENSE). London geography © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), distributed under ODbL 1.0. See [data sources and regeneration](src/data/README.md). This is a research simulator. The zones and flight rules are fictional and unsuitable for navigation.
