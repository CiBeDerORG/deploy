import importlib.util
from pathlib import Path
import unittest
import tempfile
import json
import os
import shutil
import subprocess

import yaml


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

    def test_existing_app_enables_mapping_by_source_files_only(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            app = root / "autoglm-gui"
            shutil.copytree(ROOT / "autoglm-gui", app)
            shutil.copytree(ROOT / "schema", root / "schema")
            shutil.copytree(ROOT / "lib", root / "lib")
            shutil.copytree(ROOT / "lib", root / "deploy/lib")
            (root / "deploy/.env").write_text("")
            (root / "deploy/.secrets").write_text("")
            installer = app / "deploy/install.sh"
            script_before = installer.read_bytes()
            compose_before = (app / "deploy/docker-compose.yaml").read_bytes()
            bin_dir = root / "bin"
            bin_dir.mkdir()
            mock = bin_dir / "docker"
            mock.write_text("""#!/usr/bin/env bash
set -euo pipefail
printf '%s\\n' "$*" >> "$DOCKER_CAPTURE"
if [[ "$1" == compose && "$*" == *' config --quiet' && -n "\${REAL_DOCKER:-}" ]]; then
    args=("$@")
    unset 'args[\${#args[@]}-1]'
    "$REAL_DOCKER" "\${args[@]}" --format json > "$COMPOSE_CAPTURE"
fi
""".replace("\\$", "$"))
            mock.chmod(0o755)
            log = root / "docker.log"
            capture = root / "compose.json"
            env = {**os.environ, "PATH": str(bin_dir) + ":" + os.environ["PATH"],
                   "EASYHOSTAGENT_PLATFORM": "macos", "DOCKER_CAPTURE": str(log),
                   "COMPOSE_CAPTURE": str(capture),
                   "REAL_DOCKER": (shutil.which("docker") or "") if os.getenv("EASY_TEST_REAL_COMPOSE") == "1" else ""}
            if os.getenv("EASY_TEST_REAL_COMPOSE") == "1":
                self.assertTrue(env["REAL_DOCKER"], "CI must have Docker Compose")
            def run(mode):
                log.write_text("")
                result = subprocess.run(["bash", str(installer), mode], env=env, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                return log.read_text()

            override = app / "config/docker-compose.easy.yaml"
            self.assertNotIn(str(override), run("install"))
            # 只变更源配置、能力声明和其包清单，不动应用脚本及原始 Compose。
            config = yaml.safe_load((app / "config.yaml").read_text())
            config["fields"].append({"key": "TEST_EXTRA_PORTS", "label": "调试端口",
                                     "type": "port_ranges", "required": False,
                                     "default": "", "custom_input": True, "editable": True,
                                     "description": "仅测试源驱动能力"})
            (app / "config.yaml").write_text(yaml.safe_dump(config, allow_unicode=True))
            manifest_path = app / "app.yaml"
            manifest = yaml.safe_load(manifest_path.read_text())
            declaration = "autoglm-gui/deploy/docker-port-mapping.env"
            manifest["package"]["files"].append({"source": declaration, "destination": declaration})
            manifest_path.write_text(yaml.safe_dump(manifest, allow_unicode=True))
            (root / declaration).write_text(
                "PORT_MAPPING_SERVICE=autoglm-gui\nPORT_MAPPING_CONFIG_KEY=TEST_EXTRA_PORTS\n"
                "PORT_MAPPING_BIND_ADDRESS_KEY=AUTOGLM_GUI_BIND_IP\nPORT_MAPPING_RESERVED_PORTS=8000\n"
                "PORT_MAPPING_RESERVED_KEYS=AUTOGLM_GUI_HTTP_PORT\n")
            fields = validator.resolve_config(manifest, root)
            (app / "deploy/config.env.example").write_text(validator.defaults_text(fields, "env"))
            validator.validate(manifest_path, root)
            # 安装表单或 CLI 写入正常应用配置。
            runtime = app / "config/.env"
            with runtime.open("a") as f:
                f.write('TEST_EXTRA_PORTS="18000-18002,18005"\n')
            commands = run("update")
            for action in ("config --quiet", "pull autoglm-gui", "up -d"):
                self.assertTrue(any(str(override) in line and action in line for line in commands.splitlines()), action)
            self.assertIn('"127.0.0.1:18000-18002:18000-18002/tcp"', override.read_text())
            if env["REAL_DOCKER"]:
                ports = json.loads(capture.read_text())["services"]["autoglm-gui"]["ports"]
                self.assertEqual({(int(p["published"]), p["target"]) for p in ports},
                                 {(8000, 8000), (18000, 18000), (18001, 18001), (18002, 18002), (18005, 18005)})
            runtime.write_text(runtime.read_text().replace("18000-18002,18005", ""))
            self.assertNotIn(str(override), run("update"))
            if env["REAL_DOCKER"]:
                ports = json.loads(capture.read_text())["services"]["autoglm-gui"]["ports"]
                self.assertEqual({int(p["published"]) for p in ports}, {8000})
            # 用真实应用入口和模拟已安装容器标签测试即时编辑；仍使用真实 Compose config。
            # Docker 启停由测试替身记录，不启动 AutoGLM 业务镜像。
            mock_text = mock.read_text()
            mock.write_text(mock_text.replace('if [[ "$1" == compose', """if [[ "$1" == ps ]]; then
    printf '%s\\n' owned-container
    exit 0
fi
if [[ "$1" == inspect || "$1" == image ]]; then
    case "$*" in
        *'com.docker.compose.service'*)
            if [[ "$*" == *'com.docker.compose.project" }}|'* ]]; then
                printf '%s\\n' "autoglm-gui|autoglm-gui|$TEST_APP/deploy|$TEST_APP/deploy/docker-compose.yaml"
            else
                printf '%s\\n' "$TEST_APP/deploy|$TEST_APP/deploy/docker-compose.yaml|autoglm-gui"
            fi ;;
        *'{{.Config.Image}}'*) printf '%s\\n' 'example/image:installed' ;;
        *'{{.Image}}'*|*'{{.Id}}'*) printf 'sha256:%064d\\n' 1 ;;
        *) exit 1 ;;
    esac
    exit 0
fi
if [[ "$1" == compose"""))
            env["TEST_APP"] = str(app)
            runtime.write_text(runtime.read_text().replace('TEST_EXTRA_PORTS=""', 'TEST_EXTRA_PORTS="18010-18012"'))
            commands = run("reconfigure-ports")
            self.assertIn("--no-deps --no-build --pull never", commands)
            self.assertIn(str(override), commands)
            self.assertNotIn(" pull autoglm-gui", commands)
            self.assertNotIn(" build ", commands)
            if env["REAL_DOCKER"]:
                service = json.loads(capture.read_text())["services"]["autoglm-gui"]
                self.assertEqual(service["image"], "example/image:installed")
                self.assertEqual({int(p["published"]) for p in service["ports"]}, {8000, 18010, 18011, 18012})
            runtime.write_text(runtime.read_text().replace("18010-18012", ""))
            commands = run("reconfigure-ports")
            self.assertNotIn(str(override), commands)
            self.assertIn("--no-deps --no-build --pull never", commands)
            if env["REAL_DOCKER"]:
                self.assertEqual({int(p["published"]) for p in json.loads(capture.read_text())["services"]["autoglm-gui"]["ports"]}, {8000})
            self.assertEqual(installer.read_bytes(), script_before)
            self.assertEqual((app / "deploy/docker-compose.yaml").read_bytes(), compose_before)
