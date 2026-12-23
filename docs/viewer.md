# Viewer and replays

[Run locally](../README.md#run-locally) · [Controls](#controls) · [Save a run](#save-a-run) · [Branch a replay](#compare-alternate-futures) · [Heatmaps](#map-congestion)

## Scenarios

**Thesis 30** starts 20 minutes into a 359-minute experiment at City University (C2) and London South Bank (C3). Open **Charts** for [network totals](live.png), then click **All hubs** to cycle through individual depots. Samples cover the last hour at ten-second intervals. Hover to read a value.

![Two university hubs dispatch drones around five restricted areas in central London. Live network totals run along the bottom.](preview.png)

**[Stress 3,000](stress.png)** starts at 02:30 with five depots, 128 destinations and finite charging pads. Try changing the wind and watching the charging queue. **Weather FX** toggles [rain and mist](storm.png) independently of wind, speed and battery use.

**Metro** starts a new 15-minute simulated timeline in the [selected city](../README.md#metro-cities). Select **Next 5 hubs** to cycle through the depots. Hovering over a warehouse temporarily shows its group. [Lisbon’s sidebar](lisbon.png) shows the airborne fraction of each depot’s fleet.

In [Metro London](metro.png), scrub across 02:00 or 09:00 to see the [temporary closures](restrictions.md#metro-exercises). The camera keys bring [Tower Bridge](bridge.png) and other [landmarks](landmarks.md) into view. The bridge and boats follow the simulation clock at close range. The overview hides boats and keeps the bridge closed.

## Disruptions

Click a depot row or hover over a depot and press **X** to hold launches. Pink pause icons mark held sites. The sidebar shows their queue lengths. Deliveries in flight, returns and charging continue. Orders still arrive and can overflow. Click again or press **X** over the depot to resume.

In Stress or Metro, click **F Front** or press **F**. A band of rain moves east over eight simulated minutes in Metro and four in Stress. A stationary observer sees 30 seconds of breeze, 60 of storm and 30 of breeze. Watch the band cross London at 60×, then rewind and press **S** to give the whole city the same two-minute squall at once.

The countdown follows simulation time. Repeat the key to cancel and restore the previous wind. Starting another event or selecting a wind preset replaces the current event. **W** hides or shows the weather without changing flights. [How wind affects battery use](model.md#metro).

Try both at Bermondsey in London at 02:30. Release the hold at 04:30 and compare drops after recovery. Rewind before 02:30 and change a control to replace the future. Each clock has its own disruptions. Restart clears them. Saved replays stay read-only.

## Controls

**Simulated** lets you drag the timeline to pause and inspect a tick. Jumping ahead computes the missing flights. Rewinding restores checkpoints every 30 seconds. Changing settings after rewinding replaces the future from that tick.

**Real time** runs at 1× from zero. Switching clocks preserves each run and its pause state. **R** restarts the active run with its current settings. Changing scenario resets both.

| Control | Action |
| --- | --- |
| M | Hide or restore map overlays |
| P | Toggle horizontal repulsion and restart the selected clock with the same seed |
| X | Hold or resume launches at the highlighted depot |
| F | Start or cancel a west-to-east weather front in Stress or Metro |
| S | Start or cancel a citywide squall in Stress or Metro |
| W | Toggle weather effects in the 3,000 and 6,000 drone views |
| B | Cycle through density, pulses, queues and flights in a saved replay |
| 1 to 6 | Visit the London Eye, Shard, Gherkin, St Paul’s, Tower Bridge and Elizabeth Tower |
| 7 | Frame HMS Belfast, Tower Bridge and the river traffic in London |
| Left drag, scroll | Pan, zoom toward the pointer |
| Right drag or Shift + left drag | Rotate horizontally and tilt vertically from 6° to overhead |
| Hover over a depot or its sidebar row | Show its ID and name in gold on the map and highlight the matching row |
| Hover over an aircraft | Inspect its route, payload, charge and altitude |
| T | Switch between real time and simulated time |
| Left / right arrow | Move ten seconds in simulated mode |
| Shift + left / right arrow | Step one 250 ms tick |
| Space, L, H | Pause, toggle routes, recenter |
| G or click a bottom chart | Open charts |
| Sidebar | Change scheduler, demand or scenario |
| D or the dock icon in the dispatch header | Move dispatch to the opposite side |
| Drag the divider between dispatch and the map | Resize dispatch |
| Drag above the bottom charts | Resize charts. Hover over an expanded plot to inspect earlier samples |
| Tab or the arrow beside the clock | Hide or restore dispatch |
| Backspace | Reset the panel sizes and show dispatch on the right |
| Esc | Quit |

Press **H** to reset the [camera](tilt.png). It follows window and panel changes until you move it.

## Save a run

Follow the [London recording example](../README.md#record-a-day-and-replay-it-later) to create `day.airspace`. Only the viewer needs raylib. For a shorter storm in Tokyo, run these commands from the repo root.

```sh
zig build record -Doptimize=fast -- tokyo 15 tokyo.airspace rate 3000 storm
zig build run -Doptimize=fast -- --replay tokyo.airspace
```

Use `thesis`, `stress` or a Metro [city ID](../src/data/README.md). London uses `metro` for recordings and `london` for sweeps. Other IDs are lowercase city names without spaces.

Pass 1 to 1,440 whole minutes and a new filename. Optional arguments, in order, are [policy](model.md#queue-policies) (`fcfs`, `sjf`, `llv`, `split`, `rate`, `hrrn`), orders/min (0 to 7,500) and wind (`calm`, `breeze`, `storm`). Defaults are FCFS, scenario demand and calm wind. Thesis only accepts calm.

[Saved replays](replay.png) open paused with read-only settings. Drag the timeline or use the arrow keys to seek. Press **R** to rewind. Checkpoints are two minutes apart. The viewer caches five-second snapshots for short rewinds. London recordings use v3. The viewer preserves the original rounding of v1 and v2 files. Other cities use v5 with [battery limits](model.md#metro). Older v4 files and their heatmap indexes still work with the original flight rules. Both versions check the [map fingerprint](../src/data/README.md#sweep-fingerprints).

## Compare alternate futures

From noon, run every policy for ten minutes and sample once a minute. The start tick and duration count 250 ms steps and must fit inside the recording.

```sh
zig build branch -Doptimize=fast -- day.airspace 172800 2400 --policies 240 > futures.csv
```

Each branch inherits the flights, queues and random state at noon. Each sample has one row per policy for the network and each depot. Append `--network` as the last argument on any `branch` command to keep only network rows. The CSV columns stay the same. Totals include the morning. Deltas subtract the recorded policy’s result at the same tick. The recording stays unchanged.

The interval counts quarter-second ticks. The final sample always lands on the requested end tick, even if the last interval is shorter. Omit `--policies 240` to get only the final sample.

The [dispatch chart](https://airspace.pbio.xyz/#policies) plots SJF and Rate and lists all five alternatives to FCFS. Switch between **Deliveries** and **Profit** to see how their rankings change. The data comes from the [London recording](../README.md#record-a-day-and-replay-it-later). At 12:10, SJF had completed **6,560 more deliveries** than FCFS. Rate completed **4,035 more** than FCFS and earned **£20,531.52 more than SJF**. Subtract the two `delta_profit_gbp` values before rounding to pennies. These are cumulative results from one seed.

### Finish outstanding orders

Append `--drain` to a policy or weather comparison to stop new orders at the end of the window. Each branch keeps flying until its queues are empty and no aircraft are airborne. This includes return energy. Charging can continue after the last landing.

```sh
zig build branch -Doptimize=fast -- day.airspace 172800 240 --drain > final.csv
zig build branch -Doptimize=fast -- day.airspace 172800 2400 --weather 240 --drain > storm.csv
```

To stop demand independently at **every** sample, supply an interval with `--policies`, `--weather` or `--matrix` and use `--drain-each`. The next interval continues from the original snapshot. Earlier cutoffs reuse one extra copy of each branch, even when the last interval is shorter.

```sh
zig build branch -Doptimize=fast -- day.airspace 172800 2400 --policies 240 --drain-each > cutoffs.csv
```

- `phase=sample` gives the usual snapshots. With `--drain` only the last snapshot gets a matching set of final rows.
- `phase=drained` compares each branch with the baseline **after both have finished**. Each branch has its own `end_tick`. Subtract `drain_ticks` to recover the cutoff. Both fields count quarter seconds.
- `queued` counts orders waiting for dispatch. `in_flight` includes aircraft returning empty. Both reach zero in the final rows. Energy uses full battery packs.

The cutoff must fit in the recording. Flights can continue past it without changing the file. If work remains after another simulated day, the command fails with `IncompleteDrain`. Discard partial output on failure.

The [After returns chart](https://airspace.pbio.xyz/#returns) uses a separate cutoff for each minute from 12:01 to 12:10. Compare the `network` rows in `cutoffs.csv` by cutoff and policy. At 12:01 SJF and Rate had delivered 511 and 342 more orders than FCFS. Both finished eight ahead.

### Compare weather

In Stress or any Metro city, append `--weather` to keep the recorded scheduler. The three branches start with the same queues, aircraft, charge and incoming orders. One keeps the recorded wind. The others start the viewer’s [squall or moving front](#disruptions) at the selected tick and restore the recorded wind when the event ends.

```sh
zig build branch -Doptimize=fast -- day.airspace 172800 2400 --weather 240 > weather.csv
```

The same interval gives ten samples from 12:01 through 12:10 in one pass. Omit the final `240` to get only the last sample.

Filter `hub` to `network` for fleet totals or pick a depot. For each `end_tick`, compare the three `event` rows. Totals include the morning. The `delta_` columns subtract the unchanged branch at the same tick. Energy counts full battery packs consumed. Orders still queued or in flight can affect the delivery gap.

The [London chart](https://airspace.pbio.xyz/#weather) uses the [day recording](../README.md#record-a-day-and-replay-it-later). At 12:08 the squall branch was 826 deliveries behind calm. At 12:09 it was 798 behind. Subtract consecutive `delta_delivered` values to see that the squall fleet completed **28 more deliveries** than calm in that minute. The gap starts at zero.

### Compare policies in changing weather

Use `--matrix` in Stress or Metro to run all six schedulers in each of the [three weather scenarios](#compare-weather). All 18 branches inherit the same recording at the chosen tick. The interval and [cutoff options](#finish-outstanding-orders) work as above.

```sh
zig build branch -Doptimize=fast -- day.airspace 172800 2400 --matrix 240 --drain-each --network > matrix.csv
```

The baseline for each `delta_` column is the recorded scheduler **in the same weather scenario**. For example, the `squall` rows compare SJF and Rate with FCFS flying through that same squall. To measure the effect of weather on SJF itself, compare the raw `delivered` totals for SJF across events.

To reproduce the [Dispatch](https://airspace.pbio.xyz/#policies) and [After returns](https://airspace.pbio.xyz/#returns) charts, select `event=recorded`, `squall` or `front`. Match rows by `end_tick - drain_ticks` for each cutoff. At 12:05 the squall run gave SJF a lead of 1,767 deliveries over FCFS at cutoff and 1,721 after returns. The moving front gave leads of 2,022 and 2,006. These comparisons use one London recording.

## Map congestion

**Density**, **Pulses** and **Queues** pause playback and map the next five minutes or the remaining time if shorter. Scrub to move the window. Hover for mean airborne count, total avoidance pulses or mean queue length. Colours use a fourth-root scale relative to the layer peak. **Exit map** returns to the same tick. **Space** resumes.

![Mean airborne drones per 100 m cell in Metro London from noon to 12:05](congestion.png)

Export the same noon window as the branch above. For repeated queries, index a recording once (v3 or newer).

```sh
zig build heatmap -Doptimize=fast -- day.airspace 172800 1200 > cells.csv
zig build heatmap-index -Doptimize=fast -- day.airspace
zig build heatmap -Doptimize=fast -- day.airspace 0 345600 > day.csv
```

Alternatively append `--heatmap-index` when recording at least two minutes. Both methods create a separate `.airspace.heatmap` file and refuse to overwrite it. The viewer and exporter replay missing, invalid or partial intervals. Move a stale index aside before rebuilding it.

Each nonempty 100 m cell has a centre in [local metres](../src/data/README.md#geometry-and-coverage). Aircraft and queues contribute 0.25 drone-seconds or order-seconds per tick after the start through the final tick. Divide by window seconds for mean occupancy. Each pulse counts where it begins. A turn or climb can trigger one without a [separation breach](throughput.md#check-flight-separation).
