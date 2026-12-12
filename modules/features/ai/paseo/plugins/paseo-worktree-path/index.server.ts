import { existsSync, readFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import type { PluginServerContext } from "@getpaseo/plugin/server";

function resolveWorktreeRoot(): string {
  const configRoot = process.env.XDG_CONFIG_HOME || path.join(os.homedir(), ".config");
  const configPath = path.join(configRoot, "shelken-ai", "plugins.json");
  try {
    const parsed = JSON.parse(readFileSync(configPath, "utf8")) as {
      worktree?: { root?: string };
    };
    const raw = parsed.worktree?.root?.trim();
    if (raw) {
      return raw.startsWith("~/") ? path.join(os.homedir(), raw.slice(2)) : raw;
    }
  } catch {
  }
  return path.join(os.homedir(), "Code", "worktrees");
}

function resolveWorktreePath(repoRoot: string, slug: string): string {
  const repoName = path.basename(repoRoot);
  const basePath = path.join(resolveWorktreeRoot(), repoName, slug);
  let candidate = basePath;
  let suffix = 1;
  while (existsSync(candidate)) {
    candidate = `${basePath}-${suffix++}`;
  }
  return candidate;
}

export default function contribute(server: PluginServerContext) {
  return server.addHook("worktree.create.before", async ({ request }) => ({
    ...request,
    path: resolveWorktreePath(request.repoRoot, request.slug),
  }));
}
