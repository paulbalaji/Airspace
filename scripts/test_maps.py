import struct
import unittest
import zlib
from pathlib import Path


class OfflineMapTest(unittest.TestCase):
    def test_tile_directory_matches_mesh(self):
        data = Path(__file__).resolve().parents[1] / 'src' / 'data'
        for mesh in (data / 'london.bin', data / 'lisbon' / 'map.bin'):
            with self.subTest(mesh=mesh):
                directory = mesh.with_name('tiles.bin').read_bytes()
                self.assertTrue(directory)
                length = 0
                for n, indices, x0, z0, x1, z1, height in struct.iter_unpack('<IIhhhhH', directory):
                    self.assertTrue(0 < n <= 65536)
                    self.assertTrue(indices > 0 and indices % 3 == 0)
                    self.assertTrue(-7000 <= x0 <= x1 <= 11000)
                    self.assertTrue(-5500 <= z0 <= z1 <= 5500)
                    self.assertLessEqual(height, 320)
                    length += n * 7 + indices * 2
                stream = zlib.decompressobj()
                self.assertEqual(len(stream.decompress(mesh.read_bytes())), length)
                self.assertTrue(stream.eof)
                self.assertFalse(stream.unused_data)
