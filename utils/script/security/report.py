from __future__ import annotations

import argparse
import json
import sys
from collections import Counter
from pathlib import Path

SARIF_SCHEMA = "https://json.schemastore.org/sarif-2.1.0.json"
SEVERITY_ORDER = ("Critical", "High", "Medium", "Low", "Negligible", "Unknown")
SEVERITY_RANK = {name: idx for idx, name in enumerate(SEVERITY_ORDER)}

NPM_BUCKET_URIS = (
    ("npm/pi/", "modules/features/ai/pi/settings.json"),
    ("npm/omp/", "modules/features/ai/omp/plugins/package.json"),
    ("npm/nix-npm/", "modules/features/ai/ai-apps.nix"),
)


def _rewrite_sarif_uri(uri: str, default_uri: str) -> str:
    normalized = uri.replace("\\", "/")
    for marker, target in NPM_BUCKET_URIS:
        if marker in normalized:
            return target
    if normalized.startswith(("file://", "/", "../")) or "/_temp/" in normalized or "/tmp/" in normalized:
        return default_uri
    return default_uri if not normalized else normalized


def _normalize_sarif_doc(doc: dict[str, object], default_uri: str) -> dict[str, object]:
    for run in doc.get("runs", []):
        if not isinstance(run, dict):
            continue
        for artifact in run.get("artifacts", []):
            loc = artifact.get("location", {})
            if isinstance(loc, dict) and "uri" in loc:
                loc["uri"] = _rewrite_sarif_uri(str(loc["uri"]), default_uri)
        for result in run.get("results", []):
            locations = result.get("locations")
            if not locations:
                result["locations"] = [
                    {
                        "physicalLocation": {
                            "artifactLocation": {"uri": default_uri},
                            "region": {"startLine": 1},
                        }
                    }
                ]
                continue
            for loc in locations:
                phys = loc.get("physicalLocation", {})
                art = phys.get("artifactLocation", {})
                if isinstance(art, dict):
                    art["uri"] = _rewrite_sarif_uri(str(art.get("uri", "")), default_uri)
                if isinstance(phys, dict) and "region" not in phys:
                    phys["region"] = {"startLine": 1}
    return doc


