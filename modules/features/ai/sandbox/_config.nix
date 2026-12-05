{
  pkgs,
  lib,
  manifest,
  guest,
}:
let
  publishDir = manifest.statePaths.publishDir;
  devMiseTools = manifest.miseTools;
  devWritableRoots = manifest.writableRoots;

  miseToml = (pkgs.formats.toml { }).generate "sandbox-mise.toml" {
    tools = devMiseTools;
  };

  configEntries = manifest.declaredEntries;

  configManifest = pkgs.writeText "sandbox-config-manifest" (
    lib.concatStringsSep "\n" (map (e: "${e.target}\t${toString e.path}") configEntries) + "\n"
  );

  declaredPaths = pkgs.writeText "declared-paths" (
    lib.concatStringsSep "\n" (map (e: e.target) configEntries) + "\n"
  );

  writableRootsFile = pkgs.writeText "writable-roots" (
    lib.concatMapStrings (r: "${r}\n") (lib.unique (lib.sort lib.lessThan devWritableRoots))
  );

  publishScript =
    let
      inherit (guest) guestEnvSh;
    in
    pkgs.writeScript "publish-sandbox-config" ''
      #!${pkgs.python3}/bin/python3 -I
      import os
      import shutil
      import stat
      import sys
      import time


      def ensure_writable(path):
          st = os.lstat(path)
          if not stat.S_ISLNK(st.st_mode) and not (st.st_mode & stat.S_IWUSR):
              os.chmod(path, st.st_mode | stat.S_IWUSR)


      def copy_deref_writable(src, dst, umask):
          real = os.path.realpath(src)
          if os.path.isdir(real):
              os.makedirs(dst, exist_ok=True)
              with os.scandir(real) as it:
                  for entry in it:
                      copy_deref_writable(entry.path, os.path.join(dst, entry.name), umask)
              os.chmod(dst, (os.stat(real).st_mode & 0o777 & ~umask) | stat.S_IWUSR)
          else:
              shutil.copy2(real, dst)
              ensure_writable(dst)


      def replace_symlink(target, link_path):
          if os.path.lexists(link_path):
              os.unlink(link_path)
          os.symlink(target, link_path)


      def main():
          umask = os.umask(0)
          os.umask(umask)
          cfg_root = sys.argv[1] if len(sys.argv) > 1 else ${builtins.toJSON publishDir}
          os.makedirs(cfg_root, exist_ok=True)
          version = f"v{time.strftime('%Y%m%d%H%M%S')}-{os.getpid()}"
          dst = os.path.join(cfg_root, version)
          tmp = f"{dst}.tmp"
          if os.path.lexists(tmp):
              shutil.rmtree(tmp)
          os.makedirs(tmp, exist_ok=True)

          with open(${builtins.toJSON "${configManifest}"}, encoding="utf-8") as f:
              for raw in f:
                  line = raw.rstrip("\n")
                  if not line:
                      continue
                  target, src = line.split("\t", 1)
                  if not target:
                      continue
                  out_path = os.path.join(tmp, target)
                  os.makedirs(os.path.dirname(out_path), exist_ok=True)
                  real = os.path.realpath(src)
                  if real.startswith("/nix/store/"):
                      replace_symlink(real, out_path)
                  else:
                      if os.path.lexists(out_path):
                          if os.path.isdir(out_path) and not os.path.islink(out_path):
                              shutil.rmtree(out_path)
                          else:
                              os.unlink(out_path)
                      copy_deref_writable(src, out_path, umask)

          os.makedirs(os.path.join(tmp, "bin"), exist_ok=True)
          replace_symlink(${builtins.toJSON "${guest.miseBin}"}, os.path.join(tmp, "bin", "mise"))
          replace_symlink(${builtins.toJSON "${miseToml}"}, os.path.join(tmp, "mise.toml"))
          replace_symlink(${builtins.toJSON "${guestEnvSh}"}, os.path.join(tmp, "guest-env.sh"))
          replace_symlink(${builtins.toJSON "${declaredPaths}"}, os.path.join(tmp, "declared-paths"))
          replace_symlink(${builtins.toJSON "${writableRootsFile}"}, os.path.join(tmp, "writable-roots"))

          os.rename(tmp, dst)
          cur = os.path.join(cfg_root, "current")
          cur_new = os.path.join(cfg_root, "current.new")
          replace_symlink(version, cur_new)
          os.replace(cur_new, cur)

          active = os.readlink(cur)
          cutoff = time.time() - 7 * 24 * 60 * 60
          with os.scandir(cfg_root) as it:
              for entry in it:
                  if not entry.name.startswith("v") or entry.name in (version, active):
                      continue
                  try:
                      if entry.stat(follow_symlinks=False).st_mtime < cutoff:
                          shutil.rmtree(entry.path)
                  except OSError:
                      pass


      if __name__ == "__main__":
          main()
    '';
in
{
  inherit publishScript;
}
