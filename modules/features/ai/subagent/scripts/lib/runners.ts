import { spawnSync } from "node:child_process"
import { randomUUID } from "node:crypto"
import {
  appendFileSync,
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  renameSync,
  rmSync,
  statSync,
  symlinkSync,
  unlinkSync,
  writeFileSync,
} from "node:fs"
import { homedir } from "node:os"
import { dirname, join, resolve } from "node:path"
import {
  AGY_CMD,
  AGY_RUN_ENV,
  CONFIG_ERROR_RE,
  INTERCOM_CLI,
  PI_CMD,
  SUB_HOME,
  canEdit,
  classifyFailure,
  dispatchResult,
  readJson,
  sleep,
  writeFileAtomic,
  type Agent,
  type DispatchResult,
  type Runner,
} from "./core.ts"
import { agyCliModelId } from "./profiles.ts"

export type LaunchSpec = {
  kind: Runner
  env: Record<string, string>
  cmd: readonly string[]
  args: string[]
  promptArgs: (prompt: string) => string[]
}

export type HealthObservation = { status: "none" | "healthy" | "error"; reason?: string; final?: boolean }

export type AgyMeta = {
  agentName: string
  profile: string
  intercom: string
  readOnly: boolean
  promptFile?: string
}

export type RunnerPlan = {
  agentName: string
  profile: string
  launch: LaunchSpec
  prompt: string
  observe: () => HealthObservation
  onHealthy?: () => void
}

export type GatedTarget = {
  agent: Agent
  slug: string
  pane: string
  agentName: string
  observe: () => HealthObservation
  onHealthy?: () => void
  alive?: () => boolean
  closePane: () => void
}

type AgyRoot = { conversationId: string; transcriptPath: string }
type AgyStep = { type?: string; content?: string; tool_calls?: unknown[] }

const AGY_EDIT_TOOLS = ["write_file", "edit_file"]
// EXTERNAL: agy transcript 在首条回复完成时才落盘，高档位思考可超健康门期限
const AGY_QUIET_HEALTHY_MS = 20_000
const HEALTH_GATE_TIMEOUT_MS = 45_000

function replaceSymlinkAtomic(src: string, dst: string): void {
  try {
    if (readlinkSync(dst) === src) return
  } catch {}
  const tmp = `${dst}.${process.pid}.${Math.random().toString(36).slice(2, 6)}.lnk`
  try {
    symlinkSync(src, tmp, lstatSync(src).isDirectory() ? "dir" : "file")
    if (existsSync(dst) && !lstatSync(dst).isSymbolicLink()) rmSync(dst, { recursive: true, force: true })
    renameSync(tmp, dst)
  } catch (e) {
    rmSync(tmp, { force: true })
    try {
      if (readlinkSync(dst) === src) return
    } catch {}
    throw e
  }
}

export function prepareEnv(exclude: readonly string[]): void {
  const main = join(homedir(), ".pi", "agent")
  mkdirSync(join(SUB_HOME, "sessions"), { recursive: true })
  mkdirSync(join(SUB_HOME, "tmp"), { recursive: true })
  const own = new Set(["settings.json", "sessions", "tmp", "config.toml", "agent-prompts"])
  const linked = readdirSync(main).filter((ent) => !own.has(ent))
  for (const ent of linked) replaceSymlinkAtomic(join(main, ent), join(SUB_HOME, ent))
  const linkedSet = new Set(linked)
  for (const ent of readdirSync(SUB_HOME)) {
    if (own.has(ent) || linkedSet.has(ent) || ent.endsWith(".lnk") || ent.endsWith(".tmp")) continue
    const dst = join(SUB_HOME, ent)
    try {
      if (!lstatSync(dst).isSymbolicLink()) continue
      const target = resolve(SUB_HOME, readlinkSync(dst))
      if (target === join(main, ent) && !existsSync(target)) unlinkSync(dst)
    } catch {}
  }

  const pkgName = (p: any): string | null => {
    const raw = p && typeof p === "object" ? p.source : p
    if (typeof raw !== "string" || !raw) return null
    const s = raw.replace(/^-/, "")
    const bare = s.includes(":") && !s.startsWith("/") ? s.split(":").slice(1).join(":") : s
    return bare.split("/").filter(Boolean).at(-1)?.split("@")[0] ?? null
  }
  const settings = JSON.parse(readFileSync(join(main, "settings.json"), "utf8"))
  if (Array.isArray(settings.packages)) {
    settings.packages = settings.packages.map((p: any) => {
      const name = pkgName(p)
      if (!name || !exclude.includes(name)) return p
      if (p && typeof p === "object") {
        const src = String(p.source)
        return src.startsWith("-") ? p : { ...p, source: `-${src}` }
      }
      return typeof p === "string" && !p.startsWith("-") ? `-${p}` : p
    })
  }
  writeFileAtomic(join(SUB_HOME, "settings.json"), `${JSON.stringify(settings, null, 2)}\n`, true)
}

