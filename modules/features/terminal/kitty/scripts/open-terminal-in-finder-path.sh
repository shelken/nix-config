usage() {
  cat <<'EOF'
用法: open-terminal-in-finder-path

在 Kitty 新标签页里打开 Finder 当前窗口的目录；Kitty 未运行时新开窗口。
EOF
}

if [[ $# -eq 1 && ( "$1" == "-h" || "$1" == "--help" ) ]]; then
  usage
  exit 0
fi

if [[ $# -ne 0 ]]; then
  usage >&2
  exit 64
fi

if ! target_dir=$(/usr/bin/osascript -e '
  if application "Finder" is not running then
    error "Finder is not running" number 1
  end if
  tell application "Finder"
    POSIX path of ((insertion location) as alias)
  end tell
' 2>/dev/null); then
  echo "open-terminal-in-finder-path: Finder 未运行或无法读取当前窗口路径" >&2
  exit 1
fi

sock=""
newest=-1
for candidate in /tmp/kitty-*; do
  [[ -S $candidate ]] || continue
  pid=${candidate##*-}
  [[ $pid =~ ^[0-9]+$ ]] || continue
  kill -0 "$pid" 2>/dev/null || continue
  mtime=$(/usr/bin/stat -f %m "$candidate" 2>/dev/null) || continue
  if (( mtime > newest )); then
    newest=$mtime
    sock=$candidate
  fi
done

if [[ -n $sock ]] && kitten @ --to "unix:$sock" launch --type=tab --cwd="$target_dir" >/dev/null 2>&1; then
  /usr/bin/open -a kitty
else
  /usr/bin/open -na kitty --args --directory "$target_dir"
fi
