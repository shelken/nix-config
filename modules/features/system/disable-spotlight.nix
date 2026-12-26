{
  flake.modules.darwin.disable-spotlight.system.activationScripts.postActivation.text = ''
    /usr/bin/mdutil -a -i off -d
  '';
}