function buildAgentName(profile: string, slug: string): string {
  const suffix = `${Date.now().toString(36)}${Math.random().toString(36).slice(2, 4)}`
  const p = profile.toLowerCase()
  const budget = 32 - 2 - suffix.length - p.length
  const name =
    budget >= 1
      ? `${p}-${slug.slice(0, budget).replace(/-$/, "")}-${suffix}`
      : `${p.slice(0, 31 - suffix.length).replace(/-$/, "")}-${suffix}`
  if (name.length > 32) throw new Error(`无法构造 32 字符内的 agent 名（profile='${profile}' slug='${slug}'）`)
  return name
}

// EXTERNAL: pi 的 --session-id 落盘为 <ts>_<id>.jsonl，子目录名由 pi 按 cwd 哈希决定
function sessionLocator(sessionId: string): () => string | null {
  let found: string | null = null
  return () => {
    if (found) return found
    const root = join(SUB_HOME, "sessions")
    if (!existsSync(root)) return null
    for (const d of readdirSync(root, { withFileTypes: true })) {
      if (!d.isDirectory()) continue
      try {
        const f = readdirSync(join(root, d.name)).find((x) => x.endsWith(`_${sessionId}.jsonl`))
        if (f) return (found = join(root, d.name, f))
      } catch {}
    }
    return null
  }
}

export function observeHealth(text: string): HealthObservation {
  let reason = ""
  for (const line of text.trim().split("\n")) {
    let event: any
    try {
      event = JSON.parse(line)
    } catch {
      continue
    }
    const message = event?.type === "message" ? event.message : null
    if (message?.role !== "assistant") continue
    if (message.stopReason !== "error") return { status: "healthy" }
    reason = message.errorMessage || "model error"
  }
  return reason ? { status: "error", reason } : { status: "none" }
}

function agySteps(transcript: string): AgyStep[] {
  if (!existsSync(transcript)) return []
  return readFileSync(transcript, "utf8")
    .split("\n")
    .flatMap((line) => {
      try {
        return [JSON.parse(line)]
      } catch {
        return []
      }
    })
}

function observeAgy(runDir: string): HealthObservation {
  const rootFile = join(runDir, "root.json")
  const root = readJson<AgyRoot>(rootFile)
  const stop = readJson<{ terminationReason: string; error: string }>(join(runDir, "stop.json"))
  if (root && agySteps(root.transcriptPath).some((s) => s.type === "PLANNER_RESPONSE")) {
    return { status: "healthy" }
  }
  if (stop) {
    return {
      status: "error",
      final: true,
      reason: stop.error || `agy 在模型响应前停止（${stop.terminationReason}）`,
    }
  }
  if (root) {
    try {
      if (Date.now() - statSync(rootFile).mtimeMs > AGY_QUIET_HEALTHY_MS) return { status: "healthy" }
    } catch {}
  }
  return { status: "none" }
}

