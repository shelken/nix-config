{ ... }:
{
  when = "4:30";
  weekday = [ 0 ];
  user = true;
  script = ''
    exec /usr/local/bin/docker --context orbstack image prune -af --filter until=336h
  '';
}
