# Dispatch after warmup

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

## Reproduce

The published results used Zig 0.16.0. The commands below target Zig 0.17.1. The pilot used seeds 100 to 103 and FCFS only. Select the highest tested load with mean drops at or below 1 per 100 requests, the load closest to 10, and the lowest at or above 25. The selected loads had 0.695, 10.327 and 30.020 drops per 100 respectively.

```sh
zig build sweep -Doptimize=fast -- 10 4 300,600,900,1200,1500,1800,2100,2400,3000 calm --seed-start 100 --warmup 15 --policies fcfs > pilot.csv
zig build sweep -Doptimize=fast -- 10 30 900,1500,2400 calm --seed-start 1000 --warmup 15 --policies fcfs,rate > window.csv
python3 scripts/paired.py < window.csv > paired.csv
```

The comparison used fresh seeds 1000 to 1029 under each load. For each metric and load the script subtracts FCFS from Rate within each seed and resamples the 30 differences 10,000 times with seed 42. Bounds are the 2.5th and 97.5th percentiles of the resampled means, pointwise for each comparison.
