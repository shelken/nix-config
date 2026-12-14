from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from pathlib import Path

COMPOSE_IMAGE_RE = re.compile(
    r'^\s*image:\s*["\']?(?P<ref>[^"\'\s@]+:[^"\'\s@]+@sha256:[a-f0-9]{64})["\']?\s*$'
)
NIX_IMAGE_RE = re.compile(
    r'image\s*=\s*"(?P<ref>[^"@]+:[^"@]+@sha256:[a-f0-9]{64})"'
)
RENOVATE_ANNOTATION_RE = re.compile(
    r'# renovate:\s*datasource=(?P<datasource>[a-z-]+)\s+depName=(?P<dep>\S+)[ \t]*\n'
    r'[^\n=]+=[ \t]*"(?P<version>\d+\.\d+(?:\.\d+)?)"'
)
GITHUB_RELEASE_URL_RE = re.compile(
    r'https://github\.com/(?P<dep>[^/\s"${]+/[^/\s"${]+)/releases/download/(?P<version>[^/\s"${]+)/'
)
NPM_SPEC_RE = re.compile(r"^npm:(?P<name>@?[^@\s]+)@(?P<version>[^@\s]+)$")
HERDR_LOCK_RE = re.compile(r"^(?P<repo>[^/\s#]+/[^@\s#]+)@(?P<commit>[a-f0-9]{40})$")
OPENWRT_NOISE_PREFIXES = ("kmod-", "luci-i18n-", "default-settings")


@dataclass(frozen=True)
class ContainerImage:
    reference: str
    digest: str
    hosts: tuple[str, ...]
    sources: tuple[str, ...]


@dataclass
class _ContainerAcc:
    reference: str
    hosts: set[str] = field(default_factory=set)
    sources: set[str] = field(default_factory=set)


@dataclass(frozen=True)
class OpenWrtPackage:
    name: str
    raw_version: str


@dataclass(frozen=True)
class ToolComponent:
    ecosystem: str
    name: str
    version: str
    source: str


@dataclass(frozen=True)
class SkippedItem:
    source: str
    name: str
    spec: str
    reason: str


@dataclass
class NixScanResult:
    npm_deps: dict[str, str] = field(default_factory=dict)
    npm_sources: dict[str, str] = field(default_factory=dict)
    github_tools: list[ToolComponent] = field(default_factory=list)


@dataclass
class NpmBuckets:
    pi: dict[str, str] = field(default_factory=dict)
    omp: dict[str, str] = field(default_factory=dict)
    nix_npm: dict[str, str] = field(default_factory=dict)
    nix_npm_sources: dict[str, str] = field(default_factory=dict)
    skipped: list[SkippedItem] = field(default_factory=list)


def _host_from_path(rel_path: str) -> str:
    parts = Path(rel_path).parts
    if len(parts) >= 3 and parts[0] == "hosts" and parts[1] == "vps":
        return parts[2]
    if len(parts) >= 2 and parts[0] == "hosts":
        return parts[1]
    return "unknown"


def _normalize_npm_version(version: str) -> str:
    if re.fullmatch(r"\d+\.\d+", version):
        return f"~{version}.0"
    return version


def collect_containers(repo: Path) -> list[ContainerImage]:
    by_digest: dict[str, _ContainerAcc] = {}

    def record(ref: str, rel_path: str) -> None:
        digest = ref.split("@", 1)[1]
        acc = by_digest.get(digest)
        if acc is None:
            acc = _ContainerAcc(reference=ref)
            by_digest[digest] = acc
        acc.hosts.add(_host_from_path(rel_path))
        acc.sources.add(rel_path)

    hosts_dir = repo / "hosts"
    if not hosts_dir.exists():
        return []

    for path in sorted(hosts_dir.rglob("*")):
        if not path.is_file() or "apps" not in path.parts:
            continue
        rel = path.relative_to(repo).as_posix()
        text = path.read_text(encoding="utf-8")
        if path.suffix in (".yaml", ".yml"):
            for line in text.splitlines():
                match = COMPOSE_IMAGE_RE.match(line)
                if match:
                    record(match.group("ref"), rel)
        elif path.suffix == ".nix":
            for match in NIX_IMAGE_RE.finditer(text):
                record(match.group("ref"), rel)

    return [
        ContainerImage(
            reference=acc.reference,
            digest=digest,
            hosts=tuple(sorted(acc.hosts)),
            sources=tuple(sorted(acc.sources)),
        )
        for digest, acc in sorted(by_digest.items(), key=lambda pair: pair[1].reference)
    ]


