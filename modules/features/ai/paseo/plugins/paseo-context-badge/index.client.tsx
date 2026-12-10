import { useEffect, useState } from "react";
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
    const m = tokens / 1_000_000;
    return `${Number.isInteger(m) ? m : m.toFixed(1)}m`;
  }
  if (tokens >= 1_000) {
    return `${Math.round(tokens / 1_000)}k`;
  }
  return String(tokens);
}

function useAgentUsage(agentId: string): UsageSnapshot | null {
  const agent = useAgent(agentId);
  const paseo = usePaseo();
  const [usage, setUsage] = useState<UsageSnapshot | null>(null);
  const agentRef = agent?.ref;

  useEffect(() => {
    if (!agentRef) return;
    const handle = paseo.agents.ref(agentRef);
    let active = true;

    const sync = () => {
      if (!active) return;
      setUsage(handle.lastUsage ? { ...handle.lastUsage } : null);
    };

    sync();
    void handle.refresh().then(sync).catch(() => {});
    const unsubscribe = handle.subscribe(sync);

    return () => {
      active = false;
      unsubscribe();
    };
  }, [agentRef, paseo]);

  return usage;
}

function ContextBadge({ agentId }: PluginComposerPillItemProps) {
  const usage = useAgentUsage(agentId);
  const used = usage?.contextWindowUsedTokens;
  const max = usage?.contextWindowMaxTokens;
  if (typeof used !== "number" || typeof max !== "number" || max <= 0) {
    return null;
  }

  const pct = Math.round((used / max) * 100);
  const label = `${formatTokens(used)} / ${formatTokens(max)} (${pct}%)`;

  return <ComposerPill icon="Gauge" label={label} onPress={() => {}} />;
}

export default function contribute(client: PluginClientContext) {
  return client.addComposerPillItem({
    id: "context-window-badge",
    title: "Context Window",
    Component: ContextBadge,
  });
}
