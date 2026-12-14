from __future__ import annotations

import json, os, re, subprocess, sys
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

IMG_RE = re.compile(r"(?P<ref>(?:[a-z0-9.-]+/)*[a-z0-9._-]+:[^\"'\s@]+@sha256:[a-f0-9]{64})")
RENOVATE_RE = re.compile(
    r'# renovate:\s*datasource=(?P<ds>[a-z-]+)\s+depName=(?P<dep>\S+)[ \t]*\n[^\n=]+=[ \t]*"(?P<ver>\d+\.\d+(?:\.\d+)?)"'
)
GH_URL_RE = re.compile(r'https://github\.com/(?P<dep>[^/\s"${]+/[^/\s"${]+)/releases/download/v?(?P<ver>[^/\s"${]+)/')
NPM_RE = re.compile(r"^npm:(?P<name>@?[^@\s]+)@(?P<ver>[^@\s]+)$")
VARIANT_RE = re.compile(r"-(?:full|json|tiny|openssl|nodbus-daemon)$")
SKIP_DIRS = {".git", ".sec-scan", "node_modules", "result"}


def _wjson(path: Path, data: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def _cdx(name: str, kind: str, comps: list[dict]) -> dict:
    return {"bomFormat": "CycloneDX", "specVersion": "1.5", "version": 1, "metadata": {"component": {"type": kind, "name": name}}, "components": comps}


def _load_json(path: Path) -> object | None:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, OSError):
        return None


def extract(repo: Path, out: Path) -> None:
    containers, npm_deps, skipped, openwrt, tools = {}, {}, [], [], {}
    for cur, dirs, files in os.walk(repo):
        dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
        for fname in sorted(files):
            path = Path(cur) / fname
            rel = path.relative_to(repo).as_posix()
            if path.suffix in (".nix", ".yaml", ".yml") and rel.startswith("hosts/"):
                parts = path.parts[len(repo.parts) :]
                host = parts[2] if len(parts) >= 3 and parts[1] == "vps" else (parts[1] if len(parts) >= 2 else "unknown")
                for m in IMG_RE.finditer(path.read_text(encoding="utf-8", errors="ignore")):
                    ref = m.group("ref")
                    containers.setdefault(ref.split("@", 1)[1], {"reference": ref, "hosts": set()})["hosts"].add(host)
            if fname.endswith("firmware.lock.json") and isinstance(data := _load_json(path), dict):
                for pkg, raw in sorted(data.get("manifest", {}).items()):
                    ver = re.sub(r"-r\d+$", "", str(raw).split("~", 1)[0])
                    if not pkg.startswith(("kmod-", "luci-i18n-", "default-settings")) and not re.match(r"^(?:\d{4}\.\d{2}\.\d{2}|\d+$)", ver):
                        openwrt.append({"type": "library", "name": VARIANT_RE.sub("", pkg), "version": ver})
            elif fname == "package.json" and isinstance(data := _load_json(path), dict):
                for name, spec in sorted(data.get("dependencies", {}).items()):
                    s = str(spec)
                    if s.startswith("git+ssh://"):
                        skipped.append({"source": rel, "name": name, "reason": "git+ssh"})
                    else:
                        m = NPM_RE.match(s)
                        npm_deps[m.group("name") if m else name] = m.group("ver") if m else s
            elif path.suffix == ".json" and path.stat().st_size < 200_000 and isinstance(data := _load_json(path), dict) and isinstance(data.get("packages"), list):
                for entry in data["packages"]:
                    raw = entry.get("source", "") if isinstance(entry, dict) else str(entry)
                    if raw and not raw.startswith("-"):
                        if m := NPM_RE.match(raw):
                            npm_deps[m.group("name")] = m.group("ver")
                        else:
                            skipped.append({"source": rel, "name": raw, "reason": "non-npm"})
            elif path.suffix == ".nix":
                text = path.read_text(encoding="utf-8", errors="ignore")
                for m in RENOVATE_RE.finditer(text):
                    ds, dep, ver = m.group("ds"), m.group("dep"), m.group("ver")
                    if ds == "npm":
                        npm_deps[dep] = f"~{ver}.0" if re.fullmatch(r"\d+\.\d+", ver) else ver
                    elif ds == "github-releases" and "/" in dep:
                        owner, name = dep.split("/", 1)
                        tools[(dep, ver)] = {"type": "application", "group": owner, "name": name, "version": ver}
                for m in GH_URL_RE.finditer(text):
                    owner, name = m.group("dep").split("/", 1)
                    tools.setdefault((m.group("dep"), m.group("ver")), {"type": "application", "group": owner, "name": name, "version": m.group("ver")})

    c_list = sorted(({"reference": v["reference"], "hosts": sorted(v["hosts"])} for v in containers.values()), key=lambda x: x["reference"])
    if not (c_list or openwrt or npm_deps or tools):
        raise SystemExit("no inventory items extracted")
    _wjson(out / "containers.json", c_list)
    _wjson(out / "openwrt.cdx.json", _cdx("openwrt", "firmware", openwrt))
    _wjson(out / "tools.cdx.json", _cdx("tools", "application", list(tools.values())))
    _wjson(out / "npm/package.json", {"name": "sec-scan-npm", "version": "0.0.0", "private": True, "dependencies": dict(sorted(npm_deps.items()))})
    _wjson(out / "skipped.json", skipped)
    print(json.dumps({"containers": len(c_list), "openwrt": len(openwrt), "npm": len(npm_deps), "tools": len(tools), "skipped": len(skipped)}))


