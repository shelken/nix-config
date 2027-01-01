: "${AGENT_GH_OWNER:?}"

[[ -n ${AGENT_GITHUB_TOKEN-} ]] || exec gh "$@"

is_agent_env() {
  [[ -n ${AGENT_HARNESS-} || -n ${AGENT_SANDBOX-} || -n ${SB_DATA_DIR-} || -n ${PASEO_AGENT_ID-} || -n ${ANTIGRAVITY_CONVERSATION_ID-} ]]
}

is_agent_env || exec gh "$@"

owner_of_repo() {
  [[ $1 == */* ]] || return 0
  local head=${1%/*}
  echo "${head##*/}"
}

is_target_owner() {
  local owner=$1
  [[ -n $owner && ${owner,,} == "${AGENT_GH_OWNER,,}" ]]
}

agent_repo_owner() {
  local repo=${1:-${GH_REPO-}} owner="" info
  local -a args=()
  if [[ -n $repo ]]; then
    owner=$(owner_of_repo "$repo")
    is_target_owner "$owner" || return 0
    args+=("$repo")
  fi
  if info=$(gh repo view "${args[@]}" --json owner,isPrivate --jq '[.owner.login, .isPrivate] | @tsv' 2>/dev/null); then
    [[ ${info##*[[:space:]]} == true ]] && return 0
    owner=${info%%[[:space:]]*}
  fi
  printf '%s' "$owner"
}

agent_login() {
  GH_TOKEN=$AGENT_GITHUB_TOKEN gh api user --jq .login 2>/dev/null || true
}

is_authored_by_agent() {
  local author=$1
  [[ -n $author ]] || return 1
  local me
  me=$(agent_login)
  [[ -n $me && ${author,,} == "${me,,}" ]]
}

exec_as_agent() {
  GH_TOKEN=$AGENT_GITHUB_TOKEN exec gh "$@"
}

footer_tmp_dir=""
cleanup_footer_tmp() {
  [[ -n $footer_tmp_dir ]] && rm -rf "$footer_tmp_dir"
  return 0
}

ensure_footer_tmp() {
  if [[ -z $footer_tmp_dir ]]; then
    footer_tmp_dir=$(mktemp -d)
    trap cleanup_footer_tmp EXIT
  fi
}

should_append_footer() {
  local owner=${1,,}
  local list=${AGENT_GH_FOOTER_OWNERS-${AGENT_GH_OWNER}}
  [[ -n $owner && -n $list ]] || return 1
  local -a items=()
  IFS=', ' read -r -a items <<<"$list"
  local item
  for item in "${items[@]}"; do
    [[ -n $item ]] || continue
    if [[ $item == "*" || ${item,,} == "$owner" ]]; then
      return 0
    fi
  done
  return 1
}

sanitize_footer_token() {
  printf '%s' "${1//[^A-Za-z0-9._-]/}"
}

build_footer() {
  local harness=""
  if [[ -n ${AGENT_HARNESS-} ]]; then
    harness=$(sanitize_footer_token "$AGENT_HARNESS")
  elif [[ -n ${ANTIGRAVITY_CONVERSATION_ID-} ]]; then
    harness=agy
  elif [[ -n ${PASEO_AGENT_ID-} ]]; then
    harness=paseo
  fi

  local -a parts=()
  [[ -n $harness ]] && parts+=("$harness")
  if [[ -n ${PASEO_AGENT_ID-} && $harness != paseo ]]; then
    parts+=(paseo)
  fi
  if [[ -n ${AGENT_SANDBOX-} ]]; then
    local sb_host
    sb_host=$(sanitize_footer_token "$AGENT_SANDBOX")
    if [[ -n $sb_host ]]; then
      parts+=("sandbox: ${sb_host}")
    else
      parts+=(sandbox)
    fi
  elif [[ -n ${SB_DATA_DIR-} ]]; then
    parts+=(sandbox)
  fi

  ((${#parts[@]} > 0)) || return 1
  local out=${parts[0]} i
  for ((i = 1; i < ${#parts[@]}; i = i + 1)); do
    out+=" · ${parts[i]}"
  done
  printf '<sub>%s</sub>' "$out"
}

append_footer_text() {
  local text=$1 footer=$2
  local trimmed=$text
  while [[ $trimmed == *$'\n' || $trimmed == *$'\r' ]]; do
    trimmed=${trimmed%?}
  done
  local check=$trimmed
  while [[ $check == *" " || $check == *$'\t' ]]; do
    check=${check%?}
  done
  if [[ -z $check ]]; then
    printf '%s' "$text"
    return 0
  fi
  local last_line=${trimmed##*$'\n'}
  if [[ $last_line == "$footer" || $last_line =~ ^\<sub\>.*\</sub\>[[:space:]]*$ ]]; then
    printf '%s' "$text"
    return 0
  fi
  printf '%s\n\n%s' "$trimmed" "$footer"
}

append_footer_to_file() {
  local src=$1 footer=$2 dst=$3 content
  if [[ $src == - ]]; then
    if ! content=$(cat && printf x); then
      return 1
    fi
  elif [[ -d $src || ! -r $src ]]; then
    return 1
  elif ! content=$(cat "$src" && printf x); then
    return 1
  fi
  content=${content%x}
  local updated
  updated=$(append_footer_text "$content" "$footer"; printf x)
  updated=${updated%x}
  printf '%s' "$updated" >"$dst"
}

append_footer_to_json_file() {
  local src=$1 footer=$2 dst=$3
  local actual_src=$src
  if [[ $src == - ]]; then
    ensure_footer_tmp
    actual_src=$(mktemp "$footer_tmp_dir/json.XXXXXX")
    cat >"$actual_src" || return 1
    cp "$actual_src" "$dst"
  elif [[ -d $src || ! -r $src ]]; then
    return 1
  fi
  if ! command -v jq >/dev/null 2>&1; then
    [[ $src == - ]] && return 0
    return 1
  fi
  local body
  if ! body=$(jq -er 'if (.body | type) == "string" then .body else empty end' "$actual_src" 2>/dev/null); then
    [[ $src == - ]] && return 0
    return 1
  fi
  local updated
  updated=$(append_footer_text "$body" "$footer"; printf x)
  updated=${updated%x}
  jq --arg body "$updated" '.body = $body' "$actual_src" >"$dst"
}

run_agent_with_args() {
  if [[ -z $footer_tmp_dir ]]; then
    exec_as_agent "$@"
  fi
  local rc=0
  GH_TOKEN=$AGENT_GITHUB_TOKEN gh "$@" || rc=$?
  exit "$rc"
}

exec_as_agent_with_footer() {
  local owner=$1 mode=$2
  shift 2
  local footer=""
  if should_append_footer "$owner"; then
    footer=$(build_footer || true)
  fi
  if [[ -z $footer ]]; then
    exec_as_agent "$@"
  fi

  local subcmd="$1 $2"
  local -a args=("$1" "$2")
  local expect="" end_of_flags=0 arg tmp="" cluster prefix rest i ch
  for arg in "${@:3}"; do
    if [[ -n $expect ]]; then
      case $expect in
        body)
          arg=$(append_footer_text "$arg" "$footer"; printf x)
          arg=${arg%x}
          ;;
        body-file)
          ensure_footer_tmp
          tmp=$(mktemp "$footer_tmp_dir/body.XXXXXX")
          if append_footer_to_file "$arg" "$footer" "$tmp"; then
            arg=$tmp
          fi
          ;;
        comment)
          arg=$(append_footer_text "$arg" "$footer"; printf x)
          arg=${arg%x}
          ;;
        skip) ;;
      esac
      args+=("$arg")
      expect=""
      continue
    fi
    if ((!end_of_flags)); then
      case $arg in
        --)
          end_of_flags=1
          args+=("$arg")
          continue
          ;;
        --help | --help=true)
          exec_as_agent "$@"
          ;;
        -R | --repo)
          expect=skip
          args+=("$arg")
          continue
          ;;
        --repo=*)
          args+=("$arg")
          continue
          ;;
        --title | --label | --assignee | --milestone | --project | --template)
          if [[ $subcmd == "issue create" || $subcmd == "issue new" ]]; then
            expect=skip
          fi
          args+=("$arg")
          continue
          ;;
        --reason | --duplicate-of)
          if [[ $mode == comment ]]; then
            expect=skip
          fi
          args+=("$arg")
          continue
          ;;
        -b | --body)
          if [[ $mode == body ]]; then
            expect=body
          fi
          args+=("$arg")
          continue
          ;;
        --body=*)
          if [[ $mode == body ]]; then
            local val=${arg#--body=}
            val=$(append_footer_text "$val" "$footer"; printf x)
            val=${val%x}
            arg="--body=$val"
          fi
          args+=("$arg")
          continue
          ;;
        -F | --body-file)
          if [[ $mode == body ]]; then
            expect="body-file"
          fi
          args+=("$arg")
          continue
          ;;
        --body-file=*)
          if [[ $mode == body ]]; then
            local fval=${arg#--body-file=}
            ensure_footer_tmp
            tmp=$(mktemp "$footer_tmp_dir/body.XXXXXX")
            if append_footer_to_file "$fval" "$footer" "$tmp"; then
              arg="--body-file=$tmp"
            fi
          fi
          args+=("$arg")
          continue
          ;;
        -c | --comment)
          if [[ $mode == comment ]]; then
            expect=comment
          fi
          args+=("$arg")
          continue
          ;;
        --comment=*)
          if [[ $mode == comment ]]; then
            local cval=${arg#--comment=}
            cval=$(append_footer_text "$cval" "$footer"; printf x)
            cval=${cval%x}
            arg="--comment=$cval"
          fi
          args+=("$arg")
          continue
          ;;
        --*)
          args+=("$arg")
          continue
          ;;
        -?*)
          cluster=${arg#-}
          for ((i = 0; i < ${#cluster}; i = i + 1)); do
            ch=${cluster:i:1}
            prefix=${cluster:0:i}
            rest=${cluster:i+1}
            case $ch in
              R)
                [[ -z $rest ]] && expect=skip
                break
                ;;
              t | l | a | m | p | T)
                if [[ $subcmd == "issue create" || $subcmd == "issue new" ]]; then
                  [[ -z $rest ]] && expect=skip
                  break
                fi
                ;;
              r)
                if [[ $mode == comment ]]; then
                  [[ -z $rest ]] && expect=skip
                  break
                fi
                ;;
              b)
                if [[ $mode == body ]]; then
                  if [[ -z $rest ]]; then
                    expect=body
                  else
                    rest=$(append_footer_text "$rest" "$footer"; printf x)
                    rest=${rest%x}
                    arg="-${prefix}b${rest}"
                  fi
                  break
                fi
                ;;
              F)
                if [[ $mode == body ]]; then
                  if [[ -z $rest ]]; then
                    expect="body-file"
                  else
                    ensure_footer_tmp
                    tmp=$(mktemp "$footer_tmp_dir/body.XXXXXX")
                    if append_footer_to_file "$rest" "$footer" "$tmp"; then
                      arg="-${prefix}F${tmp}"
                    fi
                  fi
                  break
                fi
                ;;
              c)
                if [[ $mode == comment ]]; then
                  if [[ -z $rest ]]; then
                    expect=comment
                  else
                    rest=$(append_footer_text "$rest" "$footer"; printf x)
                    rest=${rest%x}
                    arg="-${prefix}c${rest}"
                  fi
                  break
                fi
                ;;
            esac
          done
          args+=("$arg")
          continue
          ;;
      esac
    fi
    args+=("$arg")
  done

  run_agent_with_args "${args[@]}"
}

