# Benchmarks on Apple Silicon

Run from the repository root with the [current toolchain](../README.md#run-locally). The [Metro day](../README.md#throughput-on-apple-silicon) includes recording to disk. The five-depot stress test times simulation ticks. Policy sweeps measure many independent runs.

## Repulsion off and on

```sh
zig build bench -Doptimize=fast -- --repulsion both
```

Use `on` (default) or `off` for one pass. Turning off lateral steering keeps route planning and altitude checks active. The same orders can lead to different flight times, charging queues and deliveries.

| Drones | Off, wall ms | On, wall ms | Off, delivered | On, delivered |
|---:|---:|---:|---:|---:|
| 60 | 0.915 | 1.755 | 93 | 94 |
| 1,000 | 11.220 | 37.705 | 1,681 | 1,590 |
| 3,000 | 42.780 | 101.910 | 4,915 | 4,397 |
| 6,000 | 79.395 | 225.745 | 9,792 | 8,286 |

[Six paired trials](repulsion.csv) per fleet on a 15-core M5 Pro with Zig 0.17.1 alternated which mode ran first. Medians cover 300 simulated seconds after 150 seconds of warmup. The [benchmark](../src/bench.zig) uses five depots, FCFS, seed 724, calm weather and one expected order per drone per minute. It times simulation and airborne counts, excluding initialisation, rendering and CSV output.

## Accelerate a sweep

On Apple Silicon with macOS 15 or later, substitute `metal-sweep` for [`sweep`](paired.md). The arguments and CSV format match.

```sh
zig build metal-sweep -Doptimize=fast -- 10 5 6000 calm,storm --warmup 5 > study.csv
zig build metal-test -Doptimize=fast --summary all
```

At 64 worlds, the adaptive sweep ran **3.00×** as fast as CPU in London and **3.10×** in Lisbon. The [M5 Pro trials](https://github.com/paulbalaji/airspace/issues/119#issuecomment-7957249650) timed the entire command, including device selection and CSV output. Each world ran three simulated minutes at 6,000 orders per minute in calm weather. CPU and adaptive CSVs matched byte for byte.

The adaptive path batches up to 64 worlds. An explicit worker count, short run, small batch or light demand keeps work on CPU. Eligible batches check two ticks against Zig, then time CPU, hybrid and CPU for eight simulated seconds each. Metal must save over 10% against the CPU average. Probes advance the run and report decisions on stderr. A failed check or command stops CSV output. Use `sweep` for lower memory use.

Metal computes repulsion, steering, position and battery use for up to two ticks per command. The CPU commits arrivals, charging and accounting in tick and aircraft order. Keep the [idle gap between trials](https://github.com/paulbalaji/airspace/issues/163#issuecomment-7957929474) consistent.

## Profile one world

`zig build profile -Doptimize=fast` compares serial Zig, adaptive Zig and Metal forces byte for byte over 128 snapshots after 600 warmup ticks. It covers the five-depot fleets and all Metro cities at 0.1 and 1 order per drone per minute. Timings are mean microseconds per snapshot.

- `tick_us` measures a separate run of ordinary CPU ticks from the same starting state.
- Compare `serial_us` with `collect_us + evaluate_us` for adaptive Zig. Evaluation includes the scan, worker synchronization and force reduction.
- For synchronous Metal, add `pack_us` and `command_us`. The latter includes submission and the wait for completion. `gpu_us` measures GPU execution within that interval.

## Compare independent worlds

`zig build metal-bench -Doptimize=fast -- 64 6000` tests repulsion alone on Metal while CPU threads advance four staggered groups of worlds. Pass 4 to 64 worlds (default 32) and 0 to 7,500 orders/min per world (default 6,000). Each world uses 6,000 drones, FCFS and calm weather. Seeds start at 42.

The CSV gives four paired trials in alternating order. Each trial starts from the same 600-tick warmup and times 1,200 quarter-second ticks, including thread startup, packing and final waits. Shader compilation, state restoration and checks are outside the timer. The benchmark checks active force bytes for 16 ticks before timing and compares flight state, queues, docks and accounting after each pair.

## Check a CPU change across workloads

On macOS, build a baseline and a candidate from their respective checkouts with the same compiler and flags. Choose the seed after freezing the builds. For example, run the first command before editing the source and the rest after.

```sh
zig build-exe src/sweep.zig -Ofast -femit-bin=before
zig build-exe src/sweep.zig -Ofast -femit-bin=after
seed=$(python3 -c 'import secrets; print(secrets.randbits(32))')
python3 -B scripts/bench_sweep.py "$seed" ./before ./after > trials.csv
```

The [comparison](../scripts/bench_sweep.py) runs each case once per executable to warm up and check output. With two builds it then runs four timed pairs, reversing the order twice. Additional candidate paths are supported. Each build occupies every slot twice. Any change in sweep CSV bytes fails the comparison.

| Case | Worlds per command | Demand per minute | Coverage |
| --- | ---: | --- | --- |
| [Control](https://github.com/paulbalaji/airspace/issues/275) | 480 | 900 and 2,400 | All cities and policies, calm and storm, seeds 42 and 43 |
| Light, medium and heavy | 180 each | One rate each from 100 to 600, 1,000 to 3,000 and 4,500 to 7,500 | All cities, policies and winds |
| One world per city | 1 each | One sampled rate per city | Shuffled demand bands, sampled wind and policy |

Each case includes one simulated minute of warmup followed by two minutes in the worker pool or five in a single world. The clock includes startup, warmup and CSV output. The CSV records the suite seed, exact arguments, binary and output hashes, wall time, CPU time and peak RSS. Build zero is the baseline. Each stderr ratio is the median of baseline time divided by candidate time within each block.

Keep power settings and other work constant. Inspect regressions by case. Reuse the seed to reproduce a result and draw another after changing the implementation. Repeating a timing does not add independent demand samples. These cases cover Metro CPU runs. Use the separate fleet, Metal and viewer checks for other paths.

## Compare Macs

On a clean checkout run `python3 scripts/scale.py > scale.csv` on each Mac. Compare with `python3 scripts/scale.py --compare pro.csv studio.csv`. Match power and thermal conditions. The script verifies complete trials, identical revisions, Zig versions and output hashes.

Each timed sweep comprises 30 two-minute Metro runs, seeds 42 to 46, all policies, calm weather and 6,000 orders/min. The comparison uses median wall time including startup and CSV output, peak resident memory over four trials and throughput per logical core. Compare equal worker counts as well as each host’s fastest count.

## Check flight separation

With the macOS SDK installed, run `zig build audit -Doptimize=fast`. It replays 15 minutes of Metro and checks every airborne pair at every 250 ms tick, independently of the spatial hash. A breach prints the tick and both aircraft IDs and fails the command. This checks simulated positions at tick boundaries. It cannot detect a crossing between ticks.

Pass `auto`, `cpu` or `metal` and a [recording scenario](viewer.md#save-a-run), for example `zig build audit -Doptimize=fast -- auto lisbon`. Auto uses Metal from 128 airborne drones when available at startup.

## First 74 revisions

[Adding repulsion](https://github.com/paulbalaji/airspace/pull/20) took the 6,000-drone simulation from **2.15×** at commit 30 to **0.23×** at commit 31. By [commit 74](https://github.com/paulbalaji/airspace/pull/122), after [parallel scans](https://github.com/paulbalaji/airspace/pull/22) and [parallel movement](https://github.com/paulbalaji/airspace/pull/39), it reached **0.66×** the original speed, or **2.88×** the first version with repulsion.

The [chart](throughput.svg) and [raw timings](throughput.csv) cover the original compiler series. Run these commands from the repository root in a full clone.

Each bar divides the first commit’s median wall time by the median at that revision. Six trials per revision ran in alternating order on a 15-core Apple M5 Pro with macOS 27.3 and Zig 0.16.0 ReleaseFast. The report includes startup and CSV output. The five-depot simulation times 300 simulated seconds after warmup. Both use the CPU. The inputs stayed fixed but steering changed delivery outcomes.

```sh
python3 -m pip install --target .tools/v16 ziglang==0.16.0
PATH="$PWD/.tools/v16/ziglang:$PATH" python3 scripts/bench_history.py
```
