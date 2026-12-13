{ config, lib, ... }:
{
  options.router.system = lib.mkOption {
    type = lib.types.attrsOf lib.types.str;
  };

  config = {
    router.system = {
      _type = "system";
      compat_version = "1.1";
      hostname = "router-mine";
      timezone = "CST-8";
      ttylogin = "0";
      urandom_seed = "0";
      zonename = "Asia/Shanghai";
    };

    uci.settings.system.system = [ config.router.system ];
  };
}
