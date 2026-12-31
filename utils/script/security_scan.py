from __future__ import annotations

import json, os, re, subprocess, sys
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from http.client import HTTPException
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.request import urlopen

APK_IMAGE = "alpine:3.25.1@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e"
OPENWRT_URL = re.compile(r"https?://(?:github\.com/openwrt/|git\.openwrt\.org/(?:\?p=)?project/)([\w.-]+?)(?:\.git)?(?:[/?#;]|$)")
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


def _firmware_changes(path: Path, manifest: dict, extra: set[str]) -> None:
    ref = os.environ.get("BASE_SHA") if os.environ.get("GITHUB_ACTIONS") else "HEAD"
    if not ref:
        return
    if not subprocess.check_output(["git", "ls-tree", "--name-only", ref, "--", str(path)]):
        print("\n首次记录该固件锁文件，暂无对比基线。")
        return
    previous = json.loads(subprocess.check_output(["git", "show", f"{ref}:{path}"]))["manifest"]
    changed = sorted(k for k in previous.keys() | manifest.keys() if previous.get(k) != manifest.get(k))
    print(f"\n### 相对 `{ref[:12]}` 的固件包变化（{len(changed)}）\n")
    if changed:
        print("| 软件包 | 原版本 | 当前版本 | 扫描分类 |\n|---|---|---|---|")
        for k in changed:
            if k not in manifest:
                category = "移除"
            elif k in extra:
                category = "第三方包"
            else:
                category = _firmware_version(k, manifest[k])[1]
            print(f"| `{k}` | `{previous.get(k, '-')}` | `{manifest.get(k, '-')}` | {category} |")


def _read_source(label, fetch, *args, failure="报告不完整"):
    try:
        return fetch(*args)
    except (OSError, HTTPException, subprocess.SubprocessError, json.JSONDecodeError) as exc:
        print(f"{label}: {exc}", file=sys.stderr)
        print(f"\n**{failure}**，读取 `{label}` 失败（{type(exc).__name__}）。\n")
        return None


def _download_indexes(indexes: list[str], fetch) -> list[bytes]:
    def download(path: str):
        return _read_source(path, fetch, f"{path}/packages.adb", failure="索引下载警告")

    with ThreadPoolExecutor(max_workers=4) as pool:
        return [data for data in pool.map(download, indexes) if data]


def _firmware_indexes(version: str, target: str) -> list[dict]:
    root = f"https://downloads.immortalwrt.org/releases/{version}"

    def fetch(path: str) -> bytes:
        with urlopen(f"{root}/{path}", timeout=20) as response:
            return response.read()

    info = json.loads(fetch(f"targets/{target}/profiles.json"))
    arch = info["arch_packages"]
    abi = "{version}-{release}-{vermagic}".format(**info["linux_kernel"])
    indexes = [f"targets/{target}/packages", f"targets/{target}/kmods/{abi}"]
    indexes.extend(f"packages/{arch}/{feed}" for feed in ("base", "luci", "packages", "routing", "telephony"))
    files = _download_indexes(indexes, fetch)
    if not files:
        return []
    with TemporaryDirectory() as directory:
        for i, data in enumerate(files):
            Path(directory, f"{i}.adb").write_bytes(data)
        output = subprocess.check_output([
            "docker", "run", "--rm", "--network=none", "-v", f"{directory}:/indexes:ro", APK_IMAGE,
            "sh", "-ec", r'for file in /indexes/*.adb; do apk adbdump --format json "$file"; printf "\036"; done',
        ], timeout=90)
    packages = []
    for doc in output.split(b"\x1e"):
        if doc.strip():
            packages.extend(json.loads(doc)["packages"])
    return packages


