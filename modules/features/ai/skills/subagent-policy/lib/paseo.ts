import { randomUUID } from "node:crypto"
import { existsSync, readFileSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"
import {
  CONFIG_ERROR_RE,
  CliError,
  canEdit,
  classifyFailure,
  dispatchResult,
  mapLimit,
  sleep,
  type Agent,
  type Backend,
  type CatalogLoader,
  type DispatchResult,
  type ManagedSubagent,
  type ModelCatalog,
  type ModelCatalogEntry,
  type Runner,
} from "./core.ts"

const SPAWN_LABEL = "spawned-by"
const SPAWN_VALUE = "spawn-subagent"
const PARENT_LABEL = "spawn-parent"
const NONCE_LABEL = "spawn-nonce"
const DEFAULT_TIMEOUT_MS = 45_000
// EXTERNAL: Paseo 服务端 agent-prompt.ts 的 AGENT_RUN_START_TIMEOUT_MS 为 120s，创建超时须覆盖该窗口
const CREATE_TIMEOUT_MS = 135_000
const HEALTH_WINDOW_MS = 3_000
const STATUS_CONCURRENCY = 8

type PaseoContext = { callerAgentId: string; url: string; unixSocket?: string; token: string }

class PaseoServerError extends Error {}

const baseLabels = (ctx: PaseoContext, extra: Record<string, string> = {}) => ({
  [SPAWN_LABEL]: SPAWN_VALUE,
  [PARENT_LABEL]: ctx.callerAgentId,
  ...extra,
})

function parsePaseoListen(listen: string): { urlBase: string; unixSocket?: string } {
  const s = listen.trim()
  if (s.startsWith("unix://")) return { urlBase: "http://localhost", unixSocket: s.slice(7).trim() }
  if (s.startsWith("/")) return { urlBase: "http://localhost", unixSocket: s }
  const hostPort = s
    .replace(/^tcp:\/\//, "")
    .replace(/^0\.0\.0\.0:/, "127.0.0.1:")
    .replace(/^\[::\]:|^:::/, "[::1]:")
  return { urlBase: `http://${hostPort}` }
}

function parseMcpResponseBody(text: string): any {
  const s = text.trim()
  if (!s) throw new Error("Paseo MCP 返回空响应")
  if (s.startsWith("{")) return JSON.parse(s)
  const dataLines = s
    .split("\n")
    .map((l) => l.trim())
    .filter((l) => l.startsWith("data: "))
    .map((l) => l.slice(6).trim())
    .filter(Boolean)
  if (!dataLines.length) throw new Error(`无法解析 Paseo MCP 响应: ${s.slice(0, 200)}`)
  return JSON.parse(dataLines.at(-1)!)
}

function resolvePaseoContext(): PaseoContext {
  const callerAgentId = process.env.PASEO_AGENT_ID?.trim()
  if (!callerAgentId) throw new CliError("context", "缺少 PASEO_AGENT_ID")
  const paseoHome = process.env.PASEO_HOME?.trim() || join(homedir(), ".paseo")
  const pidPath = join(paseoHome, "paseo.pid")
  const credPath = join(paseoHome, "local-credential")
  if (!existsSync(pidPath)) throw new CliError("context", `Paseo 守护进程未运行（缺少 ${pidPath}）`)
  let pidInfo: any
  try {
    pidInfo = JSON.parse(readFileSync(pidPath, "utf8"))
  } catch (e: any) {
    throw new CliError("context", `无法解析 ${pidPath}（${e.message}）`)
  }
  if (typeof pidInfo?.listen !== "string" || !pidInfo.listen.trim()) {
    throw new CliError("context", `${pidPath} 缺少 listen 地址`)
  }
  if (!existsSync(credPath)) throw new CliError("context", `缺少本地凭证文件 ${credPath}`)
  const token = readFileSync(credPath, "utf8").trim()
  if (!/^[A-Za-z0-9_-]{43}$/.test(token)) throw new CliError("context", `${credPath} 凭证格式无效`)
  const { urlBase, unixSocket } = parsePaseoListen(pidInfo.listen)
  return {
    callerAgentId,
    url: `${urlBase}/mcp/agents?callerAgentId=${encodeURIComponent(callerAgentId)}`,
    unixSocket,
    token,
  }
}

async function mcpCall(
  ctx: PaseoContext,
  toolName: string,
  args: Record<string, unknown>,
  timeoutMs = DEFAULT_TIMEOUT_MS,
): Promise<any> {
  const init: any = {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Accept: "application/json, text/event-stream",
      Authorization: `Bearer ${ctx.token}`,
    },
    body: JSON.stringify({
      jsonrpc: "2.0",
      id: 1,
      method: "tools/call",
      params: { name: toolName, arguments: args },
    }),
    signal: AbortSignal.timeout(timeoutMs),
    ...(ctx.unixSocket ? { unix: ctx.unixSocket } : {}),
  }

  let res: Response
  try {
    res = await fetch(ctx.url, init)
  } catch (e: any) {
    throw new Error(`连接 Paseo 失败（${e.message ?? e}）`)
  }
  const text = await res.text()
  if (!res.ok) {
    let msg = text.trim()
    try {
      msg = JSON.parse(msg)?.error ?? msg
    } catch {}
    throw new PaseoServerError(`Paseo MCP HTTP ${res.status}: ${msg || res.statusText}`)
  }
  const envelope = parseMcpResponseBody(text)
  if (envelope.error) {
    throw new PaseoServerError(envelope.error.message || JSON.stringify(envelope.error))
  }
  const result = envelope.result
  if (result?.isError) {
    const errText = Array.isArray(result.content)
      ? result.content
          .map((c: any) => c?.text ?? "")
          .filter(Boolean)
          .join("\n")
      : ""
    throw new PaseoServerError(errText || `Paseo 工具 ${toolName} 执行失败`)
  }
  if (result?.structuredContent && typeof result.structuredContent === "object") {
    return result.structuredContent
  }
  if (Array.isArray(result?.content) && typeof result.content[0]?.text === "string") {
    const t = result.content[0].text
    const start = t.indexOf("{")
    if (start >= 0) {
      try {
        return JSON.parse(t.slice(start))
      } catch {}
    }
    return { text: t }
  }
  return result
}

async function connectPaseo(): Promise<PaseoContext> {
  const ctx = resolvePaseoContext()
  let snap: any
  try {
    snap = (await mcpCall(ctx, "get_agent_status", { agentId: ctx.callerAgentId }))?.snapshot
  } catch (e: any) {
    throw new CliError("context", `PASEO_AGENT_ID='${ctx.callerAgentId}' 不可用（${e.message ?? e}）`)
  }
  if (!snap || snap.id !== ctx.callerAgentId) {
    throw new CliError("context", `PASEO_AGENT_ID='${ctx.callerAgentId}' 在当前 Paseo 守护进程中不存在`)
  }
  if (snap.archivedAt) throw new CliError("context", `PASEO_AGENT_ID='${ctx.callerAgentId}' 已归档`)
  return ctx
}

function createPaseoCatalogLoader(ctx: PaseoContext): CatalogLoader {
  const cache = new Map<Runner, { catalog: ModelCatalog } | { error: CliError }>()
  return async (runner) => {
    const hit = cache.get(runner)
    if (hit) {
      if ("error" in hit) throw hit.error
      return hit.catalog
    }
    const provider = runner === "agy" ? "antigravity" : "pi"
    try {
      const data = await mcpCall(ctx, "list_models", { provider })
      const map = new Map<string, ModelCatalogEntry>()
      for (const item of Array.isArray(data?.models) ? data.models : []) {
        if (typeof item?.id !== "string") continue
        const opts = Array.isArray(item.thinkingOptions)
          ? item.thinkingOptions.map((o: any) => String(o?.id ?? "")).filter(Boolean)
          : []
        map.set(item.id, { id: item.id, thinkingOptions: opts })
      }
      if (!map.size) throw new CliError("config", `Paseo provider '${provider}' 未返回任何可用模型`)
      cache.set(runner, { catalog: map })
      return map
    } catch (e: any) {
      const err =
        e instanceof CliError
          ? e
          : new CliError("config", `无法获取 Paseo ${provider} 模型列表（${e?.message ?? e}）`)
      cache.set(runner, { error: err })
      throw err
    }
  }
}

function buildSystemPrompt(g: Agent, slug: string): string {
  const tools = g.tools
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean)
  const rules = [
    `你是通过 spawn-subagent 在 Paseo 环境中派发的子代理（profile: ${g.name}，slug: ${slug}），为当前父代理工作。`,
    "完成任务后直接输出最终结论；不要调用 intercom 或其他消息回传工具，Paseo 会在本轮结束时自动将你的最终回复通知父代理。",
    "不要派生子代理，不要向用户提问；缺少信息或受阻时，直接在最终回复中写明原因与所需信息。",
    `你的 profile 允许的工具范围（Paseo 软约束）: ${tools.join(", ")}；请仅使用与该范围等价的能力。`,
    ...(!canEdit(g.tools)
      ? ["你是只读角色（Paseo 软约束）：不要修改、创建或删除任何文件，包括通过 shell 命令修改。"]
      : []),
    ...(!tools.includes("bash")
      ? ["你的 profile 不包含 bash 工具（Paseo 软约束）：不要执行任何 shell / 终端命令。"]
      : []),
    ...(g.runner === "pi" && g.exclude.length > 0
      ? [
          `以下 Pi 扩展在子代理配置中属于排除列表，请不要主动调用它们提供的工具或命令（注：自动触发的后台扩展无法通过提示词禁用）: ${g.exclude.join(", ")}。`,
        ]
      : []),
  ]
  return [g.body, `## spawn-subagent 约定\n${rules.map((r) => `- ${r}`).join("\n")}`]
    .filter(Boolean)
    .join("\n\n")
}