def _rel_sarif(path: Path, prefix: str, default_uri: str) -> dict:
    doc = json.loads(path.read_text(encoding="utf-8"))
    for run in doc.get("runs", []):
        for res in run.get("results", []):
            if isinstance(fp := res.get("partialFingerprints"), dict):
                fp.pop("primaryLocationLineHash", None)
            locs = res.get("locations") or []
            if not locs:
                res["locations"] = [{"physicalLocation": {"artifactLocation": {"uri": default_uri}, "region": {"startLine": 1}}}]
                continue
            for loc in locs:
                phys = loc.setdefault("physicalLocation", {})
                art = phys.setdefault("artifactLocation", {})
                uri = str(art.get("uri", "")).removeprefix("file://").removeprefix(prefix).lstrip("/")
                art["uri"] = uri or default_uri
                phys.setdefault("region", {"startLine": 1})
    _wjson(path, doc)
    return doc


def scan(repo: Path, out: Path, summary_path: Path | None) -> None:
    prefix = repo.as_posix().rstrip("/") + "/"
    c_list = json.loads((out / "containers.json").read_text(encoding="utf-8"))
    (out / "c").mkdir(exist_ok=True)

    def scan_img(idx_item: tuple[int, dict]) -> tuple[str, Path, Path]:
        idx, item = idx_item
        ref = item["reference"]
        target = f"registry:{'docker.io/library/' if '/' not in ref.split('@', 1)[0] else ''}{ref}"
        sarif, jpath = out / f"c/{idx:02d}.sarif", out / f"c/{idx:02d}.json"
        subprocess.run(["grype", target, "-o", f"sarif={sarif}", "-o", f"json={jpath}"], check=True)
        return f"{ref.split('@', 1)[0]} ({', '.join(item['hosts'])})", sarif, jpath

    with ThreadPoolExecutor(max_workers=6) as pool:
        c_res = list(pool.map(scan_img, enumerate(c_list, 1)))

    rules, results, driver = {}, [], {"name": "grype"}
    for _, sarif, _ in c_res:
        for run in _rel_sarif(sarif, prefix, ".sec-scan/containers.json").get("runs", []):
            drv = run.get("tool", {}).get("driver", {})
            if drv.get("name"):
                driver = {k: v for k, v in drv.items() if k != "rules"}
            for r in drv.get("rules", []):
                rules.setdefault(r["id"], r)
            results.extend(run.get("results", []))
    driver["rules"] = list(rules.values())
    _wjson(out / "grype-containers.sarif", {"$schema": "https://json.schemastore.org/sarif-2.1.0.json", "version": "2.1.0", "runs": [{"tool": {"driver": driver}, "results": results}]})

    for name in ("openwrt", "tools"):
        subprocess.run(["grype", f"sbom:{out / f'{name}.cdx.json'}", "-o", f"sarif={out / f'grype-{name}.sarif'}", "-o", f"json={out / f'grype-{name}.json'}"], check=True)
        _rel_sarif(out / f"grype-{name}.sarif", prefix, f".sec-scan/{name}.cdx.json")

    osv = subprocess.run(["osv-scanner", "scan", "source", "-r", str(out / "npm"), "--format", "sarif", "--output-file", str(out / "osv-npm.sarif")])
    if osv.returncode not in (0, 1):
        raise SystemExit(osv.returncode)
    osv_doc = _rel_sarif(out / "osv-npm.sarif", prefix, ".sec-scan/npm/package-lock.json")

    if summary_path:
        lines, kev, crit, counts = ["## Security Scan Summary", ""], [], [], Counter()
        for label, jpath in [(lbl, jp) for lbl, _, jp in c_res] + [("openwrt", out / "grype-openwrt.json"), ("tools", out / "grype-tools.json")]:
            for m in json.loads(jpath.read_text(encoding="utf-8")).get("matches", []):
                v, a = m.get("vulnerability", {}), m.get("artifact", {})
                sev = str(v.get("severity") or "Unknown")
                counts[sev] += 1
                if v.get("knownExploited") or sev == "Critical":
                    row = (label, v.get("id", ""), sev, f"{a.get('name', '')}@{a.get('version', '')}", ", ".join(v.get("fix", {}).get("versions", [])) or "-")
                    (kev if v.get("knownExploited") else crit).append(row)
        osv_n = sum(len(r.get("results", [])) for r in osv_doc.get("runs", []))
        lines += [f"Grype: {dict(counts)} | OSV npm advisories: **{osv_n}**", ""]
        for heading, rows in (("CISA KEV", kev), ("Critical", crit[:30])):
            if rows:
                lines += [f"### {heading}", "| Target | CVE | Severity | Package | Fix |", "| :--- | :--- | :--- | :--- | :--- |"]
                lines += [f"| `{t}` | `{c}` | **{s}** | `{p}` | `{f}` |" for t, c, s, p, f in sorted(set(rows))] + [""]
        if skipped := json.loads((out / "skipped.json").read_text(encoding="utf-8")):
            lines += ["### Skipped", "| Source | Dependency | Reason |", "| :--- | :--- | :--- |"]
            lines += [f"| `{x['source']}` | `{x['name']}` | {x['reason']} |" for x in skipped] + [""]
        summary_path.write_text("\n".join(lines) + "\n", encoding="utf-8")


if __name__ == "__main__":
    cmd, repo, out = sys.argv[1], Path(".").resolve(), Path(".sec-scan").resolve()
    extract(repo, out) if cmd == "extract" else scan(repo, out, Path(os.environ["GITHUB_STEP_SUMMARY"]) if "GITHUB_STEP_SUMMARY" in os.environ else None)
