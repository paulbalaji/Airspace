# Airspace

Simulate drone deliveries across ten cities in Zig. Fly 6,000 drones over London, change how depots dispatch orders or replay a day to see what a different policy would have earned.

[Explore Airspace](https://airspace.pbio.xyz/) · [Viewer and replays](docs/viewer.md) · [Policy experiments](docs/paired.md) · [Benchmarks](docs/throughput.md)

![Rain sweeps across Tower Bridge as it lifts for a sailing barge. An Uber Boat passes HMS Belfast and delivery drones pulse cyan as they steer apart.](docs/thames.gif)

## Run locally

Tested on Apple Silicon with Zig 0.17.1 and raylib 6.2. The viewer bundles all ten maps in [one offline executable](src/data/README.md#offline-files). Historical results also work offline. With Zig already on your path, skip the Python and `export` lines.

```sh
git clone https://github.com/paulbalaji/airspace.git
cd airspace
brew install raylib
python3 -m pip install --target .tools/v17 ziglang==0.17.1
export PATH="$PWD/.tools/v17/ziglang:$PATH"
zig build run -Doptimize=fast -Draylib="$(brew --prefix raylib)"
```

For the Thames scene, choose **Change scenario → Stress 3,000**, press **7** and click **Wind** twice. Tower Bridge lifts at **02:30**. Press **W** to toggle rain and mist. Cyan rings mark [avoidance manoeuvres](docs/model.md#reactive-avoidance).

## Metro cities

Choose a city under **Change scenario**. Each has 20 depots, 6,000 drones, 1,000 charging pads and 1,024 delivery stops.

![New York at 02:30 with the ten-city picker open](docs/cities.png)

Barcelona, Buenos Aires, Cape Town, Lisbon, London, New York, Singapore, Sydney, Tokyo and Toronto are available [in the atlas](https://airspace.pbio.xyz/#cities). Only London models [restricted airspace](docs/restrictions.md). In the other nine cities, drones fly direct from hypothetical depots and launch only if they expect to return with [at least 10% charge](docs/model.md#metro).

Drag to pan, scroll to zoom and right-drag to rotate or tilt. Click a depot row to pause launches. In Stress or Metro, press **F** to send a [weather front](docs/viewer.md#disruptions) across the city or **S** for a two-minute squall. Rewind to try a different response. Press **H** to recenter, **G** for charts and **Space** to pause. [See all controls](docs/viewer.md#controls).

## Optimise dispatch across all ten cities

[Pick a city, load and wind](https://airspace.pbio.xyz/#cities) to see how the policy chosen on four seeds performed on four fresh ones. Run all ten searches in one CPU worker pool. Each city trains and tests its own choices.

```sh
zig build sweep -Doptimize=fast -- 10 8 900,2400 calm,storm --city all --seed-start 72001 --warmup 5 > cities.csv
python3 -B scripts/policy.py --all-cities < cities.csv > choices.csv
```

[How to read the results](docs/paired.md#optimise-every-city) · [Resume all ten cities from one database](docs/paired.md#resume-an-interrupted-sweep)

## Record a day and replay it later

Record headlessly with Zig alone. Open the file in the viewer to scrub through the day, map congestion or inspect a flight.

```sh
zig build record -Doptimize=fast -- metro 1440 day.airspace fcfs 6000
zig build run -Doptimize=fast -- --replay day.airspace
```

[Branch the recording at noon](docs/viewer.md#compare-alternate-futures) and sample the next ten minutes in one pass. The first command compares all six schedulers on the same orders. [Compare deliveries and profit against FCFS](https://airspace.pbio.xyz/#policies) or [change the weather](https://airspace.pbio.xyz/#weather) with dispatch held fixed.

```sh
zig build branch -Doptimize=fast -- day.airspace 172800 2400 --policies 240 > futures.csv
zig build branch -Doptimize=fast -- day.airspace 172800 2400 --weather 240 > weather.csv
```

At 12:01, SJF led FCFS by 511 deliveries. [Stop new orders there and finish every flight](https://airspace.pbio.xyz/#returns) and the lead falls to eight. Use [`--drain-each`](docs/viewer.md#finish-outstanding-orders) to repeat that comparison at every minute mark in one run.

```sh
zig build branch -Doptimize=fast -- day.airspace 172800 2400 --policies 240 --drain-each > final.csv
```

How much does weather change that lead? [Select **Dispatch → Squall**](https://airspace.pbio.xyz/#policies) and scrub to 12:05. SJF led FCFS by 1,767 deliveries in the squall run and 2,082 in calm weather. [Compare all six schedulers in all three conditions](docs/viewer.md#compare-policies-in-changing-weather) from the same checkpoint. Append `--network` for fleet totals only.

```sh
zig build branch -Doptimize=fast -- day.airspace 172800 2400 --matrix 240 --drain-each --network > matrix.csv
```

## What changes with the scheduler?

Choose **Thesis 30** for the two university hubs from the [SpatialOS dissertation](https://github.com/paulbalaji/drone-sim) and [paper](https://doi.org/10.1145/3306309.3306339). Open **Charts → Simulate** to compare policies on identical orders. **Original logs** shows the [historical experiments](docs/history.md), which used different orders.

![Simulated wait, delivery and flight times across six policies](docs/policies.png)

In a [359-minute run](docs/comparison.csv) with 1,959 requests and seed 42, shortest job first delivered the most orders. Rate earned £289.03 more but dropped 41 more orders. Mean delivery time covers completed orders only.

| Policy | Delivered | Dropped | Mean delivery (s) | Profit (GBP) |
| --- | ---: | ---: | ---: | ---: |
| FCFS | 1,694 | 212 | 596.95 | 4,176.23 |
| SJF | 1,781 | 128 | 265.01 | 4,601.39 |
| LLV | 1,759 | 149 | 484.45 | 4,607.38 |
| Split | 1,772 | 138 | 345.51 | 4,653.89 |
| Rate | 1,739 | 169 | 209.78 | 4,890.42 |
| HRRN | 1,695 | 213 | 590.18 | 4,182.27 |

```sh
zig build test --summary all
zig build compare -Doptimize=fast > results.csv
zig build sharing -Doptimize=fast > sharing.csv
```

[Inspect a policy](https://airspace.pbio.xyz/#dispatch) · [Model and assumptions](docs/model.md) · [Overflow sharing](docs/model.md#overflow-sharing) · [Run a Metro sweep](docs/paired.md)

## Throughput on Apple Silicon

On a 15-core M5 Pro, recording the London day above took **49.27 seconds** on average, **1,754× real time** including file output. [Two runs per build](https://github.com/paulbalaji/airspace/issues/37#issuecomment-7956978868) used calm weather, FCFS, 6,000 orders/min, repulsion and altitude checks.

### Repulsion off and on

The separate [five-depot benchmark](docs/throughput.md#repulsion-off-and-on) ran 6,000 drones at **3,779×** real time with horizontal steering off and **1,329×** with it on. Press **P** to restart the active clock with the same seed and toggle steering.

[Compare two CPU builds](docs/throughput.md#check-a-cpu-change-across-workloads) on fresh demand across all ten cities, including one world at a time.

### Throughput since the first commit

![London throughput on an M5 Pro. Both workloads start at 1×. At commit 74 the thesis report reaches 9.65× and the 6,000-drone simulation reaches 0.66×. Horizontal repulsion starts at commit 31.](docs/throughput.svg)

The [chart](docs/throughput.md#first-74-revisions) uses the first commit as 1×. Between commits 31 and 74, the 6,000-drone simulation with repulsion sped up 2.88×.

## Weather over Tower Bridge

![Rain and mist switch on as Tower Bridge lifts, a sailing barge passes and drones steer apart.](docs/storm.gif)

[6,000-drone overview](docs/avoidance.gif) · [London landmarks](docs/landmarks.md) · [Website source](website/)

## Origins and licensing

The dissertation built on the [AATC group project](https://github.com/samuknet/aatc-visualiser) by Sam Wood, Jan Matas, Galina Peycheva, Andrea Janoscikova, David Cattle and Paul Balaji. Its flight paths and shaded exclusion volumes inspired this viewer.

Code is [MIT licensed](LICENSE). Map data for all cities © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), distributed under ODbL 1.0. See [data sources and regeneration](src/data/README.md). This is a research simulator. The airspace model is incomplete and unsuitable for navigation.