async function spawnViaPaseo(
  ctx: PaseoContext,
  loadCatalog: CatalogLoader,
  g: Agent,
  slug: string,
  task: string,
): Promise<DispatchResult> {
  const agentName = `${g.name}-${slug}`
  const fail = (reason: string, pane = "-") => dispatchResult(g, slug, pane, agentName, reason)
  const providerPrefix = g.runner === "agy" ? "antigravity" : "pi"
  const settings: Record<string, unknown> = { systemPrompt: buildSystemPrompt(g, slug) }
  const modelMeta = (await loadCatalog(g.runner)).get(g.model)
  if (modelMeta && modelMeta.thinkingOptions.length > 0 && g.thinking) {
    settings.thinkingOptionId = g.thinking
  }

  const nonce = randomUUID()
  let agentId = ""
  let lastStatus = ""
  try {
    const created = await mcpCall(
      ctx,
      "create_agent",
      {
        title: `${g.name} · ${slug}`.slice(0, 60),
        provider: `${providerPrefix}/${g.model}`,
        initialPrompt: `你是通过 spawn-subagent 派发的子代理（profile: ${g.name}，slug: ${slug}）。\n请直接完成下方任务并在最终回复中给出结论（无需调用回传工具，Paseo 会自动通知主代理）。\n\n任务原文:\n---\n${task}\n---`,
        notifyOnFinish: true,
        settings,
        labels: baseLabels(ctx, { [NONCE_LABEL]: nonce, profile: g.name, slug }),
      },
      CREATE_TIMEOUT_MS,
    )
    agentId = String(created?.agentId ?? "")
    lastStatus = String(created?.status ?? "")
  } catch (e: any) {
    const msg = String(e.message ?? e)
    let found: string | null = null
    let probeErr = ""
    try {
      const res = await mcpCall(
        ctx,
        "list_agents",
        { labels: baseLabels(ctx, { [NONCE_LABEL]: nonce }), includeBackground: true, limit: 10 },
        10_000,
      )
      const first = Array.isArray(res?.agents) ? res.agents[0] : null
      if (typeof first?.agentId === "string") found = first.agentId
    } catch (pe: any) {
      probeErr = String(pe.message ?? pe)
    }
    if (found) {
      return fail(
        `launch-error (status-unknown): ${msg}（服务端已存在子代理 ${found}，请先用 spawn-subagent ps 检查/清理，勿盲目重发）`,
        found,
      )
    }
    if (e instanceof PaseoServerError && !probeErr) {
      return fail(CONFIG_ERROR_RE.test(msg) ? `config-error: ${msg}` : `launch-error: ${msg}`)
    }
    const note = probeErr ? `核对失败: ${probeErr}` : "暂未查到记录，但服务端可能仍在创建中"
    return fail(`launch-error (uncertain): ${msg}（${note}；请先执行 spawn-subagent ps 核对）`)
  }
  if (!agentId) return fail("launch-error: Paseo create_agent 未返回 agentId")

  const deadline = Date.now() + HEALTH_WINDOW_MS
  let confirmed = false
  let lastProbeErr = ""
  while (Date.now() < deadline) {
    try {
      const st = await mcpCall(ctx, "get_agent_status", { agentId })
      const snap = st?.snapshot
      if (snap?.archivedAt) return fail("transient: 子代理在启动观察期间已被归档")
      const status = String(st?.status ?? snap?.status ?? "")
      lastStatus = status
      lastProbeErr = ""
      if (status === "idle") return dispatchResult(g, slug, agentId, agentName)
      if (status === "error") {
        const detail =
          (typeof snap?.lastError === "string" && snap.lastError.trim()) ||
          "agent entered error state after creation"
        try {
          await mcpCall(ctx, "archive_agent", { agentId })
        } catch {}
        return fail(classifyFailure(detail))
      }
      if (status === "closed") {
        return fail(
          `transient (status-unknown): 子代理 ${agentId} 处于 closed 状态，请用 spawn-subagent ps 检查`,
          agentId,
        )
      }
      if (status === "running" || status === "initializing") confirmed = true
    } catch (e: any) {
      lastProbeErr = String(e.message ?? e)
    }
    await sleep(500)
  }
  if (!confirmed) {
    const detail = lastProbeErr || (lastStatus ? `status=${lastStatus}` : "未能确认状态")
    return fail(
      `transient (status-unknown): 子代理 ${agentId} 已创建但健康检查未确认（${detail}），请先用 spawn-subagent ps 检查`,
      agentId,
    )
  }
  return dispatchResult(g, slug, agentId, agentName)
}

