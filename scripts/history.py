"""Rebuild historical network metrics from the original two-controller logs."""
from datetime import datetime
from math import isfinite
from pathlib import Path
import struct
from urllib.request import urlopen

REV = "e608eaa1dcac5aff96a5676bc04547bfdb15f5bf"
BASE = f"https://raw.githubusercontent.com/paulbalaji/drone-sim/{REV}/codebase/analysis"
OUT = Path(__file__).resolve().parents[1] / "src/data/history.bin"


def aggregate(rows):
    def total(key):
        return sum(row[key] for row in rows)

    def mean(key, weight):
        n = total(weight)
        return sum(row[key] * row[weight] for row in rows if row[weight]) / n if n else 0

    profit = total("revenue") - total("penalties") - total("costs") / 100
    completed = total("deliveries")
    wait = mean("avgWaitTime", "launches")
    delivery = mean("avgDelTime", "deliveries")
    lost = total("potentialLost")
    evicted = total("evicted")
    return (total("queue"), total("drones"), profit, profit / completed if completed else 0,
            completed, lost, lost / evicted if evicted else 0, wait, delivery,
            delivery - wait if completed else 0)


def samples(policy):
    with urlopen(f"{BASE}/16jun_small_{policy}.txt", timeout=30) as stream:
        columns = stream.readline().decode().split()
        # The second penalties field belongs to the scheduler.
        columns[19] = "schedulerPenalty"
        logs = {2: [], 3: []}
        for line in stream:
            data = line.decode().split()
            assert len(data) == len(columns)
            t = datetime.strptime(data[2], "%H:%M:%S.%f")
            row = dict(zip(columns[4:], map(float, data[4:])))
            row["launches"] = sum(row[k] for k in ("drones", "fullTrips", "fDel", "fRet"))
            # Every legacy scheduler reports FailedDeliveryPenalty * rejections.
            row["evicted"] = row["schedulerPenalty"] / 5
            assert row["evicted"].is_integer()
            if row["potentialLost"]:
                assert round(row["potentialLost"] / row["avgPotentialLost"]) == row["evicted"]
            logs[row["controller"]].append((t, row))
    start = min(t for log in logs.values() for t, _ in log)
    # Only the minutes bracketing a timestamp can be within 32 seconds.
    # Keep the first row in file order on ties, even for unsorted logs.
    snapshots = []
    for log in logs.values():
        nearest = [(float("inf"), None)] * 360
        for t, row in log:
            seconds = (t - start).total_seconds()
            lower = int(seconds // 60)
            for minute in (lower, lower + 1):
                distance = abs(seconds - 60 * minute)
                if minute < len(nearest) and distance < nearest[minute][0]:
                    nearest[minute] = (distance, row)
        assert all(distance <= 32 for distance, _ in nearest)
        snapshots.append([row for _, row in nearest])
    for snapshot in zip(*snapshots):
        metrics = aggregate(snapshot)
        assert all(map(isfinite, metrics))
        yield metrics


if __name__ == "__main__":
    data = bytearray()
    for policy in ("fcfs", "sjf", "llv"):
        for metrics in samples(policy):
            data.extend(struct.pack("<10f", *metrics))
        print(policy, metrics)
    OUT.write_bytes(data)
