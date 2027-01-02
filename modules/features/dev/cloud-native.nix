{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.cloud-native ];

  flake.modules.homeManager.cloud-native =
    {
      pkgs,
      ...
    }:
    {
      home.file.".kube/config" = {
        text = "";
        force = true;
      };

      home.packages = [
        pkgs.skopeo
      ];

      programs.k9s = {
        enable = true;

        plugins = {
          debug = {
            shortCut = "Shift-D";
            description = "Add debug container";
            dangerous = true;
            scopes = [ "containers" ];
            command = "bash";
            background = false;
            confirm = true;
            args = [
              "-c"
              "kubectl debug -it --context $CONTEXT -n=$NAMESPACE $POD --target=$NAME --image=nicolaka/netshoot:v0.14 --profile=sysadmin --share-processes -- bash"
            ];
          };
        };
      };

      programs.zsh = {
        oh-my-zsh.plugins = [
          "kubectl"
          "fluxcd"
        ];
      };

      programs.nushell.shellAliases.k = "kubectl";

      programs.kubecolor = {
        enable = true;
        enableAlias = true;
      };
    };
}