def _firmware_sources(manifest: dict, packages: list[dict]) -> tuple[dict, dict, dict]:
    selected = {pkg["name"]: pkg for pkg in packages if pkg["name"] in manifest}
    missing = manifest.keys() - selected.keys()
    for pkg in packages:
        for provided in pkg.get("provides", []):
            alias = provided.partition("=")[0]
            if alias not in missing or not pkg["name"].startswith(alias):
                continue
            if alias in selected and selected[alias]["name"] != pkg["name"]:
                raise ValueError(f"APK 别名对应多个软件包：{alias}")
            selected[alias] = pkg

    published = {}
    sources = {name: name for name in manifest}
    feeds = {"openwrt"}
    components = set()
    for name in sorted(selected, key=lambda item: (len(item), item)):
        package = selected[name]
        origin = re.fullmatch(r"feeds/([^/]+)/(?:.*/)?([^/]+)", package.get("origin") or "")
        if not origin:
            continue
        published[name] = package["version"]
        if origin[1] != "base":
            feeds.add(origin[1])
        upstream = OPENWRT_URL.match(package.get("url") or "")
        components.add(origin[2])
        sources.setdefault(origin[2], name)
        if upstream:
            components.add(upstream[1])
            sources.setdefault(upstream[1], name)
    if "libc" in manifest:
        sources["musl"] = "libc"
    repos = {source: sources[source] for source in components}
    repos.update(dict.fromkeys(feeds))
    return published, sources, repos


def _openwrt_advisories(repo: str) -> list[dict]:
    pages = _github_pages(f"repos/openwrt/{repo}/security-advisories?state=published&per_page=100")
    return [advisory for page in pages for advisory in page]


def _patch_version(source: str, sha: str) -> str:
    repo = "repos/immortalwrt/immortalwrt"
    files = subprocess.check_output([
        "gh", "api", f"{repo}/commits/{sha}", "--jq",
        '.files[] | select(.status != "removed") | .filename',
    ], text=True, timeout=20).splitlines()
    recipes = [f for f in files if f.startswith("package/") and f.endswith(f"/{source}/Makefile")]
    if len(recipes) != 1:
        return "见提交"
    recipe = subprocess.check_output([
        "gh", "api", f"{repo}/contents/{recipes[0]}?ref={sha}", "-H", "Accept: application/vnd.github.raw+json",
    ], text=True, timeout=20)
    fields = dict(re.findall(r"^PKG_(NAME|UPSTREAM_VERSION|VERSION|RELEASE|SOURCE_DATE|SOURCE_VERSION):?=([\w.-]+)$", recipe, re.M))
    if fields.get("NAME") != source:
        return "见提交"
    version = fields.get("UPSTREAM_VERSION") or fields.get("VERSION")
    if "SOURCE_DATE" in fields and "SOURCE_VERSION" in fields:
        version = fields["SOURCE_DATE"].replace("-", ".") + "~" + fields["SOURCE_VERSION"][:8]
    if not version:
        return "见提交"
    return f"{version}-r{fields['RELEASE']}" if "RELEASE" in fields else version


def _before(locked: str, bound: str) -> bool | None:
    pattern = r"(\d+(?:\.\d+)*)(?:~([0-9a-f]{7,40}))?(?:-r(\d+))?"
    current = re.fullmatch(pattern, locked)
    limit = re.fullmatch(pattern, bound)
    if not current or not limit or bool(current[2]) != bool(limit[2]):
        return None
    left = tuple(map(int, current[1].split(".")))
    right = tuple(map(int, limit[1].split(".")))
    if len(left) != len(right):
        return None
    if left != right:
        return left < right
    if current[2] != limit[2] or (limit[3] and not current[3]):
        return None
    return int(current[3] or 0) < int(limit[3] or 0)


def _advisory_status(locked: str, affected: dict) -> str | None:
    interval = (affected.get("vulnerable_version_range") or "").strip()
    bounds = re.fullmatch(r"(?:>=\s*([^,\s]+)\s*,\s*)?<\s*([^,\s]+)", interval)
    fixes = [v.strip() for v in (affected.get("patched_versions") or "").split(",")]
    if not bounds or bounds[2] not in fixes:
        return "待核实"
    if bounds[1]:
        below = _before(locked, bounds[1])
        if below is None:
            return "待核实"
        if below:
            return None
    upstream = locked.partition("-r")[0]
    for fix in fixes:
        if upstream == fix.partition("-r")[0] and _before(locked, fix) is False:
            return "已达到公告修复版本"
    if _before(locked, bounds[2]) is True:
        return "低于修复版本"
    if all(_before(locked, fix) is False for fix in fixes):
        return "已达到公告修复版本"
    return "待核实"


def _advisory_packages(affected: dict, sources: dict, component: str | None) -> list[str]:
    package = affected.get("package") or {}
    label = (package.get("name") or "").replace("\u200b", "").strip().lower()
    if not label:
        return [component] if component else []
    if label == "openwrt":
        return ["固件"]
    names = re.split(r"[,/\s()]+", label)
    return sorted({sources[name] for name in names if name in sources})


