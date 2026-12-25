#!/usr/bin/env python3
"""构建前摘要：统计待构建派生、待下载路径与工具链引入源。"""

from concurrent.futures import Future, ThreadPoolExecutor
from dataclasses import dataclass
import json
import os
import re
import subprocess
import sys

import deploy_diff as dd

TOOLCHAIN_OUT_RE = re.compile(
    r"^(rustc|cargo|llvm|clang|gcc|go|ghc|swift|swiftc|swiftpm|swift-build|zig|cmake|meson|ninja|openjdk|jdk|nodejs|dotnet-sdk|dotnet-runtime)(-wrapper|-wrapped|-auditable)?-[0-9]"
)
NON_COMPILER_SUFFIX_RE = re.compile(r"-(lib|libgcc|doc|man|info|data)$")
CC_STDENV_RE = re.compile(r"^stdenv-(linux|darwin)(?!-no-cc)")
COMPILER_INPUT_RE = re.compile(
    r"^(rustc|cargo|go|ghc|swift|swiftc|swiftpm|zig|gcc|clang|nodejs|openjdk|jdk|gradle|maven|cmake|meson|ninja|dotnet-sdk)(-wrapper|-wrapped)?-[0-9]"
)
EXTRA_BUILD_TOOL_RE = re.compile(
    r"^(gnumake|autoconf|automake|autoreconf-hook|libtool|pkg-config|scons|bazel)(-wrapper|-wrapped)?-[0-9]"
)
TOOLCHAIN_DRV_RE = re.compile(
    r"^(?:(?:rustc|cargo|llvm|clang|gcc|go|ghc|swift|swiftc|swiftpm|swift-build|zig|cmake|meson|ninja|openjdk|jdk|gradle|maven|nodejs|dotnet-sdk|dotnet-runtime)(?:-wrapper|-wrapped|-auditable)?-[0-9]|stdenv-(?:linux|darwin)(?!-no-cc)$)"
)
LANG_RULES: list[tuple[re.Pattern[str], str]] = [
    (re.compile(r"(^| )(rustc|cargo)-"), "rust"),
    (re.compile(r"(^| )go-[0-9]"), "go"),
    (re.compile(r"(^| )ghc-"), "haskell"),
    (re.compile(r"(^| )(swift|swiftc|swiftpm)-"), "swift"),
    (re.compile(r"(^| )zig-"), "zig"),
    (re.compile(r"(^| )(openjdk|jdk|gradle|maven)"), "java"),
    (re.compile(r"(^| )dotnet-sdk-"), "dotnet"),
    (re.compile(r"(^| )nodejs-"), "node"),
    (re.compile(r"(^| )(gcc|clang)(-wrapper)?-[0-9]"), "c/c++"),
    (re.compile(r"(^| )stdenv-(linux|darwin)(?!-no-cc)"), "c/c++"),
]
BINARY_ARCHIVE_SUFFIXES = (".pkg", ".dmg", ".deb", ".rpm", ".appimage")
BINARY_SOURCE_EXCLUDES = (".src.rpm", ".nosrc.rpm")
SCRIPT_COMPILE_RE = re.compile(
    r"(?:\$\{?(?:CC|CXX|NIX_CC)\}?|(?:^|[\s;&|()\"'/])(?:cc|c\+\+|gcc|clang|g\+\+|clang\+\+|make|gmake|cmake|ninja|cargo|rustc|go\s+build|swiftc|zig)(?:$|[\s;&|()\"']))"
)
SAFE_REPACK_PHASES = frozenset({
    "unpackPhase",
    "patchPhase",
    "installPhase",
    "fixupPhase",
    "installCheckPhase",
    "distPhase",
})
CUSTOM_PHASE_HOOK_ATTRS = (
    "prePhases",
    "preConfigurePhases",
    "preBuildPhases",
    "preInstallPhases",
    "preFixupPhases",
    "preDistPhases",
    "postPhases",
)
REPACK_SCRIPT_ATTRS = (
    "preUnpack",
    "unpackPhase",
    "unpackCmd",
    "setSourceRoot",
    "postUnpack",
    "prePatch",
    "patchPhase",
    "postPatch",
    "preConfigure",
    "postConfigure",
    "preBuild",
    "postBuild",
    "preCheck",
    "checkPhase",
    "postCheck",
    "preInstall",
    "installPhase",
    "postInstall",
    "preFixup",
    "fixupPhase",
    "postFixup",
    "preInstallCheck",
    "installCheckPhase",
    "postInstallCheck",
    "preDist",
    "distPhase",
    "postDist",
)
BUILD_TOOL_ATTRS = (
    "nativeBuildInputs",
    "depsBuildBuild",
    "depsBuildTarget",
    "propagatedNativeBuildInputs",
)
CONTROL_DIR = "/tmp/nix-plan-ssh"


