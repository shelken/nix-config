{ ... }:
{
  flake.modules.homeManager.github-profile =
    { config, pkgs, ... }:
    let
      token = config.sops.secrets."github/cli-token".path;
    in
    {
      sops.secrets."github/cli-token" = { };
      shelken.tasks.profile-usage = {
        when = [
          "0:04"
          "12:04"
        ];
        packages = with pkgs; [
          git
          mise
        ];
        secrets = {
          GH_TOKEN = token;
          GITHUB_TOKEN = token;
        };
        script = ''
          REPO="$HOME/Code/active/shelken"
          if [ ! -d "$REPO/.git" ]; then
            echo "Profile repository $REPO not found, skipping."
            exit 0
          fi

          cd "$REPO"
          if [ ! -d "$REPO/node_modules" ]; then
            mise exec -- bun install --frozen-lockfile 2>/dev/null || mise exec -- bun install
          fi

          mise exec -- just sync-push
        '';
      };
    };
}
