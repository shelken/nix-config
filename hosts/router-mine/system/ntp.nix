{
  uci.settings.system.ntp = {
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
}
