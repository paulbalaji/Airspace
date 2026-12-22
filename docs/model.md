# Model and experiments

The baseline follows the [small London scene](https://github.com/paulbalaji/drone-sim/blob/e608eaa1dcac5aff96a5676bc04547bfdb15f5bf/codebase/workers/unity/Assets/LondonSnapshot_SMALL.unity) and [simulation settings](https://github.com/paulbalaji/drone-sim/blob/e608eaa1dcac5aff96a5676bc04547bfdb15f5bf/codebase/workers/unity/Assets/Gamelogic/Core/SimulationSettings.cs). The historical graphs come from the [recorded experiments](history.md). The Zig comparison generates new orders.

## Small London

- City University (C2) and London South Bank University (C3) have 15 aircraft and 40 queue slots each. Each controller can dispatch one order every ten seconds. Aircraft fly at 10 m/s. The simulation advances in 250 ms steps.
- Seed 42 drives a uniform destination generator over 4.8 by 3.8 km. It excludes five original polygons, assigns the nearest controller farther than 250 m and generates a request every 11 seconds. The CLI also tests three times that demand.
- Six package classes, weight bands, four priority tiers and two time-value functions set the fee. Each priority step multiplies it by 1.5. One function halves the fee after 30 minutes. The other reduces it by a tenth every six minutes. Both expire after one hour.
- Profit subtracts electricity consumed so far from collected fees, including energy for flights in progress. The baseline uses 8,355.1 W and GBP 0.055/kWh. An eviction loses estimated remaining revenue less estimated round-trip electricity. A negative value means the trip would have cost more than the remaining fee.
- Wait runs from arrival to dispatch. Delivery runs from arrival to drop-off. The difference measures time out for delivery. Zig averages all three over completed orders. Historical wait uses launches. Charts display zero for undefined means and the CSV leaves those cells blank.

## Parity limits

The scene preserves controller offsets and all 32 exclusion vertices. Run `python3 scripts/zones.py LondonSnapshot_SMALL.unity` to print the source polygons. The overlay uses an approximate translation onto contemporary London. Geometry is independent of the basemap and buildings do not constrain altitude.

The original used distributed workers, grid planning and reactive avoidance. Zig uses a deterministic loop, a visibility graph, local repulsion and discrete altitude reservations. Drones start available. Launch clocks are synchronised. Turnaround is immediate in the baseline. There are no spawn failures, crash penalties, hover costs or explicit runway manoeuvres. The random generator differs from Unity. The results cannot reproduce the original event stream exactly.

## Queue policies

All policies evict the lowest-ranked order on overflow. Equal scores favour earlier arrivals.

| Policy | Dispatch rule |
| --- | --- |
| FCFS | Oldest order |
| SJF | Shortest predicted flight to the destination |
| LLV | Lowest loss imposed on other jobs minus the candidate's loss avoided by serving it before the longest alternative |
| Split | The dissertation's future-work proposal. Eight drones per campus use LLV and seven use SJF. Both draw from one queue with LLV eviction. |
| Rate | Highest remaining fee at predicted arrival divided by estimated round-trip seconds |
| HRRN | Highest wait divided by estimated service duration. Adding the usual constant one leaves the ordering unchanged. |

LLV uses each delayed order's own fee and value function for both terms. The [Unity implementation](https://github.com/paulbalaji/drone-sim/blob/e608eaa1dcac5aff96a5676bc04547bfdb15f5bf/codebase/workers/unity/Assets/Gamelogic/Scheduler/LeastLostValueScheduler.cs#L144-L177) used the candidate's package for one term. Zig prunes immediately on overflow and recalculates priority at dispatch.

Rate adapts the [rate-greedy rule for jobs with decaying value](https://arxiv.org/abs/1606.04136). [Highest response ratio next](https://research.dahahm.de/assets/opsys-ws23-08.pdf#page=69) tests whether ageing helps longer trips. Both scan the queue once. LLV considers pairs. These are heuristics for this workload.

## Overflow sharing

In Small London, enable **Share overflow** and press **R** to restart. Shared flights appear in mint. The **Simulate** chart has its own switch. Both default to off.

A campus can accept an order the other would drop if it has an idle drone, an empty queue and a destination over 250 m away. Predicted revenue must cover round-trip electricity. Transfers retain their age and can only move once. This assumes either campus stocks the package.

[Five paired runs](sharing.csv) per policy used seeds 42 to 46, 359 minutes and 1,959 requests each at normal demand. Split delivered the most with sharing, averaging 1,845.2 deliveries against 1,781.2 locally. Rate earned the most, but sharing added just £2.64 per run while mean delivery time rose by 46 seconds. At triple demand neither hub could help and all 30 pairs matched.

## Fleet stress scenario

Destinations come from the [OpenStreetMap sample](../src/data/README.md). Five hubs share the fleet evenly. Poisson arrivals go to the closest hub by route length around a rectangular Westminster restriction. Drones cruise at 16 m/s in still air. Breeze and storm add 3 or 7 m/s of eastbound wind projected onto the route. Power increases by 5% or 25% respectively and by 15% per kg carried. A full charge represents 16 km of still-air unloaded range. Charging is linear over 360 seconds and pads serve arrivals FIFO. Each hub gets one pad per 30 fleet aircraft, rounded up.

## Metro

Each of the [ten cities](../README.md#metro-cities) uses 1,024 equally likely destinations, 20 depots, 6,000 aircraft, 1,000 pads and the same GBP costs. London routes around [closures](restrictions.md). The other nine cities use direct flights.

A [moving front](viewer.md#disruptions) travels east at 50 m/s. This sets the speed of the exercise. The wind experienced by an aircraft is 7 m/s inside the 3 km storm core, 3 m/s in each 1.5 km shoulder and calm elsewhere. Each step samples wind at the aircraft’s position. The previous preset resumes when the front clears the map.

Before launching a direct flight, the depot estimates the charge needed to fly out loaded and return empty. It accounts for the scheduled phases of a squall or the expected time inside each part of a moving front. It cannot anticipate later edits or steering around other aircraft. If that would leave less than 10% of a full battery, the depot counts the order as dropped and tries the next one. The [storm trials](https://github.com/paulbalaji/airspace/issues/205#issuecomment-7971690352) informed this simulation margin.

Steering or a change of wind can still exhaust the reserve. A drone that cannot complete its next step lands in place and stays grounded for the rest of the run. An outbound landing counts as a drop. A return landing leaves the delivery intact. The sidebar and recorder report range drops and grounded aircraft separately when either occurs.

## Reactive avoidance

Every tick starts with a snapshot of the airborne fleet. A spatial hash finds neighbours before anyone moves. Each aircraft follows its next waypoint while the nearest aircraft and nearest relevant restriction edge push it sideways. The [steering code](../src/repulsion.zig) uses the negative gradient of the [Unity potential](https://github.com/paulbalaji/drone-sim/blob/e608eaa1dcac5aff96a5676bc04547bfdb15f5bf/codebase/workers/unity/Assets/Gamelogic/ReactiveLayer/APF.cs) with the original attraction of 1.0038 and repulsion potential of 446.78 / (distance in metres − 0.5).

The Zig version computes the lateral component analytically in the horizontal plane. The denominator gap has a 1 m floor. Repulsion fades from 24 to 32 m. The two forces add independently. There is no pull toward the previous target. The planner checks both the proposed movement and the remaining straight leg against restrictions. Turns are limited to 45° and taper near a waypoint to avoid stalls.

A second term predicts the closest approach over up to 32 m of flight along the current legs at equal speed. A predicted miss below 20 m prompts a turn away from the strongest conflict. Both aircraft keep right on an exact collision course. The predictor ignores wind differences and vertical spacing. The actual movement includes wind. On Metro, each accepted course change must preserve the minimum progress used to [anticipate closures](restrictions.md#metro-exercises).

Cyan rings mark accepted corrections that move at least 10% of a nominal step sideways, or a layer change during a flight leg. The pulse repeats after 1.5 simulated seconds if corrections continue. The [separation audit](throughput.md#check-flight-separation) independently checks for breaches.

In full simulations a spatial hash reserves layers in aircraft ID order at each tick. Outbound layers start at 60 m, returning layers at 63 m, each spaced by 6 m. Aircraft within 8 m horizontally must be at least 3 m apart vertically at that instant. Changes are instantaneous. There is no ceiling or continuous collision guarantee between ticks.
