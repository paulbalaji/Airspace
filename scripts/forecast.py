"""Score five-minute Metro eviction forecasts on held-out seeds."""
import csv
from heapq import nsmallest
from statistics import fmean, median
import sys

SCENARIOS = ("constant", "lunch", "burst")
POLICIES = ("fcfs", "rate")
DEPOTS = range(20)
WINDOWS = range(24)


def observations(rows):
    series = {}
    seeds = set()
    arrivals = {}
    for r in rows:
        seed, depot, window = (int(r[k]) for k in ("seed", "depot", "window"))
        count, drops = int(r["arrivals"]), int(r["evictions"])
        scenario, policy = r["scenario"], r["policy"]
        if (scenario not in SCENARIOS or policy not in POLICIES or depot not in DEPOTS
                or window not in WINDOWS or min(seed, count, drops) < 0):
            raise ValueError("invalid demand window")
        key = (scenario, seed, depot)
        demand = arrivals.setdefault(key, [None] * len(WINDOWS))
        if demand[window] is not None and demand[window] != count:
            raise ValueError("policies received different orders")
        demand[window] = count
        seeds.add(seed)
        history = series.setdefault((*key, policy), [None] * len(WINDOWS))
        if history[window] is not None:
            raise ValueError("duplicate demand window")
        history[window] = drops

    expected = len(seeds) * len(SCENARIOS) * len(POLICIES) * len(DEPOTS)
    if len(seeds) < 2 or len(series) != expected or any(None in y for y in series.values()):
        raise ValueError("need complete paired windows for at least two seeds")
    return sorted(seeds), arrivals, series


def neighbours(training, past):
    # Compare up to 20 minutes of completed windows. The target window's
    # arrivals are unknown. Match the same depot even when a peak shifts.
    recent = past[-4:]
    candidates = []
    for seed, history in training.items():
        for w in range(len(recent), len(history)):
            sample = history[w - len(recent):w]
            distance = sum((a - b) ** 2 for a, b in zip(recent, sample))
            candidates.append((distance, seed, w))
    return [(seed, w) for _, seed, w in nsmallest(5, candidates)]


def evaluate(rows, output):
    seeds, arrivals, drops = observations(rows)
    train, test = seeds[:len(seeds) // 2], seeds[len(seeds) // 2:]
    writer = csv.writer(output, lineterminator="\n")
    writer.writerow(["scenario", "seed", "forecasts", "mean_mae", "last_mae",
                     "median_mae", "clock_median_mae", "neighbours_mae"])
    for scenario in SCENARIOS:
        errors = {seed: [] for seed in test}
        for depot in DEPOTS:
            training = {s: arrivals[scenario, s, depot] for s in train}
            profiles = {}
            for policy in POLICIES:
                histories = [drops[scenario, s, depot, policy] for s in train]
                targets = [n for history in histories for n in history[1:]]
                profiles[policy] = fmean(targets), median(targets), list(map(median, zip(*histories)))
            for seed in test:
                demand = arrivals[scenario, seed, depot]
                for w in WINDOWS[1:]:
                    matches = neighbours(training, demand[:w])
                    for policy, (mean, typical, clock) in profiles.items():
                        history = drops[scenario, seed, depot, policy]
                        nearest = median(drops[scenario, s, depot, policy][i] for s, i in matches)
                        forecasts = mean, history[w - 1], typical, clock[w], nearest
                        errors[seed].append([abs(history[w] - v) for v in forecasts])
        for seed, trials in errors.items():
            writer.writerow([scenario, seed, len(trials), *map(fmean, zip(*trials))])


if __name__ == "__main__":
    try:
        evaluate(csv.DictReader(sys.stdin), sys.stdout)
    except (ValueError, KeyError, TypeError) as error:
        sys.exit(f"Invalid demand export: {error}")
