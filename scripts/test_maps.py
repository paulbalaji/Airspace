import csv
import struct
import subprocess
import sys
import unittest
import zlib
from pathlib import Path

from policy import CITIES
from restrictions import in_exercise

DATA = Path(__file__).resolve().parents[1] / 'src' / 'data'
MAPS = [DATA / city for city in CITIES if city != 'london']


class OfflineMapTest(unittest.TestCase):
    def test_london_exercises_match_the_planner(self):
        source = Path(__file__).with_name("restrictions.py")
        polygons = subprocess.check_output([sys.executable, str(source)], text=True)
        self.assertIn(polygons, (DATA.parent / "restricted.zig").read_text())
        for point in [(3519, -3309), (2814, 3693), (3550, -3200), (2710, 3300)]:
            self.assertTrue(in_exercise(*point))
        for stop in struct.iter_unpack("<hh", (DATA / "metro.bin").read_bytes()):
            self.assertFalse(in_exercise(*stop))

    def test_city_networks(self):
        for city in MAPS:
            with self.subTest(city=city.name):
                homes = list(struct.iter_unpack('<hh', (city / 'metro.bin').read_bytes()))
                self.assertEqual(len(homes), 1024)
                self.assertEqual(len(set(homes)), len(homes))
                self.assertTrue(all(-5500 <= x <= 9500 and abs(z) <= 4400 for x, z in homes))
                with (city / 'depots.csv').open() as file:
                    depots = list(csv.DictReader(file))
                sites = [(int(d['x_m']), int(d['z_m'])) for d in depots]
                self.assertEqual(len(sites), 20)
                self.assertEqual(len(set(sites)), len(sites))
                self.assertTrue(all(-7000 <= x < 11000 and abs(z) <= 5500 for x, z in sites))
                self.assertEqual(sum(int(d['aircraft']) for d in depots), 6000)
                self.assertEqual(sum(int(d['pads']) for d in depots), 1000)
                self.assertTrue(all(0 < int(d['pads']) <= int(d['aircraft']) for d in depots))

    def test_tile_directory_matches_mesh(self):
        maps = [(DATA / 'london.bin', (-10000, -7500, 14000, 7500))]
        maps.extend((city / 'map.bin', (-7000, -5500, 11000, 5500)) for city in MAPS)
        for mesh, bounds in maps:
            with self.subTest(mesh=mesh):
                directory = mesh.with_name('tiles.bin').read_bytes()
                self.assertTrue(directory)
                length = 0
                left, top, right, bottom = bounds
                extent = [right, bottom, left, top]
                for n, indices, x0, z0, x1, z1, height in struct.iter_unpack('<IIhhhhH', directory):
                    self.assertTrue(0 < n <= 65536)
                    self.assertTrue(indices > 0 and indices % 3 == 0)
                    self.assertTrue(left <= x0 <= x1 <= right)
                    self.assertTrue(top <= z0 <= z1 <= bottom)
                    extent = [min(extent[0], x0), min(extent[1], z0),
                              max(extent[2], x1), max(extent[3], z1)]
                    self.assertLessEqual(height, 320 if mesh.name == 'london.bin' else 1000)
                    length += n * 7 + indices * 2
                self.assertEqual(tuple(extent), bounds)
                stream = zlib.decompressobj()
                self.assertEqual(len(stream.decompress(mesh.read_bytes())), length)
                self.assertTrue(stream.eof)
                self.assertFalse(stream.unused_data)
