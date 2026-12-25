{
  config,
  lib,
  pkgs,
  mylib,
  ...
}:
let
  tasksLib = mylib.mkTasksLib {
    inherit lib pkgs;
    isUser = true;
    homeDir = config.home.homeDirectory;
    secretsEnabled = config.shelken.secrets.enable;
    opTokenFile =
      if config.shelken.secrets.enable && (config.sops.secrets ? "op/service-account-token") then
        config.sops.secrets."op/service-account-token".path
      else
        null;
  };

  taskCfg = config.shelken.tasks;
  userTasks = tasksLib.enabled taskCfg;

  taskCli = pkgs.writers.writePython3Bin "ntask" { flakeIgnore = [ "E501" ]; } (
    builtins.replaceStrings [ "@labelPrefix@" ] [ tasksLib.labelPrefix ] (
      builtins.readFile ./_cli/task.py
    )
  );
  taskCompletion = pkgs.writeTextDir "share/zsh/site-functions/_ntask" (
    builtins.readFile ./_cli/_ntask
  );
in
{
  options.shelken.tasks = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule tasksLib.mkTaskType);
    default = { };
    description = "由 Home Manager 模块声明的用户任务";
  };

  config = {
    assertions = tasksLib.mkAssertions taskCfg;

    launchd.agents = lib.mapAttrs (
      name: t:
      mylib.mkLaunchCommand {
        name = "task-${name}";
        commandFile = "${t.package}/bin/task-${name}";
        # 始终 user domain：任务执行不与图形会话绑定（gui domain 在无图形登录时不运行）
        domain = "user";
        config = tasksLib.mkLaunchdConfig name t;
      }
    ) userTasks;

    home.packages = (builtins.map (t: t.package) (builtins.attrValues userTasks)) ++ [
      taskCli
      taskCompletion
    ];
  };
}
