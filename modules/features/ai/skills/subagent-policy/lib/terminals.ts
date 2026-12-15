import { execFileSync } from "node:child_process"
import {
  AGY_RUN_ENV,
  CliError,
  cliError,
  dispatchResult,
  shellQuote,
  sleep,
  type Backend,
  type BackendKind,
  type ManagedSubagent,
  type Runner,
  type TerminalBackendKind,
} from "./core.ts"
import {
  ensureAgyInbox,
  inboxSocketPath,
  registerInboxAgent,
  resolveTerminalHost,
} from "./inbox.ts"
import { createTerminalCatalogLoader } from "./profiles.ts"
import {
  gateAgent,
  prepareEnv,
  prepareRunnerPlan,
  type GatedTarget,
  type LaunchSpec,
} from "./runners.ts"

type TermDriver = {
  kind: TerminalBackendKind
  supportsFinished: boolean
  validate(forDispatch: boolean): void
  start(o: {
    agentName: string
    profile: string
    slug: string
    launch: LaunchSpec
    prompt: string
  }): Promise<{ pane: string; alive?: () => boolean }>
  send(pane: string, text: string): Promise<boolean>
  close(pane: string): void
  list?(): ManagedSubagent[]
  getRunner?(pane: string): Runner | undefined
  focusMain?(): void
}

type KittyWindow = { id: number; lines: number; user_vars?: Record<string, string> }
type KittyTab = { layout: string; windows: KittyWindow[] }

const BACKEND_ENVS: readonly (readonly [string, BackendKind])[] = [
  ["PASEO_AGENT_ID", "paseo"],
  ["HC_TERMINAL_ID", "hc"],
  ["HERDR_PANE_ID", "herdr"],
  ["KITTY_WINDOW_ID", "kitty"],
]
const HERDR_START_READY_MS = 10_000
const HC_SPAWN_LABEL = "spawned-by=spawn-subagent"

const envPairs = (env: Record<string, string>) => Object.entries(env).map(([k, v]) => `${k}=${v}`)
const parseRunner = (v: unknown): Runner | undefined => (v === "pi" || v === "agy" ? v : undefined)
const isKittyChild = (w: KittyWindow, main: string) =>
  w.user_vars?.subagent === "1" && w.user_vars?.subagent_parent === main

function stripEnvs(): string[] {
  return [
    AGY_RUN_ENV,
    ...Object.keys(process.env).filter(
      (k) => k.startsWith("ANTIGRAVITY_") && /^[A-Za-z_][A-Za-z0-9_]*$/.test(k),
    ),
  ]
}

const herdr = (args: string[]) => JSON.parse(execFileSync("herdr", args, { encoding: "utf8" }))

function paneShellAlive(pane: string): boolean | undefined {
  try {
    const pid = herdr(["pane", "process-info", "--pane", pane]).result.process_info?.shell_pid
    return typeof pid === "number" && pid > 0
  } catch {
    return undefined
  }
}

function layoutHerdrPane(mainPane: string): string {
  const layout = herdr(["pane", "layout", "--pane", mainPane]).result.layout
  const mainRect = layout.panes.find((p: any) => p.pane_id === mainPane)?.rect
  if (!mainRect) throw new Error(`找不到主 pane ${mainPane} 的布局信息`)
  const target = layout.panes
    .filter((p: any) => p.rect.x > mainRect.x)
    .sort((a: any, b: any) => a.rect.y - b.rect.y)
    .at(-1)?.pane_id
  const newPane: string = target
    ? herdr(["pane", "split", "--pane", target, "--direction", "down", "--ratio", "0.5", "--no-focus"])
        .result.pane.pane_id
    : herdr([
        "pane",
        "split",
        "--pane",
        mainPane,
        "--direction",
        "right",
        "--ratio",
        "0.55",
        "--no-focus",
      ]).result.pane.pane_id

  for (let i = 0; i < 6; i++) {
    const l = herdr(["pane", "layout", "--pane", mainPane]).result.layout
    const cur = l.panes.find((q: any) => q.pane_id === newPane)
    if (!cur) break
    const colX = cur.rect.x
    const panes = l.panes
      .filter((p: any) => p.rect.x === colX)
      .sort((a: any, b: any) => a.rect.y - b.rect.y)
    const n = panes.length
    if (n < 2) break
    const splits = l.splits
      .filter((s: any) => s.direction === "down" && Math.abs((s.rect?.x ?? -1) - colX) < 1)
      .sort((a: any, b: any) => a.rect.y - b.rect.y)
    if (splits.length < n - 1) break
    let changed = false
    for (let k = n - 2; k >= 0; k--) {
      const delta = Math.round((1 / (n - k) - splits[k].ratio) * 1e6) / 1e6
      if (delta === 0) continue
      herdr([
        "pane",
        "resize",
        "--pane",
        (delta > 0 ? panes[k] : panes[k + 1]).pane_id,
        "--direction",
        delta > 0 ? "down" : "up",
        "--amount",
        String(Math.abs(delta)),
      ])
      changed = true
    }
    if (!changed) break
  }
  return newPane
}

