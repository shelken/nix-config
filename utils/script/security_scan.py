from __future__ import annotations

import json, os, re, subprocess, sys
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.request import urlopen

IMG_RE = re.compile(r"(?P<ref>(?:[a-z0-9.-]+/)*[a-z0-9._-]+:[^\"'\s@]+@sha256:[a-f0-9]{64})")
RENOVATE_NPM_RE = re.compile(
    r'# renovate:\s*datasource=npm\s+depName=(?P<dep>\S+)[ \t]*\n[^\n=]+=[ \t]*"(?P<ver>\d+\.\d+(?:\.\d+)?)"'
)
NPM_RE = re.compile(r"^npm:(?P<name>@?[^@\s]+)@(?P<ver>[^@\s]+)$")
VARIANT_RE = re.compile(r"-(?:full|json|tiny|openssl|nodbus-daemon)$")
OPENWRT_RENAME = {"libc": "cpe:2.3:a:musl-libc:musl:{v}:*:*:*:*:*:*:*", "libopenssl": "cpe:2.3:a:openssl:openssl:{v}:*:*:*:*:*:*:*"}
SKIP_DIRS = {".git", ".sec-scan", "node_modules", "result"}
CONTAINER_GRYPE_ENV = {"GRYPE_ADD_CPES_IF_NONE": "false", "GRYPE_MATCH_STOCK_USING_CPES": "false"}


def _wjson(path: Path, data: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def _strict_json(path: Path) -> object:
    return json.loads(path.read_text(encoding="utf-8"))


def _maybe_json(path: Path) -> object | None:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, OSError):
        return None


def _firmware_version(pkg: str, raw: str) -> tuple[str, str]:
    if pkg == "kernel" or pkg.startswith("kmod-"):
        return "", "内核及模块"
    if pkg.startswith(("luci-i18n-", "default-settings")):
        return "", "语言包及默认配置"
    ver = re.sub(r"-r\d+$", "", raw.split("~", 1)[0])
    if re.match(r"^\d{4}\.\d{2}\.\d{2}", ver):
        return "", "日期版本"
    if ver.isdigit():
        return "", "整数版本"
    return ver, "Grype"


def _github_pages(route: str) -> list:
    return json.loads(subprocess.check_output(["gh", "api", "--paginate", "--slurp", route], timeout=60))


def _previous_manifest(path: Path) -> tuple[str, dict]:
    if not os.environ.get("GITHUB_ACTIONS"):
        return "HEAD", json.loads(subprocess.check_output(["git", "show", f"HEAD:{path}"]))["manifest"]
    repo = os.environ["GITHUB_REPOSITORY"]
    ref = os.environ.get("BASE_SHA")
    if not ref:
        changes = json.loads(subprocess.check_output([
            "gh", "api", f"repos/{repo}/commits?path={path}&sha={os.environ['GITHUB_SHA']}&per_page=2",
        ]))
        if len(changes) < 2:
            return "首次记录", {}
        ref = changes[1]["sha"]
    previous = subprocess.check_output([
        "gh", "api", f"repos/{repo}/contents/{path}?ref={ref}", "-H", "Accept: application/vnd.github.raw+json",
    ])
    return ref[:12], json.loads(previous)["manifest"]


def _published_versions(version: str, target: str) -> dict[str, str]:
    root = f"https://downloads.immortalwrt.org/releases/{version}"

    def fetch(path: str) -> dict:
        with urlopen(f"{root}/{path}", timeout=20) as response:
            return json.load(response)

    arch = fetch(f"targets/{target}/profiles.json")["arch_packages"]
    indexes = [f"targets/{target}/packages/index.json"]
    indexes.extend(f"packages/{arch}/{feed}/index.json" for feed in ("base", "luci", "packages", "routing", "telephony"))
    with ThreadPoolExecutor(max_workers=4) as pool:
        return {k: v for index in pool.map(fetch, indexes) for k, v in index["packages"].items()}