rewrite_api_body_field() {
  local flag=$1 spec=$2 footer=$3
  if [[ $spec != body=* ]]; then
    REWRITTEN_FIELD=$spec
    return 0
  fi
  local raw=${spec#body=}
  if [[ $flag == magic && $raw == @* ]]; then
    local fsrc=${raw#@}
    ensure_footer_tmp
    local tmp
    tmp=$(mktemp "$footer_tmp_dir/body.XXXXXX")
    if append_footer_to_file "$fsrc" "$footer" "$tmp"; then
      REWRITTEN_FIELD="body=@$tmp"
      return 0
    fi
    REWRITTEN_FIELD=$spec
    return 0
  fi
  local updated
  updated=$(append_footer_text "$raw" "$footer"; printf x)
  updated=${updated%x}
  REWRITTEN_FIELD="body=$updated"
}

exec_as_agent_api_with_footer() {
  local owner=$1 rest=$2
  shift 2
  local footer=""
  if [[ $rest != */reactions ]] && should_append_footer "$owner"; then
    footer=$(build_footer || true)
  fi
  if [[ -z $footer ]]; then
    exec_as_agent "$@"
  fi

  local -a args=("$1")
  local expect="" end_of_flags=0 arg tmp="" REWRITTEN_FIELD="" cluster prefix frest i ch
  for arg in "${@:2}"; do
    if [[ -n $expect ]]; then
      case $expect in
        raw-field)
          rewrite_api_body_field raw "$arg" "$footer"
          arg=$REWRITTEN_FIELD
          ;;
        magic-field)
          rewrite_api_body_field magic "$arg" "$footer"
          arg=$REWRITTEN_FIELD
          ;;
        input)
          ensure_footer_tmp
          tmp=$(mktemp "$footer_tmp_dir/body.XXXXXX")
          if append_footer_to_json_file "$arg" "$footer" "$tmp"; then
            arg=$tmp
          fi
          ;;
        skip) ;;
      esac
      args+=("$arg")
      expect=""
      continue
    fi
    if ((!end_of_flags)); then
      case $arg in
        --)
          end_of_flags=1
          args+=("$arg")
          continue
          ;;
        --help | --help=true)
          exec_as_agent "$@"
          ;;
        -X | --method | --hostname | --cache | -H | --header | -q | --jq | -p | --preview | -t | --template)
          expect=skip
          args+=("$arg")
          continue
          ;;
        -f | --raw-field)
          expect="raw-field"
          args+=("$arg")
          continue
          ;;
        -F | --field)
          expect="magic-field"
          args+=("$arg")
          continue
          ;;
        --input)
          expect=input
          args+=("$arg")
          continue
          ;;
        --raw-field=*)
          rewrite_api_body_field raw "${arg#--raw-field=}" "$footer"
          args+=("--raw-field=$REWRITTEN_FIELD")
          continue
          ;;
        --field=*)
          rewrite_api_body_field magic "${arg#--field=}" "$footer"
          args+=("--field=$REWRITTEN_FIELD")
          continue
          ;;
        --input=*)
          local fval=${arg#--input=}
          ensure_footer_tmp
          tmp=$(mktemp "$footer_tmp_dir/body.XXXXXX")
          if append_footer_to_json_file "$fval" "$footer" "$tmp"; then
            arg="--input=$tmp"
          fi
          args+=("$arg")
          continue
          ;;
        --*)
          args+=("$arg")
          continue
          ;;
        -?*)
          cluster=${arg#-}
          for ((i = 0; i < ${#cluster}; i = i + 1)); do
            ch=${cluster:i:1}
            prefix=${cluster:0:i}
            frest=${cluster:i+1}
            case $ch in
              i) ;;
              X | H | q | p | t)
                [[ -z $frest ]] && expect=skip
                break
                ;;
              f)
                if [[ -z $frest ]]; then
                  expect="raw-field"
                else
                  rewrite_api_body_field raw "$frest" "$footer"
                  arg="-${prefix}f${REWRITTEN_FIELD}"
                fi
                break
                ;;
              F)
                if [[ -z $frest ]]; then
                  expect="magic-field"
                else
                  rewrite_api_body_field magic "$frest" "$footer"
                  arg="-${prefix}F${REWRITTEN_FIELD}"
                fi
                break
                ;;
              *) break ;;
            esac
          done
          args+=("$arg")
          continue
          ;;
      esac
    fi
    args+=("$arg")
  done

  run_agent_with_args "${args[@]}"
}

