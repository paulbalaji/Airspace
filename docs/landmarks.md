# London landmarks

[The renderer](../src/landmarks.zig) constructs six landmarks from geometric primitives in local metres. The origin is 51.51° N, 0.11° W. Positive X points east and positive Z points south. One raylib world unit spans 100 metres.

Anchors are rounded footprint centres from the [Geofabrik Greater London extract](https://download.geofabrik.de/europe/united-kingdom/england/greater-london.html), © [OpenStreetMap contributors](https://www.openstreetmap.org/copyright), ODbL. Tower Bridge uses the midpoint between its two towers. The footprint links identify the source features.

| Landmark | X (m) | Z (m) | Scale and features |
|---|---:|---:|---|
| [London Eye](https://www.openstreetmap.org/way/204068874) | -672 | 740 | [135 m overall, 120 m wheel, 32 capsules](https://www.londoneye.com/about-us/history/). Twin rim rails, spokes and a cantilevered support. |
| [The Shard](https://www.openstreetmap.org/way/31110737) | 1635 | 622 | [309.6 m](https://www.the-shard.com/about/). Eight tapered glass planes terminate at different heights around an open crown. |
| [30 St Mary Axe](https://www.openstreetmap.org/way/4959489) | 2059 | -498 | [180 m](https://www.arup.com/globalassets/downloads/insights/t/tall-buildings-rising-to-the-net-zero-challenge/tall-buildings-rising-to-the-net-zero-challenge_arupv2-1.pdf#page=15). A 57 m maximum diameter based on the footprint, spiral glazing and a diamond lattice. |
| [St Paul's Cathedral](https://www.openstreetmap.org/way/369161987) | 800 | -420 | [111 m to the cross](https://www.stpauls.co.uk/explore-our-map). Cruciform plan, paired western towers, two-storey portico, drum, dome and lantern. |
| Tower Bridge [north](https://www.openstreetmap.org/way/367652787) and [south](https://www.openstreetmap.org/way/367652791) | 2404 | 499 | [Nearly 63 m from roadway to crest and 66 m clear central span](https://www.towerbridge.org.uk/stories/top-facts-of-tower-bridge). The roadway sits 10 m above the map plane. Paired high walkways and suspended side spans follow the mapped bridge axis. |
| [Elizabeth Tower](https://www.openstreetmap.org/way/123557148) | -1011 | 1034 | [96 m tower, 12 m square shaft and four 7 m dials](https://www.parliament.uk/globalassets/documents/commons-information-office/Big-Ben.pdf#page=2). Decorative hands are static. |

The models approximate silhouettes for the simulator. Individual roof pitches, glazing, tracery, ornament and colours are artistic choices. All elevations use a flat ground or river plane. These visual meshes do not define flight restrictions.
