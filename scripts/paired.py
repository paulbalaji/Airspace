"""Compare dispatch policies against FCFS on matched Metro sweep seeds."""
import csv
import math
import random
from statistics import fmean, quantiles
import sys

from policy import SCENARIO, scenario

METRICS = ("gbp_per_request", "drops_per_100_requests", "delivered", "mean_delivery_s", "mean_wait_s")


def compare(rows, output):
    cases = {}
    seeds, policies, windows = set(), set(), set()
    for row in rows:
        seed = int(row["seed"])
        policy = row["policy"]
        warmup = int(row.get("warmup_minutes", 0))
        windows.add((warmup, int(row["minutes"]), scenario(row)))
        seeds.add(seed)
        policies.add(policy)
        case = int(row["orders_per_min"]), row["weather"]
        trial = cases.setdefault(case, {}).setdefault(seed, {})
        if policy in trial:
            raise ValueError(f"duplicate {policy} under {case}, seed {seed}")
        requested, dropped, delivered = (int(row[k]) for k in ("requested", "dropped", "delivered"))
        if requested <= 0 or delivered <= 0:
            raise ValueError("profit per request and mean times require requests and completions")
        if warmup and int(row["pending_start"]) + requested != dropped + delivered + int(row["pending_end"]):
            raise ValueError("inconsistent order balance")
        values = (float(row["profit_gbp"]) / requested, 100 * dropped / requested, delivered,
                  float(row["mean_delivery_s"]), float(row["mean_wait_s"]))
        if not all(map(math.isfinite, values)):
            raise ValueError("nonfinite metric")
        trial[policy] = requested, values

    if len(windows) != 1 or len(seeds) < 2 or "fcfs" not in policies or len(policies) < 2:
        raise ValueError("need matching scenarios and windows, multiple seeds and FCFS plus another policy")
    for case, trials in cases.items():
        if trials.keys() != seeds:
            raise ValueError(f"missing seeds under {case}")
        for seed, trial in trials.items():
            if trial.keys() != policies or len({n for n, _ in trial.values()}) != 1:
                raise ValueError(f"unpaired policies or demand under {case}, seed {seed}")

    writer = csv.writer(output, lineterminator="\n")
    warmup, minutes, location = windows.pop()
    writer.writerow(["warmup_minutes", "minutes", "orders_per_min", "weather", "policy", "seeds",
                     "metric", "fcfs_mean", "policy_mean", "mean_difference", "lower_95", "upper_95",
                     *(SCENARIO if location else ())])
    for case, trials in sorted(cases.items()):
        for policy in sorted(policies - {"fcfs"}):
            for i, metric in enumerate(METRICS):
                baseline, candidate = zip(*[(trials[s]["fcfs"][1][i], trials[s][policy][1][i])
                                            for s in sorted(seeds)])
                deltas = [b - a for a, b in zip(baseline, candidate)]
                # Reuse the same whole-seed resamples across all metrics and conditions.
                rng = random.Random(42)
                means = (fmean(rng.choices(deltas, k=len(seeds))) for _ in range(10000))
                limits = quantiles(means, n=40, method="inclusive")
                writer.writerow([warmup, minutes, *case, policy, len(seeds), metric, fmean(baseline),
                                 fmean(candidate), fmean(deltas), limits[0], limits[-1], *location])


if __name__ == "__main__":
    try:
        compare(csv.DictReader(sys.stdin), sys.stdout)
    except (ValueError, TypeError, KeyError) as error:
        sys.exit(f"Invalid paired sweep: {error}")
