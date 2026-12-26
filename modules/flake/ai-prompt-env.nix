{
  self,
  inputs,
  lib,
  mylib,
  myvars,
  secretVars,
  ...
}:
{
  perSystem =
    { pkgs, ... }:
    let
      homeConfig = inputs.home-manager.lib.homeManagerConfiguration {
        inherit pkgs;
        extraSpecialArgs = {
          inherit
            inputs
            self
            mylib
            myvars
            secretVars
            ;
          hostname = "ai-prompt-env";
          osConfig.shelken.secrets.enable = true;
        };
        modules = with self.modules.homeManager; [
          core
          tools
          secrets
          skill-options
          session-archive-options
          backup-options
          ai
          {
            options.shelken.tinycast.commands = lib.mkOption { default = [ ]; };
            config.home = {
              username = lib.mkDefault myvars.username;
              homeDirectory = lib.mkDefault "/tmp/ai-prompt-home";
            };
          }
        ];
      };

      aiTools = homeConfig.config.shelken.dev.tools;

      commonFiles = lib.filterAttrs (path: _: !(lib.hasPrefix ".agents/skills" path)) (
        aiTools.agent-common.files or { }
      );

      agentFiles =
        agentName:
        lib.filterAttrs (
          path: _: path != ".${agentName}/agent/AGENTS.md" && path != ".${agentName}/agent/models.json"
        ) (aiTools.${agentName}.files or { });

      resolveStorePath =
        entry: mylib.storePathOf (if builtins.isAttrs entry && entry ? source then entry.source else entry);

      toLinkEntries =
        prefix: files:
        lib.mapAttrsToList (relPath: entry: {
          name = "${prefix}/${relPath}";
          path = resolveStorePath entry;
        }) files;

      writeEnvJson =
        agentName:
        pkgs.writeText "${agentName}.env.json" (
          builtins.toJSON (
            lib.mapAttrs (_: toString) ((aiTools.agent-common.env or { }) // (aiTools.${agentName}.env or { }))
          )
        );
    in
    {
      packages.ai-prompt-env = pkgs.linkFarm "ai-prompt-env" (
        toLinkEntries "pi" (commonFiles // agentFiles "pi")
        ++ toLinkEntries "omp" (commonFiles // agentFiles "omp")
        ++ [
          {
            name = "omp/.omp/plugins/package.json";
            path = ../features/ai/omp/plugins/package.json;
          }
          {
            name = "pi.env.json";
            path = writeEnvJson "pi";
          }
          {
            name = "omp.env.json";
            path = writeEnvJson "omp";
          }
        ]
      );
    };
}
