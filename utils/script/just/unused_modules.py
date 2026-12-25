#!/usr/bin/env python3
import json
import subprocess
import sys

GRAPH_FILES = """cs: builtins.mapAttrs (_: c:
  let
    flat = n: [ n.file ] ++ builtins.concatMap flat (n.imports or [ ]);
    files = g: builtins.concatMap flat g;
    users = c.options.home-manager.users.valueMeta.attrs or { };
  in
  files c.graph
  ++ builtins.concatMap (u: files u.configuration.graph) (builtins.attrValues users)) cs"""


def run(*args):
    return subprocess.check_output(args, text=True)


def main():
    root = json.loads(run("nix", "flake", "prefetch", "--json", "."))["storePath"] + "/"

    loaded = set()
    for kind in ("darwinConfigurations", "nixosConfigurations"):
        hosts = json.loads(run("nix", "eval", "--quiet", "--json", f".#{kind}", "--apply", GRAPH_FILES))
        for files in hosts.values():
            loaded.update(f[len(root):].split(",")[0] for f in files if f.startswith(root))

    tracked = run("git", "ls-files", "modules/features", "modules/profiles").split()
    candidates = {f for f in tracked if f.endswith(".nix") and "/_" not in f}

    unused = sorted(candidates - loaded)
    print("\n".join(unused))
    print(f"{len(unused)} / {len(candidates)} 个文件未被任何主机引用", file=sys.stderr)


if __name__ == "__main__":
    main()