@dataclass(frozen=True)
class BuiltPlan:
    builds: list[tuple[str, str]]
    compile_drvs: dict[str, dict]
    repack_drvs: dict[str, dict]
    n_fetch: int
    n_gen: int


def strip_store_name(path: str) -> str:
    base = path.rsplit("/", 1)[-1]
    base = re.sub(r"^[a-z0-9]{32}-", "", base)
    return re.sub(r"\.drv$", "", base)


def to_store_path(path: str) -> str:
    return path if path.startswith("/nix/store/") else f"/nix/store/{path}"


def parse_dry_run(output: str) -> tuple[list[str], list[str], str]:
    built_drvs: list[str] = []
    fetched: list[str] = []
    fetch_summary = ""
    section = ""
    for line in output.splitlines():
        if line.endswith("will be built:"):
            section = "build"
            continue
        m = re.search(r"will be fetched \(([^)]+)\):", line)
        if m:
            fetch_summary = m.group(1)
            section = "fetch"
            continue
        if line.endswith("will be fetched:"):
            section = "fetch"
            continue
        stripped = line.strip()
        if stripped.startswith("/nix/store/"):
            if section == "build":
                built_drvs.append(stripped)
            elif section == "fetch":
                fetched.append(stripped)
        elif stripped == "":
            section = ""

    return built_drvs, fetched, fetch_summary


def load_derivations(drv_paths: list[str]) -> dict[str, dict]:
    existing = [p for p in dict.fromkeys(drv_paths) if os.path.exists(p)]
    if not existing:
        return {}
    res = subprocess.run(["nix", "derivation", "show", *existing], capture_output=True, text=True)
    if res.returncode != 0:
        return {}
    raw = json.loads(res.stdout)
    drvs = raw.get("derivations", raw)
    return {to_store_path(k): v for k, v in drvs.items()}


def get_input_drvs(drv: dict) -> list[str]:
    inputs = drv.get("inputs", {}).get("drvs")
    if inputs is None:
        inputs = drv.get("inputDrvs", {})
    return [to_store_path(k) for k in inputs.keys()]


def merge_attrs(drv: dict) -> dict:
    attrs = dict(drv.get("env") or {})
    if isinstance(drv.get("structuredAttrs"), dict):
        attrs.update(drv["structuredAttrs"])
    return attrs


def is_build_env(drv: dict, attrs: dict) -> bool:
    if attrs.get("paths") or attrs.get("pkgs"):
        return True
    return any("buildenv" in str(a) for a in (drv.get("args") or []))


def extract_build_tools(drv: dict, attrs: dict) -> list[str]:
    names: list[str] = []
    stdenv = attrs.get("stdenv")
    if isinstance(stdenv, str) and stdenv:
        names.append(strip_store_name(stdenv))
    for key in BUILD_TOOL_ATTRS:
        val = attrs.get(key)
        if isinstance(val, list):
            names.extend(strip_store_name(str(x)) for x in val if x)
        elif isinstance(val, str) and val.strip():
            names.extend(strip_store_name(x) for x in val.split())
    if not attrs.get("buildCommand") and not is_build_env(drv, attrs):
        val = attrs.get("buildInputs")
        if isinstance(val, list):
            names.extend(strip_store_name(str(x)) for x in val if x)
        elif isinstance(val, str) and val.strip():
            names.extend(strip_store_name(x) for x in val.split())
    return names


def detect_lang(tool_names: list[str]) -> str:
    joined = " ".join(tool_names)
    for pattern, lang in LANG_RULES:
        if pattern.search(joined):
            return lang
    return "其他"


def attr_items(value: object) -> list[str]:
    if isinstance(value, list):
        return [str(item) for item in value if str(item).strip()]
    if isinstance(value, str):
        return value.split()
    return []


