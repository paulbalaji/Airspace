# Reproduce the first 74 revisions

The [chart](throughput.svg) and [raw timings](throughput.csv) cover the original compiler series. Run these commands from the repository root in a full clone. The current build uses the [toolchain in the README](../README.md#run-locally).

Each bar divides the first commit’s median wall time by the median at that revision. Six trials per revision ran in alternating order on a 15-core Apple M5 Pro with macOS 27.3 and Zig 0.16.0 ReleaseFast. The report includes startup and CSV output. The five-depot simulation times 300 simulated seconds after warmup. Both use the CPU. The inputs stayed fixed but steering changed delivery outcomes.

```sh
python3 -m pip install --target .tools/v16 ziglang==0.16.0
PATH="$PWD/.tools/v16/ziglang:$PATH" python3 scripts/bench_history.py
```
