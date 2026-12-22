import struct
import unittest
import zlib
from pathlib import Path


class OfflineMapTest(unittest.TestCase):
    def test_tile_directory_matches_mesh(self):
        data = Path(__file__).resolve().parents[1] / 'src' / 'data'
        for mesh, bounds in ((data / 'london.bin', (-10000, -7500, 14000, 7500)),
                             (data / 'lisbon' / 'map.bin', (-7000, -5500, 11000, 5500))):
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
                    self.assertLessEqual(height, 320)
                    length += n * 7 + indices * 2
                self.assertEqual(tuple(extent), bounds)
                stream = zlib.decompressobj()
                self.assertEqual(len(stream.decompress(mesh.read_bytes())), length)
                self.assertTrue(stream.eof)
                self.assertFalse(stream.unused_data)
