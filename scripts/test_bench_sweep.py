import csv
import io
import unittest
from collections import Counter
from pathlib import Path
from unittest.mock import patch

from bench_sweep import compare, orders, workloads
from policy import CITIES, POLICIES


class SweepBenchTest(unittest.TestCase):
    def test_fresh_conditions_and_stable_control(self):
        cases = list(workloads(702))
        self.assertEqual(cases, list(workloads(702)))
        other = list(workloads(703))
        self.assertEqual(cases[0], other[0])
        self.assertNotEqual(cases[1][2].split()[2], other[1][2].split()[2])
        for (_, count, args), (low, high) in zip(cases[1:4], [(100, 600), (1000, 3000), (4500, 7500)]):
            self.assertEqual(count, len(CITIES) * 3 * len(POLICIES))
            self.assertTrue(low <= int(args.split()[2]) <= high)
            self.assertIn("calm,breeze,storm", args)
            self.assertIn("--city all", args)
        self.assertCountEqual([args.split("--city ")[1].split()[0] for _, _, args in cases[4:]], CITIES)
        for _, count, args in cases[4:]:
            self.assertEqual(count, 1)
            self.assertIn(args.split()[-1], POLICIES)
            self.assertIn("--seed-start 702", args)

    def test_rotation(self):
        for n in (2, 3, 4):
            blocks = list(orders(n))
            for slot in zip(*blocks):
                self.assertEqual(Counter(slot), {i: 2 for i in range(n)})
            for i in range(1, n):
                self.assertEqual(sum(b.index(0) < b.index(i) for b in blocks), n)

    @patch("bench_sweep.workloads", return_value=[("fixture", 1, "args")])
    @patch("bench_sweep.measure")
    def test_excludes_warmup_and_rejects_late_changes(self, measure, _):
        exe = Path(__file__)
        sample = (b"minutes,seed,policy\n1,0,sjf\n", 10, 0.01, 2)
        measure.return_value = sample
        output = io.StringIO()
        with patch("sys.stderr", io.StringIO()):
            compare([exe, exe], 0, output)
        rows = list(csv.DictReader(io.StringIO(output.getvalue())))
        self.assertEqual(len(rows), 8)
        self.assertEqual({r["block"] for r in rows}, {"1", "2", "3", "4"})
        self.assertEqual(measure.call_count, 10)
        measure.side_effect = [sample] * 9 + [(sample[0].replace(b"sjf", b"llv"), 10, 0.01, 2)]
        output = io.StringIO()
        with self.assertRaisesRegex(ValueError, "output changed"):
            compare([exe, exe], 0, output)
        self.assertEqual(output.getvalue(), "")
