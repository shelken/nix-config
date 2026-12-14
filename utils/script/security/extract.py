from __future__ import annotations

import argparse
import json
import sys
from dataclasses import asdict
from pathlib import Path

from .collectors import (
    collect_containers,
    collect_github_tools,
    collect_nix_annotations,
    collect_npm_buckets,
    collect_openwrt_packages,
)
from .sbom import (
    build_openwrt_sbom,
    build_tools_sboms,
    load_openwrt_cpe_map,
    load_tool_ecosystem_map,
)


def _write_json(path: Path, payload: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        json.dumps(payload, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )


def _write_npm_package_json(path: Path, name: str, deps: dict[str, str]) -> None:
    _write_json(
        path,
        {
            "name": name,
            "version": "0.0.0",
            "private": True,
            "dependencies": dict(sorted(deps.items())),
        },
    )


def extract_all(repo: Path, out_dir: Path, require_non_empty: bool = False) -> dict[str, int]:
    containers = collect_containers(repo)
    openwrt_pkgs = collect_openwrt_packages(repo)
    nix_scan = collect_nix_annotations(repo)
    npm_buckets = collect_npm_buckets(repo, nix_scan)
    github_tools = collect_github_tools(repo, nix_scan)

    openwrt_sbom, openwrt_skipped = build_openwrt_sbom(
        openwrt_pkgs, load_openwrt_cpe_map()
    )
    osv_tools_sbom, grype_tools_sbom, tools_skipped = build_tools_sboms(
        github_tools, load_tool_ecosystem_map()
    )

    all_skipped = npm_buckets.skipped + openwrt_skipped + tools_skipped

    _write_json(out_dir / "containers.json", [asdict(c) for c in containers])
    _write_json(out_dir / "openwrt.cdx.json", openwrt_sbom)
    _write_json(out_dir / "tools-osv.cdx.json", osv_tools_sbom)
    _write_json(out_dir / "tools-grype.cdx.json", grype_tools_sbom)
    _write_json(out_dir / "skipped.json", [asdict(s) for s in all_skipped])

    npm_dir = out_dir / "npm"
    if npm_buckets.pi:
        _write_npm_package_json(npm_dir / "pi/package.json", "nix-config-pi", npm_buckets.pi)
    if npm_buckets.omp:
        _write_npm_package_json(npm_dir / "omp/package.json", "nix-config-omp", npm_buckets.omp)
    if npm_buckets.nix_npm:
        _write_npm_package_json(
            npm_dir / "nix-npm/package.json", "nix-config-nix-npm", npm_buckets.nix_npm
        )

    counts = {
        "containers": len(containers),
        "openwrt_cpe_components": len(openwrt_sbom["components"]),
        "npm_pi": len(npm_buckets.pi),
        "npm_omp": len(npm_buckets.omp),
        "npm_nix": len(npm_buckets.nix_npm),
        "tools_osv": len(osv_tools_sbom["components"]),
        "tools_grype": len(grype_tools_sbom["components"]),
        "skipped": len(all_skipped),
    }

    if require_non_empty:
        total = (
            counts["containers"]
            + counts["openwrt_cpe_components"]
            + counts["npm_pi"]
            + counts["npm_omp"]
            + counts["npm_nix"]
            + counts["tools_osv"]
            + counts["tools_grype"]
        )
        if total == 0:
            raise ValueError("security inventory extraction yielded zero items")

    return counts


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="extract")
    parser.add_argument("--repo", type=Path, default=Path("."))
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--require-non-empty", action="store_true")
    args = parser.parse_args(argv)

    counts = extract_all(args.repo.resolve(), args.out.resolve(), args.require_non_empty)
    print(json.dumps(counts, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
