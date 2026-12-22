"""Rerun the two original London workloads at selected first-parent commits."""
import csv
import io
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def measure(directory):
    start = time.perf_counter_ns()
    report = subprocess.check_output([directory / "compare"])
    elapsed = (time.perf_counter_ns() - start) / 1e6
    rows = list(csv.DictReader(io.StringIO(report.decode())))
    demand = [(r["load_x"], r["policy"], r["requests_count"]) for r in rows]
    assert len(rows) == 36 and report == (directory / "docs/comparison.csv").read_bytes()
    fleet = list(csv.DictReader(io.StringIO(output(directory / "bench"))))[-1]
    assert (fleet["fleet"], fleet["orders_per_min"], fleet["ticks"]) == ("6000", "6000", "1200")
    return demand, fleet["mean_airborne"], fleet["delivered"], elapsed, float(fleet["wall_ms"])


def main(root):
    assert output("zig", "version") == "0.16.0"
    history = output("git", "rev-list", "--first-parent", "--reverse", "bd82d85").splitlines()
    points = [1, 15, 16, 30, 31, 33, 43, 74]
    for i in points:
        rev = history[i - 1]
        print(i, rev, file=sys.stderr, flush=True)
        path = root / str(i)
        path.mkdir()
        archive = subprocess.check_output(["git", "archive", rev, "src", "docs/comparison.csv"])
        subprocess.run(["tar", "xf", "-"], input=archive, cwd=path, check=True)
        for command in ("compare", "bench"):
            subprocess.run(["zig", "build-exe", f"src/{command}.zig", "-OReleaseFast",
                            f"-femit-bin={command}"], cwd=path, check=True)

    controls = {i: measure(root / str(i))[:3] for i in points}
    assert all(v[0] == controls[1][0] for v in controls.values())
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["commit", "revision", "trial", "mean_airborne", "delivered", "compare_ms", "bench_ms"])
    for trial in range(1, 7):
        for i in points if trial % 2 else reversed(points):
            demand, airborne, delivered, compare, bench = measure(root / str(i))
            assert (demand, airborne, delivered) == controls[i]
            writer.writerow([i, history[i - 1], trial, airborne, delivered, f"{compare:.3f}", f"{bench:.2f}"])
            sys.stdout.flush()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        main(Path(tmp))