def _firmware_sources(manifest: dict) -> dict[str, str]:
    sources = {VARIANT_RE.sub("", name): name for name in manifest}
    for source, name in (("openssl", "libopenssl"), ("musl", "libc"), ("hostapd", "wpad-openssl")):
        if name in manifest:
            sources[source] = name
    sources.update({name: name for name in manifest})
    return sources


def _openwrt_advisories(feed: str) -> list[dict]:
    pages = _github_pages(f"repos/openwrt/{feed}/security-advisories?per_page=100")
    return [advisory for page in pages for advisory in page]


def _patch_version(sha: str) -> str:
    patch = subprocess.check_output([
        "gh", "api", f"repos/immortalwrt/immortalwrt/commits/{sha}",
        "--jq", '.files[] | select(.filename | endswith("/Makefile")) | .patch',
    ], text=True, timeout=20)
    fields = dict(re.findall(r"^[+ ]PKG_(UPSTREAM_VERSION|VERSION|RELEASE|SOURCE_DATE|SOURCE_VERSION):=([\w.-]+)$", patch, re.M))
    version = fields.get("UPSTREAM_VERSION") or fields.get("VERSION", "")
    if "SOURCE_DATE" in fields and "SOURCE_VERSION" in fields:
        version = fields["SOURCE_DATE"].replace("-", ".") + "~" + fields["SOURCE_VERSION"][:8]
    if "RELEASE" in fields:
        version += ("-" if version else "") + "r" + fields["RELEASE"]
    return version or "见提交"


def _firmware_security(version: str, revision: str, manifest: dict, published: dict) -> None:
    sources = _firmware_sources(manifest)
    print("\n### OpenWrt 公告（按包名关联，需核对 ImmortalWrt 回移补丁）\n")
    print("| 软件包 | 锁定版本 | 公告列出的修复版本 | 公告 |\n|---|---|---|---|")
    with ThreadPoolExecutor(max_workers=4) as pool:
        for advisories in pool.map(_openwrt_advisories, ("openwrt", "packages", "luci", "routing", "telephony")):
            for advisory in advisories:
                for affected in advisory["vulnerabilities"]:
                    source = affected["package"]["name"].strip()
                    if source == "openwrt":
                        name, locked = "固件", version
                    elif source in sources:
                        name = sources[source]
                        locked = manifest[name]
                    else:
                        continue
                    fixed = (affected["patched_versions"] or "未列出").strip()
                    link = f"[{advisory['cve_id'] or advisory['ghsa_id']}]({advisory['html_url']})"
                    print(f"| `{name}` | `{locked}` | `{fixed}` | {link} |")

    branch = "openwrt-" + version.rsplit(".", 1)[0]
    comparison = f"{revision}...{branch}"
    upstream = "immortalwrt/immortalwrt"
    pages = _github_pages(f"repos/{upstream}/compare/{comparison}?per_page=100")
    print(f"\n### [ImmortalWrt {branch}](https://github.com/{upstream}/compare/{comparison}) 安全相关提交\n")
    print("按提交说明和包名筛选。分支合入时间与软件源发布时间可能不同。\n")
    print("| 软件包 | 锁定版本 | 软件源版本 | 最近相关提交中的版本 | 相关提交（新到旧） |\n|---|---|---|---|---|")
    fixes: dict[str, list[str]] = {}
    for page in pages:
        for commit in page["commits"]:
            message = commit["commit"]["message"]
            subject = message.splitlines()[0].removeprefix("toolchain: ")
            name = sources.get(subject.partition(":")[0])
            if name and re.search(r"CVE|GHSA|security|vulnerab|overflow|out.of.bounds|use.after.free|NULL pointer", message, re.I):
                fixes.setdefault(name, []).append(commit["sha"])
    with ThreadPoolExecutor(max_workers=4) as pool:
        versions = pool.map(_patch_version, (commits[-1] for commits in fixes.values()))
        for (name, commits), patched in zip(fixes.items(), versions):
            links = " ".join(f"[{sha[:7]}](https://github.com/{upstream}/commit/{sha})" for sha in reversed(commits))
            print(f"| `{name}` | `{manifest[name]}` | `{published.get(name, '未收录')}` | `{patched}` | {links} |")


