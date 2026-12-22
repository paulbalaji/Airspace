# Metro policy experiments

Run commands from the repository root with [Zig](../README.md#run-locally). This Lisbon sweep compares [six policies](model.md#queue-policies) over two seeds and two weather conditions, for 24 runs.

```sh
zig build sweep -Doptimize=fast -- 10 2 3000 calm,storm --city lisbon > study.csv
python3 scripts/policy.py < study.csv > held-out.csv
```

Pass measured minutes, seed count (starting at 42), comma-separated integer rates (0 to 7,500 orders/min) and weather (`calm`, `breeze`, `storm`). The optional fifth argument limits concurrent runs. By default each core can take one run. Use `1` for sequential runs with parallel movement on supported Macs.

- `--city` takes a lowercase [city ID](../src/data/README.md) without spaces. The default is `london`. Keep each CSV to one city and [fingerprint](../src/data/README.md#sweep-fingerprints).
- `--seed-start` changes the first seed. `--policies fcfs,rate` restricts policies in output order.
- `--warmup` runs each policy independently before measurement. Total duration cannot exceed 1,440 minutes. Queues, batteries and the clock continue across the boundary. Pending orders are queued or outbound.

Each world starts with full batteries and empty queues. Sweeps retain routing and lateral repulsion but skip altitude assignments. Use the [audit](throughput.md#check-flight-separation) for spacing. Output follows demand, weather, seed and policy order once all runs finish. Profit includes revenue and energy during the window. Wait and delivery means include the full history of completed orders. Check drops alongside them.

For the held-out comparison, supply all six policies and at least two seeds. Using the lower half of sorted seeds, rounded down, the script chooses the most profitable policy for each demand and weather combination, and one for the whole study. Ties follow policy order. It compares both choices on each remaining seed. The two-seed example only demonstrates the workflow.

## Resume an interrupted sweep

Outside London, start a fresh database for runs made with the new [battery limits](model.md#metro). Their fingerprints differ from earlier runs.

Keep the binary and database together. Repeat only the Python command after an interruption. Change the worker count (8 here) freely. A different binary, city, fingerprint or experiment needs a new database.

```sh
mkdir -p .tools/study
zig build-exe src/sweep.zig -Ofast -femit-bin=.tools/study/sweep
python3 scripts/resume.py .tools/study/sweep .tools/study/run.sqlite 10 30 900,1500,2400 calm 8 --seed-start 1000 --warmup 15 --policies fcfs,rate > window.csv
```

Each transaction covers up to 60 simulations or a whole seed if larger. Unfinished batches run again. Use `>` to replace the CSV. For [adaptive Metal](throughput.md#accelerate-a-sweep), run `zig build install-metal-sweep -Doptimize=fast`, substitute `zig-out/bin/metal-sweep` and omit the worker count.

## Dispatch after warmup

In this Metro experiment, Rate delivered more orders than FCFS at each tested load and earned more profit per incoming request. At 2,400 orders/min, the mean gain was £0.437 per request. Drops fell from 29.93 to 25.09 per 100 incoming requests.

Each run used 6,000 drones and calm weather. Each policy started with full batteries and empty queues, warmed up independently for 15 minutes, then ran for ten measured minutes. This measures the period after the two temporary closures. It does not establish that the network has reached equilibrium.

| Orders/min | FCFS (£/request) | Rate (£/request) | Paired difference (£/request) | Lower 95% | Upper 95% |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 900 | 2.6574 | 2.6762 | +0.0188 | +0.0161 | +0.0216 |
| 1,500 | 2.4058 | 2.5725 | +0.1667 | +0.1640 | +0.1695 |
| 2,400 | 1.8801 | 2.3173 | +0.4372 | +0.4345 | +0.4401 |

| Orders/min | FCFS drops/100 | Rate drops/100 | FCFS deliveries | Rate deliveries | FCFS wait (s) | Rate wait (s) |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 900 | 0.73 | 0.51 | 8,905 | 8,925 | 2.30 | 1.43 |
| 1,500 | 10.18 | 8.31 | 13,446 | 13,724 | 5.95 | 2.84 |
| 2,400 | 29.93 | 25.09 | 16,768 | 17,926 | 15.12 | 6.76 |

At 2,400 orders/min, unfinished orders increased by 5.9 on average for FCFS and by 7.1 for Rate. Neither policy drew down its backlog on average.

The denominator counts requests received during the measured window. Some deliveries and drops involve earlier requests. Wait includes only completed deliveries. Means give each seed equal weight. The intervals describe variation across synthetic demand seeds under these conditions.

### Reproduce

The published results used Zig 0.16.0. The commands below target Zig 0.17.1. The pilot used seeds 100 to 103 and FCFS only. Select the highest tested load with mean drops at or below 1 per 100 requests, the load closest to 10, and the lowest at or above 25. The selected loads had 0.695, 10.327 and 30.020 drops per 100 respectively.

```sh
zig build sweep -Doptimize=fast -- 10 4 300,600,900,1200,1500,1800,2100,2400,3000 calm --seed-start 100 --warmup 15 --policies fcfs > pilot.csv
zig build sweep -Doptimize=fast -- 10 30 900,1500,2400 calm --seed-start 1000 --warmup 15 --policies fcfs,rate > window.csv
python3 scripts/paired.py < window.csv > paired.csv
```

The comparison used fresh seeds 1000 to 1029 under each load. For each metric and load the script subtracts FCFS from Rate within each seed and resamples the 30 differences 10,000 times with seed 42. Bounds are the 2.5th and 97.5th percentiles of the resampled means, pointwise for each comparison.

## Demand by neighbourhood

```sh
zig build demand -Doptimize=fast -- 7000 30 > windows.csv
python3 scripts/forecast.py < windows.csv > forecasts.csv
```

Pass the first seed and seed count. FCFS and Rate see the same orders over two calm hours per scenario. Each five-minute window gives arrivals, evictions and final queue and flight counts per depot. Windows and depots start at zero.

- **constant** runs at 1,500 orders/min.
- **lunch** follows 750, 1,500, 2,250, 2,250, 1,500 and 750 orders/min in 20-minute blocks. The peak shifts by up to ten minutes either way in five-minute increments. Edge rates extend to fill the two hours.
- **burst** keeps 1,500 orders/min. For 20 minutes it redirects one quarter of address draws to the western or eastern four depots. Start time and direction use a separate random stream from order generation.

The forecast targets evictions per depot in the next five minutes. Seeds 7000 to 7014 train the estimates. Seeds 7015 to 7029 test them, with 920 forecasts per seed and scenario across both policies. The neighbour estimate matches up to four recent arrival counts at that depot to the five closest training windows by squared distance. It takes the median subsequent eviction count for that policy. All methods know the synthetic scenario.

| Evictions per depot per five minutes, mean absolute error | Training mean | Last count | Training median | Clock median | Neighbours |
| --- | ---: | ---: | ---: | ---: | ---: |
| Constant | 4.79 | 7.03 | 4.44 | **4.39** | 5.15 |
| Lunch | 55.29 | 19.10 | 48.80 | 24.85 | **15.91** |
| Burst | 15.98 | 10.97 | 12.38 | 12.61 | **7.35** |
