"""Build the offline London map from the Geofabrik Greater London PBF."""
import re
import random
import struct
import zlib
import sys
from pathlib import Path

import mapbox_earcut
import numpy as np
import osmium
import shapely
from shapely.geometry import Polygon, LineString
from shapely.geometry.polygon import orient

OUT = Path(__file__).resolve().parents[1] / 'src' / 'data'
BOUNDS = shapely.box(-7000, -5500, 11000, 5500)
LONDON = shapely.box(-10000, -7500, 14000, 7500)
LONDON_EXTENSION = LONDON.difference(BOUNDS)


def local(node):
    return ((node.lon + .11) * 69400, (51.51 - node.lat) * 111200)


def extract(source, project, bounds=BOUNDS):
    left, top, right, bottom = bounds.bounds
    roads = {'primary', 'secondary', 'tertiary', 'trunk', 'residential', 'unclassified', 'motorway', 'pedestrian', 'living_street'}
    processor = (osmium.FileProcessor(source).with_areas()
                 .with_filter(osmium.filter.EntityFilter(osmium.osm.AREA | osmium.osm.WAY))
                 .with_filter(osmium.filter.KeyFilter('building', 'building:part', 'natural', 'leisure', 'landuse', 'railway', 'highway', 'waterway')))
    for obj in processor:
        tags = obj.tags
        if obj.is_way():
            if tags.get('tunnel', 'no') != 'no' or tags.get('location') == 'underground':
                continue
            if tags.get('railway') in ('rail', 'light_rail', 'subway', 'tram'):
                kind = 'rail'
            elif tags.get('highway', '').split('_link')[0] in roads:
                kind = 'bridge' if 'bridge' in tags else 'road'
            else:
                continue
            ring = obj.nodes
        else:
            if tags.get('building:part', 'no') != 'no':
                kind = 'part'
            elif tags.get('building', 'no') != 'no':
                kind = 'building'
            elif tags.get('railway') == 'platform':
                kind = 'platform'
            elif tags.get('natural') == 'wood' or tags.get('landuse') == 'forest':
                kind = 'forest'
            elif tags.get('natural') == 'water' or tags.get('waterway') == 'riverbank':
                kind = 'water'
            elif tags.get('leisure') in ('park', 'garden', 'pitch', 'common') or tags.get('landuse') in ('grass', 'recreation_ground', 'cemetery'):
                kind = 'park'
            else:
                continue
            ring = next(iter(obj.outer_rings()), None)
            if not ring:
                continue
        x, z = project(ring[0])
        if kind in ('building', 'part') and not (left - 700 <= x <= right + 700 and top - 700 <= z <= bottom + 700):
            continue
        if obj.is_way():
            geom = LineString(list(map(project, ring)))
        else:
            geom = shapely.MultiPolygon([
                Polygon(list(map(project, outer)), [list(map(project, inner)) for inner in obj.inner_rings(outer)])
                for outer in obj.outer_rings()])
        if geom.intersects(bounds):
            yield kind, obj.id, dict(tags), geom


def polygons(geometry):
    if geometry.is_empty:
        return
    if geometry.geom_type == 'Polygon':
        yield orient(geometry)
    elif hasattr(geometry, 'geoms'):
        for part in geometry.geoms:
            yield from polygons(part)


# The renderer supplies more detailed models for these OSM footprints.
LANDMARKS = {9918978, 10012122, 62221474, 247114296, 408137748, 738323974,
             735305482, 735305492, 735305574, 735305582, 735315948}
ROAD_WIDTH = {'motorway': 17, 'trunk': 16, 'primary': 14, 'secondary': 11,
              'tertiary': 9, 'residential': 6, 'pedestrian': 5, 'living_street': 5}


def metres(value):
    match = re.fullmatch(r"""(\d+(?:\.\d+)?)\s*(m|metres?|meters?|ft|feet|'|")?(?:\s*(\d+)")?""",
                         value.strip().lower().replace(',', '.'))
    if not match:
        return None
    n = float(match[1])
    if match[2] in ("ft", "feet", "'"):
        return n * .3048 + int(match[3] or 0) * .0254
    return n * .0254 if match[2] == '"' else n