resolve_owner() {
  local arg flag_repo="" next="" end_of_flags=0
  for arg in "${@:3}"; do
    if [[ -n $next ]]; then
      [[ $next == repo ]] && flag_repo=$arg
      next=""
      continue
    fi
    if [[ $arg =~ ^https?://[^/]+/([^/]+/[^/]+)/(issues|pull)/[0-9]+ ]]; then
      agent_repo_owner "${BASH_REMATCH[1]}"
      return 0
    fi
    if ((!end_of_flags)); then
      case $arg in
        --) end_of_flags=1 ;;
        --help | --help=true) return 0 ;;
        -R | --repo) next=repo ;;
        -b | --body | -F | --body-file) next=skip ;;
        -t | --title | -l | --label | -a | --assignee | -m | --milestone | -p | --project | -T | --template)
          [[ $1 == issue ]] && next=skip
          ;;
        --repo=*) flag_repo=${arg#--repo=} ;;
        -R?*) flag_repo=${arg#-R} ;;
        *) ;;
      esac
    fi
  done
  agent_repo_owner "$flag_repo"
}

pr_review_skip() {
  local arg expect_val=0 end_of_flags=0 cluster i ch
  for arg in "${@:3}"; do
    if ((expect_val)); then
      expect_val=0
      continue
    fi
    if ((end_of_flags)); then
      continue
    fi
    case $arg in
      --) end_of_flags=1 ;;
      --help | --help=true) return 0 ;;
      -a | --approve | --approve=true) return 0 ;;
      --approve=false) ;;
      -b | --body | -F | --body-file | -R | --repo) expect_val=1 ;;
      --body=* | --body-file=* | --repo=*) ;;
      --*) ;;
      -?*)
        cluster=${arg#-}
        for ((i = 0; i < ${#cluster}; i = i + 1)); do
          ch=${cluster:i:1}
          if [[ $ch == a ]]; then
            return 0
          fi
          if [[ $ch == b || $ch == F || $ch == R ]]; then
            if ((i == ${#cluster} - 1)); then
              expect_val=1
            fi
            break
          fi
        done
        ;;
    esac
  done
  return 1
}

route_issue_lifecycle() {
  local arg expect_val="" end_of_flags=0 flag_repo="" target=""
  for arg in "${@:3}"; do
    if [[ $expect_val == repo ]]; then
      flag_repo=$arg
      expect_val=""
      continue
    fi
    if [[ $expect_val == skip ]]; then
      expect_val=""
      continue
    fi
    if ((!end_of_flags)); then
      case $arg in
        --)
          end_of_flags=1
          continue
          ;;
        --help | --help=true) return 0 ;;
        -R | --repo)
          expect_val=repo
          continue
          ;;
        --repo=*)
          flag_repo=${arg#--repo=}
          continue
          ;;
        -R?*)
          flag_repo=${arg#-R}
          continue
          ;;
        -c | --comment | -r | --reason | --duplicate-of)
          expect_val=skip
          continue
          ;;
        --comment=* | --reason=* | --duplicate-of=* | -c?* | -r?*)
          continue
          ;;
        -*)
          continue
          ;;
      esac
    fi
    if [[ -z $target ]]; then
      target=$arg
    fi
  done

  [[ -n $target ]] || return 0

  local owner
  if [[ $target =~ ^https?://[^/]+/([^/]+/[^/]+)/issues/[0-9]+ ]]; then
    flag_repo=${BASH_REMATCH[1]}
  fi
  owner=$(agent_repo_owner "$flag_repo")
  is_target_owner "$owner" || return 0

  local view_args=("$target")
  if [[ -n $flag_repo && ! $target =~ ^https?:// ]]; then
    view_args+=(-R "$flag_repo")
  fi
  local author
  author=$(gh issue view "${view_args[@]}" --json author --jq .author.login 2>/dev/null || true)
  if is_authored_by_agent "$author"; then
    exec_as_agent_with_footer "$owner" comment "$@"
  fi
}

api_endpoint_mode() {
  local method=$1 rest=$2
  case $method in
    POST)
      if [[ $rest =~ ^pulls/[0-9]+/comments(/[0-9]+/replies)?$ ]] \
        || [[ $rest =~ ^pulls/[0-9]+/reviews$ ]] \
        || [[ $rest =~ ^issues(/[0-9]+/comments)?$ ]] \
        || [[ $rest =~ ^commits/[^/]+/comments$ ]] \
        || [[ $rest =~ ^(issues|issues/comments|pulls/comments|comments)/[0-9]+/reactions$ ]]; then
        echo direct
      fi
      ;;
    PATCH | DELETE)
      if [[ $rest =~ ^(pulls/comments|issues/comments|comments)/[0-9]+$ ]]; then
        echo author
      fi
      ;;
  esac
}

route_api() {
  local arg expect_val="" end_of_flags=0
  local method="" has_body=0 hostname="" endpoint=""
  local cluster i ch
  for arg in "${@:2}"; do
    if [[ $expect_val == method ]]; then
      method=$arg
      expect_val=""
      continue
    fi
    if [[ $expect_val == hostname ]]; then
      hostname=$arg
      expect_val=""
      continue
    fi
    if [[ $expect_val == skip ]]; then
      expect_val=""
      continue
    fi
    if ((!end_of_flags)); then
      case $arg in
        --)
          end_of_flags=1
          continue
          ;;
        --help | --help=true) return 0 ;;
        -X | --method)
          expect_val=method
          continue
          ;;
        --method=*)
          method=${arg#--method=}
          continue
          ;;
        --hostname)
          expect_val=hostname
          continue
          ;;
        --hostname=*)
          hostname=${arg#--hostname=}
          continue
          ;;
        -f | --raw-field | -F | --field | --input)
          has_body=1
          expect_val=skip
          continue
          ;;
        --raw-field=* | --field=* | --input=*)
          has_body=1
          continue
          ;;
        --cache | -H | --header | -q | --jq | -p | --preview | -t | --template)
          expect_val=skip
          continue
          ;;
        --*)
          continue
          ;;
        -?*)
          cluster=${arg#-}
          for ((i = 0; i < ${#cluster}; i = i + 1)); do
            ch=${cluster:i:1}
            case $ch in
              i) ;;
              X)
                if ((i == ${#cluster} - 1)); then
                  expect_val=method
                else
                  method=${cluster:i+1}
                fi
                break
                ;;
              f | F)
                has_body=1
                if ((i == ${#cluster} - 1)); then
                  expect_val=skip
                fi
                break
                ;;
              H | q | p | t)
                if ((i == ${#cluster} - 1)); then
                  expect_val=skip
                fi
                break
                ;;
              *) break ;;
            esac
          done
          continue
          ;;
      esac
    fi
    if [[ -z $endpoint ]]; then
      endpoint=$arg
    fi
  done

  [[ -n $endpoint ]] || return 0
  if [[ -n $hostname && ${hostname,,} != "github.com" ]]; then
    return 0
  fi

  if [[ -z $method ]]; then
    if ((has_body)); then
      method=POST
    else
      method=GET
    fi
  fi
  method=${method^^}

  local path=${endpoint%%\?*}
  path=${path#https://api.github.com/}
  path=${path#/}
  path=${path%/}
  [[ $path =~ ^repos/([^/]+)/([^/]+)/(.+)$ ]] || return 0
  local raw_owner=${BASH_REMATCH[1]} raw_repo=${BASH_REMATCH[2]}
  local rest=${BASH_REMATCH[3]}

  local mode
  mode=$(api_endpoint_mode "$method" "$rest")
  [[ -n $mode ]] || return 0

  local owner current=${GH_REPO-}
  if [[ $raw_owner == "{owner}" || $raw_owner == ":owner" ]]; then
    raw_owner=""
  fi
  if [[ $raw_repo == "{repo}" || $raw_repo == ":repo" ]]; then
    raw_repo=""
  fi
  if [[ -z $raw_owner && -z $raw_repo ]]; then
    owner=$(agent_repo_owner)
  else
    if [[ -z $raw_owner || -z $raw_repo ]]; then
      current=${current:-$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null)} || return 0
      raw_owner=${raw_owner:-$(owner_of_repo "$current")}
      raw_repo=${raw_repo:-${current##*/}}
    fi
    owner=$(agent_repo_owner "$raw_owner/$raw_repo")
  fi
  is_target_owner "$owner" || return 0

  if [[ $mode == direct ]]; then
    exec_as_agent_api_with_footer "$owner" "$rest" "$@"
  fi

  local comment_author
  comment_author=$(gh api "$path" --jq .user.login 2>/dev/null || true)
  if is_authored_by_agent "$comment_author"; then
    if [[ $method == PATCH ]]; then
      exec_as_agent_api_with_footer "$owner" "$rest" "$@"
    else
      exec_as_agent "$@"
    fi
  fi
}

if [[ ${1-} == api ]]; then
  route_api "$@"
else
  case "${1-} ${2-}" in
    "issue create" | "issue new" | "issue comment" | "pr comment")
      owner=$(resolve_owner "$@")
      if is_target_owner "$owner"; then
        exec_as_agent_with_footer "$owner" body "$@"
      fi
      ;;
    "pr review")
      if ! pr_review_skip "$@"; then
        owner=$(resolve_owner "$@")
        if is_target_owner "$owner"; then
          exec_as_agent_with_footer "$owner" body "$@"
        fi
      fi
      ;;
    "issue close" | "issue reopen")
      route_issue_lifecycle "$@"
      ;;
  esac
fi

exec gh "$@"