async function requireChild(ctx: PaseoContext, id: string): Promise<{ id: string; archived: boolean }> {
  let snap: any
  try {
    snap = (await mcpCall(ctx, "get_agent_status", { agentId: id }))?.snapshot
  } catch (e: any) {
    throw new CliError("transient", `子代理 ${id} 不存在或无法查询（${e.message ?? e}）`)
  }
  if (!snap) throw new CliError("transient", `子代理 ${id} 不存在`)
  const labels = snap.labels ?? {}
  if (labels[SPAWN_LABEL] !== SPAWN_VALUE || labels[PARENT_LABEL] !== ctx.callerAgentId) {
    throw new CliError("context", `子代理 ${id} 不是当前 Paseo 会话通过 spawn-subagent 派发的子代理`)
  }
  return { id: String(snap.id), archived: Boolean(snap.archivedAt) }
}

export async function createPaseoBackend(): Promise<Backend> {
  const ctx = await connectPaseo()
  const loadCatalog = createPaseoCatalogLoader(ctx)
  return {
    kind: "paseo",
    supportsFinished: true,
    loadCatalog,
    dispatch: (entries) =>
      Promise.all(entries.map((e) => spawnViaPaseo(ctx, loadCatalog, e.agent, e.slug, e.task))),
    async resume(targetId, task) {
      const child = await requireChild(ctx, targetId)
      if (child.archived) throw new CliError("context", `子代理 ${child.id} 已归档，无法 resume`)
      try {
        await mcpCall(ctx, "send_agent_prompt", {
          agentId: child.id,
          prompt: `（会话延续）新任务，完成后直接输出最终结论（Paseo 会自动通知主代理）:\n---\n${task}`,
          notifyOnFinish: true,
        })
      } catch (e: any) {
        throw new CliError("transient", `resume 失败（${e.message ?? e}）: ${targetId}`)
      }
      return child.id
    },
    async list() {
      let res: any
      try {
        res = await mcpCall(ctx, "list_agents", {
          labels: baseLabels(ctx),
          includeBackground: true,
          limit: 100,
        })
      } catch (e: any) {
        throw new CliError("transient", `查询 Paseo 子代理列表失败（${e.message ?? e}）`)
      }
      if (res?.hasMore) {
        console.error("spawn-subagent: 警告: 当前会话子代理数超过 100 条上限，仅返回前 100 条")
      }
      const rows: any[] = Array.isArray(res?.agents) ? res.agents : []
      const now = Date.now()
      return mapLimit(rows, STATUS_CONCURRENCY, async (row) => {
        const id = String(row.agentId ?? "")
        let snap: any = null
        try {
          snap = (await mcpCall(ctx, "get_agent_status", { agentId: id }))?.snapshot ?? null
        } catch {}
        const labels = snap?.labels ?? {}
        const raw = String(snap?.status ?? row.status ?? "idle")
        const state: ManagedSubagent["state"] =
          raw === "running" || raw === "initializing"
            ? "running"
            : raw === "error"
              ? "error"
              : "finished"
        return {
          id,
          name: String(snap?.title ?? row.title ?? id),
          profile: String(labels.profile ?? "-"),
          slug: String(labels.slug ?? "-"),
          state,
          ageMs: Math.max(0, now - (Date.parse(snap?.createdAt ?? row.updatedAt ?? "") || now)),
        }
      })
    },
    async close(targetId) {
      const child = await requireChild(ctx, targetId)
      if (child.archived) return child.id
      try {
        await mcpCall(ctx, "archive_agent", { agentId: child.id })
      } catch (e: any) {
        throw new CliError("transient", `关闭失败（${e.message ?? e}）: ${targetId}`)
      }
      return child.id
    },
  }
}
