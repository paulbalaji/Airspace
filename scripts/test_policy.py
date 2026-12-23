import csv
import io
import unittest

from policy import CITIES, POLICIES, evaluate


def samples():
    for seed in (5, 8, 12, 15):
        for rate in (200, 6000):
            for policy in POLICIES:
                profit = {"fcfs": 10, "sjf": 18 if rate == 200 else 0}.get(policy, 1)
                # The best choice on held-out data disagrees with training.
                if seed >= 12 and policy == "hrrn":
                    profit = 100
                yield dict(seed=seed, orders_per_min=rate, weather="storm", policy=policy,
                           minutes=10, requested=100, delivered=80, dropped=10,
                           profit_gbp=profit, mean_wait_s=4)


class PolicyTest(unittest.TestCase):
    def test_holds_out_whole_seeds(self):
        output = io.StringIO()
        evaluate(reversed(list(samples())), output)
        rows = list(csv.DictReader(io.StringIO(output.getvalue())))
        self.assertNotIn("city", rows[0])
        self.assertEqual([r["seed"] for r in rows], ["12", "12", "15", "15"])
        self.assertEqual([r["fixed"] for r in rows], ["fcfs"] * 4)
        self.assertEqual([r["selected"] for r in rows], ["sjf", "fcfs"] * 2)
        self.assertEqual([r["selected_profit_gbp"] for r in rows], ["18", "10"] * 2)

    def test_splits_weather_and_breaks_ties_in_policy_order(self):
        rows = [dict(r, city="lisbon", scenario_fingerprint="0123456789abcdef", warmup_minutes=15)
                for r in samples()]
        calm = [dict(r, weather="calm", profit_gbp=1) for r in rows]
        output = io.StringIO()
        evaluate(rows + calm, output)
        results = list(csv.DictReader(io.StringIO(output.getvalue())))
        self.assertEqual([r["selected"] for r in results[:4]], ["fcfs", "sjf", "fcfs", "fcfs"])
        self.assertEqual({(r["warmup_minutes"], r["city"], r["scenario_fingerprint"]) for r in results},
                         {("15", "lisbon", "0123456789abcdef")})

    def test_rejects_invalid_metadata_and_different_holdout_scenarios(self):
        tag = dict(city="london", scenario_fingerprint="0123456789abcdef")
        for bad in (dict(city="london"), dict(scenario_fingerprint="0" * 16), dict(tag, city="unknown"),
                    dict(tag, scenario_fingerprint="0" * 15), dict(tag, scenario_fingerprint="A" * 16),
                    dict(tag, scenario_fingerprint="x" * 16), {None: ["lisbon", "0" * 16]}):
            with self.assertRaises(ValueError):
                evaluate(({**r, **bad} for r in samples()), io.StringIO())
        for other in ({}, dict(tag, city="lisbon"), dict(tag, scenario_fingerprint="b" * 16)):
            rows = [dict(r, **(tag if r["seed"] < 12 else other)) for r in samples()]
            with self.assertRaisesRegex(ValueError, "matching scenarios"):
                evaluate(rows, io.StringIO())

    def test_rejects_unpaired_runs(self):
        rows = list(samples())
        for bad in (rows[:-1], rows[:-6], rows + rows[:1], rows[:12],
                    [dict(rows[0], warmup_minutes=15)] + rows[1:],
                    [dict(rows[0], minutes=1)] + rows[1:],
                    [dict(rows[0], profit_gbp="NaN")] + rows[1:],
                    [dict(rows[0], requested=99)] + rows[1:]):
            with self.assertRaises(ValueError):
                evaluate(bad, io.StringIO())

    def test_each_city_trains_on_its_own_seeds_and_conditions(self):
        rows = [dict(r, city=city, scenario_fingerprint=f"{i:016x}")
                for i, city in enumerate(CITIES) for r in samples()]
        for row in rows:
            if row["city"] == "lisbon" and row["policy"] == "rate":
                row["profit_gbp"] = 50
        output = io.StringIO()
        evaluate(reversed(rows), output, all_cities=True)
        results = list(csv.DictReader(io.StringIO(output.getvalue())))
        self.assertEqual([r["city"] for r in results], [city for city in CITIES for _ in range(4)])
        self.assertEqual({r["fixed"] for r in results if r["city"] == "lisbon"}, {"rate"})
        self.assertEqual({r["fixed"] for r in results if r["city"] != "lisbon"}, {"fcfs"})
        self.assertEqual({r["seed"] for r in results}, {"12", "15"})

        for bad in (list(samples()), rows[:-24], rows[:-1], rows + rows[:1],
                    [dict(rows[0], scenario_fingerprint="a" * 16)] + rows[1:],
                    [dict(r, seed=99) if r["city"] == "lisbon" and r["seed"] == 5 else r for r in rows],
                    [r for r in rows if r["city"] != "lisbon" or r["orders_per_min"] == 200]):
            output = io.StringIO()
            with self.assertRaises(ValueError):
                evaluate(bad, output, all_cities=True)
            self.assertEqual(output.getvalue(), "")
