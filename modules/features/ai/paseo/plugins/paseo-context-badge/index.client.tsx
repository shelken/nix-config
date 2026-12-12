import { useCallback, useEffect, useState } from "react";
import {
  useAgent,
  usePaseo,
  type PluginClientContext,
  type PluginComposerPillItemProps,
} from "@getpaseo/plugin/client";
import { ComposerPill } from "@getpaseo/plugin/client/ui";

interface UsageSnapshot {
  contextWindowUsedTokens?: number;
  contextWindowMaxTokens?: number;
}

function formatTokens(tokens: number): string {
  if (tokens >= 1_000_000) {
    return `${(tokens / 1_000_000).toFixed(1).replace(/\.0$/, "")}m`;
  }
  if (tokens >= 1_000) {
    return `${Math.round(tokens / 1_000)}k`;
  }
  return String(tokens);
}

function useAgentUsage(agentId: string): { usage: UsageSnapshot | null; refresh: () => void } {
  const agentRef = useAgent(agentId, (agent) => agent.ref);
  const status = useAgent(agentId, (agent) => agent.status);
  const lastActivityAt = useAgent(agentId, (agent) => agent.lastActivityAt);
  const paseo = usePaseo();
  const [usage, setUsage] = useState<UsageSnapshot | null>(null);

  useEffect(() => {
    setUsage(null);
    if (!agentRef) return;
    const handle = paseo.agents.ref(agentRef);
    let active = true;

    const sync = () => {
      if (!active || !handle.lastUsage) return;
      setUsage({ ...handle.lastUsage });
    };

    sync();
    const unsubscribe = handle.subscribe(sync);

    return () => {
      active = false;
      unsubscribe();
    };
  }, [agentRef, paseo]);

  const refresh = useCallback(() => {
    if (!agentRef) return;
    const handle = paseo.agents.ref(agentRef);
    void handle
      .refresh()
      .then((res) => {
        const next = res?.agent?.lastUsage ?? handle.lastUsage;
        if (next) setUsage({ ...next });
      })
      .catch(() => {});
  }, [agentRef, paseo]);

  useEffect(() => {
    if (!agentRef) return;
    const handle = paseo.agents.ref(agentRef);
    let cancelled = false;

    void handle
      .refresh()
      .then((res) => {
        if (cancelled) return;
        const next = res?.agent?.lastUsage ?? handle.lastUsage;
        if (next) setUsage({ ...next });
      })
      .catch(() => {});

    return () => {
      cancelled = true;
    };
  }, [agentRef, paseo, status, lastActivityAt]);

  return { usage, refresh };
}

function ContextBadge({ agentId }: PluginComposerPillItemProps) {
  const { usage, refresh } = useAgentUsage(agentId);
  const used = usage?.contextWindowUsedTokens;
  const max = usage?.contextWindowMaxTokens;
  if (
    typeof used !== "number" ||
    typeof max !== "number" ||
    !Number.isFinite(used) ||
    !Number.isFinite(max) ||
    max <= 0
  ) {
    return null;
  }

  const pct = Math.round((used / max) * 100);
  const label = `${formatTokens(used)} / ${formatTokens(max)} (${pct}%)`;

  return <ComposerPill icon="Gauge" label={label} onPress={refresh} />;
}

export default function contribute(client: PluginClientContext) {
  return client.addComposerPillItem({
    id: "context-window-badge",
    title: "Context Window",
    Component: ContextBadge,
  });
}
