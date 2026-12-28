#!/usr/bin/env bash
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
hook="$here/hook.sh"
git_bin=$(command -v git)
python_bin=$(command -v python3)
base_path="$(dirname "$git_bin"):$(dirname "$python_bin"):/usr/bin:/bin"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

global_cfg="$work/gitconfig"
cat >"$global_cfg" <<EOF
[user]
	name = Test User
	email = test@example.com
[init]
	defaultBranch = main
[hook "agent-co-authored-by"]
	event = prepare-commit-msg
	command = $hook
EOF

pass=0
fail=0

assert_eq() {
  local name=$1 want=$2 got=$3
  if [[ "$got" == "$want" ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$name" "$want" "$got" >&2
  fi
}

assert_contains() {
  local name=$1 needle=$2 haystack=$3
  if [[ "$haystack" == *"$needle"* ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL %s\n  missing: %s\n  in:\n%s\n' "$name" "$needle" "$haystack" >&2
  fi
}

assert_not_contains() {
  local name=$1 needle=$2 haystack=$3
  if [[ "$haystack" != *"$needle"* ]]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL %s\n  unexpected: %s\n  in:\n%s\n' "$name" "$needle" "$haystack" >&2
  fi
}

init_repo() {
  local dir=$1
  mkdir -p "$dir"
  env -i PATH="$base_path" HOME="$work/empty-home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$global_cfg" \
    git -C "$dir" init -q
}

commit_in_repo() {
  local dir=$1 msg=$2
  shift 2
  printf '%s\n' "$RANDOM-$msg" >>"$dir/file.txt"
  env -i PATH="$base_path" HOME="$work/empty-home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$global_cfg" \
    "$@" git -C "$dir" add file.txt
  env -i PATH="$base_path" HOME="$work/empty-home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$global_cfg" \
    "$@" git -C "$dir" commit -q -m "$msg"
  env -i PATH="$base_path" HOME="$work/empty-home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$global_cfg" \
    git -C "$dir" log -1 --format=%B
}

mkdir -p "$work/empty-home"

coexist_sess="$work/coexist-session.jsonl"
printf '{"type":"message","message":{"role":"assistant","provider":"antigravity","model":"gemini-4-neon"}}\n' >"$coexist_sess"
repo1="$work/repo-coexist"
init_repo "$repo1"
cat >"$repo1/.git/hooks/prepare-commit-msg" <<'EOF'
#!/bin/sh
printf '\nLocal-Hook: preserved\n' >>"$1"
EOF
chmod +x "$repo1/.git/hooks/prepare-commit-msg"
body=$(commit_in_repo "$repo1" "feat: coexist" \
  AGENT_HARNESS=omp \
  OMP_VERSION=19.8.14 \
  PI_SESSION_ID=sess-coexist \
  PI_TOOL_CALL_ID=call-coexist \
  PI_SESSION_FILE="$coexist_sess")
assert_contains "coexist: config hook trailer" "Co-Authored-By: gemini-4-neon <hakase@ooooo.space>" "$body"
assert_contains "coexist: generated-by" "Generated-By: omp 19.8.14" "$body"
assert_contains "coexist: repo local hook ran" "Local-Hook: preserved" "$body"
hooks_path=$(env -i PATH="$base_path" HOME="$work/empty-home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$global_cfg" \
  git -C "$repo1" config --get core.hooksPath || true)
assert_eq "coexist: core.hooksPath unset" "" "$hooks_path"

pi_agent_dir="$work/pi-agent"
mkdir -p "$pi_agent_dir/cache/provider-models"
cat >"$pi_agent_dir/models-store.json" <<'EOF'
{
  "anthropic": {
    "models": [
      { "id": "claude-fable-5", "name": "Claude Fable 5" }
    ]
  }
}
EOF
cat >"$pi_agent_dir/models.json" <<'EOF'
{
  "providers": {
    "mp": {
      "modelOverrides": {
        "manual/model-1": { "name": "Manual Override Name" }
      }
    }
  }
}
EOF
cat >"$pi_agent_dir/cache/provider-models/mp.json" <<'EOF'
{
  "version": 1,
  "models": [
    { "id": "manual/model-1", "name": "Cache Name Should Lose" },
    { "id": "codex/gpt-6.3-astra", "name": "GPT 6.3 Astra" }
  ]
}
EOF
cat >"$pi_agent_dir/cache/provider-models/listprov.json" <<'EOF'
[
  { "id": "fast-1", "name": "Fast One" }
]
EOF
cat >"$pi_agent_dir/cache/provider-models/cpa.json" <<'EOF'
{
  "version": 1,
  "models": [
    { "id": "workbuddy/glm-5.3" }
  ]
}
EOF
cat >"$pi_agent_dir/cache/models-registry.json" <<'EOF'
{
  "etag": "v1",
  "data": {
    "zai": {
      "models": {
        "glm-5.3": {
          "id": "glm-5.3",
          "name": "GLM-5.3"
        }
      }
    }
  }
}
EOF
cat >"$pi_agent_dir/settings.json" <<'EOF'
{
  "coAuthor": { "email": "pi-bot@example.com" }
}
EOF
repo2="$work/repo-pi"
init_repo "$repo2"
body=$(commit_in_repo "$repo2" "feat: pi display name" \
  PI_CODING_AGENT_DIR="$pi_agent_dir" \
  PI_SESSION_ID=sess-pi-1 \
  PI_PROVIDER=anthropic \
  PI_MODEL=claude-fable-5 \
  PI_VERSION=1.12.0)
assert_contains "pi: display name over id" "Co-Authored-By: Claude Fable 5 <pi-bot@example.com>" "$body"
assert_contains "pi: generated-by" "Generated-By: pi 1.12.0" "$body"

body=$(commit_in_repo "$repo2" "feat: pi dynamic provider-models dict cache" \
  PI_CODING_AGENT_DIR="$pi_agent_dir" \
  PI_SESSION_ID=sess-pi-2 \
  PI_PROVIDER=mp \
  PI_MODEL=codex/gpt-6.3-astra \
  PI_VERSION=1.12.0)
assert_contains "pi: provider-models dict display name" "Co-Authored-By: GPT 6.3 Astra <pi-bot@example.com>" "$body"

body=$(commit_in_repo "$repo2" "feat: pi dynamic provider-models list cache" \
  PI_CODING_AGENT_DIR="$pi_agent_dir" \
  PI_SESSION_ID=sess-pi-3 \
  PI_PROVIDER=listprov \
  PI_MODEL=fast-1 \
  PI_VERSION=1.12.0)
assert_contains "pi: provider-models list display name" "Co-Authored-By: Fast One <pi-bot@example.com>" "$body"

body=$(commit_in_repo "$repo2" "feat: pi manual models.json beats cache" \
  PI_CODING_AGENT_DIR="$pi_agent_dir" \
  PI_SESSION_ID=sess-pi-4 \
  PI_PROVIDER=mp \
  PI_MODEL=manual/model-1 \
  PI_VERSION=1.12.0)
assert_contains "pi: manual models.json wins over cache" "Co-Authored-By: Manual Override Name <pi-bot@example.com>" "$body"

body=$(commit_in_repo "$repo2" "feat: pi models-registry fallback without AUTO suffix" \
  PI_CODING_AGENT_DIR="$pi_agent_dir" \
  PI_SESSION_ID=sess-pi-5 \
  PI_PROVIDER=cpa \
  PI_MODEL=workbuddy/glm-5.3 \
  PI_VERSION=1.12.0)
assert_contains "pi: models-registry fallback name" "Co-Authored-By: GLM-5.3 <pi-bot@example.com>" "$body"
assert_not_contains "pi: models-registry no AUTO suffix" "(AUTO)" "$body"

omp_agent_dir="$work/omp-agent"
omp_sess_dir="$omp_agent_dir/sessions/-repo-omp"
mkdir -p "$omp_sess_dir"
cat >"$omp_agent_dir/config.yml" <<'EOF'
coAuthor:
  email: omp-bot@example.com
EOF
"$python_bin" - "$omp_agent_dir/models.db" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute(
    "CREATE TABLE model_cache ("
    "provider_id TEXT NOT NULL, "
    "materialization_policy TEXT NOT NULL DEFAULT '', "
    "updated_at INTEGER NOT NULL, "
    "models TEXT NOT NULL, "
    "PRIMARY KEY (provider_id, materialization_policy))"
)
con.execute(
    "INSERT INTO model_cache(provider_id, updated_at, models) VALUES (?, ?, ?)",
    (
        "antigravity:models-v1",
        100,
        json.dumps([{"id": "gemini-4-neon", "name": "Gemini 4 Neon"}]),
    ),
)
con.commit()
con.close()
PY
omp_sess_file="$omp_sess_dir/session-1.jsonl"
cat >"$omp_sess_file" <<'EOF'
{"type":"model_change","model":"antigravity/gemini-4-neon"}
{"type":"message","message":{"role":"assistant","provider":"antigravity","model":"gemini-4-neon","content":[{"type":"toolCall","id":"call-1"}]}}
EOF
repo3="$work/repo-omp"
init_repo "$repo3"
body=$(commit_in_repo "$repo3" "feat: omp db display" \
  PI_SESSION_ID=sess-omp-1 \
  PI_TOOL_CALL_ID=call-1 \
  PI_SESSION_FILE="$omp_sess_file" \
  OMP_VERSION=19.8.14)
assert_contains "omp: db display name" "Co-Authored-By: Gemini 4 Neon <omp-bot@example.com>" "$body"
assert_contains "omp: generated-by" "Generated-By: omp 19.8.14" "$body"

omp_sess_fallback="$omp_sess_dir/session-fallback.jsonl"
cat >"$omp_sess_fallback" <<'EOF'
{"type":"model_change","model":"unknown-prov/bare-model-99"}
EOF
body=$(commit_in_repo "$repo3" "feat: omp fallback id" \
  PI_SESSION_ID=sess-omp-2 \
  PI_TOOL_CALL_ID=call-2 \
  PI_SESSION_FILE="$omp_sess_fallback")
assert_contains "omp: fallback bare model_id" "Co-Authored-By: bare-model-99 <omp-bot@example.com>" "$body"
assert_contains "omp: generated-by without version" "Generated-By: omp" "$body"

omp_branch_sess="$omp_sess_dir/session-branched.jsonl"
cat >"$omp_branch_sess" <<'EOF'
{"type":"message","message":{"role":"assistant","provider":"antigravity","model":"gemini-4-neon","content":[{"type":"toolCall","id":"call-commit-branch"}]}}
{"type":"message","message":{"role":"assistant","provider":"other","model":"trailing-other-model","content":[{"type":"toolCall","id":"call-other-branch"}]}}
EOF
body=$(commit_in_repo "$repo3" "feat: omp exact toolCallId match" \
  OMPCODE=1 \
  CLAUDECODE=1 \
  PI_SESSION_ID=sess-branch \
  PI_TOOL_CALL_ID=call-commit-branch \
  PI_SESSION_FILE="$omp_branch_sess" \
  OMP_VERSION=19.8.14)
assert_contains "omp: exact toolCallId hits non-tail branch" "Co-Authored-By: Gemini 4 Neon <omp-bot@example.com>" "$body"
assert_not_contains "omp: exact toolCallId ignores trailing branch" "trailing-other-model" "$body"

body=$(commit_in_repo "$repo3" "feat: omp prelude-commit fallback" \
  OMPCODE=1 \
  PI_SESSION_ID=sess-branch \
  PI_TOOL_CALL_ID=prelude-commit-42 \
  PI_SESSION_FILE="$omp_branch_sess" \
  OMP_VERSION=19.8.14)
assert_contains "omp: prelude-commit uses tail model" "Co-Authored-By: trailing-other-model <omp-bot@example.com>" "$body"

omp_huge_branch_sess="$omp_sess_dir/session-huge-branched.jsonl"
"$python_bin" - "$omp_huge_branch_sess" <<'PY'
import json, sys
with open(sys.argv[1], "w", encoding="utf-8") as fp:
    fp.write(
        json.dumps(
            {
                "type": "message",
                "message": {
                    "role": "assistant",
                    "provider": "antigravity",
                    "model": "gemini-4-neon",
                    "content": [{"type": "toolCall", "id": "call-deep-origin"}],
                },
            }
        )
        + "\n"
    )
    pad = "z" * 4096
    for i in range(1200):
        fp.write(
            json.dumps(
                {
                    "type": "message",
                    "message": {
                        "role": "assistant",
                        "provider": "other",
                        "model": "trailing-other-model",
                        "content": [{"type": "text", "text": f"{i}-{pad}"}],
                    },
                }
            )
            + "\n"
        )
PY
body=$(commit_in_repo "$repo3" "feat: omp toolCallId beyond 4MiB" \
  OMPCODE=1 \
  PI_SESSION_ID=sess-huge-branch \
  PI_TOOL_CALL_ID=call-deep-origin \
  PI_SESSION_FILE="$omp_huge_branch_sess" \
  OMP_VERSION=19.8.14)
assert_contains "omp: toolCallId >4MiB still hits origin model" "Co-Authored-By: Gemini 4 Neon <omp-bot@example.com>" "$body"
assert_not_contains "omp: toolCallId >4MiB ignores trailing branch" "trailing-other-model" "$body"

body=$(commit_in_repo "$repo3" $'feat: omp with existing co-author\n\nCo-Authored-By: Alice <alice@example.com>' \
  OMPCODE=1 \
  CLAUDECODE=1 \
  PI_SESSION_ID=sess-omp-cc \
  PI_TOOL_CALL_ID=call-1 \
  PI_SESSION_FILE="$omp_sess_file" \
  OMP_VERSION=19.8.14)
assert_contains "omp+CLAUDECODE: keeps existing co-author" "Co-Authored-By: Alice <alice@example.com>" "$body"
assert_contains "omp+CLAUDECODE: still appends omp co-author" "Co-Authored-By: Gemini 4 Neon <omp-bot@example.com>" "$body"
assert_contains "omp+CLAUDECODE: writes omp generated-by" "Generated-By: omp 19.8.14" "$body"

repo4="$work/repo-skip"
init_repo "$repo4"
body=$(commit_in_repo "$repo4" "chore: human terminal")
assert_not_contains "skip human: no co-author" "Co-Authored-By:" "$body"
assert_not_contains "skip human: no generated-by" "Generated-By:" "$body"

body=$(commit_in_repo "$repo4" "chore: human with OPENAI_MODEL" \
  OPENAI_MODEL=gpt-4o \
  ANTHROPIC_MODEL=claude-3-7-sonnet \
  GEMINI_MODEL=gemini-2.5-pro)
assert_not_contains "skip human ambient models: no co-author" "Co-Authored-By:" "$body"
assert_not_contains "skip human ambient models: no generated-by" "Generated-By:" "$body"

body=$(commit_in_repo "$repo4" "chore: omp bang with ambient models" \
  AGENT_HARNESS=omp \
  OMPCODE=1 \
  CLAUDECODE=1 \
  OPENAI_MODEL=gpt-4o \
  ANTHROPIC_MODEL=claude-3-7-sonnet \
  PI_SESSION_ID=sess-omp-bang \
  PI_SESSION_FILE="$omp_sess_file")
assert_not_contains "skip omp !: no co-author" "Co-Authored-By:" "$body"
assert_not_contains "skip omp !: no generated-by" "Generated-By:" "$body"

body=$(commit_in_repo "$repo4" "chore: pi bang with ambient models" \
  AGENT_HARNESS=pi \
  OPENAI_MODEL=gpt-4o \
  PI_CODING_AGENT_DIR="$pi_agent_dir" \
  PI_SESSION_ID=sess-pi-bang)
assert_not_contains "skip pi !: no co-author" "Co-Authored-By:" "$body"

body=$(commit_in_repo "$repo4" "chore: omp no-session with ambient models" \
  AGENT_HARNESS=omp \
  OMPCODE=1 \
  CLAUDECODE=1 \
  ANTHROPIC_MODEL=claude-3-7-sonnet \
  PI_SESSION_ID=sess-nosess \
  PI_TOOL_CALL_ID=call-nosess)
assert_not_contains "skip omp --no-session: no co-author" "Co-Authored-By:" "$body"
assert_not_contains "skip omp --no-session: no unknown" "unknown" "$body"

repo5="$work/repo-claude"
init_repo "$repo5"
body=$(commit_in_repo "$repo5" "feat: claude auto" \
  CLAUDECODE=1 \
  ANTHROPIC_MODEL=claude-sonnet-4-6 \
  CLAUDE_CODE_VERSION=2.1.358)
assert_contains "claude: writes co-author" "Co-Authored-By: claude-sonnet-4-6 <hakase@ooooo.space>" "$body"
assert_contains "claude: writes generated-by" "Generated-By: claude 2.1.358" "$body"

body=$(commit_in_repo "$repo5" $'feat: claude existing\n\nCo-Authored-By: Claude <noreply@anthropic.com>' \
  CLAUDECODE=1 \
  ANTHROPIC_MODEL=claude-sonnet-4-6 \
  CLAUDE_CODE_VERSION=2.1.358)
co_count=$(printf '%s\n' "$body" | grep -ci '^Co-Authored-By:' || true)
assert_eq "claude: skip duplicate co-author" "1" "$co_count"
assert_not_contains "claude: skip generated-by when existing co-author" "Generated-By:" "$body"

repo6="$work/repo-version"
init_repo "$repo6"
fake_mise="$work/mise-data"
mkdir -p "$fake_mise/installs/npm-oh-my-pi-pi-coding-agent/19.9.1"
ln -s "./19.9.1" "$fake_mise/installs/npm-oh-my-pi-pi-coding-agent/latest"
body=$(commit_in_repo "$repo6" "feat: mise latest symlink" \
  MISE_DATA_DIR="$fake_mise" \
  AGENT_HARNESS=omp \
  PI_SESSION_ID=sess-ver-1 \
  PI_TOOL_CALL_ID=call-ver-1 \
  PI_SESSION_FILE="$coexist_sess")
assert_contains "version: mise latest symlink" "Generated-By: omp 19.9.1" "$body"

fake_sec="$work/sec-wrappers"
fake_shims="$work/shims"
fake_real="$work/real-pkg"
mkdir -p "$fake_sec" "$fake_shims" "$fake_real"
printf '#!/bin/sh\nexit 0\n' >"$fake_sec/pi"
printf '#!/bin/sh\nexit 0\n' >"$fake_shims/pi"
printf '#!/bin/sh\nexit 0\n' >"$fake_real/pi"
chmod +x "$fake_sec/pi" "$fake_shims/pi" "$fake_real/pi"
cat >"$fake_real/package.json" <<'EOF'
{"name": "pi-coding-agent", "version": "1.14.2"}
EOF
body=$(commit_in_repo "$repo6" "feat: sibling package.json" \
  PATH="$fake_sec:$fake_shims:$fake_real:$base_path" \
  PI_SESSION_ID=sess-pi-ver \
  PI_PROVIDER=anthropic \
  PI_MODEL=claude-test)
assert_contains "version: real bin sibling package.json" "Generated-By: pi 1.14.2" "$body"

repo7="$work/repo-sanitize"
init_repo "$repo7"
body=$(commit_in_repo "$repo7" "feat: sanitize" \
  AGENT_HARNESS=$'codex\nEvil: injected' \
  AGENT_HARNESS_VERSION=$'1.0\r\nFake: bad' \
  AGENT_MODEL_NAME=$'Model A\nSigned-off-by: Evil' \
  PI_CO_AUTHORED_BY_EMAIL=$'bot@example.com\r\nX: y')
assert_contains "sanitize: flattened co-author" "Co-Authored-By: Model A Signed-off-by: Evil <bot@example.com X: y>" "$body"
assert_contains "sanitize: flattened generated-by" "Generated-By: codex Evil: injected 1.0 Fake: bad" "$body"
assert_not_contains "sanitize: no injected Signed-off-by header" $'\nSigned-off-by:' "$body"

msg_file="$work/idempotent-msg.txt"
printf 'feat: idempotent\n' >"$msg_file"
env -i PATH="$base_path" HOME="$work/empty-home" \
  AGENT_HARNESS=omp OMP_VERSION=19.8.14 \
  PI_SESSION_ID=sess-idem PI_TOOL_CALL_ID=call-idem PI_SESSION_FILE="$coexist_sess" \
  "$hook" "$msg_file"
env -i PATH="$base_path" HOME="$work/empty-home" \
  AGENT_HARNESS=omp OMP_VERSION=19.8.14 \
  PI_SESSION_ID=sess-idem PI_TOOL_CALL_ID=call-idem PI_SESSION_FILE="$coexist_sess" \
  "$hook" "$msg_file"
content=$(cat "$msg_file")
co_count=$(printf '%s\n' "$content" | grep -c '^Co-Authored-By: gemini-4-neon <hakase@ooooo.space>$' || true)
gen_count=$(printf '%s\n' "$content" | grep -c '^Generated-By: omp 19.8.14$' || true)
assert_eq "idempotent: single co-author" "1" "$co_count"
assert_eq "idempotent: single generated-by" "1" "$gen_count"

repo8a="$work/repo-concurrent-a"
repo8b="$work/repo-concurrent-b"
init_repo "$repo8a"
init_repo "$repo8b"
sess_a="$omp_sess_dir/concurrent-a.jsonl"
sess_b="$omp_sess_dir/concurrent-b.jsonl"
printf '{"type":"message","message":{"role":"assistant","provider":"p1","model":"model-alpha"}}\n' >"$sess_a"
printf '{"type":"message","message":{"role":"assistant","provider":"p2","model":"model-beta"}}\n' >"$sess_b"
out_a="$work/out-a.txt"
out_b="$work/out-b.txt"
commit_in_repo "$repo8a" "feat: concurrent a" \
  PI_SESSION_ID=sess-a PI_TOOL_CALL_ID=call-a PI_SESSION_FILE="$sess_a" >"$out_a" &
pid_a=$!
commit_in_repo "$repo8b" "feat: concurrent b" \
  PI_SESSION_ID=sess-b PI_TOOL_CALL_ID=call-b PI_SESSION_FILE="$sess_b" >"$out_b" &
pid_b=$!
wait "$pid_a"
wait "$pid_b"
body_a=$(cat "$out_a")
body_b=$(cat "$out_b")
assert_contains "concurrent a: model-alpha" "Co-Authored-By: model-alpha <omp-bot@example.com>" "$body_a"
assert_not_contains "concurrent a: no model-beta" "model-beta" "$body_a"
assert_contains "concurrent b: model-beta" "Co-Authored-By: model-beta <omp-bot@example.com>" "$body_b"
assert_not_contains "concurrent b: no model-alpha" "model-alpha" "$body_b"

sb_xdg_data="$work/sb-xdg-data"
sb_config_dir="$work/sb-config"
mkdir -p "$sb_xdg_data/omp/sessions/proj" "$sb_config_dir/.omp/agent"
cat >"$sb_config_dir/.omp/agent/config.yml" <<'EOF'
coAuthor:
  email: sb-bot@example.com
EOF
cat >"$sb_config_dir/.omp/agent/models.yml" <<'EOF'
providers:
  cpa:
    modelOverrides:
      qwenworkcn/pro:
        name: GLM-5.2
EOF
"$python_bin" - "$sb_xdg_data/omp/models.db" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute(
    "CREATE TABLE model_cache ("
    "provider_id TEXT NOT NULL, "
    "materialization_policy TEXT NOT NULL DEFAULT '', "
    "updated_at INTEGER NOT NULL, "
    "models TEXT NOT NULL, "
    "PRIMARY KEY (provider_id, materialization_policy))"
)
con.execute(
    "INSERT INTO model_cache(provider_id, updated_at, models) VALUES (?, ?, ?)",
    (
        "mp:models-v1",
        200,
        json.dumps([{"id": "db-model-1", "name": "DB Display Model"}]),
    ),
)
con.commit()
con.close()
PY
sb_sess_yml="$sb_xdg_data/omp/sessions/proj/large.jsonl"
"$python_bin" - "$sb_sess_yml" <<'PY'
import json, sys
with open(sys.argv[1], "w", encoding="utf-8") as fp:
    fp.write(json.dumps({"type": "model_change", "model": "cpa/qwenworkcn/pro"}) + "\n")
    pad = "x" * 2000
    for i in range(200):
        fp.write(json.dumps({"type": "message", "message": {"role": "user", "text": f"{i}-{pad}"}}) + "\n")
PY
sb_sess_db="$sb_xdg_data/omp/sessions/proj/db-hit.jsonl"
printf '{"type":"message","message":{"role":"assistant","provider":"mp","model":"db-model-1"}}\n' >"$sb_sess_db"
sb_layer="$work/sb-mise-layer"
mkdir -p "$sb_layer/data/installs/npm-oh-my-pi-pi-coding-agent/19.10.0"
ln -s "./19.10.0" "$sb_layer/data/installs/npm-oh-my-pi-pi-coding-agent/latest"
repo9="$work/repo-sandbox-split"
init_repo "$repo9"
body=$(commit_in_repo "$repo9" "feat: sandbox split config models.yml and large tail" \
  XDG_DATA_HOME="$sb_xdg_data" \
  SB_CONFIG_DIR="$sb_config_dir" \
  SB_MISE_LAYER="$sb_layer" \
  OMPCODE=1 \
  PI_SESSION_ID=sess-sb-1 \
  PI_TOOL_CALL_ID=call-sb-1 \
  PI_SESSION_FILE="$sb_sess_yml")
assert_contains "sandbox split: models.yml + config.yml email + large tail" "Co-Authored-By: GLM-5.2 <sb-bot@example.com>" "$body"
assert_contains "sandbox split: sb mise layer version" "Generated-By: omp 19.10.0" "$body"

body=$(commit_in_repo "$repo9" "feat: sandbox split data models.db + config email" \
  XDG_DATA_HOME="$sb_xdg_data" \
  SB_CONFIG_DIR="$sb_config_dir" \
  OMPCODE=1 \
  PI_SESSION_ID=sess-sb-2 \
  PI_TOOL_CALL_ID=call-sb-2 \
  PI_SESSION_FILE="$sb_sess_db")
assert_contains "sandbox split: models.db display + config.yml email" "Co-Authored-By: DB Display Model <sb-bot@example.com>" "$body"

repo10="$work/repo-python-isolated"
init_repo "$repo10"
body=$(commit_in_repo "$repo10" "feat: broken PYTHONHOME does not break commit" \
  PYTHONHOME=/nonexistent \
  PYTHONPATH=/nonexistent \
  AGENT_HARNESS=omp \
  OMP_VERSION=19.8.14 \
  PI_SESSION_ID=sess-pyiso \
  PI_TOOL_CALL_ID=call-pyiso \
  PI_SESSION_FILE="$coexist_sess")
assert_contains "python -I: succeeds despite broken PYTHONHOME" "Co-Authored-By: gemini-4-neon <hakase@ooooo.space>" "$body"

broken_py="$work/broken-python"
printf '#!/bin/sh\nexit 127\n' >"$broken_py"
chmod +x "$broken_py"
body=$(commit_in_repo "$repo10" "feat: broken python binary never blocks commit" \
  AGENT_CO_AUTHOR_PYTHON="$broken_py" \
  AGENT_HARNESS=omp \
  PI_SESSION_ID=sess-pyfail \
  PI_TOOL_CALL_ID=call-pyfail \
  PI_SESSION_FILE="$coexist_sess")
assert_contains "hook resilience: commit succeeds on python failure" "feat: broken python binary never blocks commit" "$body"
assert_not_contains "hook resilience: no trailer on python failure" "Co-Authored-By:" "$body"

printf 'PASS: %d, FAIL: %d\n' "$pass" "$fail"
((fail == 0))
