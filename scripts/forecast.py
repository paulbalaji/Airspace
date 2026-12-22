"""Score five-minute Metro eviction forecasts on held-out seeds."""
import csv
from bisect import bisect_left, insort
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


def samples(training):
    # Sort by the last arrival count for each history length. Zero-pad both
    # sides of early comparisons so all distances use the same four terms.
    result = {}
    for size in range(1, 5):
        rows = []
        for seed, history in training.items():
            for w in range(size, len(history)):
                a, b, c, d = [0] * (4 - size) + history[w - size:w]
                rows.append((d, a, b, c, seed, w))
        result[size] = sorted(rows)
    return result


def neighbours(training, past):
    recent = past[-4:]
    a, b, c, d = [0] * (4 - len(recent)) + recent
    rows = training[len(recent)]
    pivot = bisect_left(rows, (d,))
    best = []
    for indices in (range(pivot, len(rows)), range(pivot - 1, -1, -1)):
        for i in indices:
            last, x, y, z, seed, w = rows[i]
            delta = (last - d) * (last - d)
            # This term alone rules out the rest of this side. Keep ties
            # for exact ordering by seed and window.
            if len(best) == 5 and delta > best[-1][0]:
                break
            dx, dy, dz = x - a, y - b, z - c
            insort(best, (delta + dx * dx + dy * dy + dz * dz, seed, w))
            if len(best) > 5:
                best.pop()
    return [(seed, w) for _, seed, w in best]


def evaluate(rows, output):
    seeds, arrivals, drops = observations(rows)
    train, test = seeds[:len(seeds) // 2], seeds[len(seeds) // 2:]
    writer = csv.writer(output, lineterminator="\n")
    writer.writerow(["scenario", "seed", "forecasts", "mean_mae", "last_mae",
                     "median_mae", "clock_median_mae", "neighbours_mae"])
    for scenario in SCENARIOS:
        errors = {seed: [] for seed in test}
        for depot in DEPOTS:
            training = samples({s: arrivals[scenario, s, depot] for s in train})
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
