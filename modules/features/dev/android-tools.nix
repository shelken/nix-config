{
  flake.modules.homeManager.android-tools =
    { pkgs, ... }:
    {
      home.packages = with pkgs; [
        android-tools
        scrcpy
      ];
    };
}
