"""Time a fixed 30-run Metro sweep on macOS. Run from the repository root."""
import csv
import hashlib
import math
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from statistics import median


def read(*args):
    return subprocess.check_output(args, text=True).strip()


def worker_counts(cores):
    limit = min(cores, 30)
    # Keep the 15-core M5 Pro endpoint on the Studio curve too.
    return sorted({1, min(15, limit), limit, *range(4, limit, 4)})


def main():
    zig = read("zig", "version")
    if zig != "0.16.0":
        sys.exit("Use Zig 0.16.0 to compare results across hosts")
    cores = int(read("sysctl", "-n", "hw.logicalcpu"))
    revision = read("git", "rev-parse", "HEAD")
    if read("git", "status", "--porcelain", "--", "src", "scripts/scale.py"):
        revision += "-dirty"
    host = [revision, zig,
            read("sw_vers", "-productVersion"), read("sysctl", "-n", "machdep.cpu.brand_string"),
            cores, read("sysctl", "-n", "hw.memsize")]
    counts = worker_counts(cores)
    trials = {n: [] for n in counts}
    writer = csv.writer(sys.stdout, lineterminator="\n")
    with tempfile.TemporaryDirectory() as tmp:
        exe = Path(tmp) / "sweep"
        subprocess.run(["zig", "build-exe", "src/sweep.zig", "-OReleaseFast",
                        f"-femit-bin={exe}"], check=True)
        workload = [exe, "2", "5", "6000", "calm"]
        reference = subprocess.check_output([*workload, str(counts[-1])])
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


def curve(rows):
    rows = list(rows)
    hosts = {(r["revision"], r["zig"], r["sha256"], r["macos"], r["chip"],
              int(r["cores"]), int(r["memory_bytes"])) for r in rows}
    if len(hosts) != 1:
        raise ValueError("expected one host, revision and digest per file")
    revision, zig, digest, macos, chip, cores, memory = hosts.pop()
    if not (re.fullmatch("[0-9a-f]{40}", revision) and zig == "0.16.0"
            and re.fullmatch("[0-9a-f]{64}", digest) and cores > 0 and memory > 0 and chip and macos):
        raise ValueError("need full clean revision, Zig 0.16.0, output digest and host details")
    samples = {n: {} for n in worker_counts(cores)}
    for row in rows:
        n, trial = int(row["workers"]), int(row["trial"])
        seconds, rss = float(row["wall_s"]), int(row["peak_rss_bytes"])
        if n not in samples or trial not in range(1, 5) or trial in samples[n]:
            raise ValueError("unexpected or repeated worker trial")
        if not math.isfinite(seconds) or seconds <= 0 or rss <= 0:
            raise ValueError("invalid timing or memory measurement")
        samples[n][trial] = seconds, rss
    if any(len(values) != 4 for values in samples.values()):
        raise ValueError("incomplete worker curve")
    times = {n: median(s for s, _ in values.values()) for n, values in samples.items()}
    peaks = {n: max(rss for _, rss in values.values()) for n, values in samples.items()}
    return (revision, zig, digest), cores, times, peaks


def compare(first, second, output):
    key, cores, times, peaks = curve(first)
    other_key, other_cores, other_times, other_peaks = curve(second)
    if key != other_key:
        raise ValueError("revision, Zig and sweep digest must match")
    writer = csv.writer(output, lineterminator="\n")
    writer.writerow(["comparison", "base_workers", "candidate_workers", "base_s", "candidate_s", "speedup",
                     "base_sim_h_per_wall_h", "candidate_sim_h_per_wall_h",
                     "base_sim_h_per_wall_h_per_core", "candidate_sim_h_per_wall_h_per_core",
                     "base_peak_rss_bytes", "candidate_peak_rss_bytes"])
    pairs = [(n, n) for n in sorted(times.keys() & other_times.keys())]
    best = min(times, key=times.get), min(other_times, key=other_times.get)
    if best not in pairs:
        pairs.append(best)
    for n, m in pairs:
        a, b = times[n], other_times[m]
        writer.writerow(["fastest" if (n, m) == best else "matched", n, m,
                         f"{a:.6f}", f"{b:.6f}", f"{a / b:.3f}",
                         f"{3600 / a:.2f}", f"{3600 / b:.2f}",
                         f"{3600 / a / cores:.2f}", f"{3600 / b / other_cores:.2f}",
                         peaks[n], other_peaks[m]])


if __name__ == "__main__":
    if len(sys.argv) == 1:
        main()
    elif len(sys.argv) == 4 and sys.argv[1] == "--compare":
        try:
            with open(sys.argv[2], newline="") as a, open(sys.argv[3], newline="") as b:
                compare(csv.DictReader(a), csv.DictReader(b), sys.stdout)
        except (OSError, ValueError, TypeError, KeyError) as error:
            sys.exit(f"Invalid scale comparison: {error}")
    else:
        sys.exit("usage: scale.py [--compare base.csv candidate.csv]")
