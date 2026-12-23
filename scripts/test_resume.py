import io
import sqlite3
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from policy import CITIES
from resume import arguments, resume


class ResumeTest(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        exe = Path(root.name) / "sweep"
        exe.write_bytes(b"first build")
        self.args = arguments([str(exe), "unused", "1", "11", "50,300", "calm", "1",
                               "--seed-start", "91", "--policies", "rate,fcfs,split"])
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.output = io.BytesIO()

    @staticmethod
    def rows(start, count, city="london", fingerprint="0123456789abcdef"):
        header = b"orders_per_min,seed,policy,city,scenario_fingerprint\n"
        return header + b"".join(f"{rate},{seed},{policy},{city},{fingerprint}\n".encode()
                                 for rate in [50, 300] for seed in range(start, start + count)
                                 for policy in ["rate", "fcfs", "split"])

    @patch("resume.subprocess.check_output")
    def test_final_batch_interrupt_then_resume_on_more_workers(self, run):
        run.side_effect = [self.rows(91, 10), KeyboardInterrupt(), self.rows(101, 1)]
        with self.assertRaises(KeyboardInterrupt):
            resume(self.args, self.db, self.output)
        self.assertEqual(self.output.getvalue(), b"")
        self.args.workers = 8
        resume(self.args, self.db, self.output)
        self.assertEqual(run.call_count, 3)
        self.assertEqual(run.call_args.args[0][5:8], ["8", "--seed-start", "101"])
        self.assertEqual(run.call_args.args[0][-2:], ["--city", "london"])
        self.assertEqual(self.output.getvalue(), self.rows(91, 11))
        resume(self.args, self.db, io.BytesIO())
        self.assertEqual(run.call_count, 3)

    def all_cities(self, seed, count=1, cities=CITIES):
        header, _, _ = self.rows(seed, count).partition(b"\n")
        return header + b"\n" + b"".join(
            self.rows(seed, count, city, f"{i:016x}").partition(b"\n")[2]
            for i, city in enumerate(cities))

    @patch("resume.subprocess.check_output")
    def test_all_cities_commit_one_seed_and_restore_city_order(self, run):
        self.args.city = "all"
        self.args.seeds = 2
        run.side_effect = [self.all_cities(91), KeyboardInterrupt(), self.all_cities(92)]
        with self.assertRaises(KeyboardInterrupt):
            resume(self.args, self.db, self.output)
        self.assertEqual(self.output.getvalue(), b"")
        self.assertEqual(self.db.execute("SELECT count(*) FROM results").fetchone()[0], 20)
        self.args.workers = 4
        resume(self.args, self.db, self.output)
        self.assertEqual(run.call_count, 3)
        self.assertEqual(run.call_args.args[0][5:8], ["4", "--seed-start", "92"])
        self.assertEqual(run.call_args.args[0][-2:], ["--city", "all"])
        self.assertEqual(self.output.getvalue(), self.all_cities(91, 2))
        self.args.city = "london"
        with self.assertRaisesRegex(ValueError, "workload"):
            resume(self.args, self.db, io.BytesIO())

    @patch("resume.subprocess.check_output")
    def test_all_cities_rejects_reordering_and_late_fingerprint_change(self, run):
        self.args.city = "all"
        self.args.seeds = 2
        run.return_value = self.all_cities(91, cities=CITIES[::-1])
        with self.assertRaisesRegex(ValueError, "scenario"):
            resume(self.args, self.db, self.output)
        second = self.all_cities(92)
        run.side_effect = [self.all_cities(91), second.replace(b"0000000000000009", b"f" * 16), second]
        with self.assertRaisesRegex(ValueError, "scenario"):
            resume(self.args, self.db, self.output)
        self.assertEqual(self.output.getvalue(), b"")
        resume(self.args, self.db, self.output)
        self.assertEqual(self.output.getvalue(), self.all_cities(91, 2))

    @patch("resume.subprocess.check_output")
    def test_city_and_fingerprint_must_match_saved_batches(self, run):
        self.args.city = "lisbon"
        run.side_effect = [self.rows(91, 10, "lisbon"), self.rows(101, 1, "lisbon", "a" * 16),
                           self.rows(101, 1, "lisbon")]
        with self.assertRaisesRegex(ValueError, "scenario"):
            resume(self.args, self.db, self.output)
        self.assertEqual(run.call_args.args[0][-2:], ["--city", "lisbon"])
        self.args.city = "london"
        with self.assertRaisesRegex(ValueError, "workload"):
            resume(self.args, self.db, self.output)
        self.assertEqual(run.call_count, 2)
        self.assertEqual(self.output.getvalue(), b"")
        self.args.city = "lisbon"
        resume(self.args, self.db, self.output)
        self.assertEqual(self.output.getvalue(), self.rows(91, 11, "lisbon"))

    @patch("resume.subprocess.check_output")
    def test_rejects_wrong_missing_or_mixed_scenario_in_first_batch(self, run):
        self.args.seeds = 1
        rows = self.rows(91, 1)
        for bad in (self.rows(91, 1, "lisbon"), self.rows(91, 1, fingerprint=""),
                    rows.replace(b"0123456789abcdef", b"a" * 16, 1),
                    b"header\n" + b"legacy\n" * 6):
            run.return_value = bad
            with self.assertRaises(ValueError):
                resume(self.args, self.db, self.output)
        self.assertEqual(self.output.getvalue(), b"")

    @patch("resume.subprocess.check_output")
    def test_reject_partial_output_changed_inputs_or_damaged_rows(self, run):
        self.args.seeds = 1
        run.side_effect = [b"header\n", self.rows(91, 1)]
        with self.assertRaises(ValueError):
            resume(self.args, self.db, self.output)
        resume(self.args, self.db, io.BytesIO())
        self.args.warmup = 1
        with self.assertRaises(ValueError):
            resume(self.args, self.db, self.output)
        self.args.warmup = 0
        self.args.sweep.write_bytes(b"second build")
        with self.assertRaises(ValueError):
            resume(self.args, self.db, self.output)
        self.args.sweep.write_bytes(b"first build")
        with self.db:
            self.db.execute("UPDATE results SET body=x'00' WHERE cell=1")
        with self.assertRaises(ValueError):
            resume(self.args, self.db, self.output)
        self.assertEqual(self.output.getvalue(), b"")
        self.assertEqual(run.call_count, 2)

    @patch("resume.subprocess.check_output")
    def test_batch_holds_a_writer_lock_and_commits_every_condition_together(self, run):
        path = self.args.sweep.with_name("locked.sqlite")
        with sqlite3.connect(path) as db:
            self.addCleanup(db.close)
            other = sqlite3.connect(path, timeout=0)
            self.addCleanup(other.close)

            def simulate(command):
                with self.assertRaisesRegex(sqlite3.OperationalError, "locked"):
                    other.execute("BEGIN IMMEDIATE")
                if command[7] == "101":
                    db.execute("CREATE TRIGGER stop BEFORE INSERT ON results WHEN NEW.cell=1 "
                               "BEGIN SELECT RAISE(ABORT, 'failure'); END")
                    return self.rows(101, 1)
                return self.rows(91, 10)

            run.side_effect = simulate
            with self.assertRaisesRegex(sqlite3.IntegrityError, "failure"):
                resume(self.args, db, self.output)
            self.assertEqual(self.output.getvalue(), b"")
            self.assertEqual(other.execute("SELECT offset, cell FROM results ORDER BY cell").fetchall(),
                             [(0, 0), (0, 1)])
