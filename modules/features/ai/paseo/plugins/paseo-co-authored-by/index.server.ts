import type { PaseoApi } from "@getpaseo/client";
import type { PluginServerContext } from "@getpaseo/plugin/server";
import {
  ensureSessionHooks,
  injectGitHooksEnv,
  removeSessionHooks,
  writeSessionMeta,
} from "./server/hooks.js";

const SKIP_PROVIDERS = new Set(["pi", "omp"]);

async function resolveAgentModel(paseo: PaseoApi, agentId: string): Promise<string | null> {
  try {
    const handle = paseo.agents.ref(agentId);
    await handle.refresh();
    return handle.runtimeInfo?.model ?? handle.current()?.model ?? null;
  } catch {
    return null;
  }
}

export default function contribute(server: PluginServerContext) {
  const unsubOpen = server.addHook("agent.open.before", async ({ request }, { paseo }) => {
    if (request.purpose !== "interactive" || SKIP_PROVIDERS.has(request.provider)) {
      return;
    }

    const { hooksDir, metaPath } = ensureSessionHooks(request.agentId);
    const model = await resolveAgentModel(paseo, request.agentId);
    writeSessionMeta(metaPath, request.provider, model);

    return {
      ...request,
      env: injectGitHooksEnv(request.env, hooksDir, metaPath),
    };
  });

  const unsubTurn = server.addHook("agent.turn.before", async ({ agent }, { paseo }) => {
    if (SKIP_PROVIDERS.has(agent.provider)) return;

    const { metaPath } = ensureSessionHooks(agent.id);
    const model = await resolveAgentModel(paseo, agent.id);
    writeSessionMeta(metaPath, agent.provider, model);
  });

  const unsubClose = server.addHook("agent.close.after", ({ agent }) => {
    if (!SKIP_PROVIDERS.has(agent.provider)) {
      removeSessionHooks(agent.id);
    }
  });

  const unsubArchive = server.addHook("agent.archive.after", ({ agent }) => {
    if (!SKIP_PROVIDERS.has(agent.provider)) {
      removeSessionHooks(agent.id);
    }
  });

  return () => {
    unsubOpen();
    unsubTurn();
    unsubClose();
    unsubArchive();
  };
}
