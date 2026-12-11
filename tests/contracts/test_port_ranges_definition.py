import importlib.util
from pathlib import Path
import unittest
import tempfile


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

    def test_source_capability_definition(self):
        with tempfile.TemporaryDirectory() as temp:
            definition = Path(temp) / "docker-port-mapping.env"
            module = Path(temp) / "docker-port-mapping.sh"
            module.touch()
            valid = ("PORT_MAPPING_SERVICE=api\nPORT_MAPPING_CONFIG_KEY=EXTRA_PORTS\n"
                     "PORT_MAPPING_BIND_ADDRESS_KEY=BIND_IP\nPORT_MAPPING_RESERVED_PORTS=8080\n"
                     "PORT_MAPPING_RESERVED_KEYS=WEB_PORT\n")
            definition.write_text(valid)
            data = {"id": "other-app", "schema_version": 2, "ports": [
                {"protocol": "tcp", "container_port": 8080, "host_port_key": "WEB_PORT",
                 "bind_address_key": "BIND_IP", "service": "api"}]}
            files = {"other-app/deploy/docker-port-mapping.env": definition,
                     "deploy/lib/docker-port-mapping.sh": module}
            services = {"api": {"ports": ["${BIND_IP}:${WEB_PORT}:8080"]}}
            config = {"EXTRA_PORTS": {"type": "port_ranges"}, "BIND_IP": {"type": "ipv4"},
                      "WEB_PORT": {"type": "port"}}
            validator.validate_port_mapping_definition(data, files, services, config)
            definition.write_text(valid.replace("PORT_MAPPING_RESERVED_PORTS=8080", "PORT_MAPPING_RESERVED_PORTS=8081"))
            with self.assertRaises(validator.ManifestError):
                validator.validate_port_mapping_definition(data, files, services, config)
