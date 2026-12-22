"""Build the offline Lisbon map from the BBBike Lisbon extract."""
import math
import random
import sys

import osmium
import shapely
from shapely.geometry.polygon import orient

from depots import write_depots
from london import BOUNDS, OUT, build, extract, write_destinations, write_tiles

LAT, LON = 38.738, -9.165
EAST = 111320 * math.cos(math.radians(LAT))
SOUTH = 111200


def local(node):
    return (node.lon - LON) * EAST, (LAT - node.lat) * SOUTH


def shoreline(lines):
    # Close clipped shorelines along the map boundary. Every resulting face
    # must lie on a consistent side of all the coastline segments it touches.
    parts = [part for line in lines for part in shapely.get_parts(line.intersection(BOUNDS))
             if part.geom_type == 'LineString' and not part.is_empty]
    faces, cuts, dangles, invalid = shapely.polygonize_full(
        shapely.get_parts(shapely.union_all([*parts, BOUNDS.boundary])))
    if not (cuts.is_empty and dangles.is_empty and invalid.is_empty):
        raise ValueError('Incomplete Lisbon coastline')
    edges = {(a, b) for line in parts for a, b in zip(line.coords, line.coords[1:])}
    sea = []
    for face in faces.geoms:
        # OSM ways have water on the right. Our south-positive z flips
        # handedness, so the water face traverses each edge forwards.
        poly = orient(face)
        sides = set()
        for ring in [poly.exterior, *poly.interiors]:
            for a, b in zip(ring.coords, ring.coords[1:]):
                if (a, b) in edges:
                    sides.add('water')
                if (b, a) in edges:
                    sides.add('land')
        if len(sides) != 1:
            raise ValueError('Missing or inconsistent Lisbon coastline')
        if 'water' in sides:
            sea.append(poly)
    return shapely.union_all(sea)


def coastline(source):
    ways = (osmium.FileProcessor(source).with_locations()
            .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY))
            .with_filter(osmium.filter.TagFilter(('natural', 'coastline'))))
    return shoreline(shapely.LineString(list(map(local, way.nodes))) for way in ways)


def sites(source, water):
    # Sample intact areas before the mesh importer simplifies outlines
    # or cuts away building parts. Keep coordinates in whole local metres.
    areas = (osmium.FileProcessor(source).with_areas()
             .with_filter(osmium.filter.EntityFilter(osmium.osm.AREA))
             .with_filter(osmium.filter.KeyFilter('building', 'industrial', 'amenity')))
    factory = osmium.geom.WKBFactory()
    shapely.prepare(water)
    addresses, depots = set(), []
    for obj in areas:
        tags = obj.tags
        building = tags.get('building')
        depot = (building in ('industrial', 'warehouse', 'post_depot', 'distribution', 'distribution_centre', 'logistics')
                 or tags.get('industrial') in ('warehouse', 'distribution', 'distribution_centre', 'logistics')
                 or tags.get('amenity') == 'post_depot')
        if tags.get('location') == 'underground':
            continue
        if not depot:
            if 'addr:street' not in tags or 'addr:housenumber' not in tags:
                continue
            if building in (None, 'no', 'construction', 'ruins', 'demolished', 'roof', 'garage', 'garages', 'carport', 'shed'):
                continue
            if tags.get('amenity') == 'post_office' or tags.get('landuse') == 'industrial':
                continue
        poly = shapely.from_wkb(factory.create_multipolygon(obj))
        area = poly.area * EAST * SOUTH
        if area < 95:
            continue
        pt = poly.representative_point()
        x, z = round((pt.x - LON) * EAST), round((LAT - pt.y) * SOUTH)
        if water.intersects(shapely.Point(x, z)):
            continue
        if depot:
            if round(area) >= 500 and -7000 <= x < 11000 and -5500 <= z < 5500:
                depots.append(('way' if obj.from_way() else 'relation', obj.orig_id(), x, z, round(area)))
        elif -5500 <= x <= 9500 and abs(z) <= 4400:
            addresses.add((x, z))
    return sorted(addresses), sorted(depots)


def destinations(addresses):
    return random.Random(91).sample(addresses, 1024)


def features(source, water):
    yield 'water', 0, {}, water
    yield from extract(source, local)


if __name__ == '__main__':
    source = sys.argv[1]
    water = coastline(source)
    addresses, depots = sites(source, water)
    homes = destinations(addresses)
    tiles, _ = build(features(source, water), london=False)
    folder = OUT / 'lisbon'
    folder.mkdir(exist_ok=True)
    write_depots(folder / 'depots.csv', depots, homes)
    write_destinations(folder / 'metro.bin', homes)
    write_tiles(tiles, folder / 'map.bin')
