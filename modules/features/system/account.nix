{ config, ... }:
{
  flake.modules.nixos.core.imports = [ config.flake.modules.nixos.account ];
  flake.modules.nixos.server.imports = [ config.flake.modules.nixos.account-root-password ];
  flake.modules.darwin.core.imports = [ config.flake.modules.darwin.account ];

  flake.modules.nixos.account =
    {
      config,
      lib,
      myvars,
      ...
    }:
    {
      users.mutableUsers = false;
      security.sudo.wheelNeedsPassword = false;

      users.groups.${myvars.username} = { };

      users.users.${myvars.username} = {
        description = myvars.userfullname;
        home = "/home/${myvars.username}";
        isNormalUser = true;
        extraGroups = [
          myvars.username
          "users"
          "wheel"
        ]
        ++ lib.optional config.networking.networkmanager.enable "networkmanager"
        ++ lib.optional config.virtualisation.docker.enable "docker";
        openssh.authorizedKeys.keys = myvars.mainSshAuthorizedKeys;
      };

      users.users.root = {
        openssh.authorizedKeys.keys = myvars.mainSshAuthorizedKeys;
      };
    };

  flake.modules.nixos.account-root-password =
    {
      config,
      lib,
      options,
      mylib,
      ...
    }:
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = options ? sops;
            message = "account-root-password: 必须导入 self.modules.nixos.sops 以解密 root 口令哈希";
          }
        ];
      }

      (lib.optionalAttrs (options ? sops) {
        sops.secrets."nixos/root-password-hash" = {
          sopsFile = mylib.mkSopsFile "nixos.yaml";
          neededForUsers = true;
        };

        users.users.root.hashedPasswordFile = config.sops.secrets."nixos/root-password-hash".path;
      })
    ];

  flake.modules.darwin.account =
    { myvars, ... }:
    {
      users.users.${myvars.username} = {
        home = "/Users/${myvars.username}";
        openssh.authorizedKeys.keys = myvars.mainSshAuthorizedKeys;
      };
    };

  flake.modules.homeManager.account =
    { osConfig, myvars, ... }:
    {
      home.homeDirectory = osConfig.users.users.${myvars.username}.home;
    };
}
