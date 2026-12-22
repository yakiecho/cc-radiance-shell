import importlib.util
import unittest
from pathlib import Path


MODULE_PATH = Path(__file__).with_name("build_rshell_archive.py")
SPEC = importlib.util.spec_from_file_location("build_rshell_archive", MODULE_PATH)
ARCHIVE = importlib.util.module_from_spec(SPEC)
assert SPEC and SPEC.loader
SPEC.loader.exec_module(ARCHIVE)


class TinyArcTests(unittest.TestCase):
    def test_round_trip_binary_data(self):
        source = bytes(range(256)) * 8 + b"\x00\x00\x00" + b"radiance" * 100
        self.assertEqual(ARCHIVE.decompress(ARCHIVE.compress(source)), source)

    def test_empty_data(self):
        self.assertEqual(ARCHIVE.decompress(ARCHIVE.compress(b"")), b"")

    def test_rejects_truncated_marker(self):
        with self.assertRaisesRegex(ValueError, "incomplete marker"):
            ARCHIVE.decompress(b"\x00\x01")

    def test_rejects_invalid_back_reference(self):
        with self.assertRaisesRegex(ValueError, "invalid back-reference"):
            ARCHIVE.decompress(b"\x00\x00\x10")

    def test_enforces_output_limit_for_literal_bytes(self):
        expanded = b"A" * (2 * 1024 * 1024 + 1)
        encoded = ARCHIVE.compress(expanded)
        with self.assertRaisesRegex(ValueError, "2 MiB limit"):
            ARCHIVE.decompress(encoded)

    def test_distance_limit_matches_wire_format(self):
        self.assertEqual(ARCHIVE.MAX_DISTANCE, 4095)
        self.assertLessEqual((ARCHIVE.MAX_DISTANCE << 4) | 15, 65535)

    def test_runtime_archive_contains_every_declared_file(self):
        packed_tree = ARCHIVE.serialize_runtime_tree()
        for name in ARCHIVE.SOURCE_FILES:
            encoded_name = b'[' + ARCHIVE.lua_quote(name.encode("utf-8")) + b']='
            self.assertIn(encoded_name, packed_tree)


if __name__ == "__main__":
    unittest.main()
