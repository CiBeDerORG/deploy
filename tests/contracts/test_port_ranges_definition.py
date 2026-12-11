import importlib.util
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("validate_app_manifest", ROOT / "tools/validate_app_manifest.py")
validator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(validator)


class PortRangesDefinitionTests(unittest.TestCase):
    def test_valid_ranges(self):
        for value in ("", "1", "3000,18000-18049", "65436-65535"):
            with self.subTest(value=value):
                validator.validate_port_ranges(value)

    def test_invalid_ranges(self):
        for value in ("0", "65536", "01", "10-", "2-1", "3000-3100", "3000-3002,3001", "3000,", "3000:3000", " 3000"):
            with self.subTest(value=value):
                with self.assertRaises(validator.ManifestError):
                    validator.validate_port_ranges(value)
