{ mylib, ... }:
{
  imports = [ ./apps ];
  sops.defaultSopsFile = mylib.mkSopsFile "hosts/sakamoto.yaml";
  shelken = { };
}
