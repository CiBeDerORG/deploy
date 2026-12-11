#!/usr/bin/env python3
"""校验 Deploy 商店展示配置与部署包；--all 从 Git 索引读取发布文件列表。"""
from __future__ import annotations

import argparse
import ipaddress
import json
import os
import posixpath
import re
import stat
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

import yaml
from jsonschema import Draft202012Validator, FormatChecker

DEFAULT_ROOT = Path(__file__).resolve().parents[1]
BLOCKED_PARTS = {"data", "state", "backup", "runtime", "workspace"}
BLOCKED_NAMES = {".env", ".secrets", ".git", ".ssh", "id_rsa", "id_ed25519"}
MAX_FILE_BYTES = 5 * 1024 * 1024
MAX_PACKAGE_BYTES = 24 * 1024 * 1024
COMPOSE_VAR = re.compile(r"\$\{([A-Z][A-Z0-9_]*)(?::[^}]*)?\}")


class ManifestError(ValueError):
    """Fail closed; messages contain relative locations, never secret values."""


class UniqueKeyLoader(yaml.SafeLoader):
    def compose_node(self, parent, index):
        if self.check_event(yaml.AliasEvent):
            raise ManifestError("不允许 YAML Alias")
        return super().compose_node(parent, index)


def _mapping(loader: UniqueKeyLoader, node: yaml.nodes.MappingNode):
    result = {}
    for key_node, value_node in node.value:
        key = loader.construct_object(key_node)
        if not isinstance(key, (str, int, float, bool)) or key in result or key == "<<":
            raise ManifestError("Duplicate or unsupported YAML mapping key")
        result[key] = loader.construct_object(value_node)
    return result


UniqueKeyLoader.add_constructor(
    yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, _mapping
)


def yaml_load(path: Path):
    try:
        with path.open("r", encoding="utf-8") as handle:
            return yaml.load(handle, Loader=UniqueKeyLoader)
    except (OSError, UnicodeError, yaml.YAMLError) as exc:
        raise ManifestError(f"Cannot read YAML: {path.name}: {type(exc).__name__}") from exc


def require(ok: bool, detail: str):
    if not ok:
        raise ManifestError(detail)


def safe_parts(raw: str, field: str, *, allow_shared: bool = True) -> tuple[str, ...]:
    require(isinstance(raw, str) and 0 < len(raw) <= 256,
            f"{field}: path must be a nonempty string of at most 256 characters")
    require(not raw.startswith("/") and "\\" not in raw and "\x00" not in raw,
            f"{field}: absolute, backslash or NUL path forbidden")
    pieces = raw.split("/")
    require(all(piece not in ("", ".", "..") for piece in pieces),
            f"{field}: empty/dot/traversal path forbidden")
    require(all(re.fullmatch(r"[A-Za-z0-9_.-]+", piece) for piece in pieces),
            f"{field}: unsafe characters")
    require(not any(piece.startswith(".") or piece.lower() in BLOCKED_NAMES for piece in pieces),
            f"{field}: hidden file or credential path forbidden")
    if not allow_shared:
        require(not any(piece.casefold() in BLOCKED_PARTS for piece in pieces),
                f"{field}: protected data directory forbidden")
    return tuple(pieces)


def verified_file(root: Path, source: str) -> Path:
    pieces = safe_parts(source, "package.source", allow_shared=False)
    current = root
    for piece in pieces:
        current = current / piece
        require(not current.is_symlink(), f"package.source: symlink forbidden: {source}")
    try:
        meta = os.lstat(current)
    except OSError as exc:
        raise ManifestError(f"package.source does not exist: {source}") from exc
    require(stat.S_ISREG(meta.st_mode), f"package.source is not a regular file: {source}")
    require(meta.st_size <= MAX_FILE_BYTES, f"package.source oversized: {source}")
    return current