export function prepareRunnerPlan(g: Agent, slug: string, task: string, intercom: string): RunnerPlan {
  const profile = g.name.toLowerCase()
  const agentName = buildAgentName(profile, slug)
  const promptFile = g.body ? join(SUB_HOME, "tmp", "agent-prompts", `${profile}.md`) : undefined
  if (promptFile) writeFileAtomic(promptFile, `${g.body}\n`, true)

  if (g.runner === "agy") {
    const runDir = join(SUB_HOME, "tmp", "agy", agentName)
    writeFileAtomic(
      join(runDir, "meta.json"),
      JSON.stringify({ agentName, profile: g.name, intercom, readOnly: !canEdit(g.tools), promptFile }),
    )
    return {
      agentName,
      profile,
      launch: {
        kind: "agy",
        env: { [AGY_RUN_ENV]: runDir },
        cmd: AGY_CMD,
        args: [
          "--model",
          agyCliModelId(g),
          "--dangerously-skip-permissions",
          "--settings",
          JSON.stringify({ trustedWorkspaces: [process.cwd()] }),
        ],
        promptArgs: (p) => ["-i", p],
      },
      prompt: `你是通过 spawn-subagent 启动的 agy 子代理（profile: ${g.name}），按系统消息中的 spawn-subagent 约定工作。\n\n任务原文:\n---\n${task}\n---`,
      observe: () => observeAgy(runDir),
      onHealthy: () => writeFileAtomic(join(runDir, "gated"), ""),
    }
  }

  const sessionId = randomUUID()
  const locate = sessionLocator(sessionId)
  return {
    agentName,
    profile,
    launch: {
      kind: "pi",
      env: { PI_CODING_AGENT_DIR: SUB_HOME },
      cmd: PI_CMD,
      args: [
        "--session-id",
        sessionId,
        "--model",
        g.model,
        "--thinking",
        g.thinking,
        "--tools",
        g.tools,
        ...(promptFile ? ["--append-system-prompt", promptFile] : []),
      ],
      promptArgs: (p) => ["--", p],
    },
    prompt: `你是通过 spawn-subagent 启动的 pi 子代理（profile: ${g.name}）。

回传协议:
- 完成或受阻时，用 intercom 工具向主代理 session 发送一条结论消息:
  intercom({ action: "send", to: "${intercom}", message: "<结论>" })
- 结论消息第一行必须是 [${agentName}]（你的 agent 名），供主代理对账。
- 消息格式由下方任务描述，不设固定字段。
- 阻塞或失败时保留当前 pane 供主代理检查，不要自行关闭。

任务原文:
---
${task}
---`,
    observe: () => {
      const f = locate()
      return f && existsSync(f) ? observeHealth(readFileSync(f, "utf8")) : { status: "none" }
    },
  }
}

export async function gateAgent(
  target: GatedTarget,
  timeoutMs = HEALTH_GATE_TIMEOUT_MS,
): Promise<DispatchResult> {
  const deadline = Date.now() + timeoutMs
  let lastErr = ""
  let healthy = false
  while (Date.now() < deadline) {
    let obs: HealthObservation = { status: "none" }
    try {
      obs = target.observe()
    } catch {}
    if (obs.status === "healthy") {
      healthy = true
      break
    }
    if (obs.status === "error") {
      lastErr = obs.reason ?? "model error"
      if (obs.final || CONFIG_ERROR_RE.test(lastErr)) break
    }
    try {
      if (target.alive && !target.alive()) {
        lastErr ||= "pane exited before model response"
        break
      }
    } catch {}
    await sleep(1_000)
  }
  if (!healthy) {
    try {
      target.closePane()
    } catch {}
    const reason = lastErr ? classifyFailure(lastErr) : "transient: health-check timeout (no model response)"
    return dispatchResult(target.agent, target.slug, "-", target.agentName, reason)
  }
  target.onHealthy?.()
  return dispatchResult(target.agent, target.slug, target.pane, target.agentName)
}

