{ lib }:
{
  username = "shelken";
  userfullname = "Shelken Pan";
  useremail = "shelken.pxk@gmail.com";
  region = "TW";
  timeZone = "Asia/Taipei";
  catppuccin = rec {
    flavor = "macchiato";
    accent = "pink";
    displayName = "Catppuccin ${lib.toSentenceCase flavor}";
  };
  fontFamilies = {
    monospace = "Iosevka Nerd Font Mono";
    cjkMonospace = "Maple Mono NF CN";
  };
  networking = import ./networking.nix { inherit lib; };
  socketVmnet = rec {
    interface = "en0";
    socket = "/var/run/socket_vmnet.bridged.${interface}";
  };
  limaUserKeys = {
    yuuko = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIvvmHR3yD9rV5bStEdkjzLtr4pGdtJBOKzcq8DkRvA3 lima";
    sakamoto = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBeElTQ7wsNp6jg50I+QCCrbHIK4A2JxLRHyR6YA3CdH lima";
  };
  mainSshAuthorizedKeys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOW/LXyWvhxL10NNfdl6s1s+kN7Rs+FCochu/a/hp+8e shelken@ooooo"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOcTu7g6jGPZ+pWIoyUYNvw4mS3sq3SpAh2CKV+nGAi+ shelken@emergency"
  ];
}
