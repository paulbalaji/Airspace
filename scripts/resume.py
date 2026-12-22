"""Save complete seed batches. Print a normal sweep CSV only after the last batch."""
import argparse
import hashlib
import json
import sqlite3
import subprocess
import sys
from contextlib import closing
from pathlib import Path

from policy import POLICIES


def arguments(argv):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("sweep", type=Path, help="compiled sweep executable")
    p.add_argument("database", type=Path)
    p.add_argument("minutes", type=int)
    p.add_argument("seeds", type=int)
    p.add_argument("rates")
    p.add_argument("weather")
    p.add_argument("workers", nargs="?", type=int)
    p.add_argument("--seed-start", type=int, default=42)
    p.add_argument("--warmup", type=int, default=0)
    p.add_argument("--policies", default=",".join(POLICIES))
    a = p.parse_args(argv)
    if not (1 <= a.seeds <= 65535 and 0 <= a.seed_start <= 2**64 - a.seeds):
        p.error("invalid seed range")
    if a.workers is not None and a.workers < 1:
        p.error("workers must be positive")
    return a


def run_batch(a, exe, offset, count):
    args = [str(a.minutes), str(count), a.rates, a.weather]
    if a.workers is not None:
        args.append(str(a.workers))
    args += ["--seed-start", str(a.seed_start + offset),
             "--warmup", str(a.warmup), "--policies", a.policies]
    return subprocess.check_output([exe, *args]).splitlines(keepends=True)


def resume(a, db, output):
    exe = a.sweep.resolve()
    model = hashlib.sha256(exe.read_bytes()).hexdigest()
    cells = len(a.rates.split(",")) * len(a.weather.split(","))
    policies = len(a.policies.split(","))
    # Two waves on a 30-core machine, or one complete seed for larger grids.
    stride = max(1, 60 // (cells * policies))
    # Exclude worker count and paths. Both may change after an interruption.
    identity = json.dumps([model, a.minutes, a.seed_start, a.seeds, a.rates, a.weather,
                           a.warmup, a.policies, stride])

    def checksum(offset, cell, header, body):
        return hashlib.sha256(f"{identity},{offset},{cell}\n".encode() + header + body).digest()

    batches = range(0, a.seeds, stride)
    for offset in batches:
        with db:
            # Hold the writer lock from the lookup through the completed batch.
            db.execute("BEGIN IMMEDIATE")
            if offset == 0 and not db.execute("SELECT 1 FROM sqlite_master").fetchone():
                db.execute("CREATE TABLE sweep (identity TEXT, header BLOB)")
                db.execute("CREATE TABLE results (offset INTEGER, cell INTEGER, body BLOB, "
                           "digest BLOB, PRIMARY KEY(offset, cell)) WITHOUT ROWID")
                db.execute("CREATE INDEX output_order ON results(cell, offset)")
            saved = db.execute("SELECT identity, header FROM sweep").fetchone()
            if saved and saved[0] != identity:
                raise ValueError("different sweep executable or workload")
            parts = db.execute("SELECT cell, body, digest FROM results WHERE offset=? ORDER BY cell",
                               (offset,)).fetchall()
            if parts:
                if not saved or len(parts) != cells:
                    raise ValueError("incomplete seed batch")
                for i, (cell, body, digest) in enumerate(parts):
                    if cell != i or checksum(offset, i, saved[1], body) != digest:
                        raise ValueError("corrupt seed batch")
                continue

            count = min(stride, a.seeds - offset)
            rows = run_batch(a, exe, offset, count)
            if hashlib.sha256(exe.read_bytes()).hexdigest() != model:
                raise ValueError("sweep executable changed during run")
            size = count * policies
            if len(rows) != 1 + cells * size or not rows[-1].endswith(b"\n"):
                raise ValueError("incomplete sweep output")
            header = rows.pop(0)
            if saved is None:
                db.execute("INSERT INTO sweep VALUES (?, ?)", (identity, header))
            elif saved[1] != header:
                raise ValueError("sweep header changed")
            for i in range(cells):
                body = b"".join(rows[i * size:(i + 1) * size])
                digest = checksum(offset, i, header, body)
                db.execute("INSERT INTO results VALUES (?, ?, ?, ?)", (offset, i, body, digest))

    if db.execute("SELECT count(*) FROM results").fetchone()[0] != cells * len(batches):
        raise ValueError("unexpected seed batches")
    output.write(db.execute("SELECT header FROM sweep").fetchone()[0])
    for body, in db.execute("SELECT body FROM results ORDER BY cell, offset"):
        output.write(body)


if __name__ == "__main__":
    args = arguments(sys.argv[1:])
    try:
        with closing(sqlite3.connect(args.database)) as db:
            resume(args, db, sys.stdout.buffer)
    except KeyboardInterrupt:
        sys.exit(130)
    except (OSError, sqlite3.Error, subprocess.CalledProcessError, ValueError) as error:
        sys.exit(f"Cannot resume sweep: {error}")