def compose_port_match(entry, declared: dict) -> bool:
    """Compare Compose port binding without mistaking ':' inside \${VAR:?message}."""
    key = declared["host_port_key"]
    target = int(declared["container_port"])
    protocol = declared["protocol"]
    bind = declared.get("bind_address_key")
    if isinstance(entry, str):
        def variable(k: str) -> str:
            return r"\$\{" + re.escape(k) + r"(?::[^}]*)?\}"
        host_port = variable(key)
        bind_prefix = variable(bind) + ":" if bind else ""
        expected = bind_prefix + host_port + ":" + str(target) + r"(?:/" + protocol + r")?"
        return re.fullmatch(expected, entry) is not None
    if isinstance(entry, dict):
        if str(entry.get("target")) != str(target) or entry.get("protocol", "tcp") != protocol:
            return False
        is_host = key in COMPOSE_VAR.findall(str(entry.get("published", "")))
        is_bind = not bind or bind in COMPOSE_VAR.findall(str(entry.get("host_ip", "")))
        return is_host and is_bind
    return False

def validate_field_presentation(fields: list[dict]) -> None:
    """Validate generic select and conditional-visibility metadata."""
    by_key = {field["key"]: field for field in fields}
    for field in fields:
        key = field["key"]
        options = field.get("options")
        if options is not None:
            require(field["type"] == "string", f"Select options require a string field: {key}")
            values = [option["value"] for option in options]
            require(len(values) == len(set(values)), f"Duplicate select option value: {key}")
            default = field.get("default")
            require(default in (None, "") or default in values,
                    f"Select default is not one of its options: {key}")

        condition = field.get("visible_when")
        if condition is None:
            continue
        dependency_key = condition["field"]
        dependency = by_key.get(dependency_key)
        require(dependency is not None and dependency_key != key,
                f"Conditional field references an unknown or itself field: {key}")
        require("visible_when" not in dependency,
                f"Conditional selector cannot itself be conditional: {dependency_key}")
        require(dependency["type"] == "string" and dependency.get("options"),
                f"Conditional field must depend on a string selector with options: {key}")
        require(dependency.get("custom_input") is not False,
                f"Conditional selector must be available to the form: {dependency_key}")
        allowed_values = {option["value"] for option in dependency["options"]}
        require(condition["equals"] in allowed_values,
                f"Conditional value is not declared by selector options: {key}")


def validate_port_ranges(value: str) -> None:
    """校验 v2 单行端口范围配置，与控制端及 Agent 保持一致。"""
    if not value:
        return
    require(len(value) <= 1200, "端口范围配置过长")
    ports = set()
    for token in value.split(","):
        require(re.fullmatch(r"[1-9][0-9]{0,4}(-[1-9][0-9]{0,4})?", token) is not None,
                "端口范围格式无效")
        first, sep, last = token.partition("-")
        start, end = int(first), int(last) if sep else int(first)
        require(start <= end <= 65535 and len(ports) + end - start + 1 <= 100,
                "端口范围倒置、越界或数量超过 100")
        current = set(range(start, end + 1))
        require(not ports.intersection(current), "端口范围重复")
        ports.update(current)


def resolve_config(data: dict, root: Path) -> list[dict]:
    """将应用内定义归一化；存储目标由文件决定，避免重复维护。"""
    if data.get("schema_version") != 2:
        return data["config"]
    schema = json.loads((root / "schema/app-fields-v2.schema.json").read_text())
    fields = []
    for name, target in (("config", "env"), ("secrets", "secrets")):
        require(data.get("configuration", {}).get(name) == name + ".yaml", "配置定义路径不符合约定")
        definition_path = verified_file(root, data["id"] + "/" + name + ".yaml")
        require(definition_path.stat().st_size <= 128 * 1024, "配置定义不能超过 128 KiB")
        definition = yaml_load(definition_path)
        require(Draft202012Validator(schema).is_valid(definition), "配置字段定义不符合 Schema")
        for field in definition["fields"]:
            require((field["type"] == "secret") == (target == "secrets"), "配置与密钥类型不匹配")
            require(target != "secrets" or field["default"] == "", "密钥默认值必须为空")
            require(not field["required"] or (field["custom_input"] and field.get("editable", True))
                    or field["default"] not in (None, "") or field.get("generated_by_script"),
                    "必填且不可输入的字段必须有默认值或生成机制")
            if field["type"] == "port_ranges":
                validate_port_ranges(field["default"])
            fields.append({**field, "target": target})
    require(len(fields) <= 120 and len({f["key"] for f in fields}) == len(fields), "配置字段重复或超过数量限制")
    validate_field_presentation(fields)
    return fields