def is_binary_repack(attrs: dict, tools: list[str]) -> bool:
    if any(COMPILER_INPUT_RE.match(name) or EXTRA_BUILD_TOOL_RE.match(name) for name in tools):
        return False
    if attr_items(attrs.get("buildInputs")) or attr_items(attrs.get("propagatedBuildInputs")):
        return False
    if str(attrs.get("buildCommand") or "").strip():
        return False
    for phase_key in ("configurePhase", "buildPhase"):
        if str(attrs.get(phase_key) or "").strip() not in ("", ":", "true"):
            return False
    if any(attr_items(attrs.get(hook)) for hook in CUSTOM_PHASE_HOOK_ATTRS):
        return False
    phases = attr_items(attrs.get("phases"))
    if phases and not set(phases).issubset(SAFE_REPACK_PHASES):
        return False
    for script_key in REPACK_SCRIPT_ATTRS:
        script = str(attrs.get(script_key) or "")
        if script and SCRIPT_COMPILE_RE.search(script):
            return False
    src_paths = attr_items(attrs.get("srcs")) or attr_items(attrs.get("src"))
    if not src_paths:
        return False
    return all(
        path.lower().endswith(BINARY_ARCHIVE_SUFFIXES)
        and not path.lower().endswith(BINARY_SOURCE_EXCLUDES)
        for path in src_paths
    )


def classify_built(drvs: dict[str, dict]) -> BuiltPlan:
    builds: list[tuple[str, str]] = []
    compile_drvs: dict[str, dict] = {}
    repack_drvs: dict[str, dict] = {}
    n_fetch = 0
    n_gen = 0
    for path, drv in drvs.items():
        attrs = merge_attrs(drv)
        if attrs.get("outputHash"):
            n_fetch += 1
            continue
        if is_build_env(drv, attrs):
            n_gen += 1
            continue

        tools = extract_build_tools(drv, attrs)
        has_compiler = any(
            COMPILER_INPUT_RE.match(name) or CC_STDENV_RE.match(name) for name in tools
        )
        if has_compiler:
            if is_binary_repack(attrs, tools):
                repack_drvs[path] = drv
            else:
                builds.append((detect_lang(tools), strip_store_name(path)))
                compile_drvs[path] = drv
        else:
            n_gen += 1
    return BuiltPlan(
        builds=sorted(builds, key=lambda x: (x[0], x[1])),
        compile_drvs=compile_drvs,
        repack_drvs=repack_drvs,
        n_fetch=n_fetch,
        n_gen=n_gen,
    )


def usage() -> None:
    print(
        "用法: nix_plan.py <主机> [system|home|deploy]\n"
        "      nix_plan.py --installable <flake 安装目标>\n\n"
        "  system  darwin 或 NixOS 系统（默认）\n"
        "  home    该主机的 Home Manager 激活包（just hm 构建的内容）\n"
        "  deploy  deploy-rs 部署 profile（含激活器）",
        file=sys.stderr,
    )


def ssh(host: str, script: str) -> str:
    res = subprocess.run(
        [
            "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "Compression=yes",
            "-o", "ControlMaster=auto", "-o", "ControlPersist=600",
            "-o", f"ControlPath={CONTROL_DIR}/%C", host, script,
        ],
        capture_output=True, text=True,
    )
    if res.returncode:
        raise RuntimeError(res.stderr.strip() or f"ssh 退出码 {res.returncode}")
    return res.stdout


def read_cache(path: str, key: list) -> dict:
    try:
        with open(path) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return {}
    return data if data.get("key") == key else {}


def write_cache(path: str, key: list, value: dict) -> dict:
    with open(path, "w") as f:
        json.dump({"key": key, **value}, f)
    return value


def host_meta(host: str) -> dict:
    res = subprocess.run(
        [
            "nix", "eval", "--impure", "--json", "--expr",
            f'let h = (import ./hosts)."{host}" or null; in '
            'if h == null then null else {'
            '  inherit (h) type;'
            '  deploy = h ? deploy;'
            '  remoteBuild = h.deploy.remoteBuild or false;'
            '  diff = h.deployDiff or true;'
            '}',
        ],
        capture_output=True, text=True,
    )
    if res.returncode != 0:
        return {}
    return json.loads(res.stdout) or {}