def heights(tags, ident, limit=320):
    low = metres(tags.get('min_height', '')) or 3.2 * (metres(tags.get('building:min_level', '')) or 0)
    high = metres(tags.get('height', ''))
    if not high:
        floors = metres(tags.get('building:levels', ''))
        roof = metres(tags.get('roof:height', '')) or 3 * (metres(tags.get('roof:levels', '')) or 0)
        high = floors * 3.2 + roof if floors else low + 8 + ident % 7
    return round(min(low, limit - 1)), round(min(high, limit))


def destinations(candidates):
    from restrictions import in_exercise, zones
    mask = shapely.union_all([Polygon(zone).buffer(40) for zone in zones])
    shapely.prepare(mask)
    homes = sorted(set(candidates))
    random.Random(91).shuffle(homes)
    valid = [point for point in homes if not in_exercise(*point) and not mask.covers(shapely.Point(point))]
    return valid[:1024]


def write_destinations(path, points):
    if len(points) != 1024:
        raise ValueError('Need 1,024 delivery targets')
    path.write_bytes(b''.join(struct.pack('<hh', *point) for point in points))


def clipped(geom, bounds, london_water):
    # Simplifying a longer reach of the Thames moves banks in central London.
    # Keep the original clip and share its endpoints across both halves.
    if london_water and geom.intersects(BOUNDS.boundary):
        seam = geom.intersection(BOUNDS.boundary)
        for region in (BOUNDS, LONDON_EXTENSION):
            part = geom.intersection(region).simplify(1.6)
            yield from polygons(shapely.snap(part, seam, 1.6))
        return
    if not bounds.contains(geom):
        geom = geom.intersection(bounds)
    yield from polygons(geom.simplify(1.6))