def _firmware_report(path: Path) -> None:
    lock = _strict_json(path)
    version, target = lock["request"]["version"], lock["request"]["target"]
    revision = lock["version_code"].rsplit("-", 1)[-1]
    if not (re.fullmatch(r"\d+\.\d+\.\d+", version) and re.fullmatch(r"[\w-]+/[\w-]+", target) and re.fullmatch(r"[0-9a-f]{7,40}", revision)):
        raise ValueError("无法识别 ImmortalWrt 发布版本、目标或源码修订号")
    manifest = lock["manifest"]
    counts = Counter(_firmware_version(k, v)[1] for k, v in manifest.items())
    total = len(manifest)
    print(f"\n## OpenWrt {version} · `{revision}`\n")
    print(f"Grype 扫描输入 **{counts['Grype']}/{total}**（{counts['Grype']/total:.1%}）。")
    print("跳过 " + "、".join(f"{k} {n}" for k, n in counts.items() if k != "Grype"))
    base, previous = _previous_manifest(path)
    changed = sorted(k for k in previous.keys() | manifest.keys() if previous.get(k) != manifest.get(k))
    print(f"\n### 相对 `{base}` 的固件包变化（{len(changed)}）\n")
    if changed:
        print("| 软件包 | 原版本 | 当前版本 | 扫描分类 |\n|---|---|---|---|")
        for k in changed:
            category = _firmware_version(k, manifest[k])[1] if k in manifest else "移除"
            print(f"| `{k}` | `{previous.get(k, '-')}` | `{manifest.get(k, '-')}` | {category} |")
    published = _published_versions(version, target)
    indexed = manifest.keys() & published.keys()
    print(f"\nImmortalWrt 软件源索引收录 **{len(indexed)}/{total}** 个锁定包。\n")
    for k in sorted(indexed):
        if published[k] != manifest[k]:
            print(f"- `{k}` 锁定 `{manifest[k]}`，软件源 `{published[k]}`")
    _firmware_security(version, revision, manifest, published)


