{
  config,
  ...
}:

{
  flake.modules.darwin.core.imports = [ config.flake.modules.darwin.tools ];
  flake.modules.nixos.core.imports = [ config.flake.modules.nixos.tools ];

  flake.modules.homeManager.tools =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.shelken.dev.tools;
      sandboxCfg = config.shelken.dev.sandbox;
      resolve = p: if lib.isFunction p then p pkgs else pkgs.${p};
      nixPackages = builtins.map (tool: resolve tool.package) (
        builtins.filter (tool: tool.package != null) (builtins.attrValues cfg)
      );
    in
    {
      options.shelken.dev.tools = lib.mkOption {
        description = "共享工具登记表：宿主与 Agent 沙箱共享的工具清单";
        default = { };
        type = lib.types.attrsOf (
          lib.types.submodule (
            { name, config, ... }:
            {
              options = {
                package = lib.mkOption {
                  type = lib.types.nullOr (lib.types.either lib.types.str (lib.types.functionTo lib.types.package));
                  default = if config.mise != null then null else name;
                  description = ''
                    nixpkgs 属性名，默认取登记名；与 mise 互斥。
                    也可以是 `pkgs -> 包` 的函数：宿主传 pkgs、沙箱传 linuxPkgs，用于仓库自建的包。
                  '';
                };

                mise = lib.mkOption {
                  type = lib.types.nullOr lib.types.anything;
                  default = null;
                  description = "mise 工具规格（版本字符串或规格属性集），与 package 互斥";
                };

                files = lib.mkOption {
                  type = lib.types.attrsOf lib.types.anything;
                  default = { };
                  description = "随工具进入沙箱的配置文件，宿主侧照常作为 home.file";
                };

                env = lib.mkOption {
                  type = lib.types.attrsOf lib.types.str;
                  default = { };
                  description = ''
                    宿主与沙箱都要的环境变量：宿主在每次交互式 zsh 启动时 export，沙箱写进 guest-env.sh。
                    沙箱不继承宿主 shell 的环境，工具或插件读的变量只写在宿主就进不了沙箱。
                    两端都按 shell 双引号展开，值写纯字符串即可；只沙箱要的变量用 sandboxEnv。
                  '';
                };

                sandboxFiles = lib.mkOption {
                  type = lib.types.attrsOf lib.types.anything;
                  default = { };
                  description = ''
                    同一份文件在沙箱里的替代内容，按目标路径覆盖 files 的同名条目。
                    宿主侧完全不受影响；未列出的路径沿用 files。这是宿主与沙箱内容
                    唯一的差异入口，生成器不解释具体语义。
                  '';
                };

                sandboxEnv = lib.mkOption {
                  type = lib.types.attrsOf lib.types.str;
                  default = { };
                  description = ''
                    沙箱内（guest-env.sh）为这个工具额外导出的环境变量。值按 shell 双引号展开，
                    可引用 SB_CONFIG_DIR、SB_MISE_LAYER、XDG_*_HOME 等 guest-env.sh 里先导出的变量。
                  '';
                };

                sandboxDirs = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                  description = "沙箱内必须预先存在的目录，写法同 sandboxEnv 的值；guest-env.sh 加载时创建";
                };

                sandboxCommand = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                  description = ''
                    沙箱内这个工具的可执行名（Agent harness 才需要）。设置后，启用沙箱的宿主会得到
                    `<可执行名>-sb` 命令，等价于 `sb run <可执行名> "$@"`。
                  '';
                };

                postInstall = lib.mkOption {
                  type = lib.types.nullOr lib.types.lines;
                  default = null;
                  description = "安装后脚本，宿主在激活时运行，沙箱在 sb sync 时运行";
                };
              };
            }
          )
        );
      };

      options.shelken.dev.sandbox = {
        hostCommands = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          description = "宿主控制命令表（命令名 -> 沙箱内执行时的报错原因说明）";
        };

        writableRoots = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = ''
            沙箱里整体可写的配置根（相对 $HOME，如 ".omp/agent"）。
            落在数据盘上、所有上下文共用；其中登记表 files 声明的路径逐项只读挂载在根上。
            launcher 只执行发布出去的这份清单，根的增删只改 Nix。
          '';
        };

        files = lib.mkOption {
          type = lib.types.attrsOf lib.types.anything;
          default = { };
          description = "不归属单个工具、需要宿主与沙箱共用的配置文件；宿主侧照常作为 home.file";
        };

        fileOverrides = lib.mkOption {
          type = lib.types.attrsOf lib.types.anything;
          default = { };
          description = "沙箱内按目标路径替代同名 files 的内容，宿主侧不受影响";
        };

        hostOnlyFiles = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
          description = "落在 writableRoots 下但有意仅留在宿主而不进入沙箱的 home.file 目标路径（路径 -> 原因说明）";
        };
      };

      options.shelken.dev.miseTools = lib.mkOption {
        type = lib.types.attrsOf lib.types.anything;
        readOnly = true;
        description = "由登记表 mise 条目生成的 mise 工具规格（工具名 -> 规格）；宿主 programs.mise 与沙箱只读 mise.toml 都读它，保证两端同版本";
      };

      config = {
        assertions = lib.concatLists (
          lib.mapAttrsToList (name: tool: [
            {
              assertion = !(tool.package != null && tool.mise != null);
              message = "shelken.dev.tools.${name}: 不能同时指定 package 与 mise（字段互斥）";
            }
            {
              assertion = tool.package != null || tool.mise != null;
              message = "shelken.dev.tools.${name}: 必须指定 package 或 mise 之一（不归属单个工具的共享文件请写 shelken.dev.sandbox.files）";
            }
          ]) cfg
        );

        home.packages = nixPackages;

        shelken.dev.miseTools = lib.listToAttrs (
          lib.concatMap (
            name:
            let
              tool = cfg.${name};
            in
            lib.optional (tool.mise != null) {
              name = if builtins.isAttrs tool.mise && tool.mise ? name then tool.mise.name else name;
              value = if builtins.isAttrs tool.mise then builtins.removeAttrs tool.mise [ "name" ] else tool.mise;
            }
          ) (builtins.attrNames cfg)
        );

        programs.mise.globalConfig.tools = config.shelken.dev.miseTools;

        home.activation = lib.listToAttrs (
          lib.concatMap (
            name:
            let
              tool = cfg.${name};
            in
            lib.optional (tool.postInstall != null && tool.postInstall != "") {
              name = "tool-postInstall-${name}";
              value = lib.hm.dag.entryAfter [ "writeBoundary" "sops-nix" ] ''
                # HM 重置 PATH；登记的 Nix 运行时须先于 mise shims，避免命中未配置版本的旧 shim。
                export PATH="${lib.makeBinPath ([ pkgs.git ] ++ nixPackages)}:$HOME/.local/share/mise/shims:$PATH"
                ${tool.postInstall}
              '';
            }
          ) (builtins.attrNames cfg)
        );

        home.file = lib.mkMerge (
          [ (lib.mkIf (sandboxCfg.files != { }) sandboxCfg.files) ]
          ++ builtins.map (tool: lib.mkIf (tool.files != { }) tool.files) (builtins.attrValues cfg)
        );

        # 每次启动交互式 shell 都导出，避免继承 HM 的已加载标记后跳过变量更新。
        programs.zsh.initContent = lib.concatMapStrings (
          tool: lib.concatStrings (lib.mapAttrsToList (name: value: "export ${name}=\"${value}\"\n") tool.env)
        ) (builtins.attrValues cfg);
      };
    };
}