async function herdrPrompt(pane: string, prompt: string): Promise<boolean> {
  for (let i = 0; i < 20; i++) {
    try {
      const out = execFileSync("herdr", ["agent", "prompt", pane, prompt], { encoding: "utf8" })
      if (out.includes('"type":"agent_prompted"')) return true
    } catch {}
    await sleep(2_000)
  }
  return false
}

// EXTERNAL: split 后立刻 agent start 时新 pane 的 shell 仍在初始化，herdr(#2773/#3208) 返回 agent_pane_busy，须在窗口内重试
async function herdrAgentStart(agentName: string, pane: string, kind: Runner, args: string[]) {
  const deadline = Date.now() + HERDR_START_READY_MS
  for (;;) {
    try {
      return herdr(["agent", "start", agentName, "--kind", kind, "--pane", pane, "--", ...args])
    } catch (e: any) {
      let code: string | undefined
      try {
        code = JSON.parse(String(e.stderr || e.stdout || ""))?.error?.code
      } catch {}
      if (code !== "agent_pane_busy" || Date.now() >= deadline || paneShellAlive(pane) === false) {
        throw e
      }
      await sleep(250)
    }
  }
}

const herdrTerm: TermDriver = {
  kind: "herdr",
  supportsFinished: false,
  validate() {
    const pane = process.env.HERDR_PANE_ID!
    try {
      herdr(["pane", "get", pane])
    } catch (e: any) {
      throw new CliError("context", `HERDR_PANE_ID='${pane}' 不可用（${cliError(e)}）`)
    }
  },
  async start({ agentName, launch, prompt }) {
    const newPane = layoutHerdrPane(process.env.HERDR_PANE_ID!)
    const closeNew = () => {
      try {
        execFileSync("herdr", ["pane", "close", newPane])
      } catch {}
    }
    try {
      const unsets = stripEnvs().filter((k) => !(k in launch.env))
      const exports = Object.entries(launch.env)
        .map(([k, v]) => `${k}=${shellQuote(v)}`)
        .join(" ")
      const setup = [unsets.length ? `unset ${unsets.join(" ")}` : "", exports ? `export ${exports}` : ""]
        .filter(Boolean)
        .join("; ")
      if (setup) execFileSync("herdr", ["pane", "run", newPane, setup])
      await herdrAgentStart(agentName, newPane, launch.kind, launch.args)
    } catch (e: any) {
      closeNew()
      throw new Error(`启动失败: ${String(e.message ?? e)}`)
    }
    if (!(await herdrPrompt(newPane, prompt))) {
      closeNew()
      throw new Error("prompt 注入失败（20 次重试后 pane 未就绪）")
    }
    return { pane: newPane }
  },
  send: herdrPrompt,
  close: (pane) => {
    execFileSync("herdr", ["pane", "close", pane])
  },
  focusMain: () => {
    execFileSync("herdr", ["agent", "focus", process.env.HERDR_PANE_ID!])
  },
}

const kitten = (args: string[], input?: string) =>
  execFileSync("kitten", ["@", ...args], { encoding: "utf8", input })
const kittyTabs = (): KittyTab[] => JSON.parse(kitten(["ls"])).flatMap((o: any) => o.tabs)
const kittyAllWindows = () => kittyTabs().flatMap((t) => t.windows)
const kittyFindWindow = (pane: string) => kittyAllWindows().find((w) => String(w.id) === pane)