def extract(repo: Path, out: Path) -> None:
    containers: dict[str, dict] = {}
    npm_buckets: dict[str, dict[str, str]] = {}
    skipped: list[dict[str, str]] = []
    openwrt: list[dict] = []
    openwrt_source = ""

    for cur, dirs, files in os.walk(repo):
        dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS)
        for fname in sorted(files):
            path = Path(cur) / fname
            rel = path.relative_to(repo).as_posix()
            if path.suffix in (".nix", ".yaml", ".yml") and rel.startswith("hosts/"):
                parts = path.parts[len(repo.parts) :]
                host = parts[2] if len(parts) >= 3 and parts[1] == "vps" else (parts[1] if len(parts) >= 2 else "unknown")
                text = path.read_text(encoding="utf-8", errors="ignore")
                for m in IMG_RE.finditer(text):
                    ref = m.group("ref")
                    item = containers.setdefault(ref.split("@", 1)[1], {"reference": ref, "hosts": set(), "source_lines": {}})
                    item["hosts"].add(host)
                    item["source_lines"].setdefault(rel, text.count("\n", 0, m.start()) + 1)
            if fname.endswith("firmware.lock.json"):
                openwrt_source = rel
                manifest = _strict_json(path).get("manifest", {})
                for pkg, raw in sorted(manifest.items()):
                    ver, _ = _firmware_version(pkg, raw)
                    if not ver:
                        continue
                    comp: dict[str, object] = {"type": "library", "name": VARIANT_RE.sub("", pkg), "version": ver}
                    if pkg in OPENWRT_RENAME:
                        comp["cpe"] = OPENWRT_RENAME[pkg].format(v=ver)
                    openwrt.append(comp)
            elif fname == "package.json":
                deps = _strict_json(path).get("dependencies", {})
                bucket = npm_buckets.setdefault(rel, {})
                for name, spec in sorted(deps.items()):
                    s = str(spec)
                    if s.startswith("git+ssh://"):
                        skipped.append({"source": rel, "name": name, "reason": "git+ssh"})
                    else:
                        m = NPM_RE.match(s)
                        bucket[m.group("name") if m else name] = m.group("ver") if m else s
            elif path.suffix == ".json" and path.stat().st_size < 200_000:
                data = _strict_json(path) if fname == "settings.json" else _maybe_json(path)
                if isinstance(data, dict) and isinstance(data.get("packages"), list):
                    bucket = npm_buckets.setdefault(rel, {})
                    for entry in data["packages"]:
                        raw = entry.get("source", "") if isinstance(entry, dict) else str(entry)
                        if raw and not raw.startswith("-"):
                            if m := NPM_RE.match(raw):
                                bucket[m.group("name")] = m.group("ver")
                            else:
                                skipped.append({"source": rel, "name": raw, "reason": "non-npm"})
            elif path.suffix == ".nix":
                text = path.read_text(encoding="utf-8", errors="ignore")
                for m in RENOVATE_NPM_RE.finditer(text):
                    dep, ver = m.group("dep"), m.group("ver")
                    npm_buckets.setdefault(rel, {})[dep] = f"~{ver}.0" if re.fullmatch(r"\d+\.\d+", ver) else ver

    c_list = sorted(({"reference": v["reference"], "hosts": sorted(v["hosts"]), "sources": sorted(v["source_lines"]), "source_lines": v["source_lines"]} for v in containers.values()), key=lambda x: x["reference"])
    if not c_list or not openwrt or not npm_buckets:
        raise SystemExit(f"incomplete inventory: containers={len(c_list)} openwrt={len(openwrt)} npm_buckets={len(npm_buckets)}")

    npm_map: dict[str, str] = {}
    for idx, (src, deps) in enumerate(sorted(npm_buckets.items()), 1):
        if not deps:
            continue
        key = f"b{idx:02d}"
        npm_map[key] = src
        _wjson(out / f"npm/{key}/package.json", {"name": f"sec-{key}", "version": "0.0.0", "private": True, "dependencies": dict(sorted(deps.items()))})

    _wjson(out / "containers.json", c_list)
    _wjson(out / "openwrt.cdx.json", {"bomFormat": "CycloneDX", "specVersion": "1.5", "version": 1, "components": openwrt})
    _wjson(out / "meta.json", {"openwrt_source": openwrt_source, "npm_map": npm_map})
    _wjson(out / "skipped.json", skipped)
    print(json.dumps({"containers": len(c_list), "openwrt": len(openwrt), "npm_buckets": len(npm_map), "npm_pkgs": sum(len(d) for d in npm_buckets.values()), "skipped": len(skipped)}))


def _container_alert(result: dict, rules: dict[str, dict]) -> bool:
    rule = rules.get(result.get("ruleId"), {})
    description = str(rule.get("shortDescription", {}).get("text", "")).lower()
    return not rule.get("name", "").endswith("CpeMatch") and " critical vulnerability " in description


def _container_high_matches(doc: dict) -> list[dict]:
    return [
        match
        for match in doc.get("matches", [])
        if match.get("vulnerability", {}).get("severity") == "High"
        and any(detail.get("type") in {"exact-direct-match", "exact-indirect-match"} for detail in match.get("matchDetails", []))
    ]


