from __future__ import annotations

import json
import re
from pathlib import Path
from urllib.parse import quote

from .collectors import OpenWrtPackage, SkippedItem, ToolComponent

OPENWRT_REVISION_RE = re.compile(r"-r\d+$")
PRERELEASE_RE = re.compile(r"^(?P<ver>\d+(?:\.\d+)*)[_-](?P<upd>[a-zA-Z]+\d*)$")


def normalize_openwrt_version(raw_version: str) -> str:
    cleaned = raw_version.split("~", 1)[0]
    cleaned = OPENWRT_REVISION_RE.sub("", cleaned)
    return cleaned


def split_cpe_version(version: str) -> tuple[str, str]:
    match = PRERELEASE_RE.match(version)
    if match:
        return match.group("ver"), match.group("upd").lower()
    return version, "*"


def normalize_pep440_version(version: str) -> str:
    parts = version.split(".")
    normalized = [str(int(p)) if p.isdigit() else p for p in parts]
    return ".".join(normalized)


def load_json_map(filename: str, path: Path | None = None) -> dict[str, object]:
    map_path = path or (Path(__file__).resolve().with_name(filename))
    return json.loads(map_path.read_text(encoding="utf-8"))


def load_openwrt_cpe_map(path: Path | None = None) -> dict[str, str]:
    raw = load_json_map("openwrt_cpe_map.json", path)
    return {str(k): str(v) for k, v in raw.items()}


def load_tool_ecosystem_map(path: Path | None = None) -> dict[str, dict[str, str]]:
    raw = load_json_map("tool_ecosystem_map.json", path)
    return {str(k): dict(v) for k, v in raw.items() if isinstance(v, dict)}


def build_openwrt_sbom(
    packages: list[OpenWrtPackage],
    cpe_map: dict[str, str],
) -> tuple[dict[str, object], list[SkippedItem]]:
    components: list[dict[str, object]] = []
    skipped: list[SkippedItem] = []

    for pkg in packages:
        cpe_template = cpe_map.get(pkg.name)
        if not cpe_template:
            if pkg.name == "wpad-openssl":
                skipped.append(
                    SkippedItem(
                        source="hosts/router-mine/firmware.lock.json",
                        name=pkg.name,
                        spec=pkg.raw_version,
                        reason="OpenWrt date-snapshot version incompatible with NVD semver CPE",
                    )
                )
            continue
        normalized = normalize_openwrt_version(pkg.raw_version)
        cpe_ver, cpe_upd = split_cpe_version(normalized)
        components.append(
            {
                "type": "library",
                "name": pkg.name,
                "version": normalized,
                "cpe": cpe_template.format(version=cpe_ver, update=cpe_upd),
                "properties": [
                    {"name": "openwrt:raw_version", "value": pkg.raw_version},
                ],
            }
        )

    sbom = {
        "bomFormat": "CycloneDX",
        "specVersion": "1.5",
        "version": 1,
        "metadata": {
            "component": {
                "type": "firmware",
                "name": "router-mine-immortalwrt",
            }
        },
        "components": components,
    }
    return sbom, skipped


def build_tools_sboms(
    tools: list[ToolComponent],
    ecosystem_map: dict[str, dict[str, str]],
) -> tuple[dict[str, object], dict[str, object], list[SkippedItem]]:
    osv_components: list[dict[str, object]] = []
    grype_components: list[dict[str, object]] = []
    skipped: list[SkippedItem] = []

    for tool in tools:
        mapping = ecosystem_map.get(tool.name)
        if not mapping:
            skipped.append(
                SkippedItem(
                    source=tool.source,
                    name=tool.name,
                    spec=tool.version,
                    reason="no upstream OSV/NVD ecosystem feed",
                )
            )
            continue

        engine = mapping["engine"]
        if engine == "osv":
            pep440 = normalize_pep440_version(tool.version)
            purl = mapping["purl"].format(
                version=quote(tool.version, safe=""),
                pep440_version=quote(pep440, safe=""),
            )
            osv_components.append(
                {
                    "type": "application",
                    "name": tool.name,
                    "version": pep440 if "{pep440_version}" in mapping["purl"] else tool.version,
                    "purl": purl,
                    "properties": [
                        {"name": "nix-config:source", "value": tool.source},
                    ],
                }
            )
        elif engine == "grype":
            cpe_ver, cpe_upd = split_cpe_version(tool.version)
            grype_components.append(
                {
                    "type": "application",
                    "name": tool.name,
                    "version": tool.version,
                    "cpe": mapping["cpe"].format(version=cpe_ver, update=cpe_upd),
                    "properties": [
                        {"name": "nix-config:source", "value": tool.source},
                    ],
                }
            )

    def wrap(name: str, comps: list[dict[str, object]]) -> dict[str, object]:
        return {
            "bomFormat": "CycloneDX",
            "specVersion": "1.5",
            "version": 1,
            "metadata": {"component": {"type": "application", "name": name}},
            "components": comps,
        }

    return (
        wrap("nix-config-tools-osv", osv_components),
        wrap("nix-config-tools-grype", grype_components),
        skipped,
    )
