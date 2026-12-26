#!/usr/bin/env python3
"""仅向内网 niks3 推送目标闭包中无上游签名的本机编译产物，不创建 pin。"""

import argparse
import json
import os
import subprocess
import sys
from urllib.error import URLError
from urllib.request import urlopen

import nix_plan

DEFAULT_SERVER_URL = "https://niks3.int.ooooo.space"


def check_health(server_url: str) -> None:
    try:
        with urlopen(f"{server_url.rstrip('/')}/health", timeout=2) as resp:
            if resp.status >= 400:
                raise RuntimeError(f"niks3 健康检查返回 {resp.status}")
    except (OSError, URLError) as err:
        raise RuntimeError(f"niks3 不可达（不在内网？）：{err}") from err


def resolve_target(target: str) -> str:
    if target.startswith("/nix/store/") or os.path.exists(target):
        resolved = os.path.realpath(target)
        if not resolved.startswith("/nix/store/"):
            raise RuntimeError(f"目标不是有效的 Nix Store 路径：{target}")
        if not os.path.exists(resolved):
            raise RuntimeError(f"路径不存在：{resolved}")
        return resolved

    res = subprocess.run(
        ["nix", "eval", "--raw", f"{target}.outPath"],
        capture_output=True,
        text=True,
    )
    if res.returncode != 0:
        raise RuntimeError(res.stderr.strip() or f"无法求值目标：{target}")
    resolved = res.stdout.strip()
    if not os.path.exists(resolved):
        raise RuntimeError(f"目标尚未构建，请先构建后再推送：{resolved}")
    return resolved


def find_compiled_outputs(target_path: str) -> list[tuple[str, int]]:
    res = subprocess.run(
        ["nix", "path-info", "-r", "--json", "--json-format", "2", target_path],
        capture_output=True,
        text=True,
    )
    if res.returncode != 0:
        raise RuntimeError(res.stderr.strip() or f"nix path-info 失败：{target_path}")
    raw = json.loads(res.stdout)
    info = raw.get("info", raw)

    drv_to_outs: dict[str, list[tuple[str, int]]] = {}
    for out_key, entry in info.items():
        if entry.get("signatures"):
            continue
        deriver = entry.get("deriver")
        if not deriver:
            continue
        full_out = nix_plan.to_store_path(out_key)
        full_drv = nix_plan.to_store_path(deriver)
        drv_to_outs.setdefault(full_drv, []).append((full_out, int(entry.get("narSize") or 0)))

    if not drv_to_outs:
        return []

    drvs = nix_plan.load_derivations(list(drv_to_outs))
    classified = nix_plan.classify_built(drvs)
    outputs: dict[str, int] = {}
    for drv_path in classified.compile_drvs:
        for out_path, size in drv_to_outs.get(drv_path, ()):
            outputs[out_path] = size
    return sorted(outputs.items())


def main() -> None:
    parser = argparse.ArgumentParser(
        prog="just cache-push",
        description="从目标闭包中筛选无上游签名的本机编译产物上传至 niks3，不创建 pin。",
    )
    parser.add_argument(
        "target",
        nargs="?",
        default="/run/current-system",
        help="要扫描的 Store 路径或 flake installable（默认 /run/current-system）",
    )
    args = parser.parse_args()

    server_url = os.environ.get("NIKS3_SERVER_URL", DEFAULT_SERVER_URL)
    check_health(server_url)
    target_path = resolve_target(args.target)
    outputs = find_compiled_outputs(target_path)
    if not outputs:
        print("cache-push: 无本机编译产物需要上传")
        return

    total_mib = sum(size for _, size in outputs) / (1024 * 1024)
    print(f"cache-push: 上传 {len(outputs)} 个本机编译产物（未压缩 {total_mib:.1f} MiB，不创建 pin）")
    for path, size in outputs:
        print(f"  {nix_plan.strip_store_name(path)} ({size / (1024 * 1024):.1f} MiB)")

    res = subprocess.run(["niks3", "push", "--server-url", server_url, *(p for p, _ in outputs)])
    if res.returncode != 0:
        raise RuntimeError(f"niks3 push 退出码 {res.returncode}")


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as err:
        sys.exit(f"cache-push: {err}")
