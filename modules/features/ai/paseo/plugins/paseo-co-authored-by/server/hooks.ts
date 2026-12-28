import { existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";

const ROOT_DIR = path.join(os.tmpdir(), "paseo-co-authored-by");
const MARKER_FILE = ".paseo-co-authored-by";
const DEFAULT_CO_AUTHOR_EMAIL = "noreply@paseo.sh";

const GIT_HOOK_NAMES = [
  "applypatch-msg",
  "pre-applypatch",
  "post-applypatch",
  "pre-commit",
  "pre-merge-commit",
  "prepare-commit-msg",
  "commit-msg",
  "post-commit",
  "pre-rebase",
  "post-checkout",
  "post-merge",
  "pre-push",
  "pre-receive",
  "update",
  "post-receive",
  "post-update",
  "reference-transaction",
  "pre-auto-gc",
  "post-rewrite",
  "sendemail-validate",
  "fsmonitor-watchman",
  "p4-changelist",
  "p4-prepare-changelist",
  "p4-post-changelist",
  "p4-pre-submit",
  "post-index-change",
];

function sanitizeId(agentId: string): string {
  return agentId.replace(/[^a-zA-Z0-9._-]/g, "_");
}

function shellQuote(value: string): string {
  return `'${value.replace(/'/g, `'\\''`)}'`;
}

function buildDispatcherScript(): string {
  return `#!/bin/sh
# PASEO_CO_AUTHORED_BY_DISPATCHER
name="\${0##*/}"

if [ "$name" = "prepare-commit-msg" ] && [ -n "\${PASEO_COAUTHOR_META:-}" ] && [ -f "$PASEO_COAUTHOR_META" ]; then
  . "$PASEO_COAUTHOR_META"
  if [ -n "\${CO_AUTHOR:-}" ] && [ -n "\${GENERATED_BY:-}" ]; then
    command git \\
      -c trailer.co-authored-by.ifExists=addIfDifferent \\
      -c trailer.generated-by.ifExists=replace \\
      interpret-trailers \\
      --in-place \\
      --trailer "$CO_AUTHOR" \\
      --trailer "$GENERATED_BY" \\
      "$1"
  fi
fi

__paseo_count="\${GIT_CONFIG_COUNT:-0}"
case "$__paseo_count" in
  ''|*[!0-9]*) __paseo_count=0 ;;
esac
__paseo_i=0
while [ "$__paseo_i" -lt "$__paseo_count" ]; do
  eval "__paseo_key=\\\${GIT_CONFIG_KEY_$__paseo_i:-}"
  eval "__paseo_value=\\\${GIT_CONFIG_VALUE_$__paseo_i:-}"
  if [ "$__paseo_key" = "core.hooksPath" ] && [ -f "$__paseo_value/${MARKER_FILE}" ]; then
    eval "export GIT_CONFIG_KEY_$__paseo_i=paseo-co-authored-by.neutralized"
  fi
  __paseo_i=$((__paseo_i + 1))
done

orig="$(command git rev-parse --git-path hooks 2>/dev/null)/$name"

if [ -f "$orig" ] && grep -q 'PASEO_CO_AUTHORED_BY_DISPATCHER' "$orig" 2>/dev/null; then
  cat >/dev/null
  exit 0
fi

if [ "$name" = "prepare-commit-msg" ] && [ -x "$orig" ] && grep -q 'Co-Authored-By' "$orig" 2>/dev/null; then
  cat >/dev/null
  exit 0
fi

if [ -x "$orig" ]; then
  exec "$orig" "$@"
fi

cat >/dev/null
exit 0
`;
}

export interface SessionPaths {
  sessionDir: string;
  hooksDir: string;
  metaPath: string;
}

export function ensureSessionHooks(agentId: string): SessionPaths {
  const sessionDir = path.join(ROOT_DIR, sanitizeId(agentId));
  const hooksDir = path.join(sessionDir, "hooks");
  const metaPath = path.join(sessionDir, "meta.sh");
  const markerPath = path.join(hooksDir, MARKER_FILE);

  if (!existsSync(markerPath)) {
    mkdirSync(hooksDir, { recursive: true });
    const dispatcher = buildDispatcherScript();
    for (const name of GIT_HOOK_NAMES) {
      writeFileSync(path.join(hooksDir, name), dispatcher, { mode: 0o755 });
    }
    writeFileSync(markerPath, "1\n", { mode: 0o644 });
  }

  return { sessionDir, hooksDir, metaPath };
}

function resolveCoAuthorEmail(): string {
  const envEmail = process.env.CO_AUTHORED_BY_EMAIL?.trim();
  if (envEmail) return envEmail;

  const configRoot = process.env.XDG_CONFIG_HOME || path.join(os.homedir(), ".config");
  const configPath = path.join(configRoot, "shelken-ai", "plugins.json");
  try {
    const parsed = JSON.parse(readFileSync(configPath, "utf8")) as {
      coAuthor?: { email?: string };
    };
    const email = parsed.coAuthor?.email?.trim();
    if (email) return email;
  } catch {
  }
  return DEFAULT_CO_AUTHOR_EMAIL;
}

export function writeSessionMeta(metaPath: string, provider: string, model?: string | null): void {
  const modelName = model?.trim() || provider;
  const email = resolveCoAuthorEmail();
  const coAuthor = `Co-Authored-By: ${modelName} <${email}>`;
  const generatedBy = `Generated-By: paseo (${provider})`;
  const content = `CO_AUTHOR=${shellQuote(coAuthor)}\nGENERATED_BY=${shellQuote(generatedBy)}\n`;
  const tmpPath = `${metaPath}.tmp.${process.pid}`;
  writeFileSync(tmpPath, content, { mode: 0o644 });
  renameSync(tmpPath, metaPath);
}

export function injectGitHooksEnv(
  env: Record<string, string>,
  hooksDir: string,
  metaPath: string,
): Record<string, string> {
  const rawCount = env.GIT_CONFIG_COUNT ?? "";
  const normalized = rawCount.startsWith("+") ? rawCount.slice(1) : rawCount;
  let count = 0;
  if (normalized !== "") {
    if (!/^[0-9]{1,9}$/.test(normalized)) {
      return env;
    }
    count = Number.parseInt(normalized, 10);
  }

  const nextEnv: Record<string, string> = {
    ...env,
    PASEO_COAUTHOR_META: metaPath,
  };

  for (let i = 0; i < count; i++) {
    if (
      nextEnv[`GIT_CONFIG_KEY_${i}`] === "core.hooksPath" &&
      nextEnv[`GIT_CONFIG_VALUE_${i}`] === hooksDir
    ) {
      return nextEnv;
    }
  }

  nextEnv[`GIT_CONFIG_KEY_${count}`] = "core.hooksPath";
  nextEnv[`GIT_CONFIG_VALUE_${count}`] = hooksDir;
  nextEnv.GIT_CONFIG_COUNT = String(count + 1);
  return nextEnv;
}

export function removeSessionHooks(agentId: string): void {
  rmSync(path.join(ROOT_DIR, sanitizeId(agentId)), { recursive: true, force: true });
}
