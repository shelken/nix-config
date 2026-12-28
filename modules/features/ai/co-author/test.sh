#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
HOOK_SH="$SCRIPT_DIR/hook.sh"
CO_AUTHOR_PY="$SCRIPT_DIR/co_author.py"

PASS=0
FAIL=0

TMP_ROOT=$(mktemp -d)
trap 'rm -rf "$TMP_ROOT"' EXIT

GIT_BIN=$(command -v git)
PYTHON_BIN=$(command -v python3)
BASE_PATH=$(dirname "$GIT_BIN"):$(dirname "$PYTHON_BIN"):/usr/bin:/bin

assert_contains() {
  local name="$1" haystack="$2" needle="$3"
  if printf '%s\n' "$haystack" | grep -Fq -- "$needle"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL [%s]: expected %q in:\n%s\n' "$name" "$needle" "$haystack" >&2
  fi
}

assert_not_contains() {
  local name="$1" haystack="$2" needle="$3"
  if ! printf '%s\n' "$haystack" | grep -Fq -- "$needle"; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL [%s]: unexpected %q in:\n%s\n' "$name" "$needle" "$haystack" >&2
  fi
}

assert_eq() {
  local name="$1" actual="$2" expected="$3"
  if [ "$actual" = "$expected" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL [%s]: expected %q, got %q\n' "$name" "$expected" "$actual" >&2
  fi
}

mkdir -p "$TMP_ROOT/home"
FAKE_BINS="$TMP_ROOT/installs"
mkdir -p \
  "$FAKE_BINS/omp/19.8.14/bin" \
  "$FAKE_BINS/pi/1.12.0/bin" \
  "$FAKE_BINS/wrap" \
  "$FAKE_BINS/mise-dir"
printf '#!/bin/sh\nexit 0\n' > "$FAKE_BINS/omp/19.8.14/bin/omp"
printf '#!/bin/sh\nexit 0\n' > "$FAKE_BINS/pi/1.12.0/bin/pi"
printf '#!/bin/sh\nexit 0\n' > "$FAKE_BINS/wrap/omp"
printf '#!/bin/sh\nexit 0\n' > "$FAKE_BINS/mise-dir/mise"
chmod +x "$FAKE_BINS/omp/19.8.14/bin/omp" "$FAKE_BINS/pi/1.12.0/bin/pi" "$FAKE_BINS/wrap/omp" "$FAKE_BINS/mise-dir/mise"
ln -s "$FAKE_BINS/omp/19.8.14" "$FAKE_BINS/omp/latest"
ln -s "$FAKE_BINS/mise-dir/mise" "$FAKE_BINS/mise-dir/omp"
TEST_PATH="$FAKE_BINS/wrap:$FAKE_BINS/mise-dir:$FAKE_BINS/omp/latest/bin:$FAKE_BINS/pi/1.12.0/bin:$BASE_PATH"

REPO="$TMP_ROOT/repo"
mkdir -p "$REPO"
git -C "$REPO" init -q -b main
git -C "$REPO" config user.name "Test"
git -C "$REPO" config user.email "test@example.com"
git -C "$REPO" config hook.agent-co-authored-by.event prepare-commit-msg
git -C "$REPO" config hook.agent-co-authored-by.command "$HOOK_SH"

commit_in() {
  local msg="$1"
  shift
  printf '%s\n' "$(date +%s%N)-$RANDOM" >> "$REPO/f"
  git -C "$REPO" add f
  env -i HOME="$TMP_ROOT/home" PATH="$TEST_PATH" GIT_CONFIG_NOSYSTEM=1 \
    CO_AUTHOR_SCRIPT="$CO_AUTHOR_PY" CO_AUTHOR_DEFAULT_EMAIL="hakase@ooooo.space" "$@" \
    git -C "$REPO" commit -q -m "$msg"
  git -C "$REPO" log -1 --format=%B
}

assert_eq "core.hooksPath unset" "$(env -i HOME="$TMP_ROOT/home" PATH="$BASE_PATH" GIT_CONFIG_NOSYSTEM=1 git -C "$REPO" config --get core.hooksPath || true)" ""

out=$(commit_in "human")
assert_not_contains "human no Co-Authored-By" "$out" "Co-Authored-By:"
assert_not_contains "human no Generated-By" "$out" "Generated-By:"

out=$(commit_in "omp bang" AGENT_HARNESS=omp OMPCODE=1 CLAUDECODE=1 PI_SESSION_ID=s1)
assert_not_contains "omp ! skip" "$out" "Co-Authored-By:"

out=$(commit_in "omp no-session" AGENT_HARNESS=omp OMPCODE=1 PI_SESSION_ID=s1 PI_TOOL_CALL_ID=tc1)
assert_not_contains "omp --no-session skip" "$out" "Co-Authored-By:"

out=$(commit_in "pi bang" AGENT_HARNESS=pi AI_AGENT=pi PI_CODING_AGENT=true)
assert_not_contains "pi ! skip" "$out" "Co-Authored-By:"

out=$(commit_in "pi two-segment" AGENT_HARNESS=pi PI_SESSION_ID=p1 PI_PROVIDER=mp PI_MODEL=codex/gpt-6.3-astra)
assert_contains "pi model" "$out" "Co-Authored-By: codex/gpt-6.3-astra <hakase@ooooo.space>"
assert_contains "pi version" "$out" "Generated-By: pi 1.12.0"

out=$(commit_in "pi strip provider" AGENT_HARNESS=pi PI_SESSION_ID=p2 PI_PROVIDER=mp PI_MODEL=mp/codex/gpt-6.3-astra)
assert_contains "pi stripped" "$out" "Co-Authored-By: codex/gpt-6.3-astra <hakase@ooooo.space>"

out=$(commit_in "pi no version" AGENT_HARNESS=pi PI_SESSION_ID=p3 PI_MODEL=gemini-4-neon PATH="$BASE_PATH")
assert_contains "pi bare model" "$out" "Co-Authored-By: gemini-4-neon <hakase@ooooo.space>"
assert_contains "pi versionless" "$out" "Generated-By: pi"

OMP_SESS="$TMP_ROOT/omp.jsonl"
cat > "$OMP_SESS" <<'EOF'
{"type":"model_change","model":"mp/codex/gpt-6.3-astra"}
{"type":"message","message":{"role":"assistant","provider":"antigravity","model":"gemini-4-neon","content":[{"type":"toolCall","id":"call_a","name":"bash"}]}}
{"type":"message","message":{"role":"assistant","provider":"mp","model":"raccoon/sn-deepseek-v4-1-flash-1214","content":[{"type":"toolCall","id":"call_b","name":"bash"}]}}
EOF

out=$(commit_in "omp exact toolCall" AGENT_HARNESS=omp OMPCODE=1 PI_SESSION_ID=o1 PI_TOOL_CALL_ID=call_a PI_SESSION_FILE="$OMP_SESS")
assert_contains "omp exact model" "$out" "Co-Authored-By: gemini-4-neon <hakase@ooooo.space>"
assert_contains "omp version via latest" "$out" "Generated-By: omp 19.8.14"

out=$(commit_in "omp fallback tail" AGENT_HARNESS=omp OMPCODE=1 PI_SESSION_ID=o1 PI_TOOL_CALL_ID=missing PI_SESSION_FILE="$OMP_SESS")
assert_contains "omp tail model" "$out" "Co-Authored-By: raccoon/sn-deepseek-v4-1-flash-1214 <hakase@ooooo.space>"

OMP_MC="$TMP_ROOT/omp-mc.jsonl"
printf '{"type":"model_change","model":"mp/codex/gpt-6.3-astra"}\n' > "$OMP_MC"
out=$(commit_in "omp model_change" AGENT_HARNESS=omp PI_SESSION_ID=o2 PI_TOOL_CALL_ID=tc2 PI_SESSION_FILE="$OMP_MC")
assert_contains "omp model_change strip first" "$out" "Co-Authored-By: codex/gpt-6.3-astra <hakase@ooooo.space>"

out=$(commit_in "pi three-segment no provider" AGENT_HARNESS=pi PI_SESSION_ID=p2b PI_MODEL=mp/codex/gpt-6.3-astra)
assert_contains "pi no-provider strip first" "$out" "Co-Authored-By: codex/gpt-6.3-astra <hakase@ooooo.space>"

out=$(commit_in "pi sdk no marker" PI_SESSION_ID=p2-sdk PI_PROVIDER=mp PI_MODEL=codex/gpt-6.3-astra)
assert_contains "pi sdk model" "$out" "Co-Authored-By: codex/gpt-6.3-astra <hakase@ooooo.space>"
assert_contains "pi sdk version" "$out" "Generated-By: pi 1.12.0"

out=$(commit_in "dedup existing"$'\n\n'"Co-Authored-By: Existing <a@b.com>" AGENT_HARNESS=pi PI_SESSION_ID=p2c PI_MODEL=codex/gpt-6.3-astra)
assert_eq "no duplicate Co-Authored-By" "$(printf '%s\n' "$out" | grep -ci '^Co-Authored-By:')" "1"
assert_contains "keeps existing Co-Authored-By" "$out" "Co-Authored-By: Existing <a@b.com>"
assert_contains "still adds Generated-By" "$out" "Generated-By: pi 1.12.0"

out=$(commit_in "sanitize" AGENT_HARNESS=pi PI_SESSION_ID=p4 PI_MODEL=$'bad\nSigned-off-by: x')
if printf '%s\n' "$out" | grep -Eq '^Signed-off-by:'; then
  FAIL=$((FAIL + 1))
  printf 'FAIL [no injected trailer]:\n%s\n' "$out" >&2
else
  PASS=$((PASS + 1))
fi

commit_in "for amend" AGENT_HARNESS=pi PI_SESSION_ID=p4b PI_MODEL=codex/gpt-6.3-astra >/dev/null
env -i HOME="$TMP_ROOT/home" PATH="$TEST_PATH" GIT_CONFIG_NOSYSTEM=1 \
  CO_AUTHOR_SCRIPT="$CO_AUTHOR_PY" CO_AUTHOR_DEFAULT_EMAIL="hakase@ooooo.space" \
  AGENT_HARNESS=pi PI_SESSION_ID=p4b PI_MODEL=codex/gpt-6.3-astra \
  git -C "$REPO" commit -q --amend --no-edit
env -i HOME="$TMP_ROOT/home" PATH="$TEST_PATH" GIT_CONFIG_NOSYSTEM=1 \
  CO_AUTHOR_SCRIPT="$CO_AUTHOR_PY" CO_AUTHOR_DEFAULT_EMAIL="hakase@ooooo.space" \
  AGENT_HARNESS=pi PI_SESSION_ID=p4b PI_MODEL=codex/gpt-6.3-astra \
  git -C "$REPO" commit -q --amend --no-edit
amend_out=$(git -C "$REPO" log -1 --format=%B)
assert_eq "amend idempotent" "$(printf '%s\n' "$amend_out" | grep -c 'Co-Authored-By: codex/gpt-6.3-astra <hakase@ooooo.space>')" "1"

MSG="$TMP_ROOT/msg-comments"
printf 'feat: x\n\n# comment\n' > "$MSG"
env -i HOME="$TMP_ROOT/home" PATH="$TEST_PATH" GIT_CONFIG_NOSYSTEM=1 \
  CO_AUTHOR_SCRIPT="$CO_AUTHOR_PY" CO_AUTHOR_DEFAULT_EMAIL="hakase@ooooo.space" \
  AGENT_HARNESS=pi PI_SESSION_ID=p5 PI_MODEL=codex/gpt-6.3-astra \
  "$HOOK_SH" "$MSG"
assert_contains "keeps comments" "$(cat "$MSG")" "# comment"
assert_contains "adds trailer with comments" "$(cat "$MSG")" "Co-Authored-By: codex/gpt-6.3-astra <hakase@ooooo.space>"

out=$(commit_in "broken pythonhome" PYTHONHOME=/nonexistent AGENT_HARNESS=pi PI_SESSION_ID=p6 PI_MODEL=codex/gpt-6.3-astra)
assert_contains "python -I" "$out" "Co-Authored-By: codex/gpt-6.3-astra <hakase@ooooo.space>"

MARKER="$TMP_ROOT/local-ran"
printf '#!/bin/sh\necho ok > %s\n' "$MARKER" > "$REPO/.git/hooks/prepare-commit-msg"
chmod +x "$REPO/.git/hooks/prepare-commit-msg"
out=$(commit_in "coexist" AGENT_HARNESS=pi PI_SESSION_ID=p7 PI_MODEL=codex/gpt-6.3-astra)
assert_eq "local hook ran" "$(cat "$MARKER" 2>/dev/null || true)" "ok"
assert_contains "config hook ran" "$out" "Co-Authored-By: codex/gpt-6.3-astra <hakase@ooooo.space>"

BIG="$TMP_ROOT/big.jsonl"
python3 - "$BIG" <<'PY'
import json, sys
with open(sys.argv[1], "w") as f:
    f.write(json.dumps({"type":"message","message":{"role":"assistant","provider":"antigravity","model":"gemini-4-neon","content":[{"type":"toolCall","id":"old","name":"bash"}]}}) + "\n")
    f.write((json.dumps({"type":"message","message":{"role":"user","content":"x"*2000}}) + "\n") * 100)
    f.write(json.dumps({"type":"message","message":{"role":"assistant","provider":"mp","model":"workbuddy/glm-5.3","content":[{"type":"toolCall","id":"new","name":"bash"}]}}) + "\n")
PY
out=$(commit_in "big session" AGENT_HARNESS=omp PI_SESSION_ID=o3 PI_TOOL_CALL_ID=old PI_SESSION_FILE="$BIG")
assert_contains "big session exact match" "$out" "Co-Authored-By: gemini-4-neon <hakase@ooooo.space>"

AGY_DATA="$TMP_ROOT/agy-data"
AGY_CONV="conv-1234"
mkdir -p "$AGY_DATA/brain/$AGY_CONV/.system_generated/logs"
cat > "$AGY_DATA/brain/$AGY_CONV/.system_generated/logs/transcript.jsonl" <<'EOF'
{"step_index":1,"type":"PLANNER_RESPONSE","model":"gemini-4-neon-high"}
{"step_index":2,"type":"PLANNER_RESPONSE","model":"gemini-helium-high"}
EOF
out=$(commit_in "agy native" ANTIGRAVITY_AGENT=1 ANTIGRAVITY_APP_DATA_DIR="$AGY_DATA" ANTIGRAVITY_CONVERSATION_ID="$AGY_CONV" ANTIGRAVITY_LS_VERSION="cli-1.6.4")
assert_contains "agy model" "$out" "Co-Authored-By: gemini-helium-high <hakase@ooooo.space>"
assert_contains "agy version" "$out" "Generated-By: agy 1.6.4"

out=$(commit_in "agy bypass wrapper" AGENT_HARNESS=omp OMPCODE=1 ANTIGRAVITY_AGENT=1 ANTIGRAVITY_APP_DATA_DIR="$AGY_DATA" ANTIGRAVITY_CONVERSATION_ID="$AGY_CONV" ANTIGRAVITY_LS_VERSION="cli-1.6.4")
assert_contains "agy beats stale omp harness" "$out" "Co-Authored-By: gemini-helium-high <hakase@ooooo.space>"
assert_contains "agy bypass version" "$out" "Generated-By: agy 1.6.4"

out=$(commit_in "pi nested inside agy" AGENT_HARNESS=pi AI_AGENT=pi PI_CODING_AGENT=true PI_SESSION_ID=p-in-agy PI_SESSION_FILE="$OMP_SESS" PI_MODEL=codex/gpt-6.3-astra ANTIGRAVITY_AGENT=1 ANTIGRAVITY_APP_DATA_DIR="$AGY_DATA" ANTIGRAVITY_CONVERSATION_ID="$AGY_CONV" ANTIGRAVITY_LS_VERSION="cli-1.6.4")
assert_contains "pi beats inherited agy" "$out" "Co-Authored-By: codex/gpt-6.3-astra <hakase@ooooo.space>"
assert_contains "pi nested version" "$out" "Generated-By: pi 1.12.0"

out=$(commit_in "agy nested inside pi" AGENT_HARNESS=agy ANTIGRAVITY_AGENT=1 ANTIGRAVITY_APP_DATA_DIR="$AGY_DATA" ANTIGRAVITY_CONVERSATION_ID="$AGY_CONV" ANTIGRAVITY_LS_VERSION="cli-1.6.4" AI_AGENT=pi PI_CODING_AGENT=true PI_SESSION_ID=p-parent PI_SESSION_FILE="$OMP_SESS" PI_MODEL=codex/gpt-6.3-astra)
assert_contains "agy beats inherited full pi" "$out" "Co-Authored-By: gemini-helium-high <hakase@ooooo.space>"
assert_contains "agy nested version" "$out" "Generated-By: agy 1.6.4"

printf '\n# Please enter the commit message\n' > "$TMP_ROOT/edit-empty"
env -i HOME="$TMP_ROOT/home" PATH="$TEST_PATH" GIT_CONFIG_NOSYSTEM=1 \
  CO_AUTHOR_SCRIPT="$CO_AUTHOR_PY" CO_AUTHOR_DEFAULT_EMAIL="hakase@ooooo.space" \
  AGENT_HARNESS=pi PI_SESSION_ID=p-edit-empty PI_MODEL=codex/gpt-6.3-astra \
  "$HOOK_SH" "$TMP_ROOT/edit-empty" message
assert_not_contains "edit-mode empty message untouched" "$(cat "$TMP_ROOT/edit-empty")" "Co-Authored-By:"

printf '\n# ------------------------ >8 ------------------------\ndiff --git a/f b/f\n' > "$TMP_ROOT/verbose-empty"
env -i HOME="$TMP_ROOT/home" PATH="$TEST_PATH" GIT_CONFIG_NOSYSTEM=1 \
  CO_AUTHOR_SCRIPT="$CO_AUTHOR_PY" CO_AUTHOR_DEFAULT_EMAIL="hakase@ooooo.space" \
  AGENT_HARNESS=pi PI_SESSION_ID=p-verb PI_MODEL=codex/gpt-6.3-astra \
  "$HOOK_SH" "$TMP_ROOT/verbose-empty"
assert_not_contains "verbose empty untouched" "$(cat "$TMP_ROOT/verbose-empty")" "Co-Authored-By:"

printf '\nSigned-off-by: Test <t@e.com>\n' > "$TMP_ROOT/sob-only"
env -i HOME="$TMP_ROOT/home" PATH="$TEST_PATH" GIT_CONFIG_NOSYSTEM=1 \
  CO_AUTHOR_SCRIPT="$CO_AUTHOR_PY" CO_AUTHOR_DEFAULT_EMAIL="hakase@ooooo.space" \
  AGENT_HARNESS=pi PI_SESSION_ID=p-sob PI_MODEL=codex/gpt-6.3-astra \
  "$HOOK_SH" "$TMP_ROOT/sob-only"
assert_not_contains "sob-only untouched" "$(cat "$TMP_ROOT/sob-only")" "Co-Authored-By:"

out=$(commit_in "omp pi conflict" AGENT_HARNESS=omp OMPCODE=1 PI_SESSION_ID=o1 PI_TOOL_CALL_ID=call_a PI_SESSION_FILE="$OMP_SESS" PI_MODEL=codex/gpt-6.3-astra)
assert_not_contains "conflict skips Co-Authored-By" "$out" "Co-Authored-By:"
assert_not_contains "conflict skips Generated-By" "$out" "Generated-By:"

out=$(commit_in "pi cli no-session" AI_AGENT=pi PI_CODING_AGENT=true PI_SESSION_ID=p-mem PI_MODEL=codex/gpt-6.3-astra)
assert_not_contains "pi --no-session skips Co-Authored-By" "$out" "Co-Authored-By:"

out=$(commit_in "divider dedup"$'\n\n'"---"$'\n\n'"Co-Authored-By: Existing <a@b.com>" AGENT_HARNESS=pi PI_SESSION_ID=p-div PI_MODEL=codex/gpt-6.3-astra)
assert_eq "divider no duplicate Co-Authored-By" "$(printf '%s\n' "$out" | grep -ci '^Co-Authored-By:')" "1"
assert_contains "divider adds Generated-By" "$out" "Generated-By: pi 1.12.0"

printf '\n# only comment\n' > "$TMP_ROOT/empty-msg"
env -i HOME="$TMP_ROOT/home" PATH="$TEST_PATH" GIT_CONFIG_NOSYSTEM=1 \
  CO_AUTHOR_SCRIPT="$CO_AUTHOR_PY" CO_AUTHOR_DEFAULT_EMAIL="hakase@ooooo.space" \
  AGENT_HARNESS=pi PI_SESSION_ID=p-empty PI_MODEL=codex/gpt-6.3-astra \
  "$HOOK_SH" "$TMP_ROOT/empty-msg"
assert_not_contains "comment-only msg untouched" "$(cat "$TMP_ROOT/empty-msg")" "Co-Authored-By:"

printf 'empty-check\n' >> "$REPO/f"
git -C "$REPO" add f
if env -i HOME="$TMP_ROOT/home" PATH="$TEST_PATH" GIT_CONFIG_NOSYSTEM=1 \
  CO_AUTHOR_SCRIPT="$CO_AUTHOR_PY" CO_AUTHOR_DEFAULT_EMAIL="hakase@ooooo.space" \
  GIT_EDITOR=true AGENT_HARNESS=pi PI_SESSION_ID=p-empty2 PI_MODEL=codex/gpt-6.3-astra \
  git -C "$REPO" commit -q 2>/dev/null; then
  FAIL=$((FAIL + 1))
  printf 'FAIL [empty commit rejected]: expected commit to fail\n' >&2
else
  PASS=$((PASS + 1))
fi
git -C "$REPO" reset -q HEAD -- f
git -C "$REPO" checkout -q -- f

CP_REPO="$TMP_ROOT/cp-repo"
mkdir -p "$CP_REPO"
git -C "$CP_REPO" init -q -b main
git -C "$CP_REPO" config user.name "Test"
git -C "$CP_REPO" config user.email "test@example.com"
git -C "$CP_REPO" config hook.agent-co-authored-by.event prepare-commit-msg
git -C "$CP_REPO" config hook.agent-co-authored-by.command "$HOOK_SH"
clean_git() {
  env -i HOME="$TMP_ROOT/home" PATH="$BASE_PATH" GIT_CONFIG_NOSYSTEM=1 git -C "$CP_REPO" "$@"
}
echo "base" > "$CP_REPO/f" && clean_git add f && clean_git commit -q -m "base"
clean_git checkout -q -b src
echo "src-change" > "$CP_REPO/s" && clean_git add s && clean_git commit -q -m "human src"
SRC_SHA=$(clean_git rev-parse HEAD)
clean_git checkout -q main
echo "main-change" > "$CP_REPO/m" && clean_git add m && clean_git commit -q -m "human main"
env -i HOME="$TMP_ROOT/home" PATH="$TEST_PATH" GIT_CONFIG_NOSYSTEM=1 \
  CO_AUTHOR_SCRIPT="$CO_AUTHOR_PY" CO_AUTHOR_DEFAULT_EMAIL="hakase@ooooo.space" \
  AGENT_HARNESS=pi PI_SESSION_ID=p-cp PI_MODEL=codex/gpt-6.3-astra \
  git -C "$CP_REPO" cherry-pick "$SRC_SHA" >/dev/null
cp_out=$(clean_git log -1 --format=%B)
assert_not_contains "cherry-pick skips Co-Authored-By" "$cp_out" "Co-Authored-By:"
assert_not_contains "cherry-pick skips Generated-By" "$cp_out" "Generated-By:"
clean_git checkout -q -b rb src~1
echo "rb-change" > "$CP_REPO/r" && clean_git add r && clean_git commit -q -m "human rb"
env -i HOME="$TMP_ROOT/home" PATH="$TEST_PATH" GIT_CONFIG_NOSYSTEM=1 \
  CO_AUTHOR_SCRIPT="$CO_AUTHOR_PY" CO_AUTHOR_DEFAULT_EMAIL="hakase@ooooo.space" \
  AGENT_HARNESS=pi PI_SESSION_ID=p-rb PI_MODEL=codex/gpt-6.3-astra \
  git -C "$CP_REPO" rebase main >/dev/null
rb_out=$(clean_git log -1 --format=%B)
assert_eq "rebase replayed human rb" "$(printf '%s\n' "$rb_out" | head -n 1)" "human rb"
assert_not_contains "rebase skips Co-Authored-By" "$rb_out" "Co-Authored-By:"
assert_not_contains "rebase skips Generated-By" "$rb_out" "Generated-By:"

printf 'PASS: %d, FAIL: %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
