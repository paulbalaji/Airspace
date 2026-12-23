# Expanded London airspace

**For simulation only.** These are static approximations of selected published boundaries. They omit other restrictions, temporary changes, permission processes and height limits. Nothing on this map establishes whether a flight is permitted. The [CAA airspace guide](https://www.caa.co.uk/drones/open-category/moving-on-to-more-advanced-flying/airspace/airspace-restrictions/) explains where to check current restrictions.

The expanded scenario treats the union of nine polygons as closed at all heights. Overlaps are intentional. Two prison polygons lie just south of the map. The thesis scenario retains its five Unity polygons.

| Model region | Published basis | Simulation choices |
| --- | --- | --- |
| Hyde Park | [SI 2017/1300, regulation 2](https://www.legislation.gov.uk/uksi/2017/1300/made) | Statutory vertices with clockwise arcs approximated by tangent intersections |
| City of London | [SI 2004/2092, regulation 2](https://www.legislation.gov.uk/uksi/2004/2092/made) | Straight lines between projected vertices |
| Isle of Dogs | [SI 2004/2091, regulation 2](https://www.legislation.gov.uk/uksi/2004/2091/made) | Same arc approximation as Hyde Park |
| Pentonville, Brixton and Wandsworth | [SI 2023/1101, schedule](https://www.legislation.gov.uk/uksi/2023/1101/made) | Full lateral polygons, including overlaps |
| London City and London Heliport | [UK AIP ENR 5.1, 5 September 2024, EGRU135A and EGRU143A](https://www.aurora.nats.co.uk/htmlAIP/Publications/2024-09-05-AIRAC/pdf/EG-amdt-en-GB.pdf#page=136) | Approximate 2 nautical mile disks around rounded local airport centres, using circumscribed 16-sided polygons |
| London City western approach | [UK AIP ENR 5.1, EGRU135B](https://www.aurora.nats.co.uk/htmlAIP/Publications/2024-09-05-AIRAC/pdf/EG-amdt-en-GB.pdf#page=136) | A simplified quadrilateral joining the airport region to the Isle of Dogs. Its vertices are simulation assumptions. The eastern approach is outside the map. |

Run `python3 scripts/restrictions.py` to regenerate the permanent and exercise polygon declarations in `src/restricted.zig`. The script projects coordinates to local metres east and south of 51.51° N, 0.11° W, rounds to whole metres and uses arc segments of at most 40°. Airport shapes are constructed locally. No aeronautical charts or third-party airspace datasets are bundled.

The planner samples candidate turns 100 metres out from convex vertices. This offset does not impose a fixed clearance along edges. The planner rejects endpoints inside the union, tests line segments against each polygon and chooses the shortest available candidate via a precomputed visibility graph. If no path fits the eight-turn limit it returns an infinite cost.

Contains public sector information licensed under the [Open Government Licence v3.0](https://www.nationalarchives.gov.uk/doc/open-government-licence/version/3/). This attribution covers the UK statutory instruments.

## Metro exercises

Two fictional temporary zones close together at 02:00 to 05:00 and 09:00 to 12:00 on the simulation clock. These times are elapsed minutes and seconds. The dashboard marks both intervals on the scrubber. The same schedule runs once in real time.

Each of 1,024 destinations keeps its nearest reachable depot and two cached routes, one for each configuration. Before each outbound or return leg, the dispatcher checks whether the normal route could still be in progress at a closure. The slowest straight flight makes 9 m/s into a headwind. The planner allows for lateral steering by requiring at least 6 m/s of progress on a full step, plus a quarter second per segment for arrivals. Flights that could overlap the closure take the detour from the start. Airborne flights finish their selected leg even if the zone reopens. This assumes advance notice. There is no live airspace feed or emergency mid-flight rerouting.
