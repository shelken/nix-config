{
  uci.settings.system.led_internet = {
    _type = "led";
    dev = "wan";
    mode = "link tx rx";
    name = "Internet";
    sysfs = "blue:net";
    trigger = "netdev";
  };
}
