from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

from utils.script.security.collectors import (
    collect_containers,
    collect_github_tools,
    collect_nix_annotations,
    collect_npm_buckets,
    collect_openwrt_packages,
)
from utils.script.security.extract import extract_all
from utils.script.security.report import (
    merge_sarif_files,
    normalize_sarif_file,
    summarize_grype,
    summarize_osv_sarif,
)
from utils.script.security.sbom import (
    build_openwrt_sbom,
    build_tools_sboms,
    load_tool_ecosystem_map,
    normalize_openwrt_version,
    normalize_pep440_version,
    split_cpe_version,
)

DIGEST_A = "sha256:" + "a" * 64
DIGEST_B = "sha256:" + "b" * 64
COMMIT_A = "1" * 40


class InventoryTests(unittest.TestCase):
    def _make_fixture_repo(self, root: Path) -> None:
        compose = root / "hosts/sakamoto/apps/compose.yaml"
        compose.parent.mkdir(parents=True)
        compose.write_text(
            f"services:\n"
            f"  caddy:\n"
            f"    image: ghcr.io/example/caddy:2.11.9@{DIGEST_A}\n"
            f"  kopia:\n"
            f"    image: kopia/kopia:0.23.1@{DIGEST_B}\n",
            encoding="utf-8",
        )

        vps_caddy = root / "hosts/vps/vps-cc/apps/caddy/default.nix"
        vps_caddy.parent.mkdir(parents=True)
        vps_caddy.write_text(
            f'{{ image = "ghcr.io/example/caddy:2.11.9@{DIGEST_A}"; }}\n',
            encoding="utf-8",
        )

        fw = root / "hosts/router-mine/firmware.lock.json"
        fw.parent.mkdir(parents=True)
        fw.write_text(
            json.dumps(
                {
                    "manifest": {
                        "busybox": "1.37.0-r6",
                        "avahi-nodbus-daemon": "0.9_rc5-r1",
                        "wpad-openssl": "2025.08.26~ca266cc2-r6",
                        "kmod-crypto-aead": "6.12.103-r1",
                        "luci-i18n-base-zh-cn": "26.298",
                        "default-settings": "29",
                    }
                }
            ),
            encoding="utf-8",
        )

        pi = root / "modules/features/ai/pi/settings.json"
        pi.parent.mkdir(parents=True)
        pi.write_text(
            json.dumps(
                {
                    "packages": [
                        "npm:pkg-alpha@0.10.66",
                        {"source": "npm:pkg-beta@0.19.0", "skills": []},
                        "-npm:pkg-disabled",
                        "-/tmp/local-pkg",
                    ]
                }
            ),
            encoding="utf-8",
        )

        omp = root / "modules/features/ai/omp/plugins/package.json"
        omp.parent.mkdir(parents=True)
        omp.write_text(
            json.dumps(
                {
                    "dependencies": {
                        "@scope/pkg-gamma": "npm:@scope/pkg-gamma@0.11.0",
                        "@scope/ssh-dep": "git+ssh://example.invalid/org/repo.git#main",
                    }
                }
            ),
            encoding="utf-8",
        )

        nix_tools = root / "modules/features/dev/tools.nix"
        nix_tools.parent.mkdir(parents=True)
        nix_tools.write_text(
            '# renovate: datasource=npm depName=@scope/cli\n'
            'cli = "1.2";\n'
            '# renovate: datasource=github-releases depName=yt-dlp/yt-dlp\n'
            'yt = "2026.07.06";\n'
            '# renovate: datasource=github-releases depName=oven-sh/bun\n'
            'bun = "1.3.4";\n'
            'url = "https://github.com/example-org/tool/releases/download/v${version}/bin";\n',
            encoding="utf-8",
        )

        herdr = root / "modules/features/dev/herdr/plugins.lock"
        herdr.parent.mkdir(parents=True)
        herdr.write_text(
            f"# lock\nexample-org/plugin-three@{COMMIT_A}\n",
            encoding="utf-8",
        )

    def test_collectors_and_real_ecosystems(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "repo"
            out = Path(tmp) / "out"
            self._make_fixture_repo(root)

            containers = collect_containers(root)
            self.assertEqual(len(containers), 2)
            caddy = next(c for c in containers if "caddy" in c.reference)
            self.assertEqual(caddy.hosts, ("sakamoto", "vps-cc"))

            nix_scan = collect_nix_annotations(root)
            npm = collect_npm_buckets(root, nix_scan)
            self.assertEqual(npm.pi, {"pkg-alpha": "0.10.66", "pkg-beta": "0.19.0"})
            self.assertEqual(npm.omp, {"@scope/pkg-gamma": "0.11.0"})
            self.assertEqual(npm.nix_npm, {"@scope/cli": "~1.2.0"})

            tools = collect_github_tools(root, nix_scan)
            self.assertNotIn("example-org/tool", {t.name for t in tools})

            osv_sbom, grype_sbom, skipped = build_tools_sboms(
                tools, load_tool_ecosystem_map()
            )
            self.assertEqual(len(osv_sbom["components"]), 1)
            self.assertEqual(
                osv_sbom["components"][0]["purl"], "pkg:pypi/yt-dlp@2026.7.6"
            )
            self.assertEqual(len(grype_sbom["components"]), 1)
            self.assertEqual(
                grype_sbom["components"][0]["cpe"],
                "cpe:2.3:a:oven:bun:1.3.4:*:*:*:*:*:*:*",
            )
            self.assertEqual([s.name for s in skipped], ["example-org/plugin-three"])

            counts = extract_all(root, out, require_non_empty=True)
            self.assertEqual(counts["containers"], 2)
            self.assertEqual(counts["openwrt_cpe_components"], 2)
            self.assertEqual(counts["tools_osv"], 1)
            self.assertEqual(counts["tools_grype"], 1)

    def test_openwrt_cpe_and_version_helpers(self) -> None:
        self.assertEqual(normalize_openwrt_version("1.37.0-r6"), "1.37.0")
        self.assertEqual(normalize_openwrt_version("6.12.103~6a2bf6a-r1"), "6.12.103")
        self.assertEqual(split_cpe_version("0.9_rc5"), ("0.9", "rc5"))
        self.assertEqual(split_cpe_version("1.37.0"), ("1.37.0", "*"))
        self.assertEqual(normalize_pep440_version("2023.07.06"), "2023.7.6")

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "repo"
            self._make_fixture_repo(root)
            sbom, skipped = build_openwrt_sbom(
                collect_openwrt_packages(root),
                {
                    "busybox": "cpe:2.3:a:busybox:busybox:{version}:{update}:*:*:*:*:*:*",
                    "avahi-nodbus-daemon": "cpe:2.3:a:avahi:avahi:{version}:{update}:*:*:*:*:*:*",
                },
            )
            by_name = {c["name"]: c for c in sbom["components"]}
            self.assertEqual(set(by_name.keys()), {"busybox", "avahi-nodbus-daemon"})
            self.assertEqual(
                by_name["avahi-nodbus-daemon"]["cpe"],
                "cpe:2.3:a:avahi:avahi:0.9:rc5:*:*:*:*:*:*",
            )
            self.assertEqual([s.name for s in skipped], ["wpad-openssl"])

    def test_sarif_normalization_merge_and_summaries(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tdir = Path(tmp)
            sarif_a = tdir / "01.sarif"
            sarif_b = tdir / "02.sarif"
            merged = tdir / "merged.sarif"

            sarif_a.write_text(
                json.dumps(
                    {
                        "version": "2.1.0",
                        "runs": [
                            {
                                "tool": {"driver": {"name": "grype", "rules": [{"id": "ADV-1"}]}},
                                "results": [
                                    {
                                        "ruleId": "ADV-1",
                                        "locations": [
                                            {
                                                "physicalLocation": {
                                                    "artifactLocation": {
                                                        "uri": "/home/runner/work/_temp/sec-inv/openwrt.cdx.json"
                                                    }
                                                }
                                            }
                                        ],
                                    }
                                ],
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )
            sarif_b.write_text(
                json.dumps(
                    {
                        "version": "2.1.0",
                        "runs": [
                            {
                                "tool": {
                                    "driver": {
                                        "name": "grype",
                                        "rules": [{"id": "ADV-1"}, {"id": "ADV-2"}],
                                    }
                                },
                                "results": [
                                    {
                                        "ruleId": "ADV-2",
                                        "locations": [
                                            {
                                                "physicalLocation": {
                                                    "artifactLocation": {
                                                        "uri": "../outside/file"
                                                    }
                                                }
                                            }
                                        ],
                                    }
                                ],
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )

            total = merge_sarif_files(
                [sarif_a, sarif_b],
                merged,
                uri_map={
                    "01": "hosts/sakamoto/apps/compose.yaml",
                    "02": "hosts/vps/vps-cc/apps/caddy/default.nix",
                },
            )
            self.assertEqual(total, 2)
            out_doc = json.loads(merged.read_text(encoding="utf-8"))
            uris = [
                r["locations"][0]["physicalLocation"]["artifactLocation"]["uri"]
                for r in out_doc["runs"][0]["results"]
            ]
            self.assertEqual(
                uris,
                [
                    "hosts/sakamoto/apps/compose.yaml",
                    "hosts/vps/vps-cc/apps/caddy/default.nix",
                ],
            )
            for uri in uris:
                self.assertFalse(uri.startswith("/"))
                self.assertFalse(uri.startswith(".."))
                self.assertNotIn("_temp", uri)

            osv_raw = tdir / "osv-raw.sarif"
            osv_norm = tdir / "osv-norm.sarif"
            osv_raw.write_text(
                json.dumps(
                    {
                        "version": "2.1.0",
                        "runs": [
                            {
                                "tool": {
                                    "driver": {
                                        "name": "osv-scanner",
                                        "rules": [
                                            {
                                                "id": "GHSA-low",
                                                "properties": {"security-severity": "3.1"},
                                            },
                                            {
                                                "id": "GHSA-crit",
                                                "properties": {"security-severity": "9.8"},
                                            },
                                        ],
                                    }
                                },
                                "results": [
                                    {
                                        "ruleId": "GHSA-low",
                                        "level": "note",
                                        "message": {"text": "Low issue"},
                                        "locations": [
                                            {
                                                "physicalLocation": {
                                                    "artifactLocation": {
                                                        "uri": "/tmp/sec-inv/npm/pi/package-lock.json"
                                                    }
                                                }
                                            }
                                        ],
                                    },
                                    {
                                        "ruleId": "GHSA-crit",
                                        "level": "error",
                                        "message": {"text": "Critical issue"},
                                        "locations": [
                                            {
                                                "physicalLocation": {
                                                    "artifactLocation": {
                                                        "uri": "/tmp/sec-inv/npm/omp/package-lock.json"
                                                    }
                                                }
                                            }
                                        ],
                                    },
                                ],
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )
            normalize_sarif_file(osv_raw, osv_norm, "modules/features/ai/pi/settings.json")
            osv_md = summarize_osv_sarif([osv_norm], None, "OSV Summary")
            self.assertLess(osv_md.index("GHSA-crit"), osv_md.index("GHSA-low"))
            self.assertIn("modules/features/ai/omp/plugins/package.json", osv_md)

            containers_meta = tdir / "containers.json"
            containers_meta.write_text(
                json.dumps(
                    [
                        {
                            "reference": f"ghcr.io/example/caddy:2.11.9@{DIGEST_A}",
                            "hosts": ["sakamoto", "vps-cc"],
                            "sources": ["hosts/sakamoto/apps/compose.yaml"],
                        }
                    ]
                ),
                encoding="utf-8",
            )
            grype_json = tdir / "01.json"
            grype_json.write_text(
                json.dumps(
                    {
                        "matches": [
                            {
                                "vulnerability": {
                                    "id": "ADV-2026-0001",
                                    "severity": "High",
                                    "knownExploited": [{"cve": "ADV-2026-0001"}],
                                    "fix": {"versions": ["1.2.3"]},
                                },
                                "artifact": {"name": "openssl", "version": "1.2.2"},
                            }
                        ]
                    }
                ),
                encoding="utf-8",
            )
            grype_md = summarize_grype([grype_json], "Grype Summary", containers_path=containers_meta)
            self.assertIn("ghcr.io/example/caddy:2.11.9 (sakamoto, vps-cc)", grype_md)

    def test_real_repo_smoke(self) -> None:
        repo = Path(__file__).resolve().parents[3]
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "out"
            counts = extract_all(repo, out, require_non_empty=True)
            self.assertGreater(counts["containers"], 0)
            self.assertGreater(counts["openwrt_cpe_components"], 0)
            self.assertGreater(counts["npm_pi"], 0)
            self.assertGreater(counts["tools_osv"], 0)
            self.assertGreater(counts["tools_grype"], 0)


if __name__ == "__main__":
    unittest.main()