def validate_port_mapping_definition(data: dict, files: dict, services: dict, config: dict) -> None:
    """能力声明由应用包提供，校验真实服务、字段类型及所有固定 TCP 端口。"""
    path = data["id"] + "/deploy/docker-port-mapping.env"
    ranges = {key for key, field in config.items() if field["type"] == "port_ranges"}
    if not ranges and path not in files:
        return
    require(data.get("schema_version") == 2 and len(ranges) == 1 and path in files,
            "port_ranges 必须对应唯一的 Docker 端口映射能力声明")
    require("deploy/lib/docker-port-mapping.sh" in files, "端口映射能力缺少公共执行模块")
    require(files[path].stat().st_size <= 8192, "端口映射声明过长")
    values = {}
    for line in files[path].read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        key, sep, value = line.partition("=")
        require(bool(sep) and key not in values, "端口映射声明格式无效或键重复")
        values[key] = value
    required = {"PORT_MAPPING_SERVICE", "PORT_MAPPING_CONFIG_KEY", "PORT_MAPPING_BIND_ADDRESS_KEY",
                "PORT_MAPPING_RESERVED_PORTS", "PORT_MAPPING_RESERVED_KEYS"}
    require(set(values) == required, "端口映射能力声明键缺失或未知")
    service = values["PORT_MAPPING_SERVICE"]
    require(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.-]*", service) is not None and service in services,
            "端口映射能力引用不存在的 Compose 服务")
    require(services[service].get("network_mode", "") not in ("host", "none")
            and not str(services[service].get("network_mode", "")).startswith(("service:", "container:")),
            "端口映射能力不支持共享或无网络模式")
    require(values["PORT_MAPPING_CONFIG_KEY"] in ranges, "端口映射能力配置键不是 port_ranges")
    bind = values["PORT_MAPPING_BIND_ADDRESS_KEY"]
    require(bind in config and config[bind]["type"] == "ipv4", "端口映射能力绑定地址必须引用 IPv4 字段")
    fixed = [p for p in data["ports"] if p["protocol"] == "tcp"]
    expected_ports = ",".join(str(p) for p in sorted({p["container_port"] for p in fixed}))
    expected_keys = ",".join(sorted({p["host_port_key"] for p in fixed}))
    require(values["PORT_MAPPING_RESERVED_PORTS"] == expected_ports and values["PORT_MAPPING_RESERVED_KEYS"] == expected_keys,
            "端口映射能力保留端口必须与清单 TCP 端口一致")
    for name, details in services.items():
        declared = [p for p in data["ports"] if p.get("service") == name]
        for mapping in details.get("ports", []):
            require(any(compose_port_match(mapping, p) for p in declared),
                    "启用端口映射能力的应用必须在清单声明全部已有 Compose 端口")


def defaults_text(fields: list[dict], target: str) -> str:
    lines = ["# 由 config.yaml / secrets.yaml 生成，请勿手工维护；不是运行时配置。"]
    for field in fields:
        if field["target"] != target:
            continue
        value = field.get("default", "")
        value = str(value).lower() if isinstance(value, bool) else str(value)
        require(not any(c in value for c in "\r\n\0"), "默认值不能包含换行或 NUL")
        lines.append(f'{field["key"]}="{value}"')
    return "\n".join(lines) + "\n"


