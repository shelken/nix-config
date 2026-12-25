{
  config,
  lib,
  pkgs,
  mylib,
  myvars,
  ...
}:
let
  taskCfg = config.shelken.tasks;
  userConfig = config.home-manager.users.${myvars.username};
  userSops = userConfig.sops;

  tasksLib = mylib.mkTasksLib {
    inherit lib pkgs;
    isUser = false;
    homeDir = userHome;
    secretsEnabled = config.shelken.secrets.enable;
    opTokenFile =
      if config.shelken.secrets.enable && (userSops.secrets ? "op/service-account-token") then
        userSops.secrets."op/service-account-token".path
      else
        null;
  };

  userHome = config.users.users.${myvars.username}.home;

  taskType = tasksLib.mkTaskType;
in
{
  options.shelken.tasks = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule taskType);
    default = { };
    description = "由 Darwin 模块声明的 root 任务";
  };

  config =
    let
      rootTasks = tasksLib.enabled taskCfg;
      userTasks = tasksLib.enabled userConfig.shelken.tasks;
      conflicts = builtins.attrNames (builtins.intersectAttrs rootTasks userTasks);
    in
    {
      assertions = tasksLib.mkAssertions taskCfg ++ [
        {
          assertion = conflicts == [ ];
          message = "ntask: Darwin 和 Home Manager 启用了同名任务：${lib.concatStringsSep ", " conflicts}";
        }
      ];

      launchd.daemons = lib.mapAttrs (name: t: {
        command = "${t.package}/bin/task-${name}";
        serviceConfig = tasksLib.mkLaunchdConfig name t;
      }) rootTasks;

      # launchd 每次启动任务都会重新打开日志，标志 N 避免 newsyslog 轮转后向 syslogd 发 SIGHUP
      environment.etc."newsyslog.d/space.ooooo.tasks.conf".text = ''
        /Library/Logs/task-*.log               root:wheel                  644  5     1024     *    GNZ
        ${userHome}/Library/Logs/task-*.log    ${myvars.username}:staff    644  5     1024     *    GNZ
      '';

      environment.systemPackages = builtins.map (t: t.package) (builtins.attrValues rootTasks);
    };
}
