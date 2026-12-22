"""Score next-window Metro evictions on held-out demand seeds."""
import csv
from itertools import product
from statistics import fmean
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
        seed, depot, window, count, drops = (int(r[k]) for k in
            ("seed", "depot", "window", "arrivals", "evictions"))
        scenario, policy = r["scenario"], r["policy"]
        if (scenario not in SCENARIOS or policy not in POLICIES or depot not in DEPOTS
                or window not in WINDOWS or min(seed, count, drops) < 0):
            raise ValueError("invalid demand window")
        key = (scenario, seed, depot, window)
        if arrivals.setdefault(key, count) != count:
            raise ValueError("policies received different orders")
        seeds.add(seed)
        history = series.setdefault((scenario, seed, policy, depot), [None] * len(WINDOWS))
        if history[window] is not None:
            raise ValueError("duplicate demand window")
        history[window] = drops

    expected = len(seeds) * len(SCENARIOS) * len(POLICIES) * len(DEPOTS)
    if len(seeds) < 2 or len(series) != expected or any(None in y for y in series.values()):
        raise ValueError("need complete paired windows for at least two seeds")
    return sorted(seeds), series


def persistence(pairs):
    # Minimise sum |current - weight * previous| over consecutive deviations
    # from the training clock profile. Each ratio has weight |previous|.
    ratios = sorted((y / x, abs(x)) for x, y in pairs if x)
    half = sum(w for _, w in ratios) / 2
    for value, weight in ratios:
        half -= weight
        if half <= 0:
            return min(1, max(0, value))
    return 0


def evaluate(rows, output):
    seeds, data = observations(rows)
    train, test = seeds[:len(seeds) // 2], seeds[len(seeds) // 2:]
    writer = csv.writer(output, lineterminator="\n")
    writer.writerow(["scenario", "seed", "forecasts", "weight", "mean_mae", "last_mae",
                     "clock_mae", "adjusted_mae"])
    for scenario in SCENARIOS:
        profiles = {}
        pairs = []
        for policy, depot in product(POLICIES, DEPOTS):
            histories = [data[scenario, seed, policy, depot] for seed in train]
            clock = list(map(fmean, zip(*histories)))
            profiles[policy, depot] = clock, fmean(clock[1:])
            for history in histories:
                diff = [n - baseline for n, baseline in zip(history, clock)]
                pairs.extend(zip(diff, diff[1:]))
        weight = persistence(pairs)
        for seed in test:
            errors = []
            for (policy, depot), (clock, typical) in profiles.items():
                history = data[scenario, seed, policy, depot]
                for w in range(1, len(history)):
                    last = history[w - 1]
                    adjusted = max(0, clock[w] + weight * (last - clock[w - 1]))
                    forecasts = typical, last, clock[w], adjusted
                    errors.append([abs(history[w] - v) for v in forecasts])
            writer.writerow([scenario, seed, len(errors), weight, *map(fmean, zip(*errors))])


if __name__ == "__main__":
    try:
        evaluate(csv.DictReader(sys.stdin), sys.stdout)
    except (ValueError, KeyError, TypeError) as error:
        sys.exit(f"Invalid demand export: {error}")