def build(features, *, london):
    bounds = LONDON if london else BOUNDS
    left, top, right, bottom = bounds.bounds
    cols, rows = int((right - left) / 1000), int((bottom - top) / 1000)
    tiles = [bytearray() for _ in range(cols * rows)]
    pack = struct.Struct('<hhhB').pack
    addresses = []
    buildings, parts, courtyards = 0, 0, 0
    features = list(features)
    limit = 320 if london else 1000
    landmarks = LANDMARKS if london else set()
    landmark_mask = shapely.union_all([geom for _, i, _, geom in features if i in landmarks])
    shapely.prepare(landmark_mask)
    # Only trim a shell where a mapped part starts on the ground.
    bases = [geom for kind, i, tags, geom in features if kind == 'part' and
             geom.area >= 12 and tags.get('location') != 'underground' and
             tags.get('building') != 'construction' and heights(tags, i, limit)[0] == 0 and
             heights(tags, i, limit)[1] > 0 and geom.is_valid]
    tree = shapely.STRtree(bases)
    for kind, ident, tags, geom in features:
        # Tower Bridge's two moving leaves replace the fixed deck and road.
        if london and ((kind == 'part' and ident in (1868113688, 1868113690)) or (
                kind == 'bridge' and ident in (97440715, 153173958))):
            continue
        low = 0
        if kind in ('building', 'part'):
            if ident in landmarks or geom.area < (12 if kind == 'part' else 70):
                continue
            if tags.get('location') == 'underground' or tags.get('building') == 'construction':
                continue
            low, h = heights(tags, ident, limit)
            if h <= low:
                continue
            tint = 14 if h > 100 else 4 if h > 55 else 5 + ident % 3
            if not geom.is_valid:
                geom = geom.buffer(0)
            if kind == 'part':
                if landmark_mask.covers(geom.representative_point()):
                    continue
                parts += 1
            else:
                if london and geom.area >= 95 and 'addr:housenumber' in tags and 'addr:street' in tags:
                    pt = geom.representative_point()
                    x, z = round(pt.x), round(pt.y)
                    if -5500 <= x <= 9500 and abs(z) <= 4400:
                        addresses.append((x, z))
                indices = tree.query(geom, predicate='intersects')
                if len(indices):
                    geom = geom.difference(shapely.union_all(tree.geometries[indices]))
                    if geom.is_empty:
                        continue
                buildings += 1
        elif kind in ('road', 'bridge', 'rail'):
            road = tags.get('highway', '')
            lanes = metres(tags.get('lanes', ''))
            width = metres(tags.get('width', '')) or (3.4 * lanes if lanes else ROAD_WIDTH.get(road, 7))
            if kind == 'rail':
                width, tint = 3.5, 10
            else:
                tint = 3 if kind == 'bridge' else 11 if ROAD_WIDTH.get(road, 0) >= 11 else 2
            geom = geom.simplify(2).buffer(max(1.5, min(16, width / 2)), cap_style=2, join_style=2)
            h = 5 if tags.get('bridge', 'no') != 'no' else 2 if kind == 'rail' else 1
        else:
            h, tint = {'water': (3, 0), 'park': (0, 1), 'forest': (1, 13), 'platform': (4, 12)}[kind]
        if not geom.is_valid:
            geom = geom.buffer(0)
        for poly in clipped(geom, bounds, london and kind == 'water'):
            xmin, zmin, xmax, zmax = poly.bounds
            col = min(cols - 1, int((xmin + xmax - 2 * left) / 2000))
            row = min(rows - 1, int((zmin + zmax - 2 * top) / 2000))
            vertices = tiles[row * cols + col]
            points, ends = [], []
            for ring in [poly.exterior, *poly.interiors]:
                coords = [(round(x), round(z)) for x, z in ring.coords]
                points.extend(coords[:-1])
                ends.append(len(points))
                if kind in ('building', 'part'):
                    for a, b in zip(coords, coords[1:]):
                        if a == b:
                            continue
                        side = 8 if a[1] > b[1] else 9
                        low_a, low_b = pack(*a, low, side), pack(*b, low, side)
                        top_a, top_b = pack(*a, h, side), pack(*b, h, side)
                        vertices.extend(low_a + top_a + top_b + low_a + top_b + low_b)
            courtyards += len(ends) - 1
            indices = mapbox_earcut.triangulate_float64(np.array(points, dtype='f8'), np.array(ends, dtype='u4'))
            for index in reversed(indices):
                vertices.extend(pack(*points[index], h, tint))

    print(buildings, 'buildings,', parts, 'parts,', courtyards, 'holes', flush=True)
    return tiles, addresses


def write_tiles(tiles, path):
    meta, data = bytearray(), bytearray()

    def append(records):
        # Preserve the first occurrence of each position/colour pair so
        # neighbouring triangles also have neighbouring indices.
        unique, first, inverse = np.unique(records, return_index=True, return_inverse=True)
        if len(unique) > 65536:
            # Split on triangle boundaries, retaining draw order for coplanar
            # surfaces. Each child gets its own bounds and 16-bit indices.
            triangles = len(records) // 3
            middle = triangles // 2 * 3
            append(records[:middle])
            append(records[middle:])
            return
        order = first.argsort()
        vertices = unique[order].view('u1').reshape(-1, 7)
        indices = order.argsort()[inverse].astype('<u2')
        xyz = np.frombuffer(vertices, dtype='<i2,<i2,<i2,u1')
        meta.extend(struct.pack('<IIhhhhH', len(unique), len(indices), xyz['f0'].min(), xyz['f1'].min(),
                                xyz['f0'].max(), xyz['f1'].max(), xyz['f2'].max()))
        data.extend(np.diff(vertices, axis=0, prepend=np.zeros((1, 7), 'u1')).tobytes())
        data.extend(np.diff(indices, prepend=np.uint16(0)).tobytes())

    for tile in tiles:
        if tile:
            append(np.frombuffer(tile, dtype='V7'))
    path.with_name('tiles.bin').write_bytes(meta)
    path.write_bytes(zlib.compress(data, 6))


if __name__ == '__main__':
    tiles, addresses = build(extract(sys.argv[1], local, LONDON), london=True)
    write_destinations(OUT / 'metro.bin', destinations(addresses))
    write_tiles(tiles, OUT / 'london.bin')