def normalize_sarif_file(input_path: Path, output_path: Path, default_uri: str) -> int:
    if not input_path.exists() or input_path.stat().st_size == 0:
        doc: dict[str, object] = {
            "$schema": SARIF_SCHEMA,
            "version": "2.1.0",
            "runs": [{"tool": {"driver": {"name": "scanner", "rules": []}}, "results": []}],
        }
    else:
        doc = json.loads(input_path.read_text(encoding="utf-8"))
        doc = _normalize_sarif_doc(doc, default_uri)
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(json.dumps(doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return sum(len(run.get("results", [])) for run in doc.get("runs", []))


def merge_sarif_files(
    inputs: list[Path],
    output: Path,
    tool_name: str = "grype",
    uri_map: dict[str, str] | None = None,
    default_uri: str = "hosts/sakamoto/apps/compose.yaml",
) -> int:
    rules_by_id: dict[str, dict[str, object]] = {}
    results: list[dict[str, object]] = []
    driver_meta: dict[str, object] = {"name": tool_name}
    mapping = uri_map or {}

    for path in inputs:
        if not path.exists() or path.stat().st_size == 0:
            continue
        doc = json.loads(path.read_text(encoding="utf-8"))
        target_uri = mapping.get(path.stem, default_uri)
        _normalize_sarif_doc(doc, target_uri)
        for run in doc.get("runs", []):
            driver = run.get("tool", {}).get("driver", {})
            if driver.get("name"):
                driver_meta = {k: v for k, v in driver.items() if k != "rules"}
            for rule in driver.get("rules", []):
                rule_id = rule.get("id")
                if rule_id and rule_id not in rules_by_id:
                    rules_by_id[rule_id] = rule
            results.extend(run.get("results", []))

    driver_meta["rules"] = list(rules_by_id.values())
    merged = {
        "$schema": SARIF_SCHEMA,
        "version": "2.1.0",
        "runs": [
            {
                "tool": {"driver": driver_meta},
                "results": results,
            }
        ],
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(merged, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return len(results)


def _container_labels(containers_path: Path | None) -> tuple[dict[str, str], dict[str, str]]:
    labels: dict[str, str] = {}
    uris: dict[str, str] = {}
    if not containers_path or not containers_path.exists():
        return labels, uris
    items = json.loads(containers_path.read_text(encoding="utf-8"))
    for idx, item in enumerate(items, start=1):
        ref = str(item["reference"])
        image_tag = ref.split("@", 1)[0]
        stem = f"{idx:02d}"
        hosts = ", ".join(item.get("hosts", []))
        labels[stem] = f"{image_tag} ({hosts})" if hosts else image_tag
        sources = item.get("sources", [])
        if sources:
            uris[stem] = str(sources[0])
    return labels, uris


def _severity_from_sarif_rule(rule: dict[str, object], result_level: str) -> str:
    props = rule.get("properties", {})
    if isinstance(props, dict):
        raw_score = props.get("security-severity")
        if raw_score is not None:
            try:
                score = float(raw_score)
            except (TypeError, ValueError):
                score = -1.0
            if score >= 9.0:
                return "Critical"
            if score >= 7.0:
                return "High"
            if score >= 4.0:
                return "Medium"
            if score >= 0.0:
                return "Low"
    if result_level == "error":
        return "High"
    if result_level == "warning":
        return "Medium"
    if result_level == "note":
        return "Low"
    return "Unknown"


def summarize_grype(
    json_files: list[Path],
    title: str,
    containers_path: Path | None = None,
) -> str:
    labels, _ = _container_labels(containers_path)
    counts: Counter[str] = Counter()
    kev_rows: list[tuple[str, str, str, str, str]] = []
    critical_rows: list[tuple[str, str, str, str]] = []

    for path in json_files:
        if not path.exists() or path.stat().st_size == 0:
            continue
        doc = json.loads(path.read_text(encoding="utf-8"))
        target = labels.get(path.stem, path.stem)
        for match in doc.get("matches", []):
            vuln = match.get("vulnerability", {})
            artifact = match.get("artifact", {})
            sev = str(vuln.get("severity") or "Unknown")
            counts[sev] += 1
            cve = str(vuln.get("id") or "")
            pkg = f"{artifact.get('name', '')}@{artifact.get('version', '')}"
            fix_versions = vuln.get("fix", {}).get("versions", [])
            fix = ", ".join(fix_versions) if fix_versions else "-"
            if vuln.get("knownExploited"):
                kev_rows.append((target, cve, sev, pkg, fix))
            elif sev == "Critical":
                critical_rows.append((target, cve, pkg, fix))

    lines = [f"## {title}", ""]
    lines.append("| Severity | Count |")
    lines.append("| :--- | ---: |")
    for sev in SEVERITY_ORDER:
        if counts.get(sev, 0) > 0:
            lines.append(f"| {sev} | {counts[sev]} |")
    if not counts:
        lines.append("| None | 0 |")
    lines.append("")

    if kev_rows:
        lines.append("### CISA KEV (Known Exploited)")
        lines.append("")
        lines.append("| Target | CVE | Severity | Package | Fixed In |")
        lines.append("| :--- | :--- | :--- | :--- | :--- |")
        for target, cve, sev, pkg, fix in sorted(set(kev_rows)):
            lines.append(f"| `{target}` | `{cve}` | **{sev}** | `{pkg}` | `{fix}` |")
        lines.append("")

    if critical_rows:
        lines.append("### Critical Findings (Non-KEV)")
        lines.append("")
        lines.append("| Target | CVE | Package | Fixed In |")
        lines.append("| :--- | :--- | :--- | :--- |")
        for target, cve, pkg, fix in sorted(set(critical_rows))[:30]:
            lines.append(f"| `{target}` | `{cve}` | `{pkg}` | `{fix}` |")
        lines.append("")

    return "\n".join(lines)


def summarize_osv_sarif(
    sarif_files: list[Path],
    skipped_path: Path | None,
    title: str,
) -> str:
    counts: Counter[str] = Counter()
    rows: list[tuple[int, str, str, str, str]] = []

    for path in sarif_files:
        if not path.exists() or path.stat().st_size == 0:
            continue
        doc = json.loads(path.read_text(encoding="utf-8"))
        for run in doc.get("runs", []):
            rules = {
                str(r.get("id", "")): r
                for r in run.get("tool", {}).get("driver", {}).get("rules", [])
            }
            for result in run.get("results", []):
                rule_id = str(result.get("ruleId", ""))
                rule = rules.get(rule_id, {})
                sev = _severity_from_sarif_rule(rule, str(result.get("level", "")))
                counts[sev] += 1
                locations = result.get("locations", [])
                uri = ""
                if locations:
                    uri = str(
                        locations[0]
                        .get("physicalLocation", {})
                        .get("artifactLocation", {})
                        .get("uri", "")
                    )
                raw_lines = str(result.get("message", {}).get("text", "")).splitlines()
                msg = (raw_lines[0] if raw_lines else "").replace("|", "/")
                rows.append((SEVERITY_RANK.get(sev, 99), sev, uri or path.name, rule_id, msg))

    lines = [f"## {title}", ""]
    lines.append("| Severity | Count |")
    lines.append("| :--- | ---: |")
    for sev in SEVERITY_ORDER:
        if counts.get(sev, 0) > 0:
            lines.append(f"| {sev} | {counts[sev]} |")
    if not counts:
        lines.append("| None | 0 |")
    lines.append("")

    if rows:
        lines.append("### Top Findings (Sorted by Severity)")
        lines.append("")
        lines.append("| Severity | Source | Advisory | Summary |")
        lines.append("| :--- | :--- | :--- | :--- |")
        for _, sev, uri, rule_id, msg in sorted(set(rows))[:50]:
            lines.append(f"| **{sev}** | `{uri}` | `{rule_id}` | {msg} |")
        lines.append("")

    if skipped_path and skipped_path.exists():
        skipped = json.loads(skipped_path.read_text(encoding="utf-8"))
        if skipped:
            lines.append("### Skipped / Unmapped Dependencies")
            lines.append("")
            lines.append("| Source | Dependency | Reason |")
            lines.append("| :--- | :--- | :--- |")
            for item in skipped:
                lines.append(
                    f"| `{item['source']}` | `{item['name']}` | {item['reason']} |"
                )
            lines.append("")

    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="report")
    sub = parser.add_subparsers(dest="cmd", required=True)

    norm_cmd = sub.add_parser("normalize-sarif")
    norm_cmd.add_argument("--input", type=Path, required=True)
    norm_cmd.add_argument("--output", type=Path, required=True)
    norm_cmd.add_argument("--default-uri", required=True)

    merge_cmd = sub.add_parser("merge-sarif")
    merge_cmd.add_argument("--output", type=Path, required=True)
    merge_cmd.add_argument("--tool", default="grype")
    merge_cmd.add_argument("--containers", type=Path)
    merge_cmd.add_argument("inputs", nargs="*", type=Path)

    sum_cmd = sub.add_parser("summary")
    sum_cmd.add_argument("--engine", choices=("grype", "osv-sarif"), required=True)
    sum_cmd.add_argument("--title", required=True)
    sum_cmd.add_argument("--containers", type=Path)
    sum_cmd.add_argument("--skipped", type=Path)
    sum_cmd.add_argument("--output", type=Path)
    sum_cmd.add_argument("inputs", nargs="*", type=Path)

    args = parser.parse_args(argv)
    if args.cmd == "normalize-sarif":
        count = normalize_sarif_file(args.input, args.output, args.default_uri)
        print(f"normalized {count} SARIF results into {args.output}")
        return 0

    if args.cmd == "merge-sarif":
        _, uri_map = _container_labels(args.containers)
        count = merge_sarif_files(args.inputs, args.output, args.tool, uri_map=uri_map)
        print(f"merged {count} SARIF results into {args.output}")
        return 0

    if args.engine == "grype":
        md = summarize_grype(args.inputs, args.title, containers_path=args.containers)
    else:
        md = summarize_osv_sarif(args.inputs, args.skipped, args.title)

    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        with args.output.open("a", encoding="utf-8") as fh:
            fh.write(md + "\n")
    else:
        print(md)
    return 0


if __name__ == "__main__":
    sys.exit(main())
