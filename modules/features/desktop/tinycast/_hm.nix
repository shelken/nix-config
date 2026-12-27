{
  config,
  lib,
  pkgs,
  mylib,
  ...
}:
let
  scriptsDir = ./scripts;

  scriptFiles = lib.filterAttrs (name: type: type == "regular" && lib.hasSuffix ".sh" name) (
    builtins.readDir scriptsDir
  );

  scripts = lib.mapAttrs' (
    fileName: _:
    let
      name = lib.removeSuffix ".sh" fileName;
    in
    lib.nameValuePair name (
      pkgs.writeShellScriptBin name (builtins.readFile (scriptsDir + "/${fileName}"))
    )
  ) scriptFiles;

  # 显示器输入源：17/18/15 是 GE278UR 的 DDC inputSelect 源码值，CLI 别名与启动器条目共用这张表
  displayInputs = [
    {
      id = "dp";
      source = "17";
      label = "DP (sakamoto)";
      icon = "display";
    }
    {
      id = "tv";
      source = "18";
      label = "HDMI1 (tv)";
      icon = "tv";
    }
    {
      id = "mio";
      source = "15";
      label = "HDMI2 (mio)";
      icon = "display";
    }
  ];

  displaySwitch = lib.getExe scripts.display-switch;

  displayPackages = map (
    input:
    pkgs.writeShellScriptBin "display-switch-${input.id}" ''
      exec ${displaySwitch} "${input.source}"
    ''
  ) displayInputs;

  displayCommands = map (input: {
    name = "显示器切到 ${input.label}";
    command = "${displaySwitch} ${input.source}";
    iconSymbol = input.icon;
  }) displayInputs;

  customCommands = [
    {
      name = "Helium (Debug)";
      command = ''open -a "Helium" --args "--remote-debugging-port=9333"'';
      iconSymbol = "globe";
      hotkey =
        let
          carbonKeyB = 11;
          carbonOptionMod = 2048;
        in
        {
          keyCode = carbonKeyB;
          modifiers = carbonOptionMod;
        };
    }
    {
      name = "New Kitty Window";
      command = lib.getExe scripts.new-kitty;
      iconSymbol = "terminal";
    }
    {
      name = "写出剪贴板内容";
      command = lib.getExe scripts.pb-type;
      iconSymbol = "keyboard";
    }
    {
      name = "复制前台应用 Bundle ID";
      command = lib.getExe scripts.get-app-bundleid;
      iconSymbol = "doc.on.clipboard";
    }
    {
      name = "在 Finder 当前目录打开 Kitty";
      command = lib.getExe scripts.open-terminal-in-finder-path;
      iconSymbol = "folder";
    }
    {
      name = "切换防休眠";
      command = "${lib.getExe scripts.coffee} toggle";
      iconSymbol = "cup.and.saucer";
      showsConfirmation = true;
      alias = "caffeinate toggle";
    }
    {
      name = "定时防休眠";
      command = ''${lib.getExe scripts.coffee} timer "$@"'';
      iconSymbol = "cup.and.saucer.fill";
      showsConfirmation = true;
      alias = "caffeinate for";
      arguments = [
        {
          name = "小时";
          isOptional = true;
        }
        {
          name = "分钟";
          isOptional = true;
        }
        {
          name = "秒";
          isOptional = true;
        }
      ];
    }
    {
      name = "查看防休眠状态";
      command = "${lib.getExe scripts.coffee} status";
      iconSymbol = "info.circle";
      showsConfirmation = true;
      alias = "caffeinate status";
    }
    {
      name = "复制 Finder 路径";
      command = lib.getExe scripts.copy-finder-path;
      iconSymbol = "doc.on.doc";
      showsConfirmation = true;
    }
    {
      name = "Base64 编码";
      command = ''${lib.getExe scripts.base64-tool} encode "$@"'';
      iconSymbol = "lock";
      showsConfirmation = true;
      arguments = [
        {
          name = "文本（留空读剪贴板）";
          isOptional = true;
        }
      ];
    }
    {
      name = "Base64 解码";
      command = ''${lib.getExe scripts.base64-tool} decode "$@"'';
      iconSymbol = "lock.open";
      showsConfirmation = true;
      arguments = [
        {
          name = "Base64（留空读剪贴板）";
          isOptional = true;
        }
      ];
    }
  ]
  ++ displayCommands;

  allCommands = config.shelken.tinycast.commands;

  commandID =
    name:
    let
      h = builtins.hashString "sha256" name;
    in
    "${builtins.substring 0 8 h}-${builtins.substring 8 4 h}-${builtins.substring 12 4 h}-${builtins.substring 16 4 h}-${builtins.substring 20 12 h}";

  hotkeyedCommands = builtins.filter (cmd: cmd.hotkey != null) allCommands;

  aliasedCommands = builtins.filter (cmd: cmd.alias != null) allCommands;

  commandRecords = map (cmd: {
    id = commandID cmd.name;
    inherit (cmd)
      name
      command
      iconSymbol
      showsOutput
      showsConfirmation
      arguments
      ;
  }) allCommands;

  # 命令内容与它的快捷键都不进 settings.json，App 只能从 UserDefaults 读到，所以这两项留在这里。
  # App 快捷键、启动器可见性等偏好一律写在 settings.json：镜像打开后 App 以文件为准，
  # 在这里重复声明只会被文件清掉。
  tinycastDefaults = {
    boundCustomCommandIDs = map (cmd: commandID cmd.name) hotkeyedCommands;
    launcherAliases = builtins.listToAttrs (
      map (cmd: {
        name = "custom-command:${commandID cmd.name}";
        value = cmd.alias;
      }) aliasedCommands
    );
    settingsFileEnabled = true;
  }
  // builtins.listToAttrs (
    map (cmd: {
      name = "hotkey.customCommand.${commandID cmd.name}";
      value = builtins.toJSON {
        combo._0 = {
          carbonKeyCode = cmd.hotkey.keyCode;
          carbonModifiers = cmd.hotkey.modifiers;
        };
      };
    }) hotkeyedCommands
  );
  commandType = lib.types.submodule {
    options = {
      name = lib.mkOption {
        type = lib.types.str;
        description = "Tinycast 自定义命令显示名称";
      };
      command = lib.mkOption {
        type = lib.types.str;
        description = "执行的 shell 命令";
      };
      iconSymbol = lib.mkOption {
        type = lib.types.str;
        default = "terminal";
        description = "SF Symbols 图标名称";
      };
      alias = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Tinycast 启动器搜索别名";
      };
      showsOutput = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "是否在 Tinycast 输出窗口显示命令输出";
      };
      showsConfirmation = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "执行完成后是否显示 HUD 确认提示";
      };
      arguments = lib.mkOption {
        type = lib.types.listOf (
          lib.types.submodule {
            options = {
              name = lib.mkOption {
                type = lib.types.str;
                description = "行内参数占位名称";
              };
              isOptional = lib.mkOption {
                type = lib.types.bool;
                default = false;
                description = "是否允许留空提交";
              };
            };
          }
        );
        default = [ ];
        description = "Tinycast 行内位置参数定义（最多 3 个）";
      };
      hotkey = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.submodule {
            options = {
              keyCode = lib.mkOption { type = lib.types.int; };
              modifiers = lib.mkOption { type = lib.types.int; };
            };
          }
        );
        default = null;
        description = "可选 Carbon 快捷键";
      };
    };
  };
in
{
  options.shelken.tinycast.commands = lib.mkOption {
    type = lib.types.listOf commandType;
    default = [ ];
    description = "注入到 Tinycast 的自定义启动命令";
  };

  config = {
    shelken.tinycast.commands = customCommands;

    home.packages = builtins.attrValues scripts ++ displayPackages;

    targets.darwin.defaults."com.tinycast.app" = tinycastDefaults;

    xdg.configFile."tinycast/scripts" = mylib.mkConfigFile config scriptsDir;

    xdg.configFile."tinycast/settings.json" = mylib.mkConfigFile config ./settings.json;

    home.activation.tinycastCustomCommands = lib.hm.dag.entryAfter [ "setDarwinDefaults" ] ''
      /usr/bin/swift ${./sync-commands.swift} '${builtins.toJSON commandRecords}'
    '';
  };
}