function kittyTabOf(main: string): KittyTab {
  const tab = kittyTabs().find((t) => t.windows.some((w) => String(w.id) === main))
  if (!tab) throw new Error(`kitty 找不到主窗口 ${main}`)
  return tab
}

const kittyTabChildren = (main: string) => kittyTabOf(main).windows.filter((w) => isKittyChild(w, main))

function requireKittyChild(pane: string): KittyWindow {
  const main = process.env.KITTY_WINDOW_ID!
  const w = kittyFindWindow(pane)
  if (!w) throw new CliError("transient", `kitty 窗口 ${pane} 不存在`)
  if (!isKittyChild(w, main)) {
    throw new CliError("context", `kitty 窗口 ${pane} 不是当前主窗口 ${main} 通过 spawn-subagent 启动的子窗口`)
  }
  return w
}

function kittyEqualize(main: string): void {
  for (let i = 0; i < 6; i++) {
    const right = kittyTabChildren(main)
    if (right.length < 2) return
    const want = Math.floor(right.reduce((sum, w) => sum + w.lines, 0) / right.length)
    let changed = false
    for (const w of right.slice(0, -1)) {
      const cur = kittyTabChildren(main).find((x) => x.id === w.id)
      if (!cur) return
      const delta = want - cur.lines
      if (Math.abs(delta) < 2) continue
      kitten(["resize-window", "--match", `id:${w.id}`, "--axis=vertical", "--increment", String(delta)])
      changed = true
    }
    if (!changed) return
  }
}

const kittyTerm: TermDriver = {
  kind: "kitty",
  supportsFinished: false,
  validate(forDispatch) {
    const main = process.env.KITTY_WINDOW_ID!
    let layout: string
    try {
      layout = kittyTabOf(main).layout
    } catch (e: any) {
      throw new CliError("context", `KITTY_WINDOW_ID='${main}' 不可用（${cliError(e)}）`)
    }
    if (forDispatch && layout !== "splits") {
      throw new CliError("context", `kitty 当前 tab 布局为 '${layout}'，需要 splits`)
    }
  },
  async start({ agentName, profile, slug, launch, prompt }) {
    const main = process.env.KITTY_WINDOW_ID!
    const anchor = kittyTabChildren(main).at(-1)?.id
    const placement = anchor
      ? ["--location=hsplit", "--bias=50", "--next-to", `id:${anchor}`]
      : ["--location=vsplit", "--bias=45", "--next-to", `id:${main}`]
    const vars = [
      "subagent=1",
      `subagent_parent=${main}`,
      `subagent_name=${agentName}`,
      `subagent_profile=${profile}`,
      `subagent_slug=${slug}`,
      `subagent_runner=${launch.kind}`,
      `subagent_created=${Date.now()}`,
    ].flatMap((v) => ["--var", v])

    let pane: string
    try {
      pane = kitten([
        "launch",
        "--match",
        `window_id:${main}`,
        "--copy-env",
        "--keep-focus",
        "--cwd",
        process.cwd(),
        ...vars,
        ...stripEnvs().flatMap((name) => ["--env", name]),
        ...envPairs(launch.env).flatMap((p) => ["--env", p]),
        ...placement,
        "--",
        ...launch.cmd,
        ...launch.args,
        ...launch.promptArgs(prompt),
      ]).trim()
    } catch (e: any) {
      throw new Error(`启动失败: ${String(e.message ?? e)}`)
    }
    try {
      kittyEqualize(main)
    } catch (e: any) {
      try {
        kitten(["close-window", "--match", `id:${pane}`])
      } catch {}
      throw new Error(`布局调整失败: ${String(e.message ?? e)}`)
    }
    return {
      pane,
      alive: () => {
        try {
          return kittyFindWindow(pane) !== undefined
        } catch {
          return true
        }
      },
    }
  },
  async send(pane, text) {
    requireKittyChild(pane)
    kitten(["send-text", "--match", `id:${pane}`, "--bracketed-paste=enable", "--stdin"], text)
    await sleep(1_000)
    kitten(["send-key", "--match", `id:${pane}`, "enter"])
    return true
  },
  close(pane) {
    requireKittyChild(pane)
    kitten(["close-window", "--match", `id:${pane}`])
  },
  list() {
    const main = process.env.KITTY_WINDOW_ID!
    const now = Date.now()
    return kittyAllWindows()
      .filter((w) => isKittyChild(w, main))
      .map((w) => {
        const v = w.user_vars ?? {}
        return {
          id: String(w.id),
          name: v.subagent_name ?? String(w.id),
          profile: v.subagent_profile ?? "-",
          slug: v.subagent_slug ?? "-",
          state: "running" as const,
          ageMs: Math.max(0, now - (Number(v.subagent_created) || now)),
        }
      })
  },
  getRunner: (pane) => parseRunner(kittyFindWindow(pane)?.user_vars?.subagent_runner),
}

