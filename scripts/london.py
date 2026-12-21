"""Build the offline London map from the Geofabrik Greater London PBF."""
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
BOUNDS = shapely.box(-3600, -2500, 3600, 2500)


def local(node):
    return ((node.lon + .11) * 69400, (51.51 - node.lat) * 111200)


def extract(source):
    roads = {'primary', 'secondary', 'tertiary', 'trunk', 'residential', 'unclassified'}
    processor = (osmium.FileProcessor(source).with_areas()
                 .with_filter(osmium.filter.EntityFilter(osmium.osm.AREA | osmium.osm.WAY))
                 .with_filter(osmium.filter.KeyFilter('building', 'natural', 'leisure', 'highway', 'waterway')))
    for obj in processor:
        tags = obj.tags
        if obj.is_way():
            if tags.get('highway') not in roads or 'tunnel' in tags:
                continue
            ring = obj.nodes
            kind = 'bridge' if 'bridge' in tags else 'road'
        else:
            if 'building' in tags:
                kind = 'building'
            elif tags.get('natural') == 'water' or tags.get('waterway') == 'riverbank':
                kind = 'water'
            elif tags.get('leisure') in ('park', 'garden'):
                kind = 'park'
            else:
                continue
            ring = next(iter(obj.outer_rings()), None)
            if not ring:
                continue
        x, z = local(ring[0])
        if kind != 'water' and (abs(x) > 3700 or abs(z) > 2600):
            continue
        if obj.is_way():
            geom = LineString(list(map(local, ring)))
        else:
            geom = shapely.MultiPolygon([
                Polygon(list(map(local, outer)), [list(map(local, inner)) for inner in obj.inner_rings(outer)])
                for outer in obj.outer_rings()])
        if geom.intersects(BOUNDS):
            yield kind, obj.id, dict(tags), geom


def polygons(geometry):
    if geometry.is_empty:
        return
    if geometry.geom_type == 'Polygon':
        yield orient(geometry)
    elif hasattr(geometry, 'geoms'):
        for part in geometry.geoms:
            yield from polygons(part)


def height_of(tags, seed):
    try:
        if 'height' in tags:
            return float(tags['height'].rstrip(' m'))
        if 'building:levels' in tags:
            return float(tags['building:levels']) * 3.3
    except ValueError:
        pass
    return 9 + seed % 18


def build(features):
    vertices = bytearray()
    pack = struct.Struct('<hhhB').pack
    addresses = []
    count = 0
    for kind, ident, tags, geom in features:
        if kind == 'building':
            if geom.area < 75:
                continue
            h = round(min(320, max(4, height_of(tags, ident))))
            tint = 4 if h > 60 else 5 + ident % 3
            count += 1
            if 'addr:housenumber' in tags and 'addr:street' in tags:
                pt = geom.representative_point()
                x, z = round(pt.x), round(pt.y)
                if abs(x) <= 2400 and abs(z) <= 1440 and not (-1240 <= x <= -820 and 830 <= z <= 1380):
                    addresses.append((x, z))
        elif kind in ('road', 'bridge'):
            geom = geom.simplify(2).buffer(9 if kind == 'bridge' else 5, cap_style=2, join_style=2)
            h, tint = (3, 3) if kind == 'bridge' else (0, 2)
        else:
            h, tint = (2, 0) if kind == 'water' else (1, 1)
        if not geom.is_valid:
            geom = geom.buffer(0)
        geom = geom.intersection(BOUNDS).simplify(2.5)
        for poly in polygons(geom):
            points, ends = [], []
            for ring in [poly.exterior, *poly.interiors]:
                coords = [(round(x), round(z)) for x, z in ring.coords]
                points.extend(coords[:-1])
                ends.append(len(points))
                if kind == 'building':
                    for a, b in zip(coords, coords[1:]):
                        side = 8 if a[1] > b[1] else 9
                        low_a, low_b = pack(*a, 0, side), pack(*b, 0, side)
                        top_a, top_b = pack(*a, h, side), pack(*b, h, side)
                        vertices.extend(low_a + top_a + top_b + low_a + top_b + low_b)
            indices = mapbox_earcut.triangulate_float64(np.array(points, dtype='f8'), np.array(ends, dtype='u4'))
            for index in reversed(indices):
                vertices.extend(pack(*points[index], h, tint))

    homes = random.Random(91).sample(sorted(set(addresses)), 128)
    (OUT / 'homes.bin').write_bytes(b''.join(struct.pack('<hh', *point) for point in homes))
    (OUT / 'london.bin').write_bytes(struct.pack('<I', len(vertices)//7) + zlib.compress(vertices, 6))
    print(count, 'buildings,', len(vertices)//21, 'triangles')


if __name__ == '__main__':
    build(extract(sys.argv[1]))
