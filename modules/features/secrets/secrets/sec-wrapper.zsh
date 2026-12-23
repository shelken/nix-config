cmd=${0:t}
if [[ -n ${SEC_WRAPPER_ENV_DIR-} && -r $SEC_WRAPPER_ENV_DIR/$cmd ]]; then
  source "$SEC_WRAPPER_ENV_DIR/$cmd"
fi
p=(${${path:#${(b)${0:h}}}:#${(b)SEC_WRAPPER_DIR}})
real=$(PATH=${(j.:.)p} whence -p -- "$cmd") || { print -u2 "$cmd: command not found"; exit 127; }
exec "$SEC_RUN_BIN" "$real" "$@"
