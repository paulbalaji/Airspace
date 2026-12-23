# Offline city data

© [OpenStreetMap contributors](https://www.openstreetmap.org/copyright). The derived files `london.bin`, `tiles.bin`, `metro.bin`, `homes.bin` and the meshes, tile directories, stops and depot tables in every city folder are available under the [Open Database License 1.0](https://opendatacommons.org/licenses/odbl/1-0/).

London uses [Geofabrik's Greater London extract](https://download.geofabrik.de/europe/united-kingdom/england/greater-london.html) with OSM replication timestamp 2026-12-20T21:21:20Z and SHA-256 `44e5847a31edf39ba33bda9dc57d99d9b45a17ae1d4835cb408190011b9efa1b`.

The other maps use [BBBike extracts](https://download.bbbike.org/osm/bbbike/) with OSM replication timestamp 2026-12-19T00:00:00Z. Each link points to the rolling extract. Check its hash before trying to reproduce these inputs.

| City | Latitude (°) | Longitude (°) | SHA-256 of the PBF |
| --- | ---: | ---: | --- |
| [barcelona](https://download.bbbike.org/osm/bbbike/Barcelona/Barcelona.osm.pbf) | 41.395 | 2.143 | `bfe215eef760f304bbf8d458ff3c93ba5a6cba3d7a16036863847a95099d31e6` |
| [buenosaires](https://download.bbbike.org/osm/bbbike/BuenosAires/BuenosAires.osm.pbf) | -34.610 | -58.444 | `38f0689824dca6b1dda450ce1492de923ff796ae47defd7b1d979a310c440a87` |
| [capetown](https://download.bbbike.org/osm/bbbike/CapeTown/CapeTown.osm.pbf) | -33.933 | 18.437 | `39c6496b6669ec118c2d9e86b9e18751019843e4605e73ea5f618b7abfde82c1` |
| [lisbon](https://download.bbbike.org/osm/bbbike/Lisbon/Lisbon.osm.pbf) | 38.738 | -9.165 | `5b9293a43f4f1bc893edb6f1a4664a74c096d093ec1f157df45d49f3201c0128` |
| [newyork](https://download.bbbike.org/osm/bbbike/NewYork/NewYork.osm.pbf) | 40.735 | -74.009 | `2d8dc18478c318922a77ad9185508117b2759dfb4a6989a406bfb7fd80adf16c` |
| [singapore](https://download.bbbike.org/osm/bbbike/Singapore/Singapore.osm.pbf) | 1.310 | 103.827 | `a66837e76a262966bed0f4b8a05d2d7a9689a46d2290f55f9982a182e1e6a34e` |
| [sydney](https://download.bbbike.org/osm/bbbike/Sydney/Sydney.osm.pbf) | -33.876 | 151.173 | `3f062e8614a63826b09713b5b6f8709f7fa1aa6d43458c1fffa6efd8edfd3a01` |
| [tokyo](https://download.bbbike.org/osm/bbbike/Tokyo/Tokyo.osm.pbf) | 35.680 | 139.729 | `cca4f1abd01cf94fe55c03180047a7ed0117d9fb9b43059bddd52de8163e4f63` |
| [toronto](https://download.bbbike.org/osm/bbbike/Toronto/Toronto.osm.pbf) | 43.679 | -79.414 | `f8139a9e3d7ab7fa3db1bf0b5cc49ae09fc831910b254d6256bb86e78fff5796` |

To refresh from a newer snapshot, install the import dependencies at the project root and run the commands for your city. New snapshots can change the sample, routes, replay compatibility and benchmark results.

```sh
python3 -m venv .tools/geo-env
.tools/geo-env/bin/python -m pip install osmium==4.4.0 shapely==2.0.7 numpy==2.0.2 mapbox-earcut==2.1.0

# London
curl -fL https://download.geofabrik.de/europe/united-kingdom/england/greater-london-latest.osm.pbf -o .tools/london.osm.pbf
.tools/geo-env/bin/python scripts/london.py .tools/london.osm.pbf

# Lisbon, or use the matching extract link and city ID above
curl -fL https://download.bbbike.org/osm/bbbike/Lisbon/Lisbon.osm.pbf -o .tools/lisbon.osm.pbf
.tools/geo-env/bin/python scripts/cities.py lisbon .tools/lisbon.osm.pbf
```

## Sweep fingerprints

After each import, or after editing depots, fleet sizes, chargers, stops or London restrictions, refresh the IDs from the repository root with Zig 0.17.1.

```sh
zig run src/sweep_ids.zig
zig build test
```

Commit `src/data/sweep_ids.zig` with the inputs. The tests recompute all fingerprints and fail on stale values. A direct build of either sweep uses the checked-in IDs, so regenerate them before comparing local edits. Outside London, sweeps and v5 recordings combine the map ID with the [battery model](../../docs/model.md#metro) version. Older v4 recordings use the map ID alone. Refresh them before recording or opening replays after a map change. Check the [depot names](../metros.zig) against the new site order. The importer can suggest nearby names with `--names FILE`.

## Geometry and coverage

Coordinates are local metres east and south. London uses 51.51° N, 0.11° W and 69,400 metres per degree longitude. The other cities use the origins above and 111,320 × cos(latitude) metres per degree longitude. All use 111,200 metres per degree latitude. The London background covers 24 × 15 km, from x = −10,000 to 14,000 m and z = −7,500 to 7,500 m. The other cities cover 18 × 11 km, from x = −7,000 to 11,000 m and z = −5,500 to 5,500 m. All heatmap grids retain the 18 × 11 km bounds. Geometry is simplified at 1.6 m and rounded to whole metres. Terrain is flat.

- London retains its original delivery points, depots and restrictions. The importer clips water polygons crossing the old 18 × 11 km boundary into two regions before simplification. It snaps the two outlines to shared crossing points so extending the Thames keeps the central banks in place.
- Building outlines of at least 70 m² and parts of at least 12 m² are extruded with interior rings for courtyards. Ground-level parts cut away overlapping outlines. London's custom landmarks replace their OSM shells and associated parts. The importer omits the two road segments and deck sections under the moving leaves of Tower Bridge. Small structures, underground features and construction sites may be absent.
- Heights use mapped height and minimum height tags in metres or imperial units, then level counts at 3.2 m per storey with roof allowance where available. The fallback adds 8–14 m based on the feature ID. Heights are capped at 320 m for London and 1,000 m elsewhere. Roofs are flat and complex building parts can overlap.
- Roads use tagged widths, lane counts or class defaults. Selected surface railways, station platforms, bridges, water, wooded areas and parks provide context. The vertical offsets of these surfaces are illustrative.
- The BBBike importer fills seas and estuaries from directed coastline ways. The importer clips them to the map, closes each face along the boundary and rejects incomplete or conflicting shorelines. Toronto uses the clipped member ways of [Lake Ontario](https://www.openstreetmap.org/relation/1206310). Starting at the dry projection origin, crossing each shore switches between land and water, preserving the islands.

## Offline files

The viewer build [packs each city](../pack.zig) once and caches it in Zig's build directory. Within each tile, the low bytes of x, z and height form three arrays, followed by the palette and the three high-byte arrays. The index deltas keep their original order. The viewer decompresses one tile at a time. Only the active city occupies GPU buffers.

The ten compressed meshes went from 65,652,848 to 52,461,586 bytes with macOS zlib on Apple Silicon. [Compare the builds and frame checks](https://github.com/paulbalaji/airspace/issues/230). Fingerprints still use the source files below. Headless commands skip the packing step.

- `london.bin` and each `map.bin` are zlib streams. Each tile stores unique vertices followed by little-endian u16 triangle indices in draw order. Each vertex holds x, z and height as little-endian i16 values followed by one palette byte. The seven byte positions are delta encoded separately modulo 256. Indices use deltas modulo 65,536. All deltas start from zero per tile.
- `tiles.bin` in each directory lists mesh batches in row-major order from the northwest. The importer skips empty cells in the grid of one-kilometre squares (24 × 15 for London and 18 × 11 elsewhere). Cells exceeding 65,536 distinct vertices split into consecutive batches on triangle boundaries. Each 18-byte record stores vertex count, index count, minimum x and z, maximum x and z, and maximum height in little-endian `IIhhhhH` format. Polygons are assigned by bounding-box centre. Each batch has its own bounds for camera culling.
- `metro.bin` stores 1,024 unique little-endian i16 coordinate pairs. The seeded sample uses interior points from buildings of at least 95 m² with street and house number tags (block and house number in Tokyo), rounded to metres. It includes commercial premises. Candidates lie within x = −5,500 to 9,500 m and z = −4,400 to 4,400 m. London excludes [permanent restrictions](../../docs/restrictions.md) with a 40 m margin and both exercise rectangles including their boundaries. Run `zig build test` after a refresh to verify the normal and diversion routes. The other cities sample with seed 91 and have no local restriction model. The locations approximate delivery targets.
- Each `depots.csv` records the OSM object type, ID, projected location, mapped area and simulated aircraft and charging pad allocations for each of 20 sites. The importer considers industrial, warehouse, postal depot and distribution areas of at least 500 m² on the land side of the coastline. The [site selector](../../scripts/depots.py) minimises squared distance to the nearest site by adding then swapping sites. Fleet and pad allocations follow the total distance to assigned stops. The sites are hypothetical. Floor space, power supply, rooftop access and operating permissions are unverified.
- `homes.bin` retains the 128 destinations from the original central London extract for the five-hub stress control. The importer deliberately leaves this fixed sample unchanged.
