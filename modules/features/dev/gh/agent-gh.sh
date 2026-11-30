: "${AGENT_GH_OWNER:?}"

[[ -n ${AGENT_GITHUB_TOKEN-} ]] || exec gh "$@"

owner_of_repo() {
  [[ $1 == */* ]] || return 0
  local head=${1%/*}
  echo "${head##*/}"
}

is_target_owner() {
  local owner=$1
  [[ -n $owner && ${owner,,} == "${AGENT_GH_OWNER,,}" ]]
}

resolve_current_repo_owner() {
  if [[ -n ${GH_REPO-} ]]; then
    owner_of_repo "$GH_REPO"
  else
    gh repo view --json owner --jq .owner.login 2>/dev/null || true
  fi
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

resolve_owner() {
  local arg flag_repo="" next=0 end_of_flags=0
  for arg in "${@:3}"; do
    if ((next)); then
      flag_repo=$arg
      next=0
      continue
    fi
    if [[ $arg =~ ^https?://[^/]+/([^/]+)/[^/]+/(issues|pull)/[0-9]+ ]]; then
      echo "${BASH_REMATCH[1]}"
      return 0
    fi
    if ((!end_of_flags)); then
      case $arg in
        --) end_of_flags=1 ;;
        --help | --help=true) return 0 ;;
        -R | --repo) next=1 ;;
        --repo=*) flag_repo=${arg#--repo=} ;;
        -R?*) flag_repo=${arg#-R} ;;
        *) ;;
      esac
    fi
  done
  if [[ -n $flag_repo ]]; then
    owner_of_repo "$flag_repo"
  else
    resolve_current_repo_owner
  fi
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

  local owner=""
  if [[ $target =~ ^https?://[^/]+/([^/]+)/[^/]+/issues/[0-9]+ ]]; then
    owner=${BASH_REMATCH[1]}
  elif [[ -n $flag_repo ]]; then
    owner=$(owner_of_repo "$flag_repo")
  else
    owner=$(resolve_current_repo_owner)
  fi
  is_target_owner "$owner" || return 0

  local view_args=("$target")
  if [[ -n $flag_repo && ! $target =~ ^https?:// ]]; then
    view_args+=(-R "$flag_repo")
  fi
  local author
  author=$(gh issue view "${view_args[@]}" --json author --jq .author.login 2>/dev/null || true)
  if is_authored_by_agent "$author"; then
    exec_as_agent "$@"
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
  local raw_owner=${BASH_REMATCH[1]}
  local rest=${BASH_REMATCH[3]}

  local mode
  mode=$(api_endpoint_mode "$method" "$rest")
  [[ -n $mode ]] || return 0

  local owner
  if [[ $raw_owner == "{owner}" || $raw_owner == ":owner" ]]; then
    owner=$(resolve_current_repo_owner)
  else
    owner=$raw_owner
  fi
  is_target_owner "$owner" || return 0

  if [[ $mode == direct ]]; then
    exec_as_agent "$@"
  fi

  local comment_author
  comment_author=$(gh api "$path" --jq .user.login 2>/dev/null || true)
  if is_authored_by_agent "$comment_author"; then
    exec_as_agent "$@"
  fi
}

if [[ ${1-} == api ]]; then
  route_api "$@"
else
  case "${1-} ${2-}" in
    "issue create" | "issue new" | "issue comment" | "pr comment")
      owner=$(resolve_owner "$@")
      if is_target_owner "$owner"; then
        exec_as_agent "$@"
      fi
      ;;
    "pr review")
      if ! pr_review_skip "$@"; then
        owner=$(resolve_owner "$@")
        if is_target_owner "$owner"; then
          exec_as_agent "$@"
        fi
      fi
      ;;
    "issue close" | "issue reopen")
      route_issue_lifecycle "$@"
      ;;
  esac
fi

exec gh "$@"