const hcOut = (args: string[]) =>
  JSON.parse(execFileSync("hc", args, { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }))

function hcGet(id: string): any | null {
  try {
    return hcOut(["get", "--json", id])
  } catch (e: any) {
    if (e.status === 3) return null
    throw e
  }
}

function requireHcChild(pane: string): any {
  const t = hcGet(pane)
  if (!t) throw new CliError("transient", `终端 ${pane} 不存在`)
  if (t.parent !== process.env.HC_TERMINAL_ID) {
    throw new CliError("context", `终端 ${pane} 不是当前终端启动的子终端`)
  }
  return t
}

const hcTerm: TermDriver = {
  kind: "hc",
  supportsFinished: true,
  validate() {
    const id = process.env.HC_TERMINAL_ID!
    let t: any
    try {
      t = hcGet(id)
    } catch (e: any) {
      throw new CliError("context", `HC_TERMINAL_ID='${id}' 无法查询（${cliError(e)}）`)
    }
    if (!t) throw new CliError("context", `HC_TERMINAL_ID='${id}' 不存在`)
    if (t.state !== "live") throw new CliError("context", `HC_TERMINAL_ID='${id}' 已结束`)
  },
  async start({ agentName, profile, slug, launch, prompt }) {
    let pane: string
    try {
      const out = hcOut([
        "run",
        "--bg",
        "--json",
        "--name",
        agentName,
        "--parent",
        process.env.HC_TERMINAL_ID!,
        "--cwd",
        process.cwd(),
        "--label",
        HC_SPAWN_LABEL,
        "--label",
        `profile=${profile}`,
        "--label",
        `slug=${slug}`,
        "--label",
        `runner=${launch.kind}`,
        "env",
        ...stripEnvs().flatMap((name) => ["-u", name]),
        ...envPairs(launch.env),
        `PATH=${process.env.PATH}`,
        ...launch.cmd,
        ...launch.args,
        ...launch.promptArgs(prompt),
      ])
      if (typeof out?.address !== "string") throw new Error("hc run 未返回 address")
      pane = out.address
    } catch (e: any) {
      throw new Error(`启动失败: ${cliError(e)}`)
    }
    return {
      pane,
      alive: () => {
        try {
          return hcGet(pane)?.state === "live"
        } catch {
          return true
        }
      },
    }
  },
  async send(pane, text) {
    requireHcChild(pane)
    try {
      execFileSync("hc", ["send", "--json", pane, text], { stdio: "ignore" })
      return true
    } catch {
      return false
    }
  },
  close(pane) {
    requireHcChild(pane)
    execFileSync("hc", ["kill", "--json", pane], { stdio: "ignore" })
    execFileSync("hc", ["rm", "--json", pane], { stdio: "ignore" })
  },
  list() {
    const { terminals } = hcOut(["ls", "--all", "--json", "--label", HC_SPAWN_LABEL])
    const now = Date.now()
    return terminals.flatMap((x: any) => {
      const t = hcGet(x.address)
      if (!t || t.parent !== process.env.HC_TERMINAL_ID) return []
      return [
        {
          id: t.address,
          name: t.name,
          profile: t.labels?.profile ?? "-",
          slug: t.labels?.slug ?? "-",
          state: t.state === "live" ? ("running" as const) : ("finished" as const),
          ageMs: Math.max(0, now - t.created_ms),
        },
      ]
    })
  },
  getRunner: (pane) => parseRunner(hcGet(pane)?.labels?.runner),
}

