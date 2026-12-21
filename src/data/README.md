# Central London data

© [OpenStreetMap contributors](https://www.openstreetmap.org/copyright). The derived map files `london.bin` and `homes.bin` are available under the [Open Database License 1.0](https://opendatacommons.org/licenses/odbl/1-0/).

The input was [Geofabrik's Greater London extract](https://download.geofabrik.de/europe/united-kingdom/england/greater-london.html) with OSM replication timestamp 2026-12-20T21:21:20Z and SHA-256 `44e5847a31edf39ba33bda9dc57d99d9b45a17ae1d4835cb408190011b9efa1b`. The viewer and simulations work offline.

To refresh from a newer snapshot, run these commands at the project root. New snapshots can change the sample, routes and benchmark results.

```sh
python3 -m venv .tools/geo-env
.tools/geo-env/bin/python -m pip install osmium==4.4.0 shapely==2.0.7 numpy==2.0.2 mapbox-earcut==2.1.0
curl -fL https://download.geofabrik.de/europe/united-kingdom/england/greater-london-latest.osm.pbf -o .tools/london.osm.pbf
.tools/geo-env/bin/python scripts/london.py .tools/london.osm.pbf
```

The importer approximates local metres east and south of 51.51° N, 0.11° W using 69,400 and 111,200 metres per degree. It clips the scene to 7.2 km by 5 km, simplifies geometry at 2.5 m and rounds coordinates to metres. It includes water, parks, selected roads and bridges, and buildings of at least 75 m². Height comes from OSM height or storey count where available, otherwise a deterministic estimate. The depots are fictional.

- `london.bin` starts with a little-endian u32 vertex count followed by zlib-compressed triangles. Each vertex stores x, z and height as little-endian i16 values followed by one palette byte.
- `homes.bin` contains 128 little-endian i16 coordinate pairs sampled from mapped buildings with street and house number tags. The sample excludes the simulated Parliament zone and a buffer. These points represent potential delivery stops, including commercial premises.
