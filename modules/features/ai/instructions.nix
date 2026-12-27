{ config, ... }:
{
  flake.modules.darwin.core.imports = [ config.flake.modules.darwin.instructions-options ];
  flake.modules.nixos.core.imports = [ config.flake.modules.nixos.instructions-options ];
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.ai ];

  flake.modules.homeManager.instructions-options =
    { lib, ... }:
    {
      options.shelken.dev.ai.instructionTargets = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "全局 AGENTS.md 部署目标路径（相对 ~/），落在 sandbox writableRoots 下的条目自动同步进沙箱";
      };
    };

  flake.modules.homeManager.ai =
    {
      config,
      lib,
      mylib,
      pkgs,
      ...
    }:
    let
      cfg = config.shelken.dev.ai;
      roots = config.shelken.dev.sandbox.writableRoots;
      inSandbox = path: lib.any (root: path == root || lib.hasPrefix "${root}/" path) roots;
      partitioned = lib.partition inSandbox (lib.unique cfg.instructionTargets);

      hostFile = mylib.mkConfigFile config ./_agents.md;
      sandboxFile = pkgs.writeText "AGENTS.sandbox.md" (
        builtins.readFile ./_agents.md + "\n" + cfg.sandboxInstructions
      );
    in
    {
      options.shelken.dev.ai.sandboxInstructions = lib.mkOption {
        type = lib.types.lines;
        default = "";
        description = ''
          追加在沙箱内 AGENTS.md 末尾的说明，宿主上的 AGENTS.md 不受影响。
          多个模块写入时按行合并；为空时沙箱沿用宿主同一份文件。
        '';
      };

      config = {
        shelken.dev.ai.instructionTargets = [
          ".workbuddy/SOUL.md"
          ".dsh/AGENTS.md"
        ];

        home.file = lib.genAttrs partitioned.wrong (_: hostFile);

        shelken.dev.tools.agent-common = {
          package = null;
          files = lib.genAttrs partitioned.right (_: hostFile);
          sandboxFiles = lib.mkIf (cfg.sandboxInstructions != "") (
            lib.genAttrs partitioned.right (_: sandboxFile)
          );
        };
      };
    };
}
