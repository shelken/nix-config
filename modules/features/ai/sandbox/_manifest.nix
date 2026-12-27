{
  config,
  lib,
  mylib,
}:
let
  devTools = config.shelken.dev.tools;
  devMiseTools = config.shelken.dev.miseTools;
  sandboxCfg = config.shelken.dev.sandbox;
  devWritableRoots = sandboxCfg.writableRoots;

  devHostCommands = sandboxCfg.hostCommands;

  statePaths = {
    msbHome = "${config.home.homeDirectory}/Data/sandboxes/msb";
    cacheDir = "${config.home.homeDirectory}/.cache/microsandbox";
    publishDir = "${config.home.homeDirectory}/.config/sandbox";
  };

  miseLayer = import ./_mise-layer.nix { homeDir = config.home.homeDirectory; };

  guestPaths = rec {
    configMount = "/run/sandbox-config";
    configDir = "${configMount}/current";
    contextsDir = "/run/sandbox/contexts";
    dataDir = "/data";
  };

  sandboxOverrides = lib.mergeAttrsList (
    [ sandboxCfg.fileOverrides ]
    ++ builtins.map (tool: tool.sandboxFiles) (builtins.attrValues devTools)
  );
  allFileSets = [
    (sandboxCfg.files // sandboxCfg.fileOverrides)
  ]
  ++ builtins.map (tool: tool.files // tool.sandboxFiles) (builtins.attrValues devTools);
  declaredEntries = lib.concatMap (
    fileSet:
    lib.mapAttrsToList (target: file: {
      inherit target;
      path = mylib.storePathOf (
        sandboxOverrides.${target} or (if builtins.isAttrs file && file ? source then file.source else file)
      );
    }) fileSet
  ) allFileSets;

  under = root: p: p == root || lib.hasPrefix "${root}/" p;
  targets = map (e: e.target) declaredEntries;
  duplicateTargets =
    let
      grouped = builtins.groupBy (x: x) targets;
    in
    builtins.filter (k: builtins.length grouped.${k} > 1) (builtins.attrNames grouped);

  assertions = [
    {
      assertion = lib.all (
        r:
        r != ""
        && !(lib.hasPrefix "/" r)
        && !(lib.hasSuffix "/" r)
        && !(lib.hasPrefix ".config/" r)
        && !(builtins.elem ".." (lib.splitString "/" r))
      ) devWritableRoots;
      message = "shelken.dev.sandbox.writableRoots: 每项必须是 $HOME 下的相对路径，不能为空、以 / 结尾、含 .. 或落在 .config/ 下：${builtins.toJSON devWritableRoots}";
    }
    {
      assertion = lib.all (a: lib.all (b: a == b || !(under a b)) devWritableRoots) devWritableRoots;
      message = "shelken.dev.sandbox.writableRoots: 根之间不能嵌套：${builtins.toJSON devWritableRoots}";
    }
    {
      assertion = duplicateTargets == [ ];
      message = "沙箱声明文件（shelken.dev.tools.*.files / shelken.dev.sandbox.files）存在重复目标路径：${builtins.toJSON duplicateTargets}";
    }
    {
      assertion = lib.all (
        t: lib.hasPrefix ".config/" t || lib.any (r: under r t) devWritableRoots
      ) targets;
      message = "沙箱声明文件的目标必须落在某个 writableRoots 下或位于 .config/ 下，否则沙箱无处挂载：${
        builtins.toJSON (
          builtins.filter (
            t: !(lib.hasPrefix ".config/" t || lib.any (r: under r t) devWritableRoots)
          ) targets
        )
      }";
    }
  ];
in
{
  inherit
    assertions
    statePaths
    miseLayer
    guestPaths
    declaredEntries
    ;

  gitUser = config.programs.git.settings.user;

  miseUrlReplacementsFile = config.shelken.nix.icache.miseConfigFile;
  npmConfigFile = config.shelken.nix.icache.npmConfigFile;

  tools = devTools;
  miseTools = devMiseTools;
  writableRoots = devWritableRoots;
  hostCommands = devHostCommands;
}