export function detectBackend(): BackendKind {
  for (const [envKey, kind] of BACKEND_ENVS) {
    if (process.env[envKey]?.trim()) return kind
  }
  throw new CliError(
    "context",
    "需要在 Paseo（PASEO_AGENT_ID）、Herdr.app（HC_TERMINAL_ID）、旧 Herdr（HERDR_PANE_ID）或 Kitty（KITTY_WINDOW_ID）中运行",
  )
}

export function createTerminalBackend(
  kind: TerminalBackendKind,
  opts: { entryScript: string; exclude: readonly string[]; requireHost: boolean; forDispatch: boolean },
): Backend {
  const term = kind === "hc" ? hcTerm : kind === "herdr" ? herdrTerm : kittyTerm
  term.validate(opts.forDispatch)
  const host = opts.requireHost ? resolveTerminalHost() : null
  const ensureMailbox = async () => {
    if (host?.isAgyHost) await ensureAgyInbox(host.intercom, opts.entryScript)
  }

  return {
    kind,
    supportsFinished: term.supportsFinished,
    loadCatalog: createTerminalCatalogLoader(),
    async dispatch(entries) {
      if (!host) throw new CliError("context", "缺少终端宿主回传上下文")
      await ensureMailbox()
      if (entries.some((e) => e.agent.runner === "pi")) prepareEnv(opts.exclude)

      const launched: { entry: (typeof entries)[number]; target: GatedTarget | null; error?: string }[] = []
      for (const entry of entries) {
        try {
          const plan = prepareRunnerPlan(entry.agent, entry.slug, entry.task, host.intercom)
          const { pane, alive } = await term.start({
            agentName: plan.agentName,
            profile: plan.profile,
            slug: entry.slug,
            launch: plan.launch,
            prompt: plan.prompt,
          })
          if (host.isAgyHost) {
            await registerInboxAgent(inboxSocketPath(host.intercom), {
              agentName: plan.agentName,
              id: pane,
              profile: entry.agent.name,
              slug: entry.slug,
            })
          }
          launched.push({
            entry,
            target: {
              agent: entry.agent,
              slug: entry.slug,
              pane,
              agentName: plan.agentName,
              observe: plan.observe,
              onHealthy: plan.onHealthy,
              alive,
              closePane: () => term.close(pane),
            },
          })
        } catch (e: any) {
          launched.push({ entry, target: null, error: String(e?.message ?? e) })
        }
      }
      return Promise.all(
        launched.map(({ entry, target, error }) =>
          target
            ? gateAgent(target)
            : Promise.resolve(dispatchResult(entry.agent, entry.slug, "-", "-", `launch-error: ${error}`)),
        ),
      )
    },
    async resume(targetId, task) {
      if (!host) throw new CliError("context", "缺少终端宿主回传上下文")
      await ensureMailbox()
      let sent: boolean
      try {
        const prompt =
          term.getRunner?.(targetId) === "agy"
            ? `（会话延续）新任务，完成后直接输出最终结论:\n---\n${task}`
            : `（会话延续）新任务，完成后按首条任务的回传协议向主代理（session ${host.intercom}）回报结论:\n---\n${task}`
        sent = await term.send(targetId, prompt)
      } catch (e: any) {
        if (e instanceof CliError) throw e
        throw new CliError("transient", `resume 发送失败（${cliError(e)}）: ${targetId}`)
      }
      if (!sent) throw new CliError("transient", `resume 注入失败（pane '${targetId}' 未就绪或已关闭）`)
      return targetId
    },
    list: term.list
      ? async () => {
          try {
            return term.list!()
          } catch (e: any) {
            if (e instanceof CliError) throw e
            throw new CliError("transient", `查询子代理列表失败（${cliError(e)}）`)
          }
        }
      : undefined,
    async close(targetId) {
      try {
        term.close(targetId)
        term.focusMain?.()
      } catch (e: any) {
        if (e instanceof CliError) throw e
        throw new CliError("transient", `关闭失败（${cliError(e)}）: ${targetId}`)
      }
      return targetId
    },
  }
}
