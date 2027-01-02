{ config, ... }:
{
  flake.modules.darwin.workstation.imports = [ config.flake.modules.darwin.rclone ];

  flake.modules.homeManager.rclone =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib) mkIf;
      cfg = config.shelken.secrets;
    in
    {
      config = lib.mkMerge [
        {
          assertions = [
            {
              assertion = cfg.enable;
              message = "rclone: 需要主机启用 secrets (shelken.secrets.enable = true)";
            }
          ];
          home.packages = [ pkgs.rclone ];
        }
        (mkIf cfg.enable {
          sops.secrets."drive/s3/url" = { };
          sops.secrets."drive/url" = { };
          sops.secrets."drive/s3/access_key_id" = { };
          sops.secrets."drive/s3/secret_access_key" = { };
          sops.secrets."drive/rclone/pass-obscured" = { };

          sops.templates."rclone.conf" = {
            content = ''
              [drive-s3]
              type = s3
              access_key_id = ${config.sops.placeholder."drive/s3/access_key_id"}
              endpoint = ${config.sops.placeholder."drive/s3/url"}
              secret_access_key = ${config.sops.placeholder."drive/s3/secret_access_key"}
              provider = Other
              [drive-dav]
              type = webdav
              url = ${config.sops.placeholder."drive/url"}/dav
              vendor = other
              user = rclone
              pass = ${config.sops.placeholder."drive/rclone/pass-obscured"}
            '';
            path = "${config.xdg.configHome}/rclone/rclone.conf";
            mode = "0600";
          };
        })
      ];
    };
}
