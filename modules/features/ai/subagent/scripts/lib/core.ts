import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs"
import { homedir } from "node:os"
import { dirname, join } from "node:path"

export type Runner = "pi" | "agy"
export type BackendKind = "paseo" | "hc" | "herdr" | "tern" | "kitty"
export type TerminalBackendKind = Exclude<BackendKind, "paseo">
export type ErrorCategory = "context" | "config" | "transient" | "launch" | "usage"
export type Overrides = { model?: string; thinking?: string }

export type Agent = {
  name: string
  runner: Runner
  model: string
  thinking: string
  tools: string
  exclude: string[]
  description: string
  body: string
}

export type DispatchEntry = { agent: Agent; slug: string; task: string }

export type DispatchResult = {
  profile: string
  slug: string
  model: string
  thinking: string
  pane: string
  agentName: string
  healthy: boolean
  reason?: string
}

export type ManagedSubagent = {
  id: string
  name: string
  profile: string
  slug: string
  state: "running" | "finished" | "error"
  ageMs: number
}

export type ModelCatalogEntry = { id: string; thinkingOptions: readonly string[] }
export type ModelCatalog = ReadonlyMap<string, ModelCatalogEntry>
export type CatalogLoader = (runner: Runner) => Promise<ModelCatalog>

export type Backend = {
  readonly kind: BackendKind
  readonly supportsFinished: boolean
  readonly loadCatalog: CatalogLoader
  dispatch(entries: readonly DispatchEntry[]): Promise<DispatchResult[]>
  resume(targetId: string, task: string): Promise<string>
  list?: () => Promise<ManagedSubagent[]>
  close(targetId: string): Promise<string>
}

export class CliError extends Error {
  constructor(
    readonly category: ErrorCategory,
    message: string,
    readonly exitCode = 1,
  ) {
    super(message)
    this.name = "CliError"
  }

  format(): string {
    if (this.category === "usage") return `spawn-subagent: ${this.message}`
    const prefix = this.category === "transient" ? "transient" : `${this.category}-error`
    return `spawn-subagent: ${prefix}: ${this.message}`
  }
}

export const SUB_HOME = join(homedir(), ".pi", "agent-subagent")
export const SUBAGENT_CONFIG_PATH = join(SUB_HOME, "config.toml")
export const PROMPTS_DIR = join(SUB_HOME, "agent-prompts")
export const AGENTS_DIR = join(homedir(), ".pi", "agent", "agents")
export const OMP_CONFIG_PATH = join(homedir(), ".omp", "agent", "config.yml")
export const INTERCOM_ROOT = join(homedir(), ".pi", "agent", "npm", "node_modules", "pi-intercom")
export const INTERCOM_CLI = join(INTERCOM_ROOT, "cli.ts")
export const AGY_PLUGIN_HOOKS = join(
  homedir(),
  ".gemini",
  "config",
  "plugins",
  "spawn-subagent",
  "hooks.json",
)
export const AGY_RUN_ENV = "SPAWN_SUBAGENT_AGY_RUN"
export const AGY_HOST_ENV = "ANTIGRAVITY_CONVERSATION_ID"
export const DEFAULT_WAIT_TIMEOUT_SEC = 300

export const PI_CMD = ["pi"] as const
export const AGY_CMD = ["agy"] as const

export const CONFIG_ERROR_RE =
  /(?<![a-z0-9])(?:400|401|403|404|429)(?![a-z0-9])|(?<![a-z])(?:un)?auth(?:entic[a-z]*|oriz[a-z]*)?(?![a-z])|(?<![a-z])(?:forbidden|not_found|resource_exhausted)/i

export const canEdit = (tools: string) => /(^|,)(edit|write)(,|$)/.test(tools)
export const displayModel = (g: Agent) => (g.runner === "agy" ? `agy/${g.model}` : g.model)
export const displayThinking = (g: Agent) => g.thinking || "-"
export const classifyFailure = (reason: string) =>
  CONFIG_ERROR_RE.test(reason) ? `config-error: ${reason}` : `transient: ${reason}`
export const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms))
export const shellQuote = (v: string) => `'${v.replace(/'/g, "'\\''")}'`

export function dispatchResult(
  agent: Agent,
  slug: string,
  pane: string,
  agentName: string,
  reason?: string,
): DispatchResult {
  return {
    profile: agent.name,
    slug,
    model: displayModel(agent),
    thinking: displayThinking(agent),
    pane,
    agentName,
    healthy: reason === undefined,
    ...(reason !== undefined ? { reason } : {}),
  }
}

export function readJson<T>(file: string): T | null {
  try {
    return JSON.parse(readFileSync(file, "utf8")) as T
  } catch {
    return null
  }
}

export function writeFileAtomic(file: string, content: string, skipIfUnchanged = false): void {
  if (skipIfUnchanged && existsSync(file)) {
    try {
      if (readFileSync(file, "utf8") === content) return
    } catch {}
  }
  mkdirSync(dirname(file), { recursive: true })
  const tmp = `${file}.${process.pid}.${Math.random().toString(36).slice(2, 6)}.tmp`
  writeFileSync(tmp, content)
  renameSync(tmp, file)
}

export function cliError(e: unknown): string {
  const err = e as { stderr?: unknown; stdout?: unknown; message?: unknown } | null
  const raw = String(err?.stderr || err?.stdout || "")
  try {
    const parsed = JSON.parse(raw)
    if (typeof parsed?.error?.message === "string") return parsed.error.message
  } catch {}
  return String(err?.stderr || err?.message || e).trim()
}

export function formatAge(ms: number): string {
  const s = Math.max(0, Math.floor(ms / 1000))
  if (s < 60) return `${s}s`
  if (s < 3600) return `${Math.floor(s / 60)}m`
  if (s < 86400) return `${Math.floor(s / 3600)}h`
  return `${Math.floor(s / 86400)}d`
}

export async function mapLimit<T, R>(
  items: readonly T[],
  limit: number,
  fn: (item: T, index: number) => Promise<R>,
): Promise<R[]> {
  const results = new Array<R>(items.length)
  let next = 0
  await Promise.all(
    Array.from({ length: Math.min(limit, items.length) }, async () => {
      while (next < items.length) {
        const i = next++
        results[i] = await fn(items[i]!, i)
      }
    }),
  )
  return results
}

export function formatTable(headers: readonly string[], rows: readonly (readonly string[])[]): string {
  const widths = headers.map((h, i) =>
    Math.max(h.length, ...rows.map((r) => (r[i] ?? "").length)),
  )
  const row = (cols: readonly string[]) =>
    cols.map((c, i) => (i === cols.length - 1 ? c : c.padEnd(widths[i]!))).join("  ")
  return [row(headers), ...rows.map(row)].join("\n")
}
