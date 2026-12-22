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

    def test_installation_lists_include_runtime_modules(self):
        root = MODULE_PATH.parent.parent
        installer = (root / "install.lua").read_text(encoding="utf-8")
        unpacker = (root / "rshell-unpack.lua").read_text(encoding="utf-8")

        required = {
            "archive/tinyarc.lua",
            "core/parser.lua",
            "core/links.lua",
            "core/line_editor.lua",
            "core/completion.lua",
            "core/storage.lua",
            "core/file_utils.lua",
            "core/arithmetic.lua",
            "core/path_commands.lua",
            "core/stream_commands.lua",
        }

        installer_match = re.search(r'APP_FILES\\s*=\\s*\\{([^}]*)\\}', installer, re.S)
        unpacker_allowed_match = re.search(r'local allowed\\s*=\\s*\\{([^}]*)\\}', unpacker, re.S)
        unpacker_files_match = re.search(r'local files\\s*=\\s*\\{([^}]*)\\}', unpacker, re.S)

        self.assertIsNotNone(installer_match, "Installer APP_FILES list not found")
        self.assertIsNotNone(unpacker_allowed_match, "Unpacker allowlist not found")
        self.assertIsNotNone(unpacker_files_match, "Unpacker extraction list not found")

        installer_files = set(re.findall(r'"([^"]+)"', installer_match.group(1)))
        unpacker_allowed = set(re.findall(r'\\["([^"]+)"\\]\\s*=\\s*true', unpacker_allowed_match.group(1)))
        unpacker_files = set(re.findall(r'"([^"]+)"', unpacker_files_match.group(1)))

        for name in required:
            self.assertIn(name, ARCHIVE.SOURCE_FILES)
            self.assertIn(name, installer_files)
            self.assertIn(name, unpacker_allowed)
            self.assertIn(name, unpacker_files)


if __name__ == "__main__":
    unittest.main()
