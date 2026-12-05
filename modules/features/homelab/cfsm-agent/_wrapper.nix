{ pkgs, cfProbe }:
pkgs.writeShellApplication {
  name = "cf-probe-start";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.gawk
    pkgs.gnugrep
  ];
  text = ''
    config_dir="$1"
    worker_url_file="$2"
    api_secret_file="$3"
    server_id_file="$4"

    mkdir -p "$config_dir"
    chmod 700 "$config_dir"
    config_file="$config_dir/config.conf"

    read_secret() {
      local path="$1"
      if [ ! -r "$path" ]; then
        echo "cf-probe-start: missing readable secret file: $path" >&2
        exit 1
      fi
      tr -d '\r\n' < "$path"
    }

    worker_url="$(read_secret "$worker_url_file")"
    api_secret="$(read_secret "$api_secret_file")"
    server_id="$(read_secret "$server_id_file")"

    upsert() {
      local key="$1"
      local value="$2"
      local tmp
      tmp="$(mktemp "$config_dir/.config.XXXXXX")"
      if [ -f "$config_file" ] && grep -q "^''${key}=" "$config_file"; then
        awk -v k="$key" -v v="$value" '
          BEGIN { done = 0 }
          {
            pos = index($0, "=")
            name = (pos > 0) ? substr($0, 1, pos - 1) : $0
            if (name == k) { print k "=\"" v "\""; done = 1 }
            else { print $0 }
          }
          END { if (done == 0) print k "=\"" v "\"" }
        ' "$config_file" > "$tmp"
      else
        if [ -f "$config_file" ]; then
          cp "$config_file" "$tmp"
          if [ -s "$tmp" ] && [ "$(tail -c1 "$tmp" | wc -l)" -eq 0 ]; then
            printf '\n' >> "$tmp"
          fi
        else
          : > "$tmp"
        fi
        printf '%s="%s"\n' "$key" "$value" >> "$tmp"
      fi
      chmod 600 "$tmp"
      mv "$tmp" "$config_file"
    }

    if [ ! -f "$config_file" ]; then
      : > "$config_file"
      chmod 600 "$config_file"
      upsert COLLECT_INTERVAL "0"
      upsert REPORT_INTERVAL "60"
      upsert RESET_DAY "1"
      upsert CONNECTION_MODE "auto"
      upsert PING_MODE "tcp"
      upsert CONFIG_MD5 "none"
    fi

    upsert SERVER_ID "$server_id"
    upsert SECRET "$api_secret"
    upsert WORKER_URL "$worker_url"
    upsert AUTO_UPDATE "0"

    exec "${cfProbe}/bin/cf-probe" run -config "$config_file"
  '';
}
