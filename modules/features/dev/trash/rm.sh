if [ -n "${NIX_BUILD_TOP:-}" ] || [ "$(id -u)" -eq 0 ]; then
  exec /bin/rm "$@"
fi

if [ "$#" -eq 0 ]; then
  echo "usage: rm [-f | -i] [-dPRrvWx] file ..." >&2
  exit 1
fi

end_of_options=0
has_force=0
has_verbose=0
operands=()
options=()

for arg in "$@"; do
  if [ "$end_of_options" -eq 0 ]; then
    case "$arg" in
      --)
        end_of_options=1
        continue
        ;;
      --force)
        has_force=1
        continue
        ;;
      --verbose)
        has_verbose=1
        continue
        ;;
      --recursive|--dir|--interactive|--interactive=*|--one-file-system|--no-preserve-root|--preserve-root|--preserve-root=*)
        continue
        ;;
      --*)
        printf 'rm: unrecognized option %s\n' "$arg" >&2
        printf 'usage: rm [-f | -i] [-dPRrvWx] file ...\n' >&2
        exit 1
        ;;
      -*)
        if [ "$arg" != "-" ]; then
          flags=${arg#-}
          for ((i = 0; i < ${#flags}; i++)); do
            ch=${flags:i:1}
            case "$ch" in
              f) has_force=1 ;;
              v) has_verbose=1 ;;
              r|R|d|i|I|P|W|x) ;;
              *)
                printf 'rm: illegal option -- %s\n' "$ch" >&2
                printf 'usage: rm [-f | -i] [-dPRrvWx] file ...\n' >&2
                exit 1
                ;;
            esac
          done
          continue
        fi
        ;;
    esac
  fi

  norm=$arg
  while [[ $norm == *//* ]]; do
    norm=${norm//\/\//\/}
  done
  while [[ $norm == */. || ( $norm != "/" && $norm == */ ) ]]; do
    norm=${norm%/.}
    norm=${norm%/}
    if [ -z "$norm" ]; then
      norm="/"
    fi
  done
  if [ "$norm" = "/" ]; then
    echo "rm: it is dangerous to operate recursively on '/'" >&2
    exit 1
  fi

  if [ -n "$arg" ] && [[ $arg != /* ]]; then
    operands+=("./$arg")
  else
    operands+=("$arg")
  fi
done

if [ "${#operands[@]}" -eq 0 ]; then
  if [ "$has_force" -eq 1 ]; then
    exit 0
  fi
  echo "usage: rm [-f | -i] [-dPRrvWx] file ..." >&2
  exit 1
fi

if [ "$has_verbose" -eq 1 ]; then
  options+=("-v")
fi

trash_bin=${TRASH_BIN:-trash}

if [ "$has_force" -eq 1 ]; then
  rc=0
  for p in "${operands[@]}"; do
    if [ -e "$p" ] || [ -L "$p" ]; then
      "$trash_bin" "${options[@]}" -- "$p" || rc=$?
    fi
  done
  exit "$rc"
fi

exec "$trash_bin" "${options[@]}" -- "${operands[@]}"
