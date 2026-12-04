{ mylib, ... }:
{
  sops.defaultSopsFile = mylib.mkSopsFile "hosts/yuuko.yaml";
  shelken = {
    neovim.minimal = true;
  };
}
