import csv
import io
import unittest

from paired import compare


def samples():
    for seed in (10, 11, 12):
        for policy in ("fcfs", "rate"):
            bonus = int(policy == "rate")
            yield dict(minutes=10, warmup_minutes=15, orders_per_min=100, weather="calm", seed=seed,
                       policy=policy, requested=100, pending_start=3, pending_end=1,
                       delivered=90 + bonus, dropped=12 - bonus, profit_gbp=100 * (seed + bonus),
                       mean_wait_s=seed * bonus, mean_delivery_s=20)


class PairedTest(unittest.TestCase):
    def test_resamples_paired_seeds_and_preserves_difference_sign(self):
        rows = [dict(r, city="lisbon", scenario_fingerprint="0123456789abcdef") for r in samples()]
        a, b = io.StringIO(), io.StringIO()
        compare(rows, a)
        compare(reversed(rows), b)
        self.assertEqual(a.getvalue(), b.getvalue())
        metrics = {r["metric"]: r for r in csv.DictReader(io.StringIO(a.getvalue()))}
        self.assertEqual({(r["city"], r["scenario_fingerprint"]) for r in metrics.values()},
                         {("lisbon", "0123456789abcdef")})
        # Raw values vary by seed, but every paired profit difference is exactly one.
        profit = metrics["gbp_per_request"]
        self.assertEqual([float(profit[k]) for k in ("mean_difference", "lower_95", "upper_95")], [1, 1, 1])
        self.assertEqual(float(metrics["drops_per_100_requests"]["mean_difference"]), -1)
        self.assertEqual(float(metrics["delivered"]["mean_difference"]), 1)
        self.assertEqual(float(metrics["mean_wait_s"]["lower_95"]), 10)
        self.assertEqual(float(metrics["mean_wait_s"]["upper_95"]), 12)

    def test_rejects_invalid_or_unmatched_windows_before_writing(self):
        rows = list(samples())
        tagged = [dict(r, city="london", scenario_fingerprint="a" * 16) for r in rows]
        for bad in (rows[:-1], rows + rows[:1], rows[:2], rows[1::2],
                    tagged[:2] + rows[2:],
                    [dict(r, city="lisbon") for r in tagged[:2]] + tagged[2:],
                    [dict(r, scenario_fingerprint="b" * 16) for r in tagged[:2]] + tagged[2:],
                    [dict(rows[0], requested=101, pending_end=2)] + rows[1:],
                    [dict(rows[0], pending_end=3)] + rows[1:],
                    [dict(rows[0], warmup_minutes=2)] + rows[1:],
                    [dict(rows[0], profit_gbp="nan")] + rows[1:],
                    [dict(rows[0], delivered=0)] + rows[1:]):
            output = io.StringIO()
            with self.assertRaises(ValueError):
                compare(bad, output)
            self.assertEqual(output.getvalue(), "")