def _advisory_rows(advisory: dict, versions: dict, sources: dict, component: str | None):
    priority = {"已达到公告修复版本": 0, "待核实": 1, "低于修复版本": 2}
    findings = {}
    other_branch = False
    for affected in advisory.get("vulnerabilities") or [{}]:
        for name in _advisory_packages(affected, sources, component):
            if name == "固件":
                branch = versions[name].rsplit(".", 1)[0]
                upper = re.fullmatch(r"<\s*(\d+\.\d+)\.\d+", (affected.get("vulnerable_version_range") or "").strip())
                if upper and upper[1] != branch:
                    other_branch = True
                    continue
            status = _advisory_status(versions[name], affected)
            if status is None:
                continue
            if name in findings and priority[status] < priority[findings[name][0]]:
                continue
            findings[name] = status, (affected.get("patched_versions") or "未列出").strip()
    if findings.keys() - {"固件"}:
        findings.pop("固件", None)
    elif other_branch and not findings:
        findings["固件"] = "待核实", "未列出当前分支"
    link = f"[{advisory['cve_id'] or advisory['ghsa_id']}]({advisory['html_url']})"
    for name, (status, fixed) in findings.items():
        yield status, f"| `{name}` | `{versions[name]}` | `{fixed}` | {status} | {link} |"


def _report_advisories(version: str, manifest: dict, sources: dict, candidates: dict) -> bool:
    pages = _read_source("OpenWrt 公开仓库列表", _github_pages, "orgs/openwrt/repos?type=public&per_page=100")
    if pages is None:
        return False
    repos = sorted({repo["name"] for page in pages for repo in page if repo["name"] in candidates})
    if not repos:
        raise RuntimeError("未找到固件对应的 OpenWrt 仓库")
    with ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(lambda repo: _read_source(f"openwrt/{repo} 公告", _openwrt_advisories, repo), repos))
    scanned = sum(result is not None for result in results)
    versions = manifest | {"固件": version}
    pending, reached = [], []
    for repo, advisories in zip(repos, results):
        for advisory in advisories or []:
            for status, row in _advisory_rows(advisory, versions, sources, candidates[repo]):
                rows = reached if status == "已达到公告修复版本" else pending
                rows.append(row)
    print("\n### OpenWrt 公告（按包名关联，需核对 ImmortalWrt 回移补丁）\n")
    header = "| 软件包 | 锁定版本 | 公告修复版本 | 版本判断 | 公告 |\n|---|---|---|---|---|"
    if pending:
        print(header, *pending, sep="\n")
    if reached:
        print(f"\n<details><summary>已达到公告修复版本（{len(reached)}）</summary>\n")
        print(header, *reached, sep="\n")
        print("\n</details>")
    print(f"\n已读取 **{scanned}/{len(repos)}** 个固件相关仓库的安全公告。")
    print("、".join(f"`{repo}`" for repo in repos))
    print(f"OpenWrt 公告仓库 {scanned}/{len(repos)}: {', '.join(repos)}", file=sys.stderr)
    return scanned == len(repos)


def _report_security_commits(version: str, revision: str, manifest: dict, published: dict, sources: dict) -> bool:
    branch = "openwrt-" + version.rsplit(".", 1)[0]
    comparison = f"{revision}...{branch}"
    upstream = "immortalwrt/immortalwrt"
    pages = _read_source(branch, _github_pages, f"repos/{upstream}/compare/{comparison}?per_page=100")
    if pages is None:
        return False
    print(f"\n### [ImmortalWrt {branch}](https://github.com/{upstream}/compare/{comparison}) 安全相关提交\n")
    print("按提交说明和包名筛选。分支合入时间与软件源发布时间可能不同。\n")
    fixes: dict[str, list[str]] = {}
    for page in pages:
        for commit in page["commits"]:
            message = commit["commit"]["message"]
            subject = message.splitlines()[0].removeprefix("toolchain: ")
            source = subject.partition(":")[0]
            if source in sources and re.search(r"CVE|GHSA|security|vulnerab|overflow|out.of.bounds|use.after.free|NULL pointer", message, re.I):
                fixes.setdefault(source, []).append(commit["sha"])
    with ThreadPoolExecutor(max_workers=4) as pool:
        versions = list(pool.map(lambda s: _read_source(f"{s} 提交详情", _patch_version, s, fixes[s][-1]), fixes))
    print("\n| 软件包 | 锁定版本 | 软件源版本 | 最近相关提交中的版本 | 相关提交（新到旧） |\n|---|---|---|---|---|")
    for (source, commits), patched in zip(fixes.items(), versions):
        name = sources[source]
        links = " ".join(f"[{sha[:7]}](https://github.com/{upstream}/commit/{sha})" for sha in reversed(commits))
        print(f"| `{name}` | `{manifest[name]}` | `{published.get(name, '未查到')}` | `{patched or '待核实'}` | {links} |")
    return True


