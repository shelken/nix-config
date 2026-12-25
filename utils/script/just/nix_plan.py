import json
import os
import re
import subprocess

TOOLCHAIN_OUT_RE = re.compile(
    r"^(rustc|cargo|llvm|clang|gcc|go|ghc|swift|swiftc|swiftpm|swift-build|zig|cmake|meson|ninja|openjdk|jdk|nodejs|dotnet-sdk|dotnet-runtime)(-wrapper|-wrapped|-auditable)?-[0-9]"
)
NON_COMPILER_SUFFIX_RE = re.compile(r"-(lib|libgcc|doc|man|info|data)$")
CC_STDENV_RE = re.compile(r"^stdenv-(linux|darwin)(?!-no-cc)")
COMPILER_INPUT_RE = re.compile(
    r"^(rustc|cargo|go|ghc|swift|swiftc|swiftpm|zig|gcc|clang|nodejs|openjdk|jdk|gradle|maven|cmake|meson|ninja|dotnet-sdk)(-wrapper|-wrapped)?-[0-9]"
)
TOOLCHAIN_DRV_RE = re.compile(
    r"^(rustc|cargo|llvm|clang|gcc|go|ghc|swift|swiftc|swiftpm|swift-build|zig|cmake|meson|ninja|openjdk|jdk|gradle|maven|nodejs|dotnet-sdk|dotnet-runtime|stdenv-(linux|darwin)(?!-no-cc))"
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
BUILD_TOOL_ATTRS = (
    "nativeBuildInputs",
    "depsBuildBuild",
    "depsBuildTarget",
    "propagatedNativeBuildInputs",
)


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


def classify_built(drvs: dict[str, dict]) -> tuple[list[tuple[str, str]], dict[str, dict], int, int]:
    builds: list[tuple[str, str]] = []
    compile_drvs: dict[str, dict] = {}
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
            builds.append((detect_lang(tools), strip_store_name(path)))
            compile_drvs[path] = drv
        else:
            n_gen += 1
    return sorted(builds, key=lambda x: (x[0], x[1])), compile_drvs, n_fetch, n_gen