def eval_drv(installable: str) -> str:
    res = subprocess.run(["nix", "eval", "--raw", f"{installable}.drvPath"], capture_output=True, text=True)
    if res.returncode:
        sys.stderr.write(res.stderr)
        sys.exit(res.returncode)
    return res.stdout.strip()


def deploy_diff_lines(host: str, host_type: str) -> list[str]:
    probe: Future = Future()
    with ThreadPoolExecutor(1) as pool:
        check_f = pool.submit(dd.check, host, host_type, probe, CONTROL_DIR)
        probe.set_result(dd.probe(host, CONTROL_DIR))
        status, details, _ = check_f.result()
    return details if status == "需部署" else ["改动：无"]


def deploy_plan(
    host: str, installable: str, meta: dict
) -> tuple[list[str], list[str], list[str], str]:
    host_type = meta.get("type", "nixos")
    if not meta.get("remoteBuild"):
        if meta.get("diff", True) and host_type in dd.ATTRS:
            with ThreadPoolExecutor(2) as pool:
                diff_f = pool.submit(deploy_diff_lines, host, host_type)
                dry_f = pool.submit(run_dry_run, installable)
                diff = diff_f.result()
                built_paths, fetched_paths, fetch_summary = dry_f.result()
        else:
            diff = []
            built_paths, fetched_paths, fetch_summary = run_dry_run(installable)
        return diff, built_paths, fetched_paths, fetch_summary

    cur, prof = ssh(
        host, "readlink -f /run/current-system; readlink -f /nix/var/nix/profiles/system"
    ).split()
    drv = eval_drv(installable)
    result_path = f"/tmp/nix-plan-{host}-result.json"
    key = [drv, cur, prof]
    if cached := read_cache(result_path, key):
        return cached["diff"], cached["built"], [], ""
    old_path = f"/tmp/nix-plan-{host}-old.json"
    old = read_cache(old_path, [cur, prof])
    probe: Future = Future()
    with ThreadPoolExecutor(2) as pool:
        old_f = None if old else pool.submit(ssh, host, f"nix-store -qR $(nix-store -q --deriver {prof})")
        check_f = pool.submit(dd.check, host, host_type, probe, CONTROL_DIR)
        probe.set_result(dd.probe(host, CONTROL_DIR))
        if old_f:
            old = write_cache(old_path, [cur, prof], {"paths": old_f.result().split()})
        status, details, _ = check_f.result()
    diff = details if status == "需部署" else ["改动：无"]
    new = set(subprocess.run(["nix-store", "-qR", drv], capture_output=True, text=True).stdout.split())
    built = sorted(p for p in new - set(old["paths"]) if p.endswith(".drv"))
    write_cache(result_path, key, {"diff": diff, "built": built})
    return diff, built, [], ""


def resolve_installable(argv: list[str]) -> tuple[str, str | None, dict]:
    if not argv:
        usage()
        sys.exit(1)
    if argv[0] == "--installable":
        if len(argv) < 2 or not argv[1]:
            usage()
            sys.exit(1)
        return argv[1], None, {}

    host = argv[0]
    kind = argv[1] if len(argv) > 1 else "system"
    meta = host_meta(host)
    if kind == "deploy" or (kind == "system" and meta.get("deploy")):
        return f".#deploy.nodes.{host}.profiles.system.path", host, meta
    if kind == "home":
        return f".#homeConfigurations.{host}.activationPackage", host, {}
    if kind == "system":
        if meta.get("type") == "darwin":
            return f".#darwinConfigurations.{host}.system", host, {}
        return f".#nixosConfigurations.{host}.config.system.build.toplevel", host, {}

    usage()
    sys.exit(1)


def run_dry_run(installable: str) -> tuple[list[str], list[str], str]:
    print(f"求值 {installable} ...", file=sys.stderr)
    res = subprocess.run(["nix", "build", installable, "--dry-run"], capture_output=True, text=True)
    if res.returncode != 0:
        sys.stderr.write(res.stderr)
        sys.exit(res.returncode)

    return parse_dry_run(res.stderr)


