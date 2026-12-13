{
  uci.settings.system.system = [
    (
      {
        _type = "system";
        compat_version = "1.1";
        hostname = "router-mine";
        timezone = "CST-8";
        ttylogin = "0";
        urandom_seed = "0";
        zonename = "Asia/Shanghai";
      }
      // import ../home-ops/syslog.nix
    )
  ];
}
