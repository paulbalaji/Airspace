"""Build an offline city network and mesh from a BBBike OSM extract."""
import argparse
import csv
import math
import random
from pathlib import Path

import osmium
import shapely
from shapely.geometry.polygon import orient

from depots import write_depots
from london import BOUNDS, OUT, build, extract, write_destinations, write_tiles

# Local origins. The shared map window is centred 2 km east of x=0.
CITIES = {
    'lisbon': (38.738, -9.165),
    'newyork': (40.735, -74.009),
    'singapore': (1.310, 103.827),
    'sydney': (-33.876, 151.173),
    'capetown': (-33.933, 18.437),
    'toronto': (43.679, -79.414),
    'buenosaires': (-34.610, -58.444),
    'tokyo': (35.680, 139.729),
    'barcelona': (41.395, 2.143),
}


class Projection:
    def __init__(self, lat, lon):
        self.lat, self.lon = lat, lon
        self.east = 111320 * math.cos(math.radians(lat))
        self.south = 111200

    def __call__(self, node):
        return (node.lon - self.lon) * self.east, (self.lat - node.lat) * self.south


def clipped_faces(lines):
    # Close clipped shorelines along the map boundary. Every resulting face
    # must lie on a consistent side of all the coastline segments it touches.
    parts = [part for line in lines for part in shapely.get_parts(line.intersection(BOUNDS))
             if part.geom_type == 'LineString' and not part.is_empty]
    faces, cuts, dangles, invalid = shapely.polygonize_full(
        shapely.get_parts(shapely.union_all([*parts, BOUNDS.boundary])))
    if not (cuts.is_empty and dangles.is_empty and invalid.is_empty):
        raise ValueError('Incomplete shoreline')
    return parts, list(faces.geoms)


def shoreline(lines):
    parts, faces = clipped_faces(lines)
    if not parts:
        return shapely.MultiPolygon()
    edges = {(a, b) for line in parts for a, b in zip(line.coords, line.coords[1:])}
    sea = []
    for face in faces:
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
            raise ValueError('Missing or inconsistent coastline')
        if 'water' in sides:
            sea.append(poly)
    return shapely.union_all(sea)


def lake_ontario(source, project):
    # The Toronto extract clips Lake Ontario's outer ring. Unlike coastline
    # ways, the relation's member ways can run in either direction.
    relations = osmium.FileProcessor(source).with_filter(osmium.filter.EntityFilter(osmium.osm.RELATION))
    members = next(({m.ref for m in r.members if m.type == 'w' and m.role in ('outer', 'inner')}
                    for r in relations if r.id == 1206310), set())
    ways = osmium.FileProcessor(source).with_locations().with_filter(osmium.filter.EntityFilter(osmium.osm.WAY))
    _, regions = clipped_faces(shapely.LineString(list(map(project, w.nodes))) for w in ways if w.id in members)
    if len(regions) < 2:
        raise ValueError('Missing Lake Ontario shoreline')

    # The origin is on land. Every shared edge crosses the shoreline,
    # including the edges of islands wholly inside the projected region.
    start = next(i for i, region in enumerate(regions) if region.contains(shapely.Point(0, 0)))
    wet = {start: False}
    pending = [start]
    while pending:
        i = pending.pop()
        for j, region in enumerate(regions):
            if i == j or regions[i].intersection(region).length == 0:
                continue
            if j not in wet:
                wet[j] = not wet[i]
                pending.append(j)
            elif wet[j] == wet[i]:
                raise ValueError('Inconsistent Lake Ontario shoreline')
    return shapely.union_all([region for i, region in enumerate(regions) if wet[i]])


def coastline(source, project):
    ways = (osmium.FileProcessor(source).with_locations()
            .with_filter(osmium.filter.EntityFilter(osmium.osm.WAY))
            .with_filter(osmium.filter.TagFilter(('natural', 'coastline'))))
    return shoreline(shapely.LineString(list(map(project, way.nodes))) for way in ways)


def sites(source, water, project, address_key='addr:street'):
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
            if address_key not in tags or 'addr:housenumber' not in tags:
                continue
            if building in (None, 'no', 'construction', 'ruins', 'demolished', 'roof', 'garage', 'garages', 'carport', 'shed'):
                continue
            if tags.get('amenity') == 'post_office' or tags.get('landuse') == 'industrial':
                continue
        ring = next(iter(obj.outer_rings()), None)
        if not ring:
            continue
        x, z = project(ring[0])
        if abs(x - 2000) > 10500 or abs(z) > 7000:
            continue
        poly = shapely.from_wkb(factory.create_multipolygon(obj))
        area = poly.area * project.east * project.south
        if area < 95:
            continue
        pt = poly.representative_point()
        x, z = round((pt.x - project.lon) * project.east), round((project.lat - pt.y) * project.south)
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


def features(source, water, project):
    if not water.is_empty:
        yield 'water', 0, {}, water
    yield from extract(source, project)


def depot_names(source, project, path):
    places = []
    processor = (osmium.FileProcessor(source)
                 .with_filter(osmium.filter.EntityFilter(osmium.osm.NODE))
                 .with_filter(osmium.filter.KeyFilter('place', 'addr:street')))
    for obj in processor:
        tags = obj.tags
        place = tags.get('place') in ('neighbourhood', 'suburb', 'quarter', 'village', 'town', 'locality')
        name = tags.get('name:en', tags.get('name')) if place else tags.get('addr:street')
        if not name or len(name) > 16:
            continue
        x, z = project(obj.location)
        if abs(x - 2000) <= 12000 and abs(z) <= 8500:
            places.append((x, z, name, place))
    names = []
    with path.open() as file:
        for row in csv.DictReader(file):
            x, z = int(row['x_m']), int(row['z_m'])
            _, name = min((math.hypot(px - x, pz - z) + (0 if place else 1000), name)
                          for px, pz, name, place in places if name not in names)
            names.append(name)
    return names


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('city', choices=CITIES)
    parser.add_argument('source', type=Path)
    parser.add_argument('--names', type=Path, help='Write suggested hub names in depot order')
    args = parser.parse_args()
    project = Projection(*CITIES[args.city])
    source = args.source
    water = lake_ontario(source, project) if args.city == 'toronto' else coastline(source, project)
    # Tokyo addresses identify a block and house, without a street.
    address_key = 'addr:block_number' if args.city == 'tokyo' else 'addr:street'
    addresses, depots = sites(source, water, project, address_key)
    print(args.city, len(addresses), 'addresses,', len(depots), 'candidate sites', flush=True)
    homes = destinations(addresses)
    folder = OUT / args.city
    folder.mkdir(exist_ok=True)
    write_depots(folder / 'depots.csv', depots, homes)
    write_destinations(folder / 'metro.bin', homes)
    if args.names:
        args.names.write_text('\n'.join(depot_names(source, project, folder / 'depots.csv')) + '\n')
    tiles, _ = build(features(source, water, project), london=False)
    write_tiles(tiles, folder / 'map.bin')


if __name__ == '__main__':
    main()
