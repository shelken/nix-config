{ config, ... }:
{
  flake.modules.darwin.desktop.imports = [ config.flake.modules.darwin.helium ];

  flake.modules.darwin.helium = {
    homebrew.casks = [ "helium-browser" ];

    system.defaults.CustomUserPreferences."net.imput.helium".NSUserKeyEquivalents = {
      "选择上一个标签" = "@←";
      "选择下一个标签" = "@→";
    };
  };

  flake.modules.homeManager.helium =
    { lib, pkgs, ... }:
    let
      externalExtensionsDir = "Library/Application Support/net.imput.helium/External Extensions";

      # Helium 把 Web Store 更新地址换成了这个占位符，运行时再改写为自家代理；
      # 写 Google 原地址会被拦截，扩展装不上（Helium 0.21 实测）
      webstoreUpdateUrl = "https://update-url-to-be-replaced.qjz9zk";

      extensions = {
        pejdijmoenmkgeppbflobdenhhabjlaj = "iCloud 密码";
        dgdbdodafgaeifgajaajohkjjgobcgje = "GeoSpoof";
        pkehgijcmpdhfbdbbnkijodmdjhbjlgp = "隐私獾";
      };
      syncExtStorage = pkgs.writeShellApplication {
        name = "helium-sync-ext";
        text =
          "ids=(${lib.escapeShellArgs (lib.attrNames extensions)})\n"
          + builtins.readFile ./sync-ext-storage.sh;
      };
    in
    {
      home.packages = [ syncExtStorage ];

      shelken.tinycast.commands = [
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
      ];

      home.file = lib.mapAttrs' (
        id: _:
        lib.nameValuePair "${externalExtensionsDir}/${id}.json" {
          text = builtins.toJSON { external_update_url = webstoreUpdateUrl; };
        }
      ) extensions;
    };
}