def _firmware_report(path: Path) -> None:
    lock = _strict_json(path)
    version, target = lock["request"]["version"], lock["request"]["target"]
    revision = lock["version_code"].rsplit("-", 1)[-1]
    if not (re.fullmatch(r"\d+\.\d+\.\d+", version) and re.fullmatch(r"[\w-]+/[\w-]+", target) and re.fullmatch(r"[0-9a-f]{7,40}", revision)):
        raise ValueError("无法识别 ImmortalWrt 发布版本、目标或源码修订号")
    manifest = lock["manifest"]
    if not manifest:
        raise ValueError(f"{path} 的固件软件包清单为空")
    extra = {p["name"] for p in lock["request"].get("extraPackages", [])}
    counts = Counter("第三方包" if k in extra else _firmware_version(k, v)[1] for k, v in manifest.items())
    total = len(manifest)
    print(f"\n## OpenWrt {version} · `{revision}`\n")
    print(f"Grype 扫描输入 **{counts['Grype']}/{total}**（{counts['Grype']/total:.1%}）。")
    print("跳过 " + "、".join(f"{k} {n}" for k, n in counts.items() if k != "Grype"))
    _firmware_changes(path, manifest, extra)
    packages = _read_source("APK 索引", _firmware_indexes, version, target)
    published, sources, candidates = _firmware_sources(manifest, packages or [])
    indexed = published.keys()
    print(f"APK 索引匹配 {len(indexed)}/{total} 个锁定包", file=sys.stderr)
    missing = manifest.keys() - indexed - extra
    if missing:
        print("\n**报告不完整**，未匹配到发布索引的锁定包：" + "、".join(sorted(missing)))
    print(f"\n已读取的 ImmortalWrt 软件源索引收录 **{len(indexed)}/{total}** 个锁定包。\n")
    for k in sorted(indexed):
        if published[k] != manifest[k]:
            print(f"- `{k}` 锁定 `{manifest[k]}`，软件源 `{published[k]}`")
    have_advisories = _report_advisories(version, manifest, sources, candidates)
    have_commits = _report_security_commits(version, revision, manifest, published, sources)
    if missing or not have_advisories or not have_commits:
        raise RuntimeError("固件安全检查不完整，请查看缺失的软件包或数据源")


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


def _openwrt_alert_ids(doc: dict) -> set[str]:
    return {
        str(v.get("id") or "")
        for m in doc.get("matches", [])
        if (v := m.get("vulnerability", {})).get("severity") == "Critical" or v.get("knownExploited")
    } - {""}


def _filter_openwrt_sarif(sarif_path: Path, json_path: Path) -> None:
    alert_ids = _openwrt_alert_ids(_strict_json(json_path))
    doc = _strict_json(sarif_path)
    for run in doc.get("runs", []):
        driver = run.get("tool", {}).get("driver")
        rules = {r["id"]: r for r in driver.get("rules", []) if "id" in r} if isinstance(driver, dict) else {}
        results = []
        for result in run.get("results", []):
            rule_id = str(result.get("ruleId") or "")
            desc = str(rules.get(rule_id, {}).get("shortDescription", {}).get("text", ""))
            if desc.split(" ", 1)[0] in alert_ids or any(rule_id == vid or rule_id.startswith(f"{vid}-") for vid in alert_ids):
                results.append(result)
        kept_rule_ids = {result.get("ruleId") for result in results}
        run["results"] = results
        if isinstance(driver, dict):
            driver["rules"] = [r for r in driver.get("rules", []) if r.get("id") in kept_rule_ids]
    _wjson(sarif_path, doc)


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
        _filter_openwrt_sarif(out / "grype-openwrt.sarif", out / "grype-openwrt.json")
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
