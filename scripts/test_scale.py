import csv
import io
import unittest

from scale import compare, worker_counts


def measurements(cores):
    return [dict(revision="a" * 40, zig="0.16.0", macos="27.3", chip="fixture",
                 cores=cores, memory_bytes=1024, sha256="b" * 64,
                 trial=trial, workers=n, wall_s=30 / n, peak_rss_bytes=100 + trial)
            for trial in range(1, 5) for n in worker_counts(cores)]


class ScaleTest(unittest.TestCase):
    def test_matched_workers_and_fastest_measured_setting(self):
        a, b = measurements(15), measurements(30)
        for row in b:
            if row["workers"] == 30:
                row["wall_s"] = [0.25, 1, 1, 9][row["trial"] - 1]
        out = io.StringIO()
        compare(a, b, out)
        rows = list(csv.DictReader(io.StringIO(out.getvalue())))
        self.assertEqual([r["candidate_workers"] for r in rows], ["1", "4", "8", "12", "15", "30"])
        self.assertEqual(rows[-1]["comparison"], "fastest")
        self.assertEqual(rows[-1]["speedup"], "2.000")
        self.assertEqual(rows[-1]["candidate_peak_rss_bytes"], "104")
        self.assertEqual(rows[-1]["candidate_sim_h_per_wall_h_per_core"], "120.00")

    def test_bad_inputs_never_emit_a_speedup(self):
        a = measurements(15)
        for rows in (a[:-1], a + [a[0]], [dict(r, revision="c" * 40) for r in a],
                     [dict(r, revision=r["revision"] + "-dirty") for r in a],
                     [dict(r, sha256="d" * 64) for r in a],
                     [dict(a[0], wall_s="NaN"), *a[1:]], [dict(a[0], chip="other"), *a[1:]]):
            out = io.StringIO()
            with self.assertRaises(ValueError):
                compare(a, rows, out)
            self.assertEqual(out.getvalue(), "")