def validate_icon(directory: Path, source: str) -> None:
    icon = verified_file(directory, source)
    require(0 < icon.stat().st_size <= 128 * 1024, "图标必须为非空文件且不能超过 128 KiB")
    content = icon.read_bytes()
    if icon.suffix == ".svg":
        require(b"<!" not in content.replace(b"<!--", b""), "SVG 不允许文档声明")
        try:
            svg = ET.fromstring(content)
        except ET.ParseError as exc:
            raise ManifestError("SVG 图标内容无效") from exc
        require(svg.tag.split("}")[-1] == "svg", "图标根元素必须是 SVG")
        for element in svg.iter():
            require(element.tag.split("}")[-1] not in ("script", "foreignObject"), "SVG 不允许脚本或内嵌页面")
            for attr, value in element.attrib.items():
                attr = attr.split("}")[-1]
                require(not attr.lower().startswith("on") and (attr != "href" or value.startswith("#")), "SVG 不允许事件或外部资源")
    elif icon.suffix == ".png":
        require(content.startswith(bytes([137, 80, 78, 71, 13, 10, 26, 10])), "PNG 图标内容无效")
    else:
        require(content[:4] == b"RIFF" and content[8:12] == b"WEBP", "WebP 图标内容无效")


def read_manifest(manifest: Path, root: Path) -> dict:
    # 清单可以位于任意子目录，读取前先确认它属于此次检出的仓库。
    try:
        manifest.parent.resolve(strict=True).relative_to(root)
    except (OSError, ValueError) as exc:
        raise ManifestError("清单路径超出仓库或不存在") from exc
    require(not manifest.is_symlink() and manifest.is_file(), "清单必须是常规文件")
    data = yaml_load(manifest)
    require(isinstance(data, dict), "Manifest must be a mapping")
    return data


def is_catalog_entry(data: dict) -> bool:
    return "catalog_only" in data or "native_install" in data