def _rewrite_sarif(path: Path, prefix: str, default_uri: str, npm_map: dict[str, str] | None = None, default_line: int = 1, force_default_location: bool = False) -> dict:
    doc = json.loads(path.read_text(encoding="utf-8"))
    for run in doc.get("runs", []):
        for res in run.get("results", []):
            if isinstance(fp := res.get("partialFingerprints"), dict):
                fp.pop("primaryLocationLineHash", None)
            locs = res.get("locations") or []
            if not locs:
                res["locations"] = [{"physicalLocation": {"artifactLocation": {"uri": default_uri}, "region": {"startLine": default_line}}}]
                continue
            for loc in locs:
                phys = loc.setdefault("physicalLocation", {})
                art = phys.setdefault("artifactLocation", {})
                uri = str(art.get("uri", "")).removeprefix("file://").removeprefix(prefix).lstrip("/")
                if force_default_location:
                    uri = default_uri
                elif npm_map and (m := re.search(r"npm/(b\d+)/", uri)):
                    uri = npm_map.get(m.group(1), default_uri)
                elif not uri or uri.startswith(".sec-scan/"):
                    uri = default_uri
                art["uri"] = uri
                if force_default_location or uri == default_uri:
                    phys["region"] = {"startLine": default_line}
                else:
                    phys.setdefault("region", {"startLine": 1})
    _wjson(path, doc)
    return doc


