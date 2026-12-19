[[ "$(id -un)" == _github-runner ]] || exit 1
umask 077
cd "$HOME" || exit 1
case "$1" in
  register)
    [[ ! -e .runner ]] || { echo "Runner 已注册" >&2; exit 1; }
    ;;
  listen)
    [[ -f .runner ]] || exit 0
    ;;
  *) exit 2 ;;
esac

if [[ ! -f .archive || "$(<.archive)" != "$archive" ]]; then
  rm -rf bin externals
  tar -xzf "$archive"
  printf '%s\n' "$archive" > .archive
fi

if [[ "$1" == register ]]; then
  IFS= read -rs ACTIONS_RUNNER_INPUT_TOKEN
  export ACTIONS_RUNNER_INPUT_TOKEN
  exec ./config.sh --unattended --disableupdate --no-default-labels \
    --url "$repository" --name sakamoto-macos --labels sakamoto-macos \
    --work "$root/work"
fi

exec ./bin/Runner.Listener run --startuptype service
