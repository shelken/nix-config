#!/usr/bin/env bash
set -euo pipefail
((BASH_VERSINFO[0] >= 4)) || { echo "需要 bash 4 以上（agent-gh.sh 用了 \${var,,}）" >&2; exit 2; }

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"

cat >"$work/bin/gh" <<'EOF'
#!/usr/bin/env bash
if [[ "${1-} ${2-}" == "repo view" ]]; then
  echo view >>"$FAKE_LOG"
  [[ -n ${FAKE_VIEW_FAIL-} ]] && exit 1
  if [[ $3 == --json ]]; then
    echo "${FAKE_VIEW_OWNER-} ${FAKE_PRIVATE-false}"
  else
    repo=${3#github.com/}
    echo "${repo%/*} $([[ ${repo#*/} == private ]] && echo true || echo false)"
  fi
  exit 0
fi
if [[ "${1-} ${2-}" == "issue view" ]]; then
  echo "issue-view:$*" >>"$FAKE_LOG"
  [[ -n ${FAKE_ISSUE_FAIL-} ]] && exit 1
  echo "${FAKE_ISSUE_AUTHOR-}"
  exit 0
fi
if [[ "${1-}" == "api" && "${2-}" == "user" && "${3-}" == "--jq" && "${4-}" == ".login" ]]; then
  echo "api-user:${GH_TOKEN-<unset>}" >>"$FAKE_LOG"
  [[ -n ${FAKE_USER_FAIL-} ]] && exit 1
  echo "${FAKE_AGENT_LOGIN-}"
  exit 0
fi
if [[ "${1-}" == "api" && "${3-}" == "--jq" && "${4-}" == ".user.login" ]]; then
  echo "api-comment:${2-}" >>"$FAKE_LOG"
  [[ -n ${FAKE_COMMENT_FAIL-} ]] && exit 1
  echo "${FAKE_COMMENT_AUTHOR-}"
  exit 0
fi
prev=""
for a in "$@"; do
  if [[ ( $prev == -F || $prev == --body-file || $prev == --input ) && $a != - && -r $a && ! -d $a ]]; then
    echo "FILE:$a=$(cat "$a")"
  elif [[ $prev == -F || $prev == --field ]] && [[ $a == body=@* && ${a#body=@} != - && -r ${a#body=@} ]]; then
    echo "API_FILE:${a#body=@}=$(cat "${a#body=@}")"
  elif [[ $a == --body-file=* && ${a#--body-file=} != - && -r ${a#--body-file=} ]]; then
    echo "FILE:${a#--body-file=}=$(cat "${a#--body-file=}")"
  fi
  prev=$a
done
echo "TOKEN=${GH_TOKEN-<unset>} ARGS=$*"
EOF
chmod +x "$work/bin/gh"

pass=0
fail=0

check() {
  local name=$1 want=$2 got
  shift 2
  local envs=()
  while [[ $1 != -- ]]; do
    envs+=("$1")
    shift
  done
  shift
  : >"$work/log"
  got=$(env -i PATH="$work/bin:/usr/bin:/bin" FAKE_LOG="$work/log" AGENT_GH_OWNER=shelken \
    "${envs[@]}" "$BASH" -euo pipefail "$here/agent-gh.sh" "$@" </dev/null 2>&1) || true
  if [[ $got == "$want" ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$name" "$want" "$got"
  fi
}

check_no_log() {
  local name=$1
  shift
  local envs=()
  while [[ $1 != -- ]]; do
    envs+=("$1")
    shift
  done
  shift
  : >"$work/log"
  env -i PATH="$work/bin:/usr/bin:/bin" FAKE_LOG="$work/log" AGENT_GH_OWNER=shelken \
    "${envs[@]}" "$BASH" -euo pipefail "$here/agent-gh.sh" "$@" >/dev/null
  if [[ -s $work/log ]]; then
    fail=$((fail + 1))
    printf 'FAIL %s\n  unexpected log: %s\n' "$name" "$(tr '\n' ';' <"$work/log")"
  else
    pass=$((pass + 1))
  fi
}

agent() { echo "TOKEN=agent-secret ARGS=$*"; }
plain() { echo "TOKEN=<unset> ARGS=$*"; }
T=AGENT_GITHUB_TOKEN=agent-secret
E=AGENT_HARNESS=pi
V=FAKE_VIEW_OWNER=none
U=FAKE_AGENT_LOGIN=hakase98

check "私仓创建保留本人身份和原文" "$(plain issue create -R shelken/private -b hi)" $T $E -- issue create -R shelken/private -b hi
check "私仓正文链接不改变目标" "$(plain issue create -R shelken/private -b https://github.com/shelken/x/issues/1)" $T $E -- issue create -R shelken/private -b https://github.com/shelken/x/issues/1
check "私仓 PR 链接优先" "$(plain pr review https://github.com/shelken/private/pull/2 -c)" $T $E GH_REPO=shelken/x -- pr review https://github.com/shelken/private/pull/2 -c
check "当前私仓" "$(plain issue comment 1 -b hi)" $T $E FAKE_VIEW_OWNER=shelken FAKE_PRIVATE=true -- issue comment 1 -b hi
check "私仓关闭 agent 的 issue" "$(plain issue close 1)" $T $E $U GH_REPO=shelken/private FAKE_ISSUE_AUTHOR=hakase98 -- issue close 1
check "私仓 API 创建" "$(plain api repos/shelken/private/issues -f body=hi)" $T $E -- api repos/shelken/private/issues -f body=hi
check "私仓 API 占位符" "$(plain api -X DELETE 'repos/{owner}/{repo}/comments/42')" $T $E $U GH_REPO=shelken/private FAKE_COMMENT_AUTHOR=hakase98 -- api -X DELETE 'repos/{owner}/{repo}/comments/42'
check "显式本人仓库查询失败保持 agent" "$(agent issue create -R shelken/x)" $T $E FAKE_VIEW_FAIL=1 -- issue create -R shelken/x

check "issue create -R" "$(agent issue create -R shelken/x -t a)" $T $E $V -- issue create -R shelken/x -t a
check "issue new 别名" "$(agent issue new -R shelken/x)" $T $E $V -- issue new -R shelken/x
check "issue comment -R" "$(agent "issue comment 1 -R shelken/x -b hi"$'\n\n''<sub>pi</sub>')" $T $E $V -- issue comment 1 -R shelken/x -b hi
check "pr comment --repo" "$(agent "pr comment 3 --repo shelken/x -b hi"$'\n\n''<sub>pi</sub>')" $T $E $V -- pr comment 3 --repo shelken/x -b hi
check "--repo=值" "$(agent pr comment 3 --repo=shelken/x)" $T $E $V -- pr comment 3 --repo=shelken/x
check "-R紧跟值" "$(agent pr comment 3 -Rshelken/x)" $T $E $V -- pr comment 3 -Rshelken/x
check "带主机名" "$(agent pr comment 3 -R github.com/shelken/x)" $T $E $V -- pr comment 3 -R github.com/shelken/x
check "owner 大小写不敏感" "$(agent pr comment 3 -R SHELKEN/x)" $T $E $V -- pr comment 3 -R SHELKEN/x

check "别人的仓库 -R" "$(plain issue create -R other/x)" $T $E $V -- issue create -R other/x
check "仓库名含 owner 字样" "$(plain pr comment 1 -R other/shelken)" $T $E $V -- pr comment 1 -R other/shelken

check "GH_REPO 命中" "$(agent pr comment 3)" $T $E $V GH_REPO=shelken/x -- pr comment 3
check "GH_REPO 不命中" "$(plain pr comment 3)" $T $E $V GH_REPO=other/x -- pr comment 3
check "-R 优先于 GH_REPO" "$(plain pr comment 3 -R other/x)" $T $E $V GH_REPO=shelken/x -- pr comment 3 -R other/x
check "链接命中" "$(agent "issue comment https://github.com/shelken/x/issues/1 -b hi"$'\n\n''<sub>pi</sub>')" $T $E $V -- issue comment https://github.com/shelken/x/issues/1 -b hi
check "PR 链接不命中" "$(plain pr comment https://github.com/other/x/pull/2 -b hi)" $T $E $V -- pr comment https://github.com/other/x/pull/2 -b hi
check "链接优先于 -R" "$(agent pr comment https://github.com/shelken/x/pull/2 -R other/x)" $T $E $V -- pr comment https://github.com/shelken/x/pull/2 -R other/x
check "当前目录命中" "$(agent issue create -t a)" $T $E FAKE_VIEW_OWNER=shelken -- issue create -t a
check "当前目录不命中" "$(plain issue create -t a)" $T $E FAKE_VIEW_OWNER=other -- issue create -t a
check "当前目录解析失败时原样交给 gh" "$(plain issue create -t a)" $T $E FAKE_VIEW_FAIL=1 -- issue create -t a
check "有 token 但 owner 为空：原样放行" "$(plain issue create -t a)" $T $E FAKE_VIEW_OWNER= -- issue create -t a

check "pr create 不换" "$(plain pr create -R shelken/x)" $T $E $V -- pr create -R shelken/x
check "issue edit 不换" "$(plain issue edit 1 -R shelken/x -t new)" $T $E $V -- issue edit 1 -R shelken/x -t new
check "无参数" "$(plain)" $T $E $V --
check "只有一个参数" "$(plain issue)" $T $E $V -- issue

check "pr review --comment 命中" "$(agent "pr review 1 -R shelken/x -c -b hi"$'\n\n''<sub>pi</sub>')" $T $E $V -- pr review 1 -R shelken/x -c -b hi
check "pr review --request-changes 命中" "$(agent "pr review 1 -R shelken/x -r -b fix"$'\n\n''<sub>pi</sub>')" $T $E $V -- pr review 1 -R shelken/x -r -b fix
check "pr review 无模式标志命中" "$(agent pr review 1 -R shelken/x)" $T $E $V -- pr review 1 -R shelken/x
check "pr review 链接命中" "$(agent pr review https://github.com/shelken/x/pull/5 -c)" $T $E $V -- pr review https://github.com/shelken/x/pull/5 -c
check "pr review 他人仓库不换" "$(plain pr review 1 -R other/x -c)" $T $E $V -- pr review 1 -R other/x -c
check "pr review -a 不换" "$(plain pr review 1 -R shelken/x -a)" $T $E $V -- pr review 1 -R shelken/x -a
check "pr review --approve 不换" "$(plain pr review 1 -R shelken/x --approve)" $T $E $V -- pr review 1 -R shelken/x --approve
check "pr review --approve=true 不换" "$(plain pr review 1 -R shelken/x --approve=true)" $T $E $V -- pr review 1 -R shelken/x --approve=true
check "pr review --approve=false 命中" "$(agent pr review 1 -R shelken/x --approve=false -c)" $T $E $V -- pr review 1 -R shelken/x --approve=false -c
check "pr review 组合短参数 -ab 不换" "$(plain pr review 1 -R shelken/x -ab lgtm)" $T $E $V -- pr review 1 -R shelken/x -ab lgtm
check "pr review 正文含 -a 命中" "$(agent "pr review 1 -R shelken/x -b -a"$'\n\n''<sub>pi</sub>')" $T $E $V -- pr review 1 -R shelken/x -b -a

check "issue close 作者是 agent（带 -c）" "$(agent "issue close 1 -R shelken/x -c hi"$'\n\n''<sub>pi</sub>')" $T $E $V $U FAKE_ISSUE_AUTHOR=hakase98 -- issue close 1 -R shelken/x -c hi
check "issue close 作者是 agent（不带 -c，大小写不敏感）" "$(agent issue close 1 -R shelken/x)" $T $E $V $U FAKE_ISSUE_AUTHOR=Hakase98 -- issue close 1 -R shelken/x
check "issue close 作者不是 agent" "$(plain issue close 1 -R shelken/x -c hi)" $T $E $V $U FAKE_ISSUE_AUTHOR=shelken -- issue close 1 -R shelken/x -c hi
check "issue close 链接目标命中" "$(agent "issue close https://github.com/shelken/x/issues/1 -c hi"$'\n\n''<sub>pi</sub>')" $T $E $V $U FAKE_ISSUE_AUTHOR=hakase98 -- issue close https://github.com/shelken/x/issues/1 -c hi
check "issue close -c 含外部链接不误判" "$(agent "issue close -c https://github.com/other/y/issues/9"$'\n\n''<sub>pi</sub> 1 -R shelken/x')" $T $E $V $U FAKE_ISSUE_AUTHOR=hakase98 -- issue close -c https://github.com/other/y/issues/9 1 -R shelken/x
check "issue close 他人仓库不换" "$(plain issue close 1 -R other/x)" $T $E $V $U FAKE_ISSUE_AUTHOR=hakase98 -- issue close 1 -R other/x
check "issue close 查 issue 失败回落" "$(plain issue close 1 -R shelken/x)" $T $E $V $U FAKE_ISSUE_FAIL=1 -- issue close 1 -R shelken/x
check "issue close 查 agent 身份失败回落" "$(plain issue close 1 -R shelken/x)" $T $E $V FAKE_USER_FAIL=1 FAKE_ISSUE_AUTHOR=hakase98 -- issue close 1 -R shelken/x
check "issue reopen 作者是 agent" "$(agent issue reopen 1 -R shelken/x)" $T $E $V $U FAKE_ISSUE_AUTHOR=hakase98 -- issue reopen 1 -R shelken/x
check "issue reopen 作者不是 agent" "$(plain issue reopen 1 -R shelken/x)" $T $E $V $U FAKE_ISSUE_AUTHOR=shelken -- issue reopen 1 -R shelken/x

check "api POST PR 评审回复" "$(agent "api -X POST repos/shelken/x/pulls/327/comments/100/replies -F body=hi"$'\n\n''<sub>pi</sub>')" $T $E $V -- api -X POST repos/shelken/x/pulls/327/comments/100/replies -F body=hi
check "api 隐式 POST（-f）PR 行内评论" "$(agent "api repos/shelken/x/pulls/327/comments -f body=hi"$'\n\n''<sub>pi</sub>')" $T $E $V -- api repos/shelken/x/pulls/327/comments -f body=hi
check "api 隐式 POST（--input）带前导斜杠" "$(agent api /repos/shelken/x/issues/1/comments --input body.json)" $T $E $V -- api /repos/shelken/x/issues/1/comments --input body.json
check "api 小写 post 建 issue" "$(agent api -X post repos/shelken/x/issues -f title=a)" $T $E $V -- api -X post repos/shelken/x/issues -f title=a
check "api --method=POST 发 PR 评审" "$(agent api --method=POST repos/shelken/x/pulls/1/reviews -f event=COMMENT)" $T $E $V -- api --method=POST repos/shelken/x/pulls/1/reviews -f event=COMMENT
check "api POST commit 评论" "$(agent "api repos/shelken/x/commits/abc123/comments -f body=hi"$'\n\n''<sub>pi</sub>')" $T $E $V -- api repos/shelken/x/commits/abc123/comments -f body=hi
check "api POST issue reaction" "$(agent api repos/shelken/x/issues/1/reactions -f content=+1)" $T $E $V -- api repos/shelken/x/issues/1/reactions -f content=+1
check "api POST comment reaction" "$(agent api repos/shelken/x/pulls/comments/9/reactions -f content=heart)" $T $E $V -- api repos/shelken/x/pulls/comments/9/reactions -f content=heart
check "api {owner} 占位符经 GH_REPO 命中" "$(agent "api repos/{owner}/{repo}/issues/1/comments -f body=hi"$'\n\n''<sub>pi</sub>')" $T $E $V GH_REPO=shelken/x -- api 'repos/{owner}/{repo}/issues/1/comments' -f body=hi
check "api :owner 占位符经当前仓库命中" "$(agent "api repos/:owner/:repo/pulls/1/comments/2/replies -F body=hi"$'\n\n''<sub>pi</sub>')" $T $E FAKE_VIEW_OWNER=shelken -- api repos/:owner/:repo/pulls/1/comments/2/replies -F body=hi
check "api {owner} 不命中" "$(plain api 'repos/{owner}/{repo}/issues/1/comments' -f body=hi)" $T $E $V GH_REPO=other/x -- api 'repos/{owner}/{repo}/issues/1/comments' -f body=hi
check "api 完整 URL 与 query 参数" "$(agent "api https://api.github.com/repos/shelken/x/issues/1/comments?foo=1 -f body=hi"$'\n\n''<sub>pi</sub>')" $T $E $V -- api https://api.github.com/repos/shelken/x/issues/1/comments?foo=1 -f body=hi
check "api 组合短参数 -iXPOST" "$(agent api -iXPOST repos/shelken/x/issues/1/comments)" $T $E $V -- api -iXPOST repos/shelken/x/issues/1/comments
check "api 组合短参数 -iF" "$(agent "api -iF body=hi"$'\n\n''<sub>pi</sub>'" repos/shelken/x/issues/1/comments")" $T $E $V -- api -iF body=hi repos/shelken/x/issues/1/comments
check "api -- 后跟端点" "$(agent api -X POST -- repos/shelken/x/issues/1/comments)" $T $E $V -- api -X POST -- repos/shelken/x/issues/1/comments
check "api 他人仓库不换" "$(plain api -X POST repos/other/x/issues/1/comments -f body=hi)" $T $E $V -- api -X POST repos/other/x/issues/1/comments -f body=hi
check "api 默认 GET 不换" "$(plain api repos/shelken/x/issues/1/comments)" $T $E $V -- api repos/shelken/x/issues/1/comments
check "api 显式 GET 带 -f 不换" "$(plain api -X GET repos/shelken/x/issues/1/comments -f per_page=10)" $T $E $V -- api -X GET repos/shelken/x/issues/1/comments -f per_page=10
check "api 白名单外 PUT 仓库配置不换" "$(plain api -X PUT repos/:owner/:repo/actions/permissions/workflow -f default_workflow_permissions=read)" $T $E FAKE_VIEW_OWNER=shelken -- api -X PUT repos/:owner/:repo/actions/permissions/workflow -f default_workflow_permissions=read
check "api 白名单外 POST merges 不换" "$(plain api -X POST repos/shelken/x/merges -f base=main)" $T $E $V -- api -X POST repos/shelken/x/merges -f base=main
check "api 白名单外 PATCH issue 不换" "$(plain api -X PATCH repos/shelken/x/issues/1 -f state=closed)" $T $E $V -- api -X PATCH repos/shelken/x/issues/1 -f state=closed
check "api graphql 不换" "$(plain api graphql -f query=mutation)" $T $E $V -- api graphql -f query=mutation
check "api 非 github.com 不换" "$(plain api --hostname ghe.example.com -X POST repos/shelken/x/issues/1/comments -f body=hi)" $T $E $V -- api --hostname ghe.example.com -X POST repos/shelken/x/issues/1/comments -f body=hi

check "api PATCH PR 评审评论（作者是 agent）" "$(agent "api -X PATCH repos/shelken/x/pulls/comments/42 -F body=hi"$'\n\n''<sub>pi</sub>')" $T $E $V $U FAKE_COMMENT_AUTHOR=hakase98 -- api -X PATCH repos/shelken/x/pulls/comments/42 -F body=hi
check "api PATCH PR 评审评论（作者不是 agent）" "$(plain api -X PATCH repos/shelken/x/pulls/comments/42 -F body=@-)" $T $E $V $U FAKE_COMMENT_AUTHOR=shelken -- api -X PATCH repos/shelken/x/pulls/comments/42 -F body=@-
check "api DELETE issue 评论（作者是 agent）" "$(agent api -X DELETE repos/shelken/x/issues/comments/42)" $T $E $V $U FAKE_COMMENT_AUTHOR=hakase98 -- api -X DELETE repos/shelken/x/issues/comments/42
check "api DELETE commit 评论（占位符 + 作者是 agent）" "$(agent api -X DELETE 'repos/{owner}/{repo}/comments/42')" $T $E $V $U GH_REPO=shelken/x FAKE_COMMENT_AUTHOR=hakase98 -- api -X DELETE 'repos/{owner}/{repo}/comments/42'
check "api PATCH 查评论作者失败回落" "$(plain api -X PATCH repos/shelken/x/pulls/comments/42 -F body=@-)" $T $E $V $U FAKE_COMMENT_FAIL=1 -- api -X PATCH repos/shelken/x/pulls/comments/42 -F body=@-

check_no_log "未命中命令不调 gh repo view" $T $E -- pr list
check_no_log "pr review -a 不调 gh repo view" $T $E -- pr review 1 -a
check_no_log "pr review --help 不调 gh repo view" $T $E -- pr review --help
check_no_log "issue close 他人仓库不查作者" $T $E $U FAKE_ISSUE_AUTHOR=hakase98 -- issue close 1 -R other/x
check_no_log "api GET 不调 gh repo view" $T $E -- api 'repos/{owner}/{repo}/issues/1/comments'
check_no_log "api 白名单外写请求不调 gh repo view" $T $E -- api -X PUT repos/:owner/:repo/actions/permissions/workflow -f a=1
check_no_log "api graphql 不调 gh repo view" $T $E -- api graphql -f query=mutation
check_no_log "api PATCH 他人仓库不查评论作者" $T $E $U FAKE_COMMENT_AUTHOR=hakase98 -- api -X PATCH repos/other/x/pulls/comments/42 -F body=@-
check_no_log "api --help 不调 gh repo view" $T $E -- api --help

check "token 缺失时放行" "$(plain issue create -R shelken/x)" $E $V -- issue create -R shelken/x
check "token 为空时放行" "$(plain pr comment 1 -R shelken/x)" AGENT_GITHUB_TOKEN= $E $V -- pr comment 1 -R shelken/x
check "token 缺失时 api 放行" "$(plain api -X POST repos/shelken/x/issues/1/comments -f body=hi)" $E $V -- api -X POST repos/shelken/x/issues/1/comments -f body=hi
check_no_log "没有 token 时不调 gh repo view" $E FAKE_VIEW_OWNER=shelken -- issue create -t a
check_no_log "没有 token 时 issue close 不查作者" $E FAKE_VIEW_OWNER=shelken -- issue close 1

check "有 token 但无 agent 环境标记时跳过" "$(plain issue create -R shelken/x)" $T $V -- issue create -R shelken/x
check "仅有 SEC_RUN 与终端变量时跳过" "$(plain pr comment 1 -R shelken/x)" $T $V SEC_RUN_LOADED=1 KITTY_WINDOW_ID=1 HC_TERMINAL_ID=h1 HERDR_PANE_ID=r1 TERN_PANE=t1 TERM_PROGRAM=kitty -- pr comment 1 -R shelken/x
check_no_log "无 agent 环境标记时不调 gh repo view" $T FAKE_VIEW_OWNER=shelken -- issue create -t a
check "AGENT_SANDBOX 宿主名命中" "$(agent pr comment 1 -R shelken/x)" $T AGENT_SANDBOX=yuuko $V -- pr comment 1 -R shelken/x
check "SB_DATA_DIR 兜底命中" "$(agent pr comment 1 -R shelken/x)" $T SB_DATA_DIR=/data $V -- pr comment 1 -R shelken/x
check "PASEO_AGENT_ID 兜底命中" "$(agent pr comment 1 -R shelken/x)" $T PASEO_AGENT_ID=a1 $V -- pr comment 1 -R shelken/x
check "ANTIGRAVITY_CONVERSATION_ID 兜底命中" "$(agent pr comment 1 -R shelken/x)" $T ANTIGRAVITY_CONVERSATION_ID=c1 $V -- pr comment 1 -R shelken/x

check "footer: 沙箱 omp@yuuko" "$(agent "pr comment 1 -R shelken/x -b hi"$'\n\n''<sub>omp · sandbox: yuuko</sub>')" $T AGENT_HARNESS=omp AGENT_SANDBOX=yuuko $V -- pr comment 1 -R shelken/x -b hi
check "footer: 宿主 paseo + pi" "$(agent "pr comment 1 -R shelken/x -b hi"$'\n\n''<sub>pi · paseo</sub>')" $T AGENT_HARNESS=pi PASEO_AGENT_ID=a1 $V -- pr comment 1 -R shelken/x -b hi
check "footer: 仅 ANTIGRAVITY_CONVERSATION_ID" "$(agent "pr comment 1 -R shelken/x -b hi"$'\n\n''<sub>agy</sub>')" $T ANTIGRAVITY_CONVERSATION_ID=c1 $V -- pr comment 1 -R shelken/x -b hi
check "footer: 仅 SB_DATA_DIR" "$(agent "pr comment 1 -R shelken/x -b hi"$'\n\n''<sub>sandbox</sub>')" $T SB_DATA_DIR=/data $V -- pr comment 1 -R shelken/x -b hi
check "footer: AGENT_GH_FOOTER_OWNERS 为空时关闭" "$(agent pr comment 1 -R shelken/x -b hi)" $T $E AGENT_GH_FOOTER_OWNERS= $V -- pr comment 1 -R shelken/x -b hi
check "footer: 其他 owner 默认不加" "$(plain pr comment 1 -R other/x -b hi)" $T $E AGENT_GH_OWNER=shelken $V -- pr comment 1 -R other/x -b hi
check "footer: AGENT_GH_FOOTER_OWNERS 不含目标时跳过" "$(agent pr comment 1 -R shelken/x -b hi)" $T $E AGENT_GH_FOOTER_OWNERS=other $V -- pr comment 1 -R shelken/x -b hi
check "footer: AGENT_GH_FOOTER_OWNERS=* 生效" "$(agent "pr comment 1 -R shelken/x -b hi"$'\n\n''<sub>pi</sub>')" $T $E AGENT_GH_FOOTER_OWNERS='*' $V -- pr comment 1 -R shelken/x -b hi
check "footer: 已含 sub footer 不重复追加" "$(agent "pr comment 1 -R shelken/x -b hi"$'\n\n''<sub>pi</sub>')" $T AGENT_HARNESS=omp AGENT_SANDBOX=yuuko $V -- pr comment 1 -R shelken/x -b $'hi\n\n<sub>pi</sub>'
check "footer: 空正文不追加" "$(agent "pr comment 1 -R shelken/x -b ")" $T $E $V -- pr comment 1 -R shelken/x -b ""
check "footer: --body= 写法" "$(agent "pr comment 1 -R shelken/x --body=hi"$'\n\n''<sub>pi</sub>')" $T $E $V -- pr comment 1 -R shelken/x --body=hi
check "footer: api reactions 不追加" "$(agent api repos/shelken/x/issues/1/reactions -f content=+1)" $T $E $V -- api repos/shelken/x/issues/1/reactions -f content=+1
check "footer: api raw-field @literal 不当文件读取" "$(agent "api repos/shelken/x/issues/1/comments -f body=@note"$'\n\n''<sub>pi</sub>')" $T $E $V -- api repos/shelken/x/issues/1/comments -f body=@note
check "footer: api 紧跟写法 -Fbody=hi" "$(agent "api repos/shelken/x/issues/1/comments -Fbody=hi"$'\n\n''<sub>pi</sub>')" $T $E $V -- api repos/shelken/x/issues/1/comments -Fbody=hi
check "footer: api 紧跟写法 -fbody=hi" "$(agent "api repos/shelken/x/issues/1/comments -fbody=hi"$'\n\n''<sub>pi</sub>')" $T $E $V -- api repos/shelken/x/issues/1/comments -fbody=hi
check "footer: pr review 组合短参 -cb" "$(agent "pr review 1 -R shelken/x -cb hi"$'\n\n''<sub>pi</sub>')" $T $E $V -- pr review 1 -R shelken/x -cb hi
check "footer: pr review 组合短参 -rb" "$(agent "pr review 1 -R shelken/x -rb fix"$'\n\n''<sub>pi</sub>')" $T $E $V -- pr review 1 -R shelken/x -rb fix
check "footer: issue create 跳过 -t 的值 -b" "$(agent "issue create -t -b -b hi"$'\n\n''<sub>pi</sub> -R shelken/x')" $T $E $V -- issue create -t -b -b hi -R shelken/x
check "footer: api 跳过 -H 的值" "$(agent "api -H -fbody=x repos/shelken/x/issues/1/comments -f body=hi"$'\n\n''<sub>pi</sub>')" $T $E $V -- api -H -fbody=x repos/shelken/x/issues/1/comments -f body=hi
check "footer: 清洗 AGENT_HARNESS 与 AGENT_SANDBOX" "$(agent "pr comment 1 -R shelken/x -b hi"$'\n\n''<sub>pisubfake · sandbox: yuuko_1.ab</sub>')" $T AGENT_HARNESS=$'pi</sub>\nfake' AGENT_SANDBOX=$'yuuko_1.a<b>' $V -- pr comment 1 -R shelken/x -b hi
check "footer: body-file 为目录时原样透传" "$(agent "pr comment 1 -R shelken/x -F $work")" $T $E $V -- pr comment 1 -R shelken/x -F "$work"

printf 'from file\n' >"$work/body.md"
got_file=$(env -i PATH="$work/bin:/usr/bin:/bin" FAKE_LOG="$work/log" AGENT_GH_OWNER=shelken $T $E $V \
  "$BASH" -euo pipefail "$here/agent-gh.sh" pr comment 1 -R shelken/x -F "$work/body.md" 2>&1)
if [[ $got_file == *"from file"$'\n\n'"<sub>pi</sub>"* && $(cat "$work/body.md") == "from file" ]]; then
  pass=$((pass + 1))
else
  fail=$((fail + 1))
  printf 'FAIL footer: -F 文件追加且不改原文件\n  got: %s\n  src: %s\n' "$got_file" "$(cat "$work/body.md")"
fi

got_stdin=$(printf 'from stdin' | env -i PATH="$work/bin:/usr/bin:/bin" FAKE_LOG="$work/log" AGENT_GH_OWNER=shelken $T AGENT_HARNESS=omp AGENT_SANDBOX=yuuko $V \
  "$BASH" -euo pipefail "$here/agent-gh.sh" pr comment 1 -R shelken/x --body-file - 2>&1)
if [[ $got_stdin == *"from stdin"$'\n\n'"<sub>omp · sandbox: yuuko</sub>"* ]]; then
  pass=$((pass + 1))
else
  fail=$((fail + 1))
  printf 'FAIL footer: --body-file - 读取 stdin 追加\n  got: %s\n' "$got_stdin"
fi

got_api_stdin=$(printf 'review reply' | env -i PATH="$work/bin:/usr/bin:/bin" FAKE_LOG="$work/log" AGENT_GH_OWNER=shelken $T $E $V \
  "$BASH" -euo pipefail "$here/agent-gh.sh" api -X POST repos/shelken/x/pulls/1/comments/2/replies -F body=@- 2>&1)
if [[ $got_api_stdin == *"review reply"$'\n\n'"<sub>pi</sub>"* ]]; then
  pass=$((pass + 1))
else
  fail=$((fail + 1))
  printf 'FAIL footer: api -F body=@- 读取 stdin 追加\n  got: %s\n' "$got_api_stdin"
fi

if command -v jq >/dev/null 2>&1; then
  printf '{"body":"json body"}\n' >"$work/body.json"
  got_json=$(env -i PATH="$work/bin:$(dirname "$(command -v jq)"):/usr/bin:/bin" FAKE_LOG="$work/log" AGENT_GH_OWNER=shelken $T $E $V \
    "$BASH" -euo pipefail "$here/agent-gh.sh" api /repos/shelken/x/issues/1/comments --input "$work/body.json" 2>&1)
  if [[ $got_json == *'json body\n\n<sub>pi</sub>'* && $(cat "$work/body.json") == '{"body":"json body"}' ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL footer: api --input JSON 追加且不改原文件\n  got: %s\n' "$got_json"
  fi

  got_json_stdin=$(printf '{"body":"stdin json"}\n' | env -i PATH="$work/bin:$(dirname "$(command -v jq)"):/usr/bin:/bin" FAKE_LOG="$work/log" AGENT_GH_OWNER=shelken $T $E $V \
    "$BASH" -euo pipefail "$here/agent-gh.sh" api /repos/shelken/x/issues/1/comments --input - 2>&1)
  if [[ $got_json_stdin == *'stdin json\n\n<sub>pi</sub>'* ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL footer: api --input - 读取 stdin JSON 追加\n  got: %s\n' "$got_json_stdin"
  fi

  got_json_stdin_nobody=$(printf '{"title":"no body"}\n' | env -i PATH="$work/bin:$(dirname "$(command -v jq)"):/usr/bin:/bin" FAKE_LOG="$work/log" AGENT_GH_OWNER=shelken $T $E $V \
    "$BASH" -euo pipefail "$here/agent-gh.sh" api /repos/shelken/x/issues/1/comments --input - 2>&1)
  if [[ $got_json_stdin_nobody == *'{"title":"no body"}'* && $got_json_stdin_nobody != *'<sub>'* ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL footer: api --input - 无 body 时保留原 JSON\n  got: %s\n' "$got_json_stdin_nobody"
  fi
fi

printf '%d 通过，%d 失败\n' "$pass" "$fail"
((fail == 0))