def validate(manifest: Path, root: Path = DEFAULT_ROOT, schema_path: Path | None = None) -> dict:
    root = root.resolve(strict=True)
    data = read_manifest(manifest, root)
    version = data.get("schema_version")
    catalog_entry = is_catalog_entry(data)
    if catalog_entry:
        schema_path = schema_path or root / "schema/app-catalog-entry.schema.json"
    else:
        require(version in (1, 2), "不支持的应用清单版本")
        schema_path = schema_path or root / f"schema/app-manifest-v{version}.schema.json"
    try:
        schema = json.loads(schema_path.read_text(encoding="utf-8"))
        Draft202012Validator.check_schema(schema)
    except Exception as exc:
        raise ManifestError(f"Schema unavailable or invalid: {type(exc).__name__}") from exc
    validation_errors = sorted(
        Draft202012Validator(schema, format_checker=FormatChecker()).iter_errors(data),
        key=lambda item: [str(x) for x in item.absolute_path],
    )
    if validation_errors:
        err = validation_errors[0]
        location = ".".join(str(i) for i in err.absolute_path) or "root"
        # Avoid echoing secret default values from validator diagnostics.
        raise ManifestError(f"Schema validation failed at {location}: {err.validator}")
    if "sort_order" in data:
        require(abs(data["sort_order"]) <= sys.float_info.max, "sort_order 必须为有限数值")
    app = data["id"]
    if catalog_entry:
        require(manifest.name in ("app.yaml", "app.yml"), "商店配置文件名应为 app.yaml 或 app.yml")
        if data.get("icon"):
            validate_icon(manifest.parent, data["icon"])
        mode = "native_install" if "native_install" in data else "catalog_only"
        return {"id": app, mode: data[mode], "enabled": data.get("enabled", True)}
    data["config"] = resolve_config(data, root)
    # Contract fixtures live under schema/examples; production must be <id>/app.yaml.
    is_fixture = (manifest.parent.resolve() == (root / "schema/examples").resolve()
                  and manifest.name == f"{app}.app.yaml")
    if not is_fixture:
        require(manifest.name == "app.yaml" and manifest.parent.resolve() == root / app,
                "Production manifest must be located exactly at <app-id>/app.yaml")

    files = {}
    src_keys, dest_keys = set(), set()
    total = 0
    for item in data["package"]["files"]:
        source, dest = item["source"], item["destination"]
        segments = safe_parts(dest, "package.destination", allow_shared=False)
        require((len(segments) >= 2 and segments[0] == app) or
                (len(segments) >= 3 and segments[:2] == ("deploy", "lib")),
                f"package.destination outside application/shared library: {dest}")
        require(dest.casefold() not in dest_keys and source.casefold() not in src_keys,
                "Duplicate package source or destination, including case-only collisions")
        dest_keys.add(dest.casefold())
        src_keys.add(source.casefold())
        require(source.startswith(app + "/") or source.startswith("lib/"),
                f"package.source outside application/shared library: {source}")
        if dest.startswith("deploy/lib/"):
            require(source == dest.removeprefix("deploy/"),
                    "Shared library destinations must preserve lib/ source paths")
        else:
            require(source == dest, "Application package destination must retain source path")
        file_path = verified_file(root, source)
        total += file_path.stat().st_size
        require(total <= MAX_PACKAGE_BYTES, "Package files exceed maximum aggregate size")
        files[dest] = file_path

    if version == 2:
        for name, target in (("config", "env"), ("secrets", "secrets")):
            require(app + "/" + name + ".yaml" in files, "配置定义必须列入安装包")
            template = app + "/deploy/config." + target + ".example"
            require(template in files, "安装包缺少生成的默认值模板")
            require(files[template].read_text() == defaults_text(data["config"], target),
                    "默认值模板已过期，请运行 --write-defaults --all")
        if data.get("icon"):
            validate_icon(root, app + "/" + data["icon"])

    compose_rel = app + "/" + data["runtime"]["compose_file"]
    require(compose_rel in files, f"Compose file absent from package: {compose_rel}")
    compose = yaml_load(files[compose_rel])
    require(isinstance(compose, dict) and isinstance(compose.get("services"), dict)
            and bool(compose["services"]), "Compose must define services")
    require(compose.get("name") == data["runtime"]["compose_project"],
            "Compose project name does not match runtime.compose_project")
    require(data["compatibility"].get("requires_docker") is True
            and data["compatibility"].get("requires_compose_v2") is True,
            "Docker Engine and Compose v2 must be explicitly required")
    services = compose["services"]
    for service, detail in services.items():
        require(isinstance(service, str) and isinstance(detail, dict),
                "Compose services must be named mappings")
    require(set(data["verification"]["required_services"]) <= set(services),
            "Verification references missing Compose services")
    if data["verification"]["state"] == "healthy":
        for name in data["verification"]["required_services"]:
            require("healthcheck" in services[name],
                    f"Healthy verification requires a Compose healthcheck: {name}")

    config = {}
    for field in data["config"]:
        key = field["key"]
        require(key not in config, f"Duplicate config key: {key}")
        config[key] = field
        require((field["type"] == "secret") == (field["target"] == "secrets"),
                f"Config secret target mismatch: {key}")
        if field["type"] == "secret":
            require("default" not in field or field["default"] == "",
                    f"Secret default must be blank: {key}")
        if field.get("generated_by_script"):
            require(field["type"] == "secret", f"Auto-generation limited to secrets: {key}")
            install_action = data["actions"]["install"]
            require(install_action["strategy"] == "script",
                    "Generated secret needs a real install script")
            script_dest = app + "/" + install_action["path"]
            require(script_dest in files, "Generated secret install script missing")
            text = files[script_dest].read_text(encoding="utf-8")
            require(re.search(r"\b" + re.escape(key) + r"\b", text) is not None
                    and ("ensure_hex_secret" in text or "generate" in text),
                    f"Generated secret has no observable implementation: {key}")
        if "min_length" in field and "max_length" in field:
            require(field["min_length"] <= field["max_length"],
                    f"Invalid string length constraints: {key}")
        if "minimum" in field and "maximum" in field:
            require(field["minimum"] <= field["maximum"],
                    f"Invalid numeric range constraints: {key}")
        default = field.get("default")
        if default is not None and field["type"] == "port":
            require(isinstance(default, int) and not isinstance(default, bool)
                    and 1 <= default <= 65535
                    and field.get("minimum", 1) <= default <= field.get("maximum", 65535),
                    f"Invalid port default: {key}")
        elif default is not None and field["type"] == "ipv4":
            try:
                ipaddress.IPv4Address(default)
            except (ValueError, TypeError) as exc:
                raise ManifestError(f"Invalid IPv4 default: {key}") from exc
        elif default is not None and field["type"] == "number":
            require(isinstance(default, int) and not isinstance(default, bool),
                    f"Invalid numeric default: {key}")
        elif default is not None and field["type"] == "boolean":
            require(isinstance(default, bool), f"Invalid boolean default: {key}")

    port_ids = set()
    for port in data["ports"]:
        require(port["id"] not in port_ids, f"Duplicate port ID: {port['id']}")
        port_ids.add(port["id"])
        key = port["host_port_key"]
        require(key in config and config[key]["type"] == "port",
                f"Port references missing/wrong-type variable: {key}")
        bind = port.get("bind_address_key")
        require(not bind or (bind in config and config[bind]["type"] == "ipv4"),
                f"Bind address references missing/wrong-type variable: {bind}")
        service = port.get("service")
        require(service in services, f"Port references unknown Compose service: {service}")
        declared = services[service].get("ports", [])
        require(isinstance(declared, list) and any(compose_port_match(e, port) for e in declared),
                f"Compose port mapping absent or mismatched: {port['id']}")

    validate_port_mapping_definition(data, files, services, config)

    for action_name, action in data["actions"].items():
        strategy = action["strategy"]
        require(strategy == "script" or
                (strategy == "compose_down" and action_name == "uninstall"),
                f"Action strategy not allowed in v1: {action_name}")
        require(not action.get("remove_orphans"), "Removing orphan containers not authorized in v1")
        argv = action.get("argv", [])
        require(not argv or (strategy == "script" and argv == [action_name]),
                f"Unapproved script arguments: {action_name}")
        if strategy == "script":
            if action_name == "uninstall" and action["path"] == data["actions"]["install"].get("path"):
                require(argv == ["uninstall"], "Shared install script requires explicit uninstall argument")
            script_dest = app + "/" + action["path"]
            require(script_dest in files, f"Action script not included in package: {action_name}")
            require(action["path"].endswith(".sh"), f"Non-shell script unsupported: {action_name}")
            require("0755" == next((f.get("mode", "0644") for f in data["package"]["files"]
                                    if f["destination"] == script_dest), None),
                    f"Script is not marked executable: {action_name}")
            actual = files[script_dest].read_text(encoding="utf-8")
            # Existing scripts discover their common dependencies at runtime.
            if "deploy/lib/image-sources.sh" in actual:
                require("deploy/lib/image-sources.sh" in files,
                        "Shared image-sources.sh dependency missing from package")
            # Validate relative scripts sourced from within the application.
            # The package builder MUST NOT depend on a global full Deploy checkout.
            for dependency in re.findall(
                r"""source\s+["']?\$DEPLOY_DIR/([A-Za-z0-9_.-]+\.sh)""", actual
            ):
                require(app + "/deploy/" + dependency in files,
                        f"Sourced install dependency missing from package: {dependency}")

    mounts = set()
    for service in services.values():
        for vol in service.get("volumes", []):
            if isinstance(vol, str):
                source = vol.split(":", 1)[0]
            elif isinstance(vol, dict):
                source = vol.get("source", "")
            else:
                continue
            if source.startswith("../"):
                normalized = posixpath.normpath(posixpath.join(app,
                    posixpath.dirname(data["runtime"]["compose_file"]), source))
                mounts.add(normalized)
    for entry in data["data"]["paths"]:
        parts = safe_parts(entry, "data.paths")
        require(parts[0] == app and len(parts) >= 2 and "data" in parts,
                f"Data path must be under the application's data directory: {entry}")
        require(entry in mounts, f"Data path absent from Compose bind mounts: {entry}")
    require(data["data"].get("default_retain") is True,
            "Uninstall must retain user data by default")
    # Explicitly declared named volumes must exist in the Compose resource map.
    declared_volumes = compose.get("volumes") or {}
    require(isinstance(declared_volumes, dict),
            "Compose named volumes must be a mapping")
    for volume in data["data"].get("named_volumes", []):
        require(volume in declared_volumes,
                f"Declared owned named volume is missing from Compose: {volume}")

    env_text = (root / (app + "/deploy/config.env.example" if version == 2 else "schema/examples/legacy.env.example" if is_fixture else ".env.example")).read_text(encoding="utf-8")
    secret_text = (root / (app + "/deploy/config.secrets.example" if version == 2 else "schema/examples/legacy.secrets.example" if is_fixture else ".secrets.example")).read_text(encoding="utf-8")
    for field in data["config"]:
        target = secret_text if field["type"] == "secret" else env_text
        require(re.search(r"(?m)^" + re.escape(field["key"]) + r"=", target) is not None,
                f"Config key missing from shared example template: {field['key']}")

    primary = next((p["id"] for p in data["ports"] if p["purpose"] == "web"),
                   data["ports"][0]["id"] if data["ports"] else None)
    return {
        "id": app,
        "compose_project": data["runtime"]["compose_project"],
        "package_file_count": len(files),
        "primary_port_id": primary,
        "required_services": data["verification"]["required_services"],
    }