export function agyHookEvent(event: string, input: any, meta: AgyMeta, runDir: string): object {
  const rootFile = join(runDir, "root.json")
  if (event === "session-start") {
    mkdirSync(dirname(rootFile), { recursive: true })
    try {
      writeFileSync(
        rootFile,
        JSON.stringify({ conversationId: input.conversationId, transcriptPath: input.transcriptPath }),
        { flag: "wx" },
      )
    } catch (e: any) {
      if (e?.code === "EEXIST") return {}
      throw e
    }
    const body = meta.promptFile ? readFileSync(meta.promptFile, "utf8").trim() : ""
    const rules = [
      `你是 spawn-subagent 派发的子代理（profile: ${meta.profile}，agent 名: ${meta.agentName}），为另一个会话里的主代理工作。`,
      "每轮结束时，你的最终回复会被自动原样转发给主代理；不要调用任何工具回传。",
      "不派生子代理，不用 ask_question 向用户提问：缺信息或受阻时，在最终回复里写明原因与所需信息。",
      ...(meta.readOnly ? ["你是只读角色：不要修改任何文件，包括通过命令修改。"] : []),
    ]
    const systemMessage = `${body}\n\n## spawn-subagent 约定\n${rules.map((r) => `- ${r}`).join("\n")}`.trim()
    return { injectSteps: [{ systemMessage: { systemMessage } }] }
  }
  if (event === "pre-tool") {
    const tool = String(input.toolCall?.name ?? "")
    if (AGY_EDIT_TOOLS.includes(tool)) {
      return meta.readOnly
        ? { decision: "deny", reason: `只读 profile（${meta.profile}）不能修改文件` }
        : { decision: "allow" }
    }
    return {
      decision: "deny",
      reason: `spawn-subagent 子代理不能使用 ${tool}：不派生子代理，也不向用户提问；受阻时在最终回复中说明`,
    }
  }
  if (event === "stop") {
    const root = readJson<AgyRoot>(rootFile)
    if (!root || root.conversationId !== input.conversationId) return {}
    if (input.fullyIdle === false && !input.error) return {}
    writeFileAtomic(
      join(runDir, "stop.json"),
      JSON.stringify({ terminationReason: input.terminationReason, error: input.error ?? "" }),
    )
    const steps = agySteps(root.transcriptPath)
    if (!steps.some((s) => s.type === "PLANNER_RESPONSE") && !existsSync(join(runDir, "gated"))) return {}
    const lastUser = steps.findLastIndex((s) => s.type === "USER_INPUT")
    const lastPlan = steps.slice(lastUser + 1).findLast((s) => s.type === "PLANNER_RESPONSE")
    const finalText = lastPlan && !lastPlan.tool_calls?.length ? lastPlan.content?.trim() : ""
    const sentFile = join(runDir, "sent")
    const key = `${steps.length}`
    if (existsSync(sentFile) && readFileSync(sentFile, "utf8") === key) return {}
    const body = input.error
      ? `agy 中断（${input.terminationReason}）: ${input.error}${finalText ? `\n\n${finalText}` : ""}`
      : finalText || `agy 已停止（${input.terminationReason}），本轮没有最终回复`
    const r = spawnSync(
      process.execPath,
      [INTERCOM_CLI, "send", "--to", meta.intercom, "--name", meta.agentName, "--text", `[${meta.agentName}]\n${body}`, "--json"],
      { encoding: "utf8", timeout: 20_000, cwd: input.cwd && existsSync(input.cwd) ? input.cwd : undefined },
    )
    if (r.status !== 0) {
      throw new Error(`intercom 投递失败: ${(r.stdout || r.stderr || String(r.error)).trim()}`)
    }
    writeFileAtomic(sentFile, key)
  }
  return {}
}

export async function runAgyHook(event: string): Promise<void> {
  const runDir = process.env[AGY_RUN_ENV] ?? ""
  let reply: object = {}
  try {
    const input = JSON.parse(await Bun.stdin.text())
    const meta = readJson<AgyMeta>(join(runDir, "meta.json"))
    if (!meta) throw new Error(`派发目录缺 meta.json: ${runDir}`)
    reply = agyHookEvent(event, input, meta, runDir)
  } catch (e: any) {
    try {
      appendFileSync(join(runDir, "hook.log"), `${new Date().toISOString()} ${event}: ${e.stack ?? e}\n`)
    } catch {}
    // EXTERNAL: agy hook 异常时默认 fail-open 放行，pre-tool 须显式返回 deny 保住只读与防嵌套约束
    if (event === "pre-tool") {
      reply = { decision: "deny", reason: `spawn-subagent hook 出错: ${e.message ?? e}` }
    }
  }
  console.log(JSON.stringify(reply))
}
