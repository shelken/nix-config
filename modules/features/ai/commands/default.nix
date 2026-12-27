{
  flake.modules.homeManager.ai =
    {
      config,
      lib,
      mylib,
      ...
    }:
    let
      listMd =
        dir:
        let
          entries = builtins.readDir dir;
        in
        builtins.filter (name: entries.${name} == "regular" && lib.hasSuffix ".md" name) (
          builtins.attrNames entries
        );

      mountDir =
        srcDir: targetPrefix:
        lib.listToAttrs (
          map (name: {
            name = "${targetPrefix}/${name}";
            value = mylib.mkConfigFile config (srcDir + "/${name}");
          }) (listMd srcDir)
        );

      sharedNames = listMd ./shared;
      piNames = listMd ./pi;
      overlap = builtins.filter (n: builtins.elem n piNames) sharedNames;
    in
    assert lib.assertMsg (overlap == [ ]) "ai/commands: shared/ 与 pi/ 存在重名命令：${toString overlap}";
    {
      home.activation.removeLegacyPiPrompts =
        lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ]
          ''
            if [[ -L "${config.home.homeDirectory}/.pi/agent/prompts" ]]; then
              run rm "${config.home.homeDirectory}/.pi/agent/prompts"
            fi
          '';

      shelken.dev.sandbox.files =
        (mountDir ./shared ".agents/commands")
        // (mountDir ./shared ".pi/agent/prompts")
        // (mountDir ./pi ".pi/agent/prompts");
    };
}
