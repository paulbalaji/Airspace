import csv
import io
from itertools import product
import unittest

from forecast import DEPOTS, POLICIES, SCENARIOS, WINDOWS, evaluate, neighbours


def windows():
    for scenario, seed, policy, depot, w in product(SCENARIOS, (10, 11, 20, 21), POLICIES, DEPOTS, WINDOWS):
        yield dict(scenario=scenario, seed=seed, policy=policy, depot=depot, window=w,
                   arrivals=40, evictions=w + {10: 0, 11: 2, 20: 4, 21: 8}[seed])


class ForecastTest(unittest.TestCase):
    def test_training_excludes_whole_test_seeds(self):
        out = io.StringIO()
        evaluate(reversed(list(windows())), out)
        rows = list(csv.DictReader(io.StringIO(out.getvalue())))
        self.assertEqual([int(r["seed"]) for r in rows], [20, 21] * 3)
        for r in rows:
            self.assertEqual(int(r["forecasts"]), 920)
            self.assertEqual(float(r["last_mae"]), 1)
            self.assertEqual(float(r["mean_mae"]), float(r["median_mae"]))
            self.assertEqual(float(r["clock_median_mae"]), 3 if r["seed"] == "20" else 7)

    def test_matches_past_arrivals_even_when_the_peak_moves(self):
        training = {seed: [3, 5, 10, 8, seed] for seed in range(5)}
        self.assertEqual(neighbours(training, [99, 3, 5, 10, 8]), [(s, 4) for s in range(5)])
        self.assertEqual(neighbours(training, [3]), [(s, 1) for s in range(5)])

    def test_rejects_incomplete_and_unpaired_exports_before_writing(self):
        rows = list(windows())
        changed = dict(rows[0], arrivals=11)
        for data in (rows[:-1], rows + rows[:1], [changed] + rows[1:]):
            out = io.StringIO()
            with self.assertRaises(ValueError):
                evaluate(data, out)
            self.assertEqual(out.getvalue(), "")
