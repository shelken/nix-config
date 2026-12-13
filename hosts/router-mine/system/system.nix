{
  uci.settings.system = {
    system = [
      {
        _type = "system";
        compat_version = "1.1";
        hostname = "router-mine";
        log_hostname = "router-mine";
        log_ip = "192.168.69.66";
        log_port = "1514";
        log_proto = "tcp";
        log_remote = "1";
        log_size = "128";
        timezone = "CST-8";
        ttylogin = "0";
        urandom_seed = "0";
        zonename = "Asia/Shanghai";
      }
    ];

    ntp = {
      _type = "timeserver";
      enable_server = "0";
      enabled = "1";
      server = [
        "ntp.tencent.com"
        "ntp1.aliyun.com"
        "ntp.ntsc.ac.cn"
        "cn.ntp.org.cn"
      ];
    };

    led_internet = {
      _type = "led";
      dev = "wan";
      mode = "link tx rx";
      name = "Internet";
      sysfs = "blue:net";
      trigger = "netdev";
    };

    imm_init = [
      {
        _type = "imm_init";
        apk_mirror = "https://mirrors.vsean.net/openwrt";
        lang = "1";
        packet_steering = "1";
        system_chn = "1";
      }
    ];
  };
}
