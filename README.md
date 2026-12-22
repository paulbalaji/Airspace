# Airspace

A native Zig simulator for drone delivery networks. Watch a fleet cross one of [ten cities](#metro-cities), change how orders are dispatched, and compare the results with the original [SpatialOS dissertation](https://github.com/paulbalaji/drone-sim) and [paper](https://doi.org/10.1145/3306309.3306339).

![Rain sweeps across Tower Bridge as it lifts for a sailing barge. An Uber Boat passes HMS Belfast and delivery drones pulse cyan as they steer apart.](docs/thames.gif)

Open **Change scenario**, select **Stress 3,000**, press **7** and click **Wind** twice for the storm. The bridge starts lifting at **02:30**. Cyan rings show avoidance manoeuvres. [Toggle the rain with W](#weather-over-tower-bridge). Watch the [6,000-drone overview](docs/avoidance.gif) to see where they cluster. Map © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright).

[Scrub the Thames clip, explore ten cities and compare six dispatch policies](https://airspace.pbio.xyz/) · [Website source](website/)

## Run locally

Tested on Apple Silicon with Zig 0.17.1 and raylib 6.2. The maps and historical results work offline. The viewer embeds 65.7 MB of compressed maps and keeps one city in GPU memory at a time.

```sh
brew install raylib
python3 -m pip install --target .tools/v17 ziglang==0.17.1
export PATH="$PWD/.tools/v17/ziglang:$PATH"
zig build run -Doptimize=fast -Draylib="$(brew --prefix raylib)"
```

With Zig 0.17.1 already on PATH, skip the Python and export steps. The following headless commands only need Zig.

```sh
zig build test --summary all
zig build compare -Doptimize=fast > results.csv
zig build bench -Doptimize=fast
zig build sharing -Doptimize=fast > sharing.csv
```

On macOS with the dynamic raylib library from Homebrew, `zig build viewer-test -Doptimize=fast --summary all` renders the viewer without opening a window. It checks depot hover, both sidebar positions, zoom, charts, clocks and replay heatmaps at 1050 × 730 and 1920 × 1080. Inspect the PNGs in `zig-out/viewer/`. The test reports a skip if CGL has no accelerated renderer.

## Metro cities

Open **Change scenario** in the sidebar and choose a city. Each starts a fresh run with 6,000 drones, 20 depots, 1,000 charging pads and 1,024 delivery stops. Choose **Thesis 30** or **Stress 3,000** to return to the smaller London fleets.

![New York at 02:30 with the ten-city picker open](docs/cities.png)

| City | Sweep ID | Recording ID |
| --- | --- | --- |
| Barcelona | `barcelona` | `barcelona` |
| Buenos Aires | `buenosaires` | `buenosaires` |
| Cape Town | `capetown` | `capetown` |
| [Lisbon](#metro-lisbon) | `lisbon` | `lisbon` |
| [London](#metro-london) | `london` | `metro` |
| New York | `newyork` | `newyork` |
| Singapore | `singapore` | `singapore` |
| Sydney | `sydney` | `sydney` |
| Tokyo | `tokyo` | `tokyo` |
| Toronto | `toronto` | `toronto` |

London retains its original depot layout, restrictions, events and landmark cameras. Elsewhere, aircraft fly direct legs with wind, repulsion, altitude separation and charging. The [importer](scripts/cities.py) samples mapped addresses and chooses hypothetical depots from local industrial and logistics sites. Coverage depends on which buildings have address tags. Orders sample stops uniformly and all cities use the same GBP cost model. See [map sources and assumptions](src/data/README.md).

```sh
zig build record -Doptimize=fast -- tokyo 15 tokyo.airspace rate 3000 storm
zig build run -Doptimize=fast -- --replay tokyo.airspace
zig build sweep -Doptimize=fast -- 10 12 3000 calm,storm --city singapore > singapore.csv
```

## Throughput on Apple Silicon

Airspace recorded **24 hours of Metro London in 49.27 seconds** on a 15-core M5 Pro with Zig 0.17.1 in fast mode. That is **1,754× real time** including file output. The run used 6,000 drones, 6,000 orders per minute, FCFS, calm weather, repulsion and altitude checks.

[Two runs per build](https://github.com/paulbalaji/airspace/issues/37#issuecomment-7956978868) averaged 50.98 seconds before [the worker changes](https://github.com/paulbalaji/airspace/compare/c589a3b...2649d84) and 49.27 seconds after. All four recordings were byte-identical. The five-depot benchmark below uses a different workload.

### Throughput since the first commit

![London throughput on an M5 Pro. Both workloads start at 1×. At commit 74 the thesis report reaches 9.65× and the 6,000-drone simulation reaches 0.66×. Horizontal repulsion starts at commit 31.](docs/throughput.svg)

By commit 74 the thesis report ran at **9.65×** its [original speed](https://github.com/paulbalaji/airspace/commit/acb87d5). [Commit 16](https://github.com/paulbalaji/airspace/pull/6) put its 12 independent simulations on multiple cores.

[Adding repulsion](https://github.com/paulbalaji/airspace/pull/20) took the 6,000-drone simulation from **2.15×** at commit 30 to **0.23×** at commit 31. By [commit 74](https://github.com/paulbalaji/airspace/pull/122), after [parallel scans](https://github.com/paulbalaji/airspace/pull/22) and [parallel movement](https://github.com/paulbalaji/airspace/pull/39), it reached **0.66×** the original speed, or **2.88×** the first version with repulsion.

These [historical trials](docs/throughput.csv) cover the first 74 revisions on the original compiler. Each bar divides the first commit’s median wall time by the median at that revision. [Reproduce the chart](docs/throughput.md).

### Repulsion off and on

With Zig 0.17.1 in fast mode, the five-depot benchmark ran 6,000 drones at **3,779× real time with repulsion off** and **1,329× with it on** on the M5 Pro. Delivered counts matched the [previous trials](https://github.com/paulbalaji/airspace/blob/2649d84/docs/repulsion.csv) at all four fleet sizes.

Turning repulsion off removes horizontal steering around aircraft and walls. Route planning and altitude reservations stay active. The two runs saw the same orders, but steering changed flight times, charging queues and deliveries.

| Drones | Off, wall ms | On, wall ms | Off, delivered | On, delivered |
|---:|---:|---:|---:|---:|
| 60 | 0.915 | 1.755 | 93 | 94 |
| 1,000 | 11.220 | 37.705 | 1,681 | 1,590 |
| 3,000 | 42.780 | 101.910 | 4,915 | 4,397 |
| 6,000 | 79.395 | 225.745 | 9,792 | 8,286 |

[Six paired trials](docs/repulsion.csv) per fleet alternate which mode runs first. The table shows median wall time and deliveries during 300 simulated seconds after 150 seconds of warmup. The five-depot London benchmark uses seed 724, FCFS, calm weather and one expected order per drone per minute.

```sh
zig build bench -Doptimize=fast -- --repulsion both
```

Use `on` (default) or `off` for a single pass. In the viewer, press **P** or click **Lateral repulsion** to restart the active clock with the same seed and current settings. Each clock remembers its own mode. Saved replays stay read-only.

[Earlier results on a three-CPU virtual M1](https://github.com/paulbalaji/airspace/blob/bd82d85933559e2602e9c0a5b573ba614c363136/README.md#throughput-since-the-first-commit) include the hosted runner’s chart and raw timings.

## Run paired Metro experiments

Compare all six dispatch policies on the same orders. Choose one [city](#metro-cities) per study with `--city`. London is the default. This example runs 432 simulations of 6,000 drones each.

```sh
zig build sweep -Doptimize=fast -- 10 12 600,3000,6000 calm,storm --city lisbon > study.csv
```

Pass minutes (1 to 1,440), number of seeds starting at 42, comma-separated integer orders per minute (0 to 7,500), and weather (`calm`, `breeze`, `storm`). An optional worker count after the weather limits simultaneous runs. The default uses up to one run per CPU core. Pass `1` to run one simulation at a time with parallel movement on supported Macs.

Each row ends with `city` and `scenario_fingerprint`. The fingerprint identifies the map and depot allocation. Both sweep executables use [precomputed IDs](src/data/README.md#sweep-fingerprints) so they can run offline without carrying the 3D meshes. Both analysis scripts keep these fields and reject mixed scenarios. You can still analyse an older untagged CSV on its own.

Policy sweeps keep horizontal repulsion and routing but skip altitude assignments. Altitude affects separation and the avoidance rings, and neither feeds the policy metrics. Use a recording for flight replay or the separation audit to check aircraft spacing.

Each run starts with full batteries and empty queues. When CPU workers have multiple runs to claim, they start with the highest demand. CSV rows follow the supplied demand, weather, seed and policy order. By default the CSV reports whole-run network totals. Mean wait and delivery times cover delivered orders only. Check drops alongside them. Output starts once all runs finish.

### Accelerate a sweep on Apple Silicon

On macOS 15 or later, `metal-sweep` takes the same arguments and writes the same CSV as `sweep`. This example runs 60 worlds across all six policies.

```sh
zig build metal-sweep -Doptimize=fast -- 10 5 6000 calm,storm --warmup 5 > study.csv
zig build metal-test -Doptimize=fast --summary all
```

At 64 worlds, the adaptive sweep ran **3.00×** as fast as CPU in London and **3.10×** in Lisbon. The [M5 Pro trials](https://github.com/paulbalaji/airspace/issues/119#issuecomment-7957249650) timed the entire command, including device selection and CSV output. Each world ran three simulated minutes at 6,000 orders per minute in calm weather. CPU and adaptive CSVs matched byte for byte.

For repeated runs, keep the gap between commands consistent. In the [16-world trials](https://github.com/paulbalaji/airspace/issues/163#issuecomment-7957929474), a short idle gap increased the median time from 177 to 214 ms per batch, including device setup.

Airspace splits the rows into balanced batches of up to 64 worlds. It stays on CPU for an explicit worker limit, less than two simulated minutes including warmup, small batches or demand up to 1,500 orders/min across all scenarios.

Airspace checks traffic after eight simulated seconds. Below 200 airborne drones per world on average, it stays on CPU. When launches are still building up, it allows another 24 seconds before comparing devices. Slower launches get 48 seconds if the probe fits before any warmup reset and leaves at least half the run. Busier worlds carry more weight in that decision. Eligible batches check two ticks of Metal forces, movement and route changes against Zig, then time three consecutive eight-second windows on CPU, hybrid and CPU. If the first probe favors the CPU, Airspace samples once more as traffic builds, provided it can finish before the warmup reset and leave at least half the run for the chosen backend. Every tick counts toward the run. Airspace continues on Metal only if the hybrid window takes over 10% less time than the CPU average. Each probe reports its decision on stderr. A failed comparison or Metal command aborts before CSV output.

Each Metal command advances two quarter-second ticks when possible. The CPU can prepare the second tick because newly assigned aircraft wait one tick before moving, and the simulator decides waypoint arrivals before steering. Metal computes repulsion, steering, position and battery use in the same pass. The CPU applies both sets of results in tick and aircraft order, including charging and accounting. An odd final tick runs alone.

The speedup depends on workload and hardware. A batch keeps one model per world in memory and uses a CPU thread to poll Metal. Use `sweep` for lower memory use. To resume an accelerated study, run `zig build install-metal-sweep -Doptimize=fast` and pass `zig-out/bin/metal-sweep` to [the recovery script](#resume-an-interrupted-sweep). Omit the worker count to allow Metal.

### Compare policies on matched seeds

```sh
zig build sweep -Doptimize=fast -- 10 30 900,1500,2400 calm --seed-start 1000 --warmup 15 --policies fcfs,rate > window.csv
python3 scripts/paired.py < window.csv > paired.csv
```

Each policy runs independently from the first tick. The example starts at seed 1000 and scores ten minutes after a 15-minute warmup. Warmup and measurement together can span at most 1,440 minutes. Select one or more policies in output order with `--policies`. The default still runs all six.

With warmup, the CSV adds `warmup_minutes`, `pending_start` and `pending_end`. Pending orders are queued or outbound. The clock, demand, batteries and queues continue through the boundary. Profit counts delivery revenue and flight energy during the window. Waiting and delivery times include the full history of orders completed in the window. Queued and airborne counts describe the end of the window.

Compare each policy with FCFS on the same seeds and incoming demand. Every seed has equal weight. Differences subtract FCFS within each seed. The 95% intervals are pointwise percentile estimates from 10,000 resamples of whole seed pairs (bootstrap seed 42). They describe simulation variability under these conditions. Use fresh seeds after choosing loads in a pilot. Every window needs requests and completed deliveries.

Profit per request and drops per 100 requests use the requests received during the window as their denominator. Completions and evictions can include orders carried over from warmup. Interpret these as rates of activity during the window. See the [30-seed comparison](docs/paired.md).

### Resume an interrupted sweep

Build once and keep this executable for the whole study. The SQLite file records the executable digest, city, scenario fingerprint and experiment settings. Pass the same `--city` to the recovery script as to the original sweep.

```sh
mkdir -p .tools/study
zig build-exe src/sweep.zig -Ofast -femit-bin=.tools/study/sweep
python3 scripts/resume.py .tools/study/sweep .tools/study/run.sqlite 10 30 900,1500,2400 calm 8 --seed-start 1000 --warmup 15 --policies fcfs,rate > window.csv
```

After an interruption, repeat only the Python command. The worker limit (8 here) can change. Use a new database for a different binary or workload. Each transaction covers whole seeds across all requested conditions, up to 60 simulations or one full seed if larger. An unfinished batch runs again. The wrapper writes one ordered CSV after all batches finish. Use `>` to replace the output file on each attempt.

### Compare policy selection on held-out seeds

Run `python3 scripts/policy.py < study.csv > held-out.csv` on a Metro sweep with all six policies and at least two seeds. The script uses the lower half of the sorted seeds for training, rounded down. It learns the highest-profit policy for each demand and weather combination and selects a single fixed policy by mean profit across all training runs. Ties follow the simulator's policy order.

Each output row compares both choices on one unseen seed under the same demand and weather. Check profit, deliveries, drops and mean wait together. This offline test only covers the combinations present in training. It leaves the live dispatch controls unchanged.

### Export demand by neighbourhood

```sh
zig build demand -Doptimize=fast -- 7000 30 > windows.csv
python3 scripts/forecast.py < windows.csv > forecasts.csv
```

Pass the first seed and seed count. Each seed runs FCFS and Rate on the same orders for two hours of calm Metro traffic in each of three synthetic scenarios. Windows and depots are zero-based. Each row gives the queue length and active flights at the end of five minutes, plus arrivals and evictions during those five minutes.

- **constant** runs at 1,500 orders/min.
- **lunch** follows 750, 1,500, 2,250, 2,250, 1,500 and 750 orders/min in 20-minute blocks. The peak shifts by up to ten minutes either way in five-minute increments. Edge rates extend to fill the two hours.
- **burst** keeps 1,500 orders/min. For 20 minutes it redirects one quarter of address draws to the western or eastern four depots. Start time and direction use a separate random stream from order generation.

The forecast script splits whole seeds into a lower training half and an upper test half. It scores evictions per depot for the next five minutes, starting after the first observation. Each test seed contributes 920 forecasts per scenario across both policies. Lower mean absolute error is better.

The nearest-neighbour estimate uses the last four completed arrival counts, or all available counts early in the run. It finds five training windows with the smallest squared differences at that depot in that scenario. The prediction is the median number evicted in their following windows under the same policy. The other columns use the last observed count, the training mean and median, and the training median at that time of day.

The example above trained on seeds 7000 through 7014 and scored 7015 through 7029. Each estimate knows the synthetic scenario. The test uses new orders and schedules from the same three families. These results measure forecast error only.

| Evictions per depot per five minutes, mean absolute error | Training mean | Last count | Training median | Clock median | Neighbours |
| --- | ---: | ---: | ---: | ---: | ---: |
| Constant | 4.79 | 7.03 | 4.44 | **4.39** | 5.15 |
| Lunch | 55.29 | 19.10 | 48.80 | 24.85 | **15.91** |
| Burst | 15.98 | 10.97 | 12.38 | 12.61 | **7.35** |

### Measure throughput across Macs

On macOS with Zig 0.17.1, run `python3 scripts/scale.py > scale.csv` from a clean checkout. It builds once, warms up, then times four alternating sweeps per worker count. Each sweep simulates one hour across 30 two-minute Metro runs (seeds 42 to 46, all six policies, calm, 6,000 orders/min). One worker runs one simulation at a time with internal parallelism. Larger counts run independent simulations.

Run `python3 scripts/scale.py --compare pro.csv studio.csv` on either Mac. Use the same clean commit and keep power and thermal conditions comparable. The comparison checks both files for complete trials, matching revisions, Zig versions and identical sweep output hashes. Rerun older benchmarks that only recorded a short commit ID.

The fastest row compares each host’s lowest median wall time. The other rows compare equal worker counts, including 15 on both Macs. Wall time includes process startup and CSV output. Peak memory is the maximum resident size across the four trials. Throughput per core divides simulated hours per wall hour by all logical cores on that Mac.

### Profile one world on Apple Silicon

Run `zig build profile -Doptimize=fast` on macOS 15 or later. It checks serial Zig, adaptive Zig and Metal forces byte for byte on the same 128 snapshots after 600 warmup ticks. Five-depot London uses the fleet sizes and seed from `bench`. All ten Metro cities use 6,000 drones and seed 42. Each fleet runs at 0.1 and 1 order per drone per minute.

The CSV counts moving tracks, candidate pairs visited (including hash collisions), tracks with a predicted avoidance force and ticks using parallel scans. Times are means in microseconds per snapshot.

- `tick_us` measures a separate run of ordinary CPU ticks from the same starting state.
- Compare `serial_us` with `collect_us + evaluate_us` for adaptive Zig. Evaluation includes the scan, worker synchronization and force reduction.
- For synchronous Metal, add `pack_us` and `command_us`. The latter includes submission and the wait for completion. `gpu_us` measures GPU execution within that interval.

Use `metal-bench` below to measure throughput when other worlds can run during that wait.

### Compare CPU and Metal on independent worlds

On Apple Silicon with macOS 15 or later, run `zig build metal-bench -Doptimize=fast -- 64 6000`. The arguments are the number of Metro worlds (4 to 64, default 32) and orders per minute per world (0 to 7,500, default 6,000). Try `64 600` for lighter traffic.

The CPU runs one thread per world. The hybrid run splits worlds into four groups. Metal computes horizontal repulsion for one group while CPU workers advance others, including dispatch, movement, altitude and charging. Each world has 6,000 drones, calm weather and FCFS dispatch. Seeds start at 42.

The CSV gives four paired trials in alternating order. Each trial starts from the same 600-tick warmup and times 1,200 quarter-second ticks, including thread startup, packing and final waits. Shader compilation, state restoration and checks are outside the timer. The benchmark checks active force bytes for 16 ticks before timing and compares flight state, queues, docks and accounting after each pair.

On an M5 Pro the hybrid ran 1.32× as fast at 32 worlds and 1.60× at 64 worlds with 6,000 orders/min per world. CPU won at 16 worlds and at all three sizes with 600 orders/min. The viewer, recordings and standard `sweep` command stay on CPU.

## Record a day and replay it later

Run the simulation without opening a window, then load the saved run in the viewer. Only playback needs raylib.

```sh
zig build record -Doptimize=fast -- metro 1440 day.airspace fcfs 6000
zig build run -Doptimize=fast -- --replay day.airspace
```

Choose `thesis`, `stress`, `metro` (London) or another [city ID](#metro-cities), followed by the duration in whole minutes (1 to 1,440) and a new filename. The optional arguments are the dispatch policy (`fcfs`, `sjf`, `llv`, `split`, `rate` or `hrrn`), orders per minute (0 to 7,500) and wind (`calm`, `breeze` or `storm`). Defaults are FCFS, the scenario's usual demand and calm wind. Thesis runs always use calm wind. The recorder leaves existing files untouched.

The viewer opens paused at the start of the run. [See the same run at noon.](docs/replay.png) Drag the timeline, press **Space** to play, **←** or **→** to skip ten seconds, **Shift** with either arrow to step 250 ms, or **R** to rewind. **G** shows the last hour of network and depot charts at the playhead. The recorded settings are read-only.

The recorder compresses each two-minute checkpoint independently and samples charts every ten seconds. The viewer keeps the chart history. Headless commands verify its checksum using the checkpoint buffer, saving [about 6 MiB of peak memory](https://github.com/paulbalaji/airspace/issues/178) on a 24-hour Metro replay. Jumping to a different two-minute interval restores its checkpoint. Within that interval the viewer keeps a snapshot every five seconds for short rewinds. The example above took 53 seconds and wrote 136 MiB on a 15-core M5 Pro. London recordings use version 3. The viewer also reads versions 1 and 2 with their original rounding. Recordings outside London use version 4 and include a fingerprint of the map, stops and depot allocations. The viewer rejects a mismatched city or fingerprint. Both current formats use double precision for cumulative depot statistics and single precision for chart samples.

## Compare alternate futures

Branch at noon and compare the next five minutes under all six dispatch policies. Both arguments after the filename are counts of 250 ms ticks. The second gives the duration, which must fit within the recording.

```sh
zig build branch -Doptimize=fast -- day.airspace 172800 1200 > futures.csv
```

Each branch starts with the same flights, queues and random state. Only the dispatch policy changes. The CSV reports cumulative results at the end of the window for the network and each depot. Deltas subtract the recorded policy’s result from each alternative. The source file stays unchanged.

## Map congestion in a recording

In a saved replay, select **Density**, **Pulses** or **Queues** to pause and map the next five minutes, clipped at the recording end. Scrub to move the window. Hover over a cell or depot for the mean number of airborne drones, total avoidance pulses or mean queue length. Colours use a fourth-root scale relative to each layer’s peak. **Exit map** returns to flights at the same tick. **Space** resumes playback.

![Mean airborne drones per 100 m cell in Metro London from noon to 12:05](docs/congestion.png)

Export five minutes from noon using the same start tick and duration as `branch`.

```sh
zig build heatmap -Doptimize=fast -- day.airspace 172800 1200 > cells.csv
```

For repeated queries, append `--heatmap-index` when recording at least two minutes.

```sh
zig build record -Doptimize=fast -- metro 1440 indexed.airspace fcfs 6000 calm --heatmap-index
zig build heatmap -Doptimize=fast -- indexed.airspace 0 345600 > day.csv
```

For an existing v3 or v4 recording, build the same index without changing the original file.

```sh
zig build heatmap-index -Doptimize=fast -- day.airspace
```

Both commands create a separate `.heatmap` file beside the recording and refuse to overwrite it. For example, `day.airspace` uses `day.airspace.heatmap`. You can delete the index to reclaim space. The viewer and exporter verify each summary against its starting checkpoint. If the selection starts just after a checkpoint and crosses the next one, they can subtract the skipped ticks from the first summary. They replay the remaining partial intervals tick by tick. Missing, stale or damaged summaries fall back to ordinary replay. The recording format stays the same.

The [wider London map](https://github.com/paulbalaji/airspace/issues/190) changes the London sweep fingerprint. Start a new London sweep database when comparing runs. Older London recordings still play. For indexed exports, move the old `.heatmap` file aside and run `heatmap-index` again. Lisbon files are unchanged.

On a 15-core M5 Pro, [parallel compression](https://github.com/paulbalaji/airspace/issues/179) cut index build time for a 24-hour London recording from 675 to 300 ms at 60 orders/min and from 7.47 to 7.10 seconds at 6,000 orders/min. Lisbon took 279 ms at 60 orders/min. For a dense London day, [a separate trial](https://github.com/paulbalaji/airspace/issues/171) measured 20 ms to export the full day with the index and 6.55 seconds without it. Short queries save less time.

The exporter splits the window at checkpoints and runs independent intervals on available CPU cores. Each worker keeps its own replay state and cell counts. Longer exports can use more memory. The viewer samples up to 32 uncached ticks per frame. A five-minute map takes 38 updates without the index and 8 to 23 with it. Starting one tick past noon now takes [8 updates](https://github.com/paulbalaji/airspace/issues/172), down from 23 with the [original index](https://github.com/paulbalaji/airspace/issues/144).

Each row gives the centre of a nonempty 100 m square in [local map coordinates](src/data/README.md). Every 250 ms after the start through the last tick, each airborne drone contributes 0.25 drone-seconds to its cell and each queued order contributes 0.25 order-seconds at its depot. Divide by the window length in seconds for mean occupancy. Avoidance counts each pulse once where it starts. A pulse can signal a turn or altitude change and does not establish a separation breach.

## Check flight separation on Apple Silicon

With the macOS SDK installed, run `zig build audit -Doptimize=fast`. It replays 15 minutes of Metro and checks every airborne pair at every 250 ms tick, independently of the spatial hash. A breach prints the tick and both aircraft IDs and fails the command. This checks simulated positions at tick boundaries. It cannot detect a crossing between ticks.

The default `auto` mode checks sparse ticks on the CPU. Starting at 128 airborne drones it batches up to 32 ticks for Metal while Zig advances the simulation in the other buffer. The CPU keeps ownership of dispatch, movement and altitude choices. If Metal is unavailable at startup, auto uses the CPU. Force either path or select a smaller scenario with the two positional arguments.

```sh
zig build audit -Doptimize=fast -- auto thesis
zig build audit -Doptimize=fast -- metal stress
zig build audit -Doptimize=fast -- cpu metro
zig build audit -Doptimize=fast -- auto lisbon
```

## Explore the network

![Two university hubs dispatch drones around five restricted areas in central London. Live network totals run along the bottom.](docs/preview.png)

In Small London the two original controllers keep their **C2** and **C3** identifiers. **Simulated** opens 20 minutes into the two-controller run. Drag the timeline to pause and inspect any instant, then press **Space** to continue. The first jump ahead computes the intervening flights. The track fills as the simulation catches up. Earlier positions use 30-second checkpoints, including random state, queues, batteries and settings. Changing a control after rewinding replaces the future from that tick onward. The thesis timeline spans 359 minutes. The larger fleets run for 15 minutes in simulated mode.

**Real time** starts a separate run at zero and advances at 1× while active. Switching clocks preserves each run and its pause state. **R** restarts the selected clock with its current settings. Changing scenario starts both clocks fresh.

| Control | Action |
| --- | --- |
| M | Hide or restore map overlays |
| P | Toggle horizontal repulsion and restart the selected clock with the same seed |
| W | Toggle weather effects in the 3,000 and 6,000 drone views |
| B | Cycle through density, pulses, queues and flights in a saved replay |
| 1 to 6 | Visit the London Eye, Shard, Gherkin, St Paul’s, Tower Bridge and Elizabeth Tower |
| 7 | Frame HMS Belfast, Tower Bridge and the river traffic in London |
| Left drag, scroll | Pan, zoom toward the pointer |
| Right drag or Shift + left drag | Rotate horizontally and tilt vertically from 6° to overhead |
| Hover over a depot or its sidebar row | Show its ID and name in gold on the map and highlight the matching row |
| Hover over an aircraft | Inspect its route, payload, charge and altitude |
| T | Switch between real time and simulated time |
| Left / right arrow | Move ten seconds in simulated mode |
| Shift + left / right arrow | Step one 250 ms tick |
| Space, L, H | Pause, toggle routes, recenter |
| G or click a bottom chart | Open charts |
| Sidebar | Change scheduler, demand or scenario |
| D or the dock icon in the dispatch header | Move dispatch to the opposite side |
| Drag the divider between dispatch and the map | Resize dispatch |
| Drag above the bottom charts | Resize charts. Hover over an expanded plot to inspect earlier samples |
| Tab or the arrow beside the clock | Hide or restore dispatch |
| Backspace | Reset the panel sizes and show dispatch on the right |
| Esc | Quit |

### Weather over Tower Bridge

![Rain and mist switch on as Tower Bridge lifts, a sailing barge passes and drones steer apart.](docs/storm.gif)

The wind holds at 7 m/s throughout both clips. Press **W** or click **Weather FX** to toggle the [rain and mist](docs/storm.png). Wind still affects speed and battery use. Effects start enabled, run at normal speed during fast playback, freeze on pause and stay off heatmaps.

To try it, select **Stress 3,000** or a **Metro** city and click **Wind** twice to go from calm through a breeze to a storm. Press **7** for the river view. To record a storm for later playback, run `zig build record -Doptimize=fast -- metro 15 storm.airspace fcfs 3000 storm`.

### London landmarks

Press **H** to fit the selected Metro delivery area below the map legend. The view follows window and panel changes until you move the camera. Hover over a depot icon or its sidebar row to see its number and name. Scroll to zoom around the pointer and reveal local streets and building details. In the larger fleets, dots become heading arrows, then individual aircraft with rotors. The pink compass pointer tracks north as you rotate and tilt.

The offline London map covers 24 × 15 km. It contains 223,522 building features and 18,280 building parts on 360 tiles. Pan or zoom out to see the surrounding boroughs. The delivery area and heatmap still cover 18 × 11 km. No-fly zones fade at that boundary. Heights use mapped values, level counts or estimates. Press **M** and **5** to inspect Tower Bridge. See [landmark dimensions and sources](docs/landmarks.md).

At close range the boats and bridge follow the selected simulation clock. The city overview keeps the bridge closed and omits moving boats.

![Tower Bridge in the London viewer](docs/bridge.png)

[See London from a low camera angle](docs/tilt.png). Press **H** to reset tilt, rotation, zoom and position.

### Charts

**Live** shows totals across the network. Click **All hubs** to cycle individual controllers. The client samples every ten simulated seconds and keeps the latest hour. Hover over a graph to inspect any sample.

![Live network load and profit](docs/live.png)

**Original logs** shows [359 minutes of the original small London experiments](docs/history.md). The client combines both controllers and weights averages by their denominators. The three historic runs used different order streams.

![Recorded SpatialOS profit and evicted potential for FCFS, SJF and LLV](docs/history.png)

**Simulate** runs six policies from zero against the same seeded orders. Toggle lines in the legend and switch between load, profit and timing. This comparison runs independently of the map controls.

![Simulated wait, delivery and flight times across six policies](docs/policies.png)

## What changes with the scheduler?

In the [sample Zig run](docs/comparison.csv), SJF completed the most orders. Rate earned the most profit but dropped 41 more orders than SJF. Mean times cover completed orders only, so read them alongside drops. Orders still queued or outbound at minute 359 remain open.

| Policy | Delivered | Dropped | Mean delivery (s) | Profit (GBP) |
| --- | ---: | ---: | ---: | ---: |
| FCFS | 1,694 | 212 | 596.95 | 4,176.23 |
| SJF | 1,781 | 128 | 265.01 | 4,601.39 |
| LLV | 1,759 | 149 | 484.45 | 4,607.38 |
| Split | 1,772 | 138 | 345.51 | 4,653.89 |
| Rate | 1,739 | 169 | 209.78 | 4,890.42 |
| HRRN | 1,695 | 213 | 590.18 | 4,182.27 |

Each row uses 1,959 requests, seed 42 and the same 30 aircraft. The CSV also includes triple demand and per-controller results. See [model assumptions and scheduler research](docs/model.md) for the differences from the dissertation.

## Can South Bank help City University?

Switch on **Share overflow** in Small London to let a controller hand off an order it would otherwise drop. Shared outbound flights appear in mint. Press **R** to start a fresh run with sharing enabled. The independent **Simulate** tab has its own switch that restarts all six policies. Sharing defaults to off as in the [v0.1.0 baseline](https://github.com/paulbalaji/airspace/releases/tag/v0.1.0).

The receiving campus must have an empty queue, an idle aircraft and a route longer than the 250 m minimum in straight-line distance. Expected revenue at the earliest scheduled delivery must cover round-trip electricity. Transfers keep their original age and cannot move again. This assumes either campus can supply the package.

The [paired experiment](docs/sharing.csv) uses seeds 42 through 46, 359 minutes per run and identical arrivals within each pair. These are five-run means at normal demand, 1,959 requests per run.

| Policy | Local deliveries | Shared deliveries | Local profit (GBP) | Shared profit (GBP) | Local mean time (s) | Shared mean time (s) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| FCFS | 1,696.6 | 1,785.8 | 4,204.68 | 4,426.78 | 597.03 | 598.11 |
| SJF | 1,791.0 | 1,838.2 | 4,611.01 | 4,703.52 | 266.65 | 292.02 |
| LLV | 1,773.2 | 1,840.6 | 4,640.43 | 4,788.36 | 491.32 | 507.22 |
| Split | 1,781.2 | 1,845.2 | 4,672.31 | 4,816.38 | 350.97 | 369.70 |
| Rate | 1,751.2 | 1,779.6 | 4,884.52 | 4,887.17 | 213.18 | 259.62 |
| HRRN | 1,704.0 | 1,793.4 | 4,207.35 | 4,419.87 | 585.95 | 584.17 |

Split delivered the most orders with sharing. Rate earned the most profit, but sharing added only GBP 2.64 per run while mean delivery time rose by 46 seconds. At triple demand neither hub had spare capacity at overflow, so all 30 pairs produced identical outcomes.

## Collision avoidance

All scenarios use [artificial potential fields](docs/model.md#reactive-avoidance). Each aircraft steers toward its next waypoint and away from nearby aircraft and restricted areas. An altitude check handles remaining conflicts. Cyan rings expand for 1.5 simulated seconds after a substantial steering correction or an avoidance climb or descent. Pause and step with **Shift + Left** or **Shift + Right** to inspect a pass.

## Metro London

Select **London** under **Metro** for 20 depots and 1,024 mapped destinations. Mint warehouse icons mark depots. Hover over one to preview its group of five in the sidebar. Move away to return to the group you chose with **Next 5 hubs**. The live charts cover the whole network and individual depots.

Nine fixed restriction polygons use published boundaries and simplified approximations. Two fictional exercises close the amber zones from 02:00 to 05:00 and 09:00 to 12:00. Scrub across an amber interval to see them appear and expire. Dispatchers anticipate closures on outbound and return legs. [Sources, assumptions and routing details](docs/restrictions.md).

![Depot 10, Bermondsey, highlighted on the London map and in the sidebar during a temporary closure](docs/metro.png)

## Metro Lisbon

Select **Lisbon** to fly 6,000 drones between 20 depots and 1,024 delivery stops. Use **Next 5 hubs** to compare activity across the city. The bars show the share of each depot’s own fleet in flight.

![Hovering over Campo de Ourique in the sidebar highlights depot 09 on the Lisbon map](docs/lisbon.png)

The [importer](scripts/depots.py) chooses 20 of 202 mapped industrial and logistics sites. It minimises the sum of squared distances to the nearest depot by adding sites one at a time, then trying replacements. Each address has the same chance of an order. A longer trip occupies an aircraft and its charger for longer, so each depot’s share of the 6,000 drones and 1,000 pads follows the total distance to its assigned stops.

These are hypothetical sites named for nearby places. Lisbon uses direct routes with wind, collision avoidance and charging. It has no local flight restrictions modelled. London’s landmark camera keys and scheduled closures stay in London. See [map sources and assumptions](src/data/README.md).

Record and replay a storm over Lisbon with the same controls as London. The `branch`, `heatmap` and `audit` commands also support Lisbon. For [policy experiments](#run-paired-metro-experiments), pass `--city lisbon` to `sweep` or `metal-sweep`.

```sh
zig build record -Doptimize=fast -- lisbon 15 lisbon.airspace rate 3000 storm
zig build run -Doptimize=fast -- --replay lisbon.airspace
```

## Stress test

Switch to **Stress 3,000** for five depots, 128 mapped destinations, varying payloads and finite charging pads. Change the wind in the sidebar and watch the charging queue. The map starts 150 simulated seconds into this scenario.

![Three thousand drones in the five-hub scenario with charging queues and a Westminster exclusion zone](docs/stress.png)

The [headless benchmark](src/bench.zig) times 1,200 quarter-second ticks after 600 warm-up ticks. It uses FCFS, calm conditions and one expected request per aircraft per minute. Every row uses the five-depot stress workload, including the 6,000-aircraft row. These medians use the six [repulsion-on trials](#repulsion-off-and-on) on the M5 Pro with Zig 0.17.1 in fast mode. They include counting airborne drones each tick and exclude rendering, initialisation and CSV output.

| Fleet | Mean airborne (rounded down) | Wall time for 300 simulated seconds (ms) | Time per tick (µs) |
| ---: | ---: | ---: | ---: |
| 60 | 27 | 1.755 | 1.455 |
| 1,000 | 477 | 37.705 | 31.420 |
| 3,000 | 1,386 | 101.910 | 84.925 |
| 6,000 | 2,777 | 225.745 | 188.120 |

On macOS, [repulsion](src/repulsion.zig) switches to four parallel ranges at 1,024 moving aircraft in full Metro simulations. In the five-depot stress scenario, aircraft cluster more tightly and parallel scans pay off earlier, at 768 moving aircraft. Each range reads the same snapshot of nearby traffic. A second parallel pass moves aircraft before the simulation commits arrivals, energy totals and altitude reservations in drone ID order. Results merge in drone ID order so equal threats resolve the same way as in the serial scan. Smaller loads and other platforms use the serial scan.

## Origins and licensing

The dissertation built on the [AATC group project](https://github.com/samuknet/aatc-visualiser) by Sam Wood, Jan Matas, Galina Peycheva, Andrea Janoscikova, David Cattle and Paul Balaji. Its flight paths and shaded exclusion volumes inspired this viewer.

Code is [MIT licensed](LICENSE). Map data for all cities © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), distributed under ODbL 1.0. See [data sources and regeneration](src/data/README.md). This is a research simulator. The airspace model is incomplete and unsuitable for navigation.
