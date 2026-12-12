import type { PluginServerContext } from "@getpaseo/plugin/server";
import {
  ensureSessionHooks,
  injectGitHooksEnv,
  removeSessionHooks,
  writeSessionMeta,
} from "./server/hooks.js";

const SKIP_PROVIDERS = new Set(["pi", "omp"]);

type PaseoClient = Parameters<Parameters<PluginServerContext["addHook"]>[1]>[1]["paseo"];

const modelLabelCache = new Map<string, string>();

async function resolveModelLabel(
  paseo: PaseoClient,
  provider: string,
  modelId: string,
): Promise<string> {
  const key = `${provider}:${modelId}`;
  const cached = modelLabelCache.get(key);
  if (cached) return cached;

  try {
    const snap = await paseo.providers.snapshot();
    for (const entry of snap.entries) {
      for (const m of entry.models ?? []) {
        if (m.label?.trim()) {
          modelLabelCache.set(`${entry.provider}:${m.id}`, m.label.trim());
        }
      }
    }
    return modelLabelCache.get(key) ?? modelId;
  } catch {
    return modelId;
  }
}

async function resolveAgentModel(
  paseo: PaseoClient,
  provider: string,
  agentId: string,
): Promise<string | null> {
  try {
    const handle = paseo.agents.ref(agentId);
    await handle.refresh();
    const modelId = handle.runtimeInfo?.model ?? handle.current()?.model ?? null;
    if (!modelId) return null;
    return await resolveModelLabel(paseo, provider, modelId);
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
    const model = await resolveAgentModel(paseo, request.provider, request.agentId);
    writeSessionMeta(metaPath, request.provider, model);

    return {
      ...request,
      env: injectGitHooksEnv(request.env, hooksDir, metaPath),
    };
  });

  const unsubTurn = server.addHook("agent.turn.before", async ({ agent }, { paseo }) => {
    if (SKIP_PROVIDERS.has(agent.provider)) return;

    const { metaPath } = ensureSessionHooks(agent.id);
    const model = await resolveAgentModel(paseo, agent.provider, agent.id);
    writeSessionMeta(metaPath, agent.provider, model);
  });

  const unsubClose = server.addHook("agent.close.after", async ({ agent }) => {
    if (!SKIP_PROVIDERS.has(agent.provider)) {
      removeSessionHooks(agent.id);
    }
  });

  const unsubArchive = server.addHook("agent.archive.after", async ({ agent }) => {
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