def scan(repo: Path, out: Path, summary_path: Path | None) -> None:
    prefix = repo.as_posix().rstrip("/") + "/"
    meta = json.loads((out / "meta.json").read_text(encoding="utf-8"))
    c_list = json.loads((out / "containers.json").read_text(encoding="utf-8"))
    npm_map: dict[str, str] = meta["npm_map"]
    errors: list[str] = []
    c_res: list[tuple[str, Path, Path]] = []
    grype_targets: list[tuple[str, Path]] = []
    osv_doc: dict = {}

    try:
        (out / "c").mkdir(exist_ok=True)
        def scan_img(idx_item: tuple[int, dict]) -> tuple[str, Path, Path]:
            idx, item = idx_item
            ref = item["reference"]
            target = f"registry:{'docker.io/library/' if '/' not in ref.split('@', 1)[0] else ''}{ref}"
            sarif, jpath = out / f"c/{idx:02d}.sarif", out / f"c/{idx:02d}.json"
            subprocess.run(["grype", target, "-o", f"sarif={sarif}", "-o", f"json={jpath}"], check=True, env=os.environ | CONTAINER_GRYPE_ENV)
            return f"{ref.split('@', 1)[0]} ({', '.join(item['hosts'])})", sarif, jpath

        with ThreadPoolExecutor(max_workers=6) as pool:
            c_res = list(pool.map(scan_img, enumerate(c_list, 1)))
        rules, results, driver = {}, [], {"name": "grype"}
        for idx, (_, sarif, _) in enumerate(c_res):
            src_uri = c_list[idx]["sources"][0]
            src_line = c_list[idx]["source_lines"][src_uri]
            for run in _rewrite_sarif(sarif, prefix, src_uri, default_line=src_line, force_default_location=True).get("runs", []):
                drv = run.get("tool", {}).get("driver", {})
                if drv.get("name"):
                    driver = {k: v for k, v in drv.items() if k != "rules"}
                for r in drv.get("rules", []):
                    rules.setdefault(r["id"], r)
                results.extend(run.get("results", []))
        results = [result for result in results if _container_alert(result, rules)]
        result_rule_ids = {result.get("ruleId") for result in results}
        driver["rules"] = [rule for rule_id, rule in rules.items() if rule_id in result_rule_ids]
        _wjson(out / "grype-containers.sarif", {"$schema": "https://json.schemastore.org/sarif-2.1.0.json", "version": "2.1.0", "runs": [{"tool": {"driver": driver}, "results": results}]})
        grype_targets.extend((lbl, jp) for lbl, _, jp in c_res)
    except Exception as exc:
        errors.append(f"containers: {exc}")

    try:
        subprocess.run(["grype", f"sbom:{out / 'openwrt.cdx.json'}", "-o", f"sarif={out / 'grype-openwrt.sarif'}", "-o", f"json={out / 'grype-openwrt.json'}"], check=True)
        _rewrite_sarif(out / "grype-openwrt.sarif", prefix, meta["openwrt_source"])
        grype_targets.append(("openwrt", out / "grype-openwrt.json"))
    except Exception as exc:
        errors.append(f"openwrt: {exc}")

    try:
        with ThreadPoolExecutor(max_workers=4) as pool:
            list(pool.map(lambda k: subprocess.run(["npm", "--prefix", str(out / f"npm/{k}"), "install", "--package-lock-only", "--ignore-scripts", "--no-audit", "--no-fund", "--legacy-peer-deps"], check=True), sorted(npm_map)))
        osv = subprocess.run(["osv-scanner", "scan", "source", "-r", str(out / "npm"), "--format", "sarif", "--output-file", str(out / "osv-npm.sarif")])
        if osv.returncode not in (0, 1):
            raise RuntimeError(f"osv-scanner exited {osv.returncode}")
        osv_doc = _rewrite_sarif(out / "osv-npm.sarif", prefix, next(iter(npm_map.values())), npm_map)
    except Exception as exc:
        errors.append(f"npm: {exc}")

    container_high = [(label, _container_high_matches(_strict_json(jpath))) for label, _, jpath in c_res]
    for label, matches in container_high:
        for m in matches:
            v, a = m.get("vulnerability", {}), m.get("artifact", {})
            fix = ", ".join(v.get("fix", {}).get("versions", [])) or "-"
            print(f"HIGH\t{label}\t{v.get('id', '')}\t{a.get('name', '')}@{a.get('version', '')}\t{fix}")

    if summary_path:
        lines, kev, crit, counts = ["## Security Scan Summary", ""], [], [], Counter()
        for label, jpath in grype_targets:
            for m in json.loads(jpath.read_text(encoding="utf-8")).get("matches", []):
                v, a = m.get("vulnerability", {}), m.get("artifact", {})
                sev = str(v.get("severity") or "Unknown")
                counts[sev] += 1
                if v.get("knownExploited") or sev == "Critical":
                    row = (label, v.get("id", ""), sev, f"{a.get('name', '')}@{a.get('version', '')}", ", ".join(v.get("fix", {}).get("versions", [])) or "-")
                    (kev if v.get("knownExploited") else crit).append(row)
        osv_n = sum(len(r.get("results", [])) for r in osv_doc.get("runs", []))
        lines += [f"Grype: {dict(counts)} | OSV npm advisories: **{osv_n}**", ""]
        if any(matches for _, matches in container_high):
            lines += ["### Container High Exact Matches", "| Image | Matches |", "| :--- | ---: |"]
            lines += [f"| `{label}` | {len(matches)} |" for label, matches in container_high if matches] + [""]
        for heading, rows in (("CISA KEV", sorted(set(kev))), ("Critical", sorted(set(crit))[:30])):
            if rows:
                lines += [f"### {heading}", "| Target | CVE | Severity | Package | Fix |", "| :--- | :--- | :--- | :--- | :--- |"]
                lines += [f"| `{t}` | `{c}` | **{s}** | `{p}` | `{f}` |" for t, c, s, p, f in rows] + [""]
        if skipped := json.loads((out / "skipped.json").read_text(encoding="utf-8")):
            by_reason = Counter(x["reason"] for x in skipped)
            lines += [f"Skipped: {dict(by_reason)}", ""]
        if errors:
            lines += ["### Scan Errors"] + [f"- `{e}`" for e in errors] + [""]
        summary_path.write_text("\n".join(lines) + "\n", encoding="utf-8")

    _wjson(out / "errors.json", errors)


if __name__ == "__main__":
    cmd, repo, out = sys.argv[1], Path(".").resolve(), Path(".sec-scan").resolve()
    if cmd == "firmware":
        _firmware_report(Path(sys.argv[2]))
    elif cmd == "extract":
        extract(repo, out)
    elif cmd == "scan":
        scan(repo, out, Path(os.environ["GITHUB_STEP_SUMMARY"]) if "GITHUB_STEP_SUMMARY" in os.environ else None)
    else:
        raise SystemExit(f"unknown command: {cmd}")
