"""Compare a demand and weather lookup table with the best fixed dispatch policy."""
import argparse
import csv
from decimal import Decimal, InvalidOperation
import re
import sys

POLICIES = ("fcfs", "sjf", "llv", "split", "rate", "hrrn")
METRICS = ("profit_gbp", "delivered", "dropped", "mean_wait_s")
CITIES = ("london", "lisbon", "newyork", "singapore", "sydney", "capetown",
          "toronto", "buenosaires", "tokyo", "barcelona")
SCENARIO = ("city", "scenario_fingerprint")


def scenario(row):
    if None in row:
        raise ValueError("unexpected extra sweep fields")
    # Older London exports have neither column. Keep those studies separate.
    if "city" not in row and "scenario_fingerprint" not in row:
        return ()
    city, fingerprint = row.get("city"), row.get("scenario_fingerprint")
    if city not in CITIES or not re.fullmatch("[0-9a-f]{16}", fingerprint or ""):
        raise ValueError("invalid city or scenario fingerprint")
    return city, fingerprint


def compare(rows):
    trials = {}
    seeds, conditions, durations = set(), set(), set()
    for row in rows:
        seed = int(row["seed"])
        condition = int(row["orders_per_min"]), row["weather"]
        durations.add((int(row["minutes"]), int(row.get("warmup_minutes", 0)), scenario(row)))
        seeds.add(seed)
        conditions.add(condition)
        policies = trials.setdefault((seed, condition), {})
        policy = row["policy"]
        if policy in policies:
            raise ValueError(f"duplicate {policy} for seed {seed}, {condition}")
        metrics = {key: Decimal(row[key]) for key in METRICS}
        if not all(x.is_finite() for x in metrics.values()):
            raise ValueError("nonfinite metric")
        metrics["requested"] = int(row["requested"])
        policies[policy] = metrics

    if len(seeds) < 2 or len(durations) != 1:
        raise ValueError("need at least two seeds with matching scenarios and durations")
    if len(trials) != len(seeds) * len(conditions):
        raise ValueError("each seed must cover the same demand and weather conditions")
    for key, policies in trials.items():
        if policies.keys() != set(POLICIES) or len({row["requested"] for row in policies.values()}) != 1:
            raise ValueError(f"expected six policies with matched demand for {key}")

    # Hold out whole seeds. Each policy has the same number of training runs,
    # so total and mean profit have the same winner. Ties follow POLICIES.
    seeds = sorted(seeds)
    train, test = seeds[:len(seeds) // 2], seeds[len(seeds) // 2:]

    def winner(cases):
        def profit(policy):
            return sum(trials[seed, case][policy]["profit_gbp"] for seed in train for case in cases)
        return max(POLICIES, key=profit)

    fixed = winner(conditions)
    table = {case: winner([case]) for case in sorted(conditions)}
    minutes, warmup, location = durations.pop()
    extra = [warmup] if warmup else []
    header = (["minutes", "seed", "orders_per_min", "weather", "fixed", "selected"] +
              [f"{choice}_{key}" for key in METRICS for choice in ("fixed", "selected")] +
              (["warmup_minutes"] if warmup else []) + (list(SCENARIO) if location else []))
    results = []
    for seed in test:
        for case, selected in table.items():
            scores = trials[seed, case]
            results.append([minutes, seed, *case, fixed, selected] +
                            [scores[p][key] for key in METRICS for p in (fixed, selected)] + extra + list(location))

    return header, results, (minutes, warmup, seeds, conditions)


def evaluate(rows, output, *, all_cities=False):
    writer = csv.writer(output, lineterminator="\n")
    if not all_cities:
        header, results, _ = compare(rows)
    else:
        cities = {city: [] for city in CITIES}
        for row in rows:
            tag = scenario(row)
            if not tag:
                raise ValueError("expected a city and fingerprint on every row")
            cities[tag[0]].append(row)
        results = []
        grid = None
        for city, group in cities.items():
            if not group:
                raise ValueError(f"missing city: {city}")
            header, values, current = compare(group)
            if grid is not None and current != grid:
                raise ValueError(f"different seeds, conditions or durations for {city}")
            grid = current
            results.extend(values)
    writer.writerow(header)
    writer.writerows(results)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--all-cities", action="store_true", help="fit a separate policy table per Metro city")
    args = parser.parse_args()
    try:
        evaluate(csv.DictReader(sys.stdin), sys.stdout, all_cities=args.all_cities)
    except (ValueError, InvalidOperation, TypeError, KeyError) as error:
        sys.exit(f"Invalid sweep CSV: {error}")