def published_manifests(root: Path) -> list[Path]:
    if not (root / ".git").exists():
        # 解压的旧版发布包仍可按原有命令校验一级应用目录。
        return sorted(p for p in root.glob("*/app.yaml") if p.is_file())
    result = subprocess.run(
        ["git", "-C", str(root), "ls-files", "-z", "--", ":(glob)**/app.yaml", ":(glob)**/app.yml"],
        capture_output=True,
    )
    require(result.returncode == 0, "无法读取 Git 索引中的应用清单")
    return [root / os.fsdecode(raw) for raw in result.stdout.split(b"\0") if raw]


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifests", nargs="*", type=Path,
                        help="应用清单、展示配置或契约示例的文件路径")
    parser.add_argument("--root", type=Path, default=DEFAULT_ROOT)
    parser.add_argument("--examples", action="store_true",
                        help="Validate both contract examples in this checkout")
    parser.add_argument("--all", action="store_true",
                        help="校验 Git 跟踪的所有 app.yaml 和 app.yml")
    parser.add_argument("--write-defaults", action="store_true", help="从应用定义生成脚本默认值模板")
    args = parser.parse_args(argv)
    paths = list(args.manifests)
    if args.examples:
        paths += sorted((args.root / "schema/examples").glob("*.app.yaml"))
    if args.all:
        try:
            paths += published_manifests(args.root)
        except (OSError, ManifestError):
            parser.error("无法枚举仓库中的应用清单")
    published_ids = set()
    if not paths:
        parser.error("Supply manifests or use --examples / --all")
    failed = False
    for path in dict.fromkeys(p.parent.resolve() / p.name for p in paths):
        try:
            if args.write_defaults:
                data = read_manifest(path, args.root.resolve(strict=True))
                if data.get("schema_version") == 2 and not is_catalog_entry(data):
                    require(path.name == "app.yaml" and path.parent.name == data.get("id")
                            and path.parent.parent == args.root.resolve(),
                            "仅支持为 <应用ID>/app.yaml 的部署清单写入配置模板")
                    fields = resolve_config(data, args.root)
                    for target in ("env", "secrets"):
                        (path.parent / "deploy" / f"config.{target}.example").write_text(defaults_text(fields, target), encoding="utf-8")
            result = validate(path, args.root)
            if path.name in ("app.yaml", "app.yml"):
                require(result["id"] not in published_ids, f"应用 ID 重复：{result['id']}")
                published_ids.add(result["id"])
            print(json.dumps({"manifest": str(path), "valid": True, **result},
                             ensure_ascii=False, sort_keys=True))
        except ManifestError as exc:
            failed = True
            print(json.dumps({"manifest": str(path), "valid": False, "error": str(exc)},
                             ensure_ascii=False), file=sys.stderr)
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
