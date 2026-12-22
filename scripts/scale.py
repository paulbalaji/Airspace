"""Time a fixed 30-run Metro sweep on macOS. Run from the repository root."""
import csv
import hashlib
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from statistics import median


def read(*args):
    return subprocess.check_output(args, text=True).strip()


def main():
    zig = read("zig", "version")
    if zig != "0.16.0":
        sys.exit("Use Zig 0.16.0 to compare results across hosts")
    cores = int(read("sysctl", "-n", "hw.logicalcpu"))
    host = [read("git", "describe", "--always", "--dirty"), zig,
            read("sw_vers", "-productVersion"), read("sysctl", "-n", "machdep.cpu.brand_string"),
            cores, read("sysctl", "-n", "hw.memsize")]
    limit = min(cores, 30)
    counts = sorted({1, limit, *range(4, limit, 4)})
    trials = {n: [] for n in counts}
    writer = csv.writer(sys.stdout, lineterminator="\n")
    with tempfile.TemporaryDirectory() as tmp:
        exe = Path(tmp) / "sweep"
        subprocess.run(["zig", "build-exe", "src/sweep.zig", "-OReleaseFast",
                        f"-femit-bin={exe}"], check=True)
        workload = [exe, "2", "5", "6000", "calm"]
        reference = subprocess.check_output([*workload, str(limit)])
        if len(reference.splitlines()) != 31:
            sys.exit("Expected a CSV header and 30 Metro runs")
        digest = hashlib.sha256(reference).hexdigest()
        writer.writerow(["revision", "zig", "macos", "chip", "cores", "memory_bytes", "trial",
                         "workers", "wall_s", "sim_hours_per_wall_hour", "peak_rss_bytes", "sha256"])
        for trial in range(4):
            for n in counts[::(-1)**trial]:
                start = time.perf_counter()
                result = subprocess.run(["/usr/bin/time", "-l", *workload, str(n)],
                                        capture_output=True, check=True)
                elapsed = time.perf_counter() - start
                if result.stdout != reference:
                    sys.exit(f"Sweep output changed with {n} workers in trial {trial + 1}")
                rss = re.search(rb"(\d+)\s+maximum resident set size", result.stderr)
                if not rss:
                    sys.exit("Missing peak RSS in macOS time output")
                trials[n].append(elapsed)
                writer.writerow([*host, trial + 1, n, f"{elapsed:.6f}", f"{3600 / elapsed:.2f}",
                                 int(rss[1]), digest])

    baseline = median(trials[1])
    for n, samples in trials.items():
        seconds = median(samples)
        print(f"{n:2} workers  {seconds:.3f} s median  {baseline / seconds:.2f}x", file=sys.stderr)


if __name__ == "__main__":
    main()
