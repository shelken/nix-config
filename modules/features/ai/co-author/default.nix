{
  flake.modules.homeManager.ai =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      mkHook =
        p:
        import ./_package.nix {
          pkgs = p;
          defaultEmail = config.shelken.dev.ai.coAuthor.email;
        };
      hookPkg = mkHook pkgs;
    in
    {
      options.shelken.dev.ai.coAuthor.email = lib.mkOption {
        type = lib.types.str;
        default = "hakase@ooooo.space";
        description = "AI agent Git commit Co-Authored-By 默认邮箱";
      };

      config = {
        shelken.dev.tools.agent-co-authored-by-hook.package = mkHook;
        programs.git.settings.hook."agent-co-authored-by" = {
          event = "prepare-commit-msg";
          command = "${hookPkg}/bin/agent-co-authored-by-hook";
        };
      };
    };
}
