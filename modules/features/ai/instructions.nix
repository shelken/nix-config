{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.ai ];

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
      hostFile = mylib.mkConfigFile config ./_agents.md;
      sandboxFile =
        if cfg.sandboxInstructions == "" then
          null
        else
          pkgs.writeText "AGENTS.sandbox.md" (
            builtins.readFile ./_agents.md + "\n" + cfg.sandboxInstructions
          );
    in
    {
      options.shelken.dev.ai = {
        sandboxInstructions = lib.mkOption {
          type = lib.types.lines;
          default = "";
          description = ''
            追加在沙箱内 AGENTS.md 末尾的说明，宿主上的 AGENTS.md 不受影响。
            多个模块写入时按行合并；为空时 instructions.sandbox 为 null，沙箱沿用宿主同一份文件。
          '';
        };

        instructions = {
          host = lib.mkOption {
            type = lib.types.attrs;
            readOnly = true;
            description = "宿主侧全局 AGENTS.md 文件条目（兼容 liveEdit），供各工具模块挂载";
          };

          sandbox = lib.mkOption {
            type = lib.types.nullOr lib.types.package;
            readOnly = true;
            description = "沙箱侧 AGENTS.md 派生（附加 sandboxInstructions，为空时为 null）";
          };
        };
      };

      config = {
        shelken.dev.ai.instructions = {
          host = hostFile;
          sandbox = sandboxFile;
        };

        home.file = lib.genAttrs [
          ".workbuddy/SOUL.md"
          ".dsh/AGENTS.md"
        ] (_: hostFile);
      };
    };
}
