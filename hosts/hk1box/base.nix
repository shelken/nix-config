{
  self,
  myvars,
  ...
}:
let
  inherit (myvars.networking) hostAddress prefixLength;
  gateway = hostAddress.router-mine.address;
in
{
  imports = [
    self.modules.nixos.server
    ./hardware.nix
  ];

  networking = {
    hostName = "hk1box";
    usePredictableInterfaceNames = false;
    useDHCP = false;
    # EXTERNAL: 这台 efuse 为空，u-boot 只按 SoC 派生一个稳定但不同的 MAC；钉回 ImmortalWrt 时的值
    interfaces.eth0.macAddress = "00:e5:00:00:15:eb";
    interfaces.eth0.ipv4.addresses = [
      {
        inherit (hostAddress.hk1box) address;
        inherit prefixLength;
      }
    ];
    defaultGateway = {
      address = gateway;
      interface = "eth0";
    };
    nameservers = [ gateway ];
  };

  system.stateVersion = "26.05";
}
