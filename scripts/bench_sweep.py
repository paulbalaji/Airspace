"""Compare CPU sweep executables on macOS. Choose a fresh seed after building them."""
import argparse
import csv
import hashlib
import os
import random
import sys
import tempfile
import time
from pathlib import Path
from statistics import median

from policy import CITIES, POLICIES

WINDS = ("calm", "breeze", "storm")


def workloads(seed):
    rng = random.Random(seed)
    # Keep the original control separate from newly sampled conditions.
    grid = len(CITIES) * len(POLICIES)
    yield "control", 8 * grid, "2 2 900,2400 calm,storm --warmup 1 --city all"
    bands = [("light", 100, 600), ("medium", 1000, 3000), ("heavy", 4500, 7500)]
    for band, low, high in bands:
        rate = rng.randint(low, high)
        args = f"2 1 {rate} {','.join(WINDS)} --warmup 1 --seed-start {seed} --city all"
        yield band, grid * len(WINDS), args

    cities = list(CITIES)
    rng.shuffle(cities)
    for i, city in enumerate(cities):
        band, low, high = bands[i % len(bands)]
        rate = rng.randint(low, high)
        wind = rng.choice(WINDS)
        policy = rng.choice(POLICIES)
        yield f"{city}-{band}", 1, (f"5 1 {rate} {wind} 1 --warmup 1 --seed-start {seed} "
                                    f"--city {city} --policies {policy}")


def orders(n):
    # Balance position within each block and which build goes first in each pair.
    ids = list(range(n))
    for i in ids:
        order = ids[i:] + ids[:i]
        yield order
        yield order[::-1]


def measure(exe, args):
    with tempfile.TemporaryFile() as out:
        action = [(os.POSIX_SPAWN_DUP2, out.fileno(), 1)]
        cmd = [str(exe), *args.split()]
        start = time.perf_counter_ns()
        pid = os.posix_spawn(cmd[0], cmd, os.environ, file_actions=action)
        _, status, usage = os.wait4(pid, 0)
        elapsed = (time.perf_counter_ns() - start) / 1e6
        if status:
            raise ValueError(f"{exe} exited with status {os.waitstatus_to_exitcode(status)}")
        out.seek(0)
        return out.read(), elapsed, usage.ru_utime + usage.ru_stime, usage.ru_maxrss


def compare(builds, seed, output):
    hashes = [hashlib.sha256(path.read_bytes()).hexdigest() for path in builds]
    rows = [["suite_seed", "case", "args", "worlds", "block", "slot", "build", "binary_sha256",
             "wall_ms", "cpu_s", "peak_rss_bytes", "csv_sha256"]]
    cases = list(workloads(seed))
    samples = {name: [[] for _ in builds] for name, _, _ in cases}
    expected = {}
    for block, order in enumerate([range(len(builds)), *orders(len(builds))]):
        for name, count, args in cases:
            for slot, index in enumerate(order):
                data, wall, cpu, rss = measure(builds[index], args)
                if not block and not slot:
                    if len(data.splitlines()) != count + 1 or not data.startswith(b"minutes,seed,"):
                        raise ValueError(f"{name}: expected {count} sweep rows")
                    expected[name] = data
                if data != expected[name]:
                    raise ValueError(f"{name}: output changed in block {block} for {builds[index]}")
                if block:
                    samples[name][index].append(wall)
                    rows.append([seed, name, args, count, block, slot, index, hashes[index],
                                 wall, cpu, rss, hashlib.sha256(data).hexdigest()])
    if hashes != [hashlib.sha256(path.read_bytes()).hexdigest() for path in builds]:
        raise ValueError("executable changed during comparison")
    csv.writer(output, lineterminator="\n").writerows(rows)
    for name, (base, *others) in samples.items():
        for path, times in zip(builds[1:], others):
            speed = median(a / b for a, b in zip(base, times))
            print(f"{name:24} {path}  {speed:.3f}x", file=sys.stderr)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("seed", type=int)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", nargs="+", type=Path)
    options = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("requires macOS for peak RSS in bytes")
    if not 0 <= options.seed < 2**64:
        parser.error("invalid seed")
    try:
        compare([p.resolve() for p in [options.baseline, *options.candidate]], options.seed, sys.stdout)
    except (OSError, ValueError) as error:
        sys.exit(str(error))
