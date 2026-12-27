#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
用法: copy-finder-path

复制 Finder 当前选中项的 POSIX 路径到剪贴板；未选中项时复制当前 Finder 窗口目录。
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

result="$(/usr/bin/osascript -e '
  if application "Finder" is not running then
    error "Finder 未运行"
  end if

  tell application "Finder"
    set selectedItems to selection as alias list
    if (count of selectedItems) > 0 then
      set outPaths to {}
      repeat with itemRef in selectedItems
        set p to POSIX path of itemRef
        if (length of p) > 1 and p ends with "/" then
          set p to text 1 thru -2 of p
        end if
        set end of outPaths to p
      end repeat
      set AppleScript'\''s text item delimiters to linefeed
      return outPaths as text
    else
      set p to POSIX path of ((insertion location) as alias)
      if (length of p) > 1 and p ends with "/" then
        set p to text 1 thru -2 of p
      end if
      return p
    end if
  end tell
')"

printf '%s' "$result" | /usr/bin/pbcopy
printf '%s\n' "$result"
