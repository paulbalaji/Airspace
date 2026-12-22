# London and Lisbon data

© [OpenStreetMap contributors](https://www.openstreetmap.org/copyright). The derived files `london.bin`, `tiles.bin`, `metro.bin`, `homes.bin` and all files under `lisbon/` are available under the [Open Database License 1.0](https://opendatacommons.org/licenses/odbl/1-0/).

London uses [Geofabrik's Greater London extract](https://download.geofabrik.de/europe/united-kingdom/england/greater-london.html) with OSM replication timestamp 2026-12-20T21:21:20Z and SHA-256 `44e5847a31edf39ba33bda9dc57d99d9b45a17ae1d4835cb408190011b9efa1b`.

Lisbon uses [BBBike's Lisbon extract](https://download.bbbike.org/osm/bbbike/Lisbon/) with OSM replication timestamp 2026-12-19T00:00:00Z and SHA-256 `5b9293a43f4f1bc893edb6f1a4664a74c096d093ec1f157df45d49f3201c0128`.

The viewer and simulations work offline.

To refresh from a newer snapshot, install the import dependencies at the project root and run the commands for your city. The download URLs roll forward. New snapshots can change the sample, routes, replay compatibility and benchmark results.

```sh
python3 -m venv .tools/geo-env
.tools/geo-env/bin/python -m pip install osmium==4.4.0 shapely==2.0.7 numpy==2.0.2 mapbox-earcut==2.1.0

# London
curl -fL https://download.geofabrik.de/europe/united-kingdom/england/greater-london-latest.osm.pbf -o .tools/london.osm.pbf
.tools/geo-env/bin/python scripts/london.py .tools/london.osm.pbf

# Lisbon
curl -fL https://download.bbbike.org/osm/bbbike/Lisbon/Lisbon.osm.pbf -o .tools/lisbon.osm.pbf
.tools/geo-env/bin/python scripts/lisbon.py .tools/lisbon.osm.pbf
```

## Sweep fingerprints

After either import, or after editing depots, fleet sizes, chargers, stops or London restrictions, refresh the IDs from the repository root with Zig 0.17.1.

```sh
zig run src/sweep_ids.zig
zig build test
```

Commit `src/data/sweep_ids.zig` with the inputs. The tests recompute both fingerprints and fail on stale values. A direct build of either sweep uses the checked-in IDs, so regenerate them before comparing local edits. Lisbon uses the same fingerprint as its recordings.

## Geometry and coverage

Coordinates are local metres east and south. London uses 51.51° N, 0.11° W and 69,400 metres per degree longitude. Lisbon uses 38.738° N, 9.165° W and 111,320 × cos(latitude) metres per degree longitude. Both use 111,200 metres per degree latitude. The London background covers 24 × 15 km, from x = −10,000 to 14,000 m and z = −7,500 to 7,500 m. Lisbon covers 18 × 11 km, from x = −7,000 to 11,000 m and z = −5,500 to 5,500 m. Both heatmap grids retain the 18 × 11 km bounds. Geometry is simplified at 1.6 m and rounded to whole metres. Terrain is flat.

- London retains its original delivery points, depots and restrictions. The importer clips water polygons crossing the old 18 × 11 km boundary into two regions before simplification. It snaps the two outlines to shared crossing points so extending the Thames keeps the central banks in place.
- Building outlines of at least 70 m² and parts of at least 12 m² are extruded with interior rings for courtyards. Ground-level parts cut away overlapping outlines. London's custom landmarks replace their OSM shells and associated parts. The importer omits the two road segments and deck sections under the moving leaves of Tower Bridge. Small structures, underground features and construction sites may be absent.
- Heights use mapped height and minimum height tags in metres or imperial units, then level counts at 3.2 m per storey with roof allowance where available. The fallback adds 8–14 m based on the feature ID. Heights are capped at 320 m. Roofs are flat and complex building parts can overlap.
- Roads use tagged widths, lane counts or class defaults. Selected surface railways, station platforms, bridges, water, wooded areas and parks provide context. The vertical offsets of these surfaces are illustrative.
- Lisbon fills the Tagus estuary from directed coastline ways. The importer clips them to the map, closes each face along the boundary and rejects incomplete or conflicting shorelines.

## Offline files

- `london.bin` and `lisbon/map.bin` are zlib streams. Each tile stores unique vertices followed by little-endian u16 triangle indices in draw order. Each vertex holds x, z and height as little-endian i16 values followed by one palette byte. The seven byte positions are delta encoded separately modulo 256. Indices use deltas modulo 65,536. All deltas start from zero per tile.
- `tiles.bin` in each directory lists mesh batches in row-major order from the northwest. The importer skips empty cells in the grid of one-kilometre squares (24 × 15 for London and 18 × 11 for Lisbon). Cells exceeding 65,536 distinct vertices split into consecutive batches on triangle boundaries. Each 18-byte record stores vertex count, index count, minimum x and z, maximum x and z, and maximum height in little-endian `IIhhhhH` format. Polygons are assigned by bounding-box centre. Each batch has its own bounds for camera culling.
- `metro.bin` stores 1,024 unique little-endian i16 coordinate pairs. The seeded sample uses interior points from buildings of at least 95 m² with street and house number tags, rounded to metres. It includes commercial premises. Candidates lie within x = −5,500 to 9,500 m and z = −4,400 to 4,400 m. London excludes [simulation restrictions](../../docs/restrictions.md) with a 40 m margin. Lisbon samples 1,024 of 10,021 distinct onshore points using seed 91 and has no local restriction model. The locations approximate delivery targets.
- `lisbon/depots.csv` records the OSM object type, ID, projected location, mapped area and simulated aircraft and charging pad allocations for each of 20 sites. The importer considers industrial, warehouse, postal depot and distribution areas of at least 500 m² on the land side of the coastline. The selected sites are hypothetical. Floor space, power supply, rooftop access and operating permissions are unverified.
- `homes.bin` retains the 128 destinations from the original central London extract for the five-hub stress control. The importer deliberately leaves this fixed sample unchanged.
