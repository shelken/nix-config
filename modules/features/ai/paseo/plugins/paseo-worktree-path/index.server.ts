import { existsSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import type { PluginServerContext } from "@getpaseo/plugin/server";

function resolveWorktreePath(repoRoot: string, slug: string): string {
  const repoName = path.basename(repoRoot);
  const basePath = path.join(os.homedir(), "Code", "worktrees", repoName, slug);
  let candidate = basePath;
  let suffix = 1;
  while (existsSync(candidate)) {
    candidate = `${basePath}-${suffix++}`;
  }
  return candidate;
}

export default function contribute(server: PluginServerContext) {
  return server.addHook("worktree.create.before", ({ request }) => ({
    path: resolveWorktreePath(request.repoRoot, request.slug),
  }));
}