def trace_toolchain_causes(
    compile_drvs: dict[str, dict], fetched_toolchains: list[str]
) -> dict[str, list[str]]:
    if not compile_drvs or not fetched_toolchains:
        return {}

    target_outs = set(fetched_toolchains)
    out_to_roots: dict[str, set[str]] = {}
    drv_to_roots: dict[str, set[str]] = {}
    frontier: list[str] = []

    for drv_path, drv in compile_drvs.items():
        root_name = strip_store_name(drv_path)
        for in_drv in get_input_drvs(drv):
            if TOOLCHAIN_DRV_RE.match(strip_store_name(in_drv)):
                if in_drv not in drv_to_roots:
                    drv_to_roots[in_drv] = set()
                    frontier.append(in_drv)
                drv_to_roots[in_drv].add(root_name)

    visited: set[str] = set()
    for _ in range(5):
        batch = [p for p in frontier if p not in visited]
        if not batch:
            break
        visited.update(batch)
        loaded = load_derivations(batch)
        next_frontier: list[str] = []
        for drv_path, drv in loaded.items():
            roots = drv_to_roots.get(drv_path, set())
            for out_info in (drv.get("outputs") or {}).values():
                out_path = out_info.get("path")
                if out_path:
                    full_out = to_store_path(out_path)
                    if full_out in target_outs:
                        out_to_roots.setdefault(full_out, set()).update(roots)
            for in_drv in get_input_drvs(drv):
                if TOOLCHAIN_DRV_RE.match(strip_store_name(in_drv)):
                    if in_drv not in drv_to_roots:
                        drv_to_roots[in_drv] = set()
                    drv_to_roots[in_drv].update(roots)
                    if in_drv not in visited:
                        next_frontier.append(in_drv)
        frontier = next_frontier

    return {k: sorted(v) for k, v in out_to_roots.items()}


def format_causes(roots: list[str]) -> str:
    if not roots:
        return ""
    if len(roots) <= 3:
        return "  <- " + ", ".join(roots)
    return f"  <- {', '.join(roots[:3])} 等 {len(roots)} 个"


def main() -> None:
    installable, host, meta = resolve_installable(sys.argv[1:])
    if meta:
        os.makedirs(CONTROL_DIR, exist_ok=True)
        diff, built_paths, fetched_paths, fetch_summary = deploy_plan(host, installable, meta)
        for line in diff:
            print(line)
    else:
        built_paths, fetched_paths, fetch_summary = run_dry_run(installable)

    if not built_paths and not fetched_paths:
        print("无需编译，无需下载")
        return

    built_drvs = load_derivations(built_paths)
    compile_drvs: dict[str, dict] = {}
    if built_paths:
        classified = classify_built(built_drvs)
        compile_drvs = classified.compile_drvs
        repack_names = sorted(map(strip_store_name, classified.repack_drvs))
        repack_part = f"，重打包 {len(repack_names)}" if repack_names else ""
        print(
            f"将构建 {len(built_paths)} 个派生：编译 {len(classified.builds)}{repack_part}，"
            f"源码下载 {classified.n_fetch}，生成 {classified.n_gen}"
        )
        for lang, name in classified.builds:
            print(f"  编译  {lang:<8s} {name}")
        for name in repack_names:
            print(f"  重打包          {name}")
    else:
        print("将构建 0 个派生")

    if fetched_paths:
        summary = f"（{fetch_summary}）" if fetch_summary else ""
        print(f"将下载 {len(fetched_paths)} 个路径{summary}")
        toolchains = sorted(
            p
            for p in fetched_paths
            if TOOLCHAIN_OUT_RE.match(strip_store_name(p))
            and not NON_COMPILER_SUFFIX_RE.search(strip_store_name(p))
        )
        if toolchains:
            causes = trace_toolchain_causes(compile_drvs, toolchains)
            compile_tc = [p for p in toolchains if causes.get(p)]
            runtime_tc = [p for p in toolchains if not causes.get(p)]
            if compile_tc:
                print("  其中编译工具链（说明有东西要现编）：")
                for p in compile_tc:
                    print(f"    {strip_store_name(p)}{format_causes(causes[p])}")
            if runtime_tc:
                print("  其中运行时工具链（非本地编译触发）：")
                for p in runtime_tc:
                    print(f"    {strip_store_name(p)}")


if __name__ == "__main__":
    main()