def collect_openwrt_packages(repo: Path) -> list[OpenWrtPackage]:
    lock_path = repo / "hosts/router-mine/firmware.lock.json"
    if not lock_path.exists():
        return []
    data = json.loads(lock_path.read_text(encoding="utf-8"))
    manifest = data.get("manifest", {})
    return [
        OpenWrtPackage(name=name, raw_version=str(version))
        for name, version in sorted(manifest.items())
        if not name.startswith(OPENWRT_NOISE_PREFIXES)
    ]


def collect_nix_annotations(repo: Path) -> NixScanResult:
    result = NixScanResult()
    seen_tools: dict[tuple[str, str], ToolComponent] = {}

    for nix_path in sorted(repo.rglob("*.nix")):
        rel = nix_path.relative_to(repo).as_posix()
        text = nix_path.read_text(encoding="utf-8")
        for match in RENOVATE_ANNOTATION_RE.finditer(text):
            ds = match.group("datasource")
            dep = match.group("dep")
            ver = match.group("version")
            if ds == "npm":
                result.npm_deps[dep] = _normalize_npm_version(ver)
                result.npm_sources[dep] = rel
            elif ds == "github-releases":
                seen_tools.setdefault(
                    (dep, ver),
                    ToolComponent(ecosystem="github", name=dep, version=ver, source=rel),
                )
        for match in GITHUB_RELEASE_URL_RE.finditer(text):
            dep = match.group("dep")
            ver = match.group("version").lstrip("v")
            seen_tools.setdefault(
                (dep, ver),
                ToolComponent(ecosystem="github", name=dep, version=ver, source=rel),
            )

    result.github_tools = [seen_tools[key] for key in sorted(seen_tools)]
    return result


def collect_npm_buckets(
    repo: Path,
    nix_scan: NixScanResult | None = None,
) -> NpmBuckets:
    scan = nix_scan if nix_scan is not None else collect_nix_annotations(repo)
    buckets = NpmBuckets(
        nix_npm=dict(scan.npm_deps),
        nix_npm_sources=dict(scan.npm_sources),
    )

    pi_path = repo / "modules/features/ai/pi/settings.json"
    if pi_path.exists():
        pi_data = json.loads(pi_path.read_text(encoding="utf-8"))
        for entry in pi_data.get("packages", []):
            raw = entry.get("source", "") if isinstance(entry, dict) else str(entry)
            if not raw or raw.startswith("-"):
                continue
            match = NPM_SPEC_RE.match(raw)
            if match:
                buckets.pi[match.group("name")] = match.group("version")
            else:
                buckets.skipped.append(
                    SkippedItem(
                        source="modules/features/ai/pi/settings.json",
                        name=raw,
                        spec=raw,
                        reason="unsupported pi package spec",
                    )
                )

    omp_path = repo / "modules/features/ai/omp/plugins/package.json"
    if omp_path.exists():
        omp_data = json.loads(omp_path.read_text(encoding="utf-8"))
        for pkg_name, spec in sorted(omp_data.get("dependencies", {}).items()):
            spec_str = str(spec)
            if spec_str.startswith("git+ssh://"):
                buckets.skipped.append(
                    SkippedItem(
                        source="modules/features/ai/omp/plugins/package.json",
                        name=pkg_name,
                        spec=spec_str,
                        reason="git+ssh dependency requires SSH key in CI",
                    )
                )
                continue
            match = NPM_SPEC_RE.match(spec_str)
            if match:
                buckets.omp[match.group("name")] = match.group("version")
            else:
                buckets.omp[pkg_name] = spec_str

    return buckets


def collect_github_tools(
    repo: Path,
    nix_scan: NixScanResult | None = None,
) -> list[ToolComponent]:
    scan = nix_scan if nix_scan is not None else collect_nix_annotations(repo)
    seen: dict[tuple[str, str], ToolComponent] = {
        (t.name, t.version): t for t in scan.github_tools
    }

    herdr_lock = repo / "modules/features/dev/herdr/plugins.lock"
    if herdr_lock.exists():
        rel = herdr_lock.relative_to(repo).as_posix()
        for line in herdr_lock.read_text(encoding="utf-8").splitlines():
            match = HERDR_LOCK_RE.match(line.strip())
            if match:
                dep = match.group("repo")
                commit = match.group("commit")
                seen.setdefault(
                    (dep, commit),
                    ToolComponent(
                        ecosystem="github", name=dep, version=commit, source=rel
                    ),
                )

    return [seen[key] for key in sorted(seen)]
