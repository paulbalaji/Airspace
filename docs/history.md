# Historical London runs

Run `python3 scripts/history.py` to rebuild `src/data/history.bin` from the [16 June small-network logs](https://github.com/paulbalaji/drone-sim/tree/e608eaa1dcac5aff96a5676bc04547bfdb15f5bf/codebase/analysis). The viewer reads the embedded results offline. These three historical runs used two controllers and different request streams. Their totals describe those runs. The Zig baseline uses two campus hubs, and the stress scenario uses five hubs.

The [small snapshot](https://github.com/paulbalaji/drone-sim/blob/e608eaa1dcac5aff96a5676bc04547bfdb15f5bf/codebase/snapshots/london_small.snapshot) places C2 at Unity (−161.865, 0.5, 1413.640) and C3 at (−110, 0.5, −1784). Its order generator shares C2’s horizontal coordinates. The [dissertation](https://github.com/paulbalaji/drone-sim/blob/e608eaa1dcac5aff96a5676bc04547bfdb15f5bf/dissertation/report.tex#L1318-L1327) locates that generator under City University, identifying C2 as City University and C3 as South Bank. The logs themselves include IDs only.

Each policy starts at its earliest UTC timestamp. For each elapsed minute from 0 through 359 the importer takes the nearest snapshot from each controller, within 32 seconds. Both controllers have observations through minute 359 for all policies. The original plots show controllers individually. This view combines them and uses seconds for duration.

The file stores ten little-endian f32 values per snapshot in policy order FCFS, SJF, LLV. Indices follow the [controller log format](https://github.com/paulbalaji/drone-sim/blob/e608eaa1dcac5aff96a5676bc04547bfdb15f5bf/codebase/workers/unity/Assets/Gamelogic/Controller/ControllerBehaviour.cs#L259-L281) and the [analysis notebook's calculations](https://github.com/paulbalaji/drone-sim/blob/e608eaa1dcac5aff96a5676bc04547bfdb15f5bf/codebase/analysis/analysis.ipynb).

| Index | Metric | Network calculation |
|---|---|---|
| 0 | Queue | Current requests waiting across both controllers |
| 1 | Active drones | Current outbound and returning drones |
| 2 | Profit, GBP | Cumulative revenue less controller penalties and energy costs converted from pence. The duplicate scheduler penalties column is excluded. |
| 3 | Profit per delivery, GBP | Network profit divided by completed deliveries |
| 4 | Completed | Cumulative successful deliveries |
| 5 | Evicted potential, GBP | Cumulative expected value lost to rejection or eviction |
| 6 | Mean evicted potential, GBP | Lost value divided by eviction count |
| 7 | Wait, seconds | Mean time from request to launch, weighted by successful launches |
| 8 | Delivery, seconds | Mean time from request to drop-off, weighted by successful deliveries |
| 9 | Out for delivery, seconds | Delivery mean minus wait mean |

The logs omit explicit launch and eviction counts. Launches are reconstructed from active drones plus completed round trips and failed outbound or return trips. Each [scheduler](https://github.com/paulbalaji/drone-sim/blob/e608eaa1dcac5aff96a5676bc04547bfdb15f5bf/codebase/workers/unity/Assets/Gamelogic/Scheduler/FirstComeFirstServeScheduler.cs#L111-L133) reports the rejection count multiplied by the [£5 penalty](https://github.com/paulbalaji/drone-sim/blob/e608eaa1dcac5aff96a5676bc04547bfdb15f5bf/codebase/workers/unity/Assets/Gamelogic/Core/SimulationSettings.cs#L89). Dividing this second penalty column by five recovers the count and agrees with the rounded total-to-mean ratio wherever lost potential is positive. Undefined means plot at zero. The outbound duration is approximate because launches and completed deliveries cover different cohorts.
