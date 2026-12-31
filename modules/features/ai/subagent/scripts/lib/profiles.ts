import { execFileSync } from "node:child_process"
import { existsSync, readFileSync } from "node:fs"
import { join } from "node:path"
import {
  AGY_CMD,
  AGY_PLUGIN_HOOKS,
  CliError,
  OMP_CONFIG_PATH,
  PI_CMD,
  PROMPTS_DIR,
  SUBAGENT_CONFIG_PATH,
  canEdit,
  cliError,
  displayModel,
  displayThinking,
  formatTable,
  type Agent,
  type CatalogLoader,
  type DispatchEntry,
  type ModelCatalog,
  type ModelCatalogEntry,
  type Overrides,
  type Runner,
} from "./core.ts"

export type ToolSet = { pi: string; omp?: string }
export type AgentConfigEntry = {
  description?: string
  prompt: string
  tools: string
  runner?: Runner
  model: string
  thinking?: string
}
export type SubagentConfig = {
  exclude: string[]
  toolSets: Record<string, ToolSet>
  agents: Record<string, AgentConfigEntry>
}
export type ModelConfig = { roles: Record<string, string> }
export type ResolvedAgent = { agent: Agent } | { error: string }

const PI_THINKING_LEVELS = ["off", "minimal", "low", "medium", "high", "xhigh", "max"] as const
const PI_THINKING_SET = new Set<string>(PI_THINKING_LEVELS)
const LEVEL_SUFFIX_RE = /:(off|minimal|low|medium|high|xhigh|max)$/
const AGY_SUFFIX_RE = /^(.+)-(minimal|low|medium|high|xhigh|max)$/
const EMPTY_THINKING = new Set(["", "-", "none"])

export function loadSubagentConfig(configPath = SUBAGENT_CONFIG_PATH): SubagentConfig {
  if (!existsSync(configPath)) {
    throw new CliError("config", `子代理配置不存在: ${configPath}（请先运行 just hm 链接 config.toml）`)
  }
  let parsed: unknown
  try {
    parsed = Bun.TOML.parse(readFileSync(configPath, "utf8"))
  } catch (e) {
    throw new CliError("config", `子代理配置不是合法 TOML: ${configPath}（${cliError(e)}）`)
  }
  if (!parsed || typeof parsed !== "object") {
    throw new CliError("config", `子代理配置内容无效: ${configPath}`)
  }
  const raw = parsed as Record<string, unknown>
  if (!Array.isArray(raw.exclude)) {
    throw new CliError("config", `子代理配置缺 exclude 数组: ${configPath}`)
  }
  const toolSets = raw.tool_sets
  if (!toolSets || typeof toolSets !== "object" || !Object.keys(toolSets).length) {
    throw new CliError("config", `子代理配置缺非空 tool_sets: ${configPath}`)
  }
  const rawAgents = raw.agents
  if (!rawAgents || typeof rawAgents !== "object" || !Object.keys(rawAgents).length) {
    throw new CliError("config", `子代理配置缺非空 agents: ${configPath}`)
  }
  const agents: Record<string, AgentConfigEntry> = {}
  for (const [name, entry] of Object.entries(rawAgents as Record<string, AgentConfigEntry>)) {
    const key = name.toLowerCase()
    const runner = entry.runner ?? "pi"
    if (runner === "pi" && entry.model !== `@${key}`) {
      throw new CliError(
        "config",
        `agent '${key}' 的 model 必须是同名 '@${key}'，当前为 '${String(entry.model)}'`,
      )
    }
    agents[key] = entry
  }
  return {
    exclude: raw.exclude as string[],
    toolSets: toolSets as Record<string, ToolSet>,
    agents,
  }
}

export const agyCliModelId = (g: Agent) => (g.thinking ? `${g.model}-${g.thinking}` : g.model)

function normalizeThinking(raw: string, runner: Runner): string {
  const v = raw.trim().toLowerCase()
  if (runner === "pi") return v === "none" || v === "-" ? "off" : v
  return EMPTY_THINKING.has(v) || v === "off" ? "" : v
}

export function validateModelSyntax(model: string, runner: Runner): string | null {
  if (!model.trim()) return "model 不能为空"
  if (model.startsWith("@")) return `运行时不支持 @role 语法 '${model}'，请直接传完整模型 ID`
  if (LEVEL_SUFFIX_RE.test(model)) {
    return `运行时不支持 ':level' 后缀 '${model}'，请用 --thinking 分开传档位`
  }
  if (runner === "pi" && !model.includes("/")) {
    return `pi 模型需要完整 provider/model 格式，收到 '${model}'`
  }
  return null
}

function loadModelConfig(path = OMP_CONFIG_PATH): ModelConfig {
  if (!existsSync(path)) {
    throw new CliError("config", `模型配置不存在: ${path}（model/thinking 只读此文件，无静态兜底）`)
  }
  let doc: any
  try {
    doc = Bun.YAML.parse(readFileSync(path, "utf8"))
  } catch (e: any) {
    throw new CliError("config", `模型配置不是合法 YAML: ${path}（${e.message}）`)
  }
  if (!doc || typeof doc !== "object") throw new CliError("config", `模型配置内容无效: ${path}`)
  return {
    roles: doc.modelRoles && typeof doc.modelRoles === "object" ? doc.modelRoles : {},
  }
}

function resolveSpec(
  spec: string,
  roles: Record<string, string>,
  seen: string[] = [],
): { model: string; thinking: string } | null {
  const m = spec.match(LEVEL_SUFFIX_RE)
  const level = m ? m[1]! : null
  const ref = m ? spec.slice(0, m.index) : spec
  if (ref.startsWith("@")) {
    const role = ref.slice(1)
    const next = !seen.includes(role) ? roles[role] : undefined
    const base = typeof next === "string" ? resolveSpec(next, roles, [...seen, role]) : null
    return base ? { model: base.model, thinking: level ?? base.thinking } : null
  }
  return ref.includes("/") ? { model: ref, thinking: level ?? "" } : null
}

export function readPromptBody(promptName: string, promptsDir = PROMPTS_DIR): string | { error: string } {
  const file = join(promptsDir, `${promptName}.md`)
  if (!existsSync(file)) {
    return { error: `agent-prompts 目录缺少 '${promptName}.md'（请先运行 just hm 链接 agent-prompts）` }
  }
  return readFileSync(file, "utf8").trim()
}

export function resolveAgent(
  profile: string,
  subCfg: SubagentConfig,
  opts: {
    cfg?: ModelConfig | null
    loadCfg?: () => ModelConfig
    overrides?: Overrides
    promptsDir?: string
  } = {},
): ResolvedAgent {
  const ov = opts.overrides
  const hasModelOv = ov?.model !== undefined
  const hasThinkOv = ov?.thinking !== undefined
  const key = profile.toLowerCase()
  const entry = subCfg.agents[key]
  if (!entry) return { error: "config.toml 无对应 agent 条目" }

  const runner = entry.runner ?? "pi"
  if (runner !== "pi" && runner !== "agy") {
    return { error: `agent '${key}' 的 runner 必须是 pi 或 agy，收到 '${String(runner)}'` }
  }
  const toolSet = subCfg.toolSets[entry.tools]
  if (!toolSet || typeof toolSet.pi !== "string" || !toolSet.pi) {
    return { error: `agent '${key}' 引用的 tool_sets.${entry.tools} 缺少 pi 工具集` }
  }
  const body = readPromptBody(entry.prompt, opts.promptsDir)
  if (typeof body !== "string") return { error: body.error }

  if (runner === "agy") {
    const model = (hasModelOv ? ov!.model! : entry.model ?? "").trim()
    if (!model) return { error: `agent '${key}' 缺少有效 model` }
    const syntaxErr = validateModelSyntax(model, "agy")
    if (syntaxErr) return { error: syntaxErr }
    const rawThink = hasThinkOv ? ov!.thinking! : entry.thinking ?? ""
    return {
      agent: {
        name: key,
        runner: "agy",
        model,
        thinking: normalizeThinking(rawThink, "agy"),
        tools: toolSet.pi,
        exclude: [],
        description: entry.description ?? "",
        body,
      },
    }
  }

  let model: string
  let thinking: string
  if (hasModelOv && hasThinkOv) {
    model = ov!.model!.trim()
    thinking = normalizeThinking(ov!.thinking!, "pi")
  } else {
    let cfg: ModelConfig
    try {
      cfg = opts.cfg ?? (opts.loadCfg ? opts.loadCfg() : loadModelConfig())
    } catch (e: any) {
      return { error: e.message ?? String(e) }
    }
    const spec = entry.model
    const resolved = resolveSpec(spec, cfg.roles)
    if (!resolved) {
      const role = spec.startsWith("@") ? spec.slice(1) : spec
      return {
        error: `config.yml 无法解析 '${spec}'（role '${role}' 不在 modelRoles、引用成环或缺 provider/model）`,
      }
    }
    if (!resolved.thinking) return { error: `config.yml 的 '${spec}' 没有 thinking 档位` }
    model = hasModelOv ? ov!.model!.trim() : resolved.model
    thinking = hasThinkOv ? normalizeThinking(ov!.thinking!, "pi") : resolved.thinking
  }

  const syntaxErr = validateModelSyntax(model, "pi")
  if (syntaxErr) return { error: syntaxErr }
  if (!thinking) {
    return { error: "pi 模型需要 thinking 档位（如 off/minimal/low/medium/high/xhigh/max）" }
  }
  return {
    agent: {
      name: key,
      runner: "pi",
      model,
      thinking,
      tools: toolSet.pi,
      exclude: subCfg.exclude,
      description: entry.description ?? "",
      body,
    },
  }
}

export function parseAgyModelsOutput(raw: string): ModelCatalog {
  const byBase = new Map<string, Set<string>>()
  for (const line of raw.split("\n")) {
    const id = line.replace(/\r/g, "").split(/\s+/)[0]?.trim() ?? ""
    if (!/^[a-z0-9][a-z0-9.-]*$/.test(id)) continue
    const m = id.match(AGY_SUFFIX_RE)
    const baseId = m ? m[1]! : id
    const set = byBase.get(baseId) ?? new Set<string>()
    if (m?.[2]) set.add(m[2])
    byBase.set(baseId, set)
  }
  return new Map([...byBase].map(([id, set]) => [id, { id, thinkingOptions: [...set] }]))
}

export function parsePiRpcModelsOutput(raw: string): ModelCatalog {
  const catalog = new Map<string, ModelCatalogEntry>()
  for (const line of raw.split("\n")) {
    if (!line.trim()) continue
    let msg: any
    try {
      msg = JSON.parse(line)
    } catch {
      continue
    }
    if (msg?.type !== "response" || msg?.command !== "get_available_models") continue
    if (msg.success === false) {
      throw new CliError("config", String(msg.error || "pi RPC get_available_models 返回失败"))
    }
    for (const m of Array.isArray(msg.data?.models) ? msg.data.models : []) {
      if (typeof m?.provider !== "string" || typeof m?.id !== "string") continue
      const map = m.thinkingLevelMap && typeof m.thinkingLevelMap === "object" ? m.thinkingLevelMap : undefined
      const thinkingOptions = m.reasoning
        ? PI_THINKING_LEVELS.filter((level) => {
            const mapped = map?.[level]
            if (mapped === null) return false
            return level === "xhigh" || level === "max" ? mapped !== undefined : true
          })
        : []
      const id = `${m.provider}/${m.id}`
      catalog.set(id, { id, thinkingOptions })
    }
  }
  return catalog
}

export function createTerminalCatalogLoader(): CatalogLoader {
  const cache = new Map<Runner, { catalog: ModelCatalog } | { error: CliError }>()
  return async (runner) => {
    const hit = cache.get(runner)
    if (hit) {
      if ("error" in hit) throw hit.error
      return hit.catalog
    }
    try {
      const catalog =
        runner === "agy"
          ? parseAgyModelsOutput(
              execFileSync(AGY_CMD[0], [...AGY_CMD.slice(1), "models"], {
                encoding: "utf8",
                stdio: ["ignore", "pipe", "pipe"],
                timeout: 15_000,
              }),
            )
          : parsePiRpcModelsOutput(
              execFileSync(PI_CMD[0], [...PI_CMD.slice(1), "--mode", "rpc", "--no-session"], {
                encoding: "utf8",
                input: `${JSON.stringify({ id: "1", type: "get_available_models" })}\n`,
                stdio: ["pipe", "pipe", "pipe"],
                timeout: 20_000,
              }),
            )
      if (catalog.size === 0) throw new Error("未返回任何可用模型")
      cache.set(runner, { catalog })
      return catalog
    } catch (e: any) {
      const err =
        e instanceof CliError
          ? e
          : new CliError(
              "config",
              runner === "agy"
                ? `无法获取 agy 模型列表（agy models: ${cliError(e)}）`
                : `无法获取 pi 模型列表（pi --mode rpc get_available_models: ${cliError(e)}）`,
            )
      cache.set(runner, { error: err })
      throw err
    }
  }
}

export async function validateAgentModel(
  g: Agent,
  opts: { isPaseo: boolean; loadCatalog: CatalogLoader },
): Promise<string | null> {
  if (!opts.isPaseo && g.runner === "agy" && !existsSync(AGY_PLUGIN_HOOKS)) {
    return `agy 插件未安装（缺 ${AGY_PLUGIN_HOOKS}，先运行 just hm）`
  }
  if (!opts.isPaseo && g.runner === "pi" && !PI_THINKING_SET.has(g.thinking)) {
    return `pi 不支持 thinking '${g.thinking}'，可用: ${PI_THINKING_LEVELS.join(", ")}`
  }
  const catalog = await opts.loadCatalog(g.runner)
  const entry = catalog.get(g.model)
  if (!entry) {
    const label = opts.isPaseo ? `Paseo ${g.runner === "agy" ? "antigravity" : "pi"}` : g.runner
    const hint =
      g.runner === "agy"
        ? `可用: ${[...catalog.keys()].join(", ")}`
        : opts.isPaseo
          ? "可用模型请查看 `paseo provider models pi`"
          : "可用模型请查看 `pi --list-models`"
    return `${label} 不认识模型 '${g.model}'（profile ${g.name}），${hint}`
  }
  if (entry.thinkingOptions.length === 0) {
    return !g.thinking || g.thinking === "off"
      ? null
      : `模型 '${g.model}' 不支持 thinking '${g.thinking}'（请传 --thinking ${g.runner === "pi" ? "off" : "none"}）`
  }
  if (!g.thinking) {
    return `模型 '${g.model}' 需要指定 thinking 档位，可用: ${entry.thinkingOptions.join(", ")}`
  }
  return entry.thinkingOptions.includes(g.thinking)
    ? null
    : `模型 '${g.model}' 不支持 thinking '${g.thinking}'，可用: ${entry.thinkingOptions.join(", ")}`
}

export function listAgents(
  subCfg: SubagentConfig,
  opts: { verbose?: boolean; json?: boolean; isPaseo?: boolean } = {},
): string {
  if (!existsSync(PROMPTS_DIR)) throw new CliError("config", `agent-prompts 目录不存在: ${PROMPTS_DIR}`)
  const names = Object.keys(subCfg.agents).sort()
  const cfg = names.some((name) => (subCfg.agents[name]!.runner ?? "pi") === "pi")
    ? loadModelConfig()
    : null
  const rows = names.map((name) => ({ name, r: resolveAgent(name, subCfg, { cfg }) }))

  if (opts.json) {
    return JSON.stringify(
      rows.map(({ name, r }) =>
        "error" in r
          ? { name, error: r.error }
          : {
              name,
              runner: r.agent.runner,
              access: canEdit(r.agent.tools) ? "rw" : "ro",
              model: displayModel(r.agent),
              thinking: displayThinking(r.agent),
              tools: r.agent.tools.split(","),
              description: r.agent.description,
            },
      ),
      null,
      2,
    )
  }

  const tableRows = rows.map(({ name, r }) =>
    "error" in r
      ? [name, `<无法解析: ${r.error}>`, "", "", ""]
      : [
          r.agent.name,
          r.agent.runner,
          canEdit(r.agent.tools) ? "rw" : "ro",
          displayModel(r.agent),
          displayThinking(r.agent),
        ],
  )
  const rendered = formatTable(["NAME", "RUNNER", "ACCESS", "MODEL", "THINK"], tableRows).split("\n")
  const lines = [rendered[0]!]
  for (let i = 0; i < rows.length; i++) {
    lines.push(rendered[i + 1]!)
    const entry = rows[i]!.r
    if (opts.verbose && "agent" in entry) lines.push(`  ${entry.agent.description}`)
  }
  const note = opts.isPaseo ? " (当前后端: paseo，ro profile 为 systemPrompt 软约束)" : ""
  lines.push(`${rows.length} agents${note}`)
  return lines.join("\n")
}

function readOptionalField(
  obj: Record<string, unknown>,
  key: "model" | "thinking" | "slug" | "task",
  where: string,
): { value?: string; error?: string } {
  if (!(key in obj) || obj[key] === undefined) return {}
  const v = obj[key]
  if (key === "thinking" && v === null) return { value: "" }
  if (typeof v !== "string") return { error: `${where} 的 ${key} 字段必须是字符串` }
  if (key === "model" && !v.trim()) return { error: `${where} 的 model 不能为空字符串` }
  return { value: v }
}

export function parseBatchManifest(
  rawJson: string,
  subCfg: SubagentConfig,
  loadCfg: () => ModelConfig = () => loadModelConfig(),
): DispatchEntry[] {
  let manifest: any
  try {
    manifest = JSON.parse(rawJson)
  } catch (e: any) {
    throw new CliError("config", `manifest 解析失败: ${e.message}`)
  }
  if (!manifest || typeof manifest !== "object" || Array.isArray(manifest)) {
    throw new CliError("config", "manifest 必须是 JSON 对象")
  }
  const sharedTask = manifest.task ?? ""
  if (typeof sharedTask !== "string") throw new CliError("config", "manifest 顶层 task 必须是字符串")
  if (!Array.isArray(manifest.agents) || manifest.agents.length === 0) {
    throw new CliError("config", "manifest 需要非空 agents 数组")
  }

  const errors: string[] = []
  const topModel = readOptionalField(manifest, "model", "manifest 顶层")
  const topThinking = readOptionalField(manifest, "thinking", "manifest 顶层")
  if (topModel.error) errors.push(topModel.error)
  if (topThinking.error) errors.push(topThinking.error)

  let cachedCfg: ModelConfig | undefined
  const lazyCfg = () => (cachedCfg ??= loadCfg())
  const entries: DispatchEntry[] = []

  for (let idx = 0; idx < manifest.agents.length; idx++) {
    const a = manifest.agents[idx]
    const where = `agents[${idx}]`
    const isObj = typeof a === "object" && a !== null && !Array.isArray(a)
    if (typeof a !== "string" && !isObj) {
      errors.push(`${where} 必须是字符串或对象`)
      continue
    }
    const profile = typeof a === "string" ? a : a.profile
    if (typeof profile !== "string" || !profile.trim()) {
      errors.push(`${where} 缺少字符串 profile`)
      continue
    }
    const slugField = isObj ? readOptionalField(a, "slug", where) : {}
    const taskField = isObj ? readOptionalField(a, "task", where) : {}
    const modelField = isObj ? readOptionalField(a, "model", where) : {}
    const thinkField = isObj ? readOptionalField(a, "thinking", where) : {}
    const fieldErrors = [slugField.error, taskField.error, modelField.error, thinkField.error].filter(
      Boolean,
    ) as string[]
    errors.push(...fieldErrors)
    if (slugField.error || taskField.error) continue

    const task = sharedTask && taskField.value ? `${sharedTask}\n\n专项任务:\n---\n${taskField.value}` : taskField.value || sharedTask
    const slug =
      slugField.value ??
      profile
        .replace(/^reviewer-/i, "")
        .replace(/[^a-z0-9-]/gi, "-")
        .toLowerCase()
    if (!/^[a-z0-9-]+$/.test(slug)) errors.push(`${where} 的 slug '${slug}' 只能含小写/数字/连字符`)
    if (!task.trim()) errors.push(`${where}（profile '${profile}'）的 task 为空`)
    if (fieldErrors.length || topModel.error || topThinking.error) continue

    const resolved = resolveAgent(profile, subCfg, {
      loadCfg: lazyCfg,
      overrides: {
        model: modelField.value ?? topModel.value,
        thinking: thinkField.value ?? topThinking.value,
      },
    })
    if ("error" in resolved) errors.push(`profile '${profile}' 无效（${resolved.error}）`)
    else entries.push({ agent: resolved.agent, slug, task })
  }

  if (errors.length) {
    throw new CliError(
      "config",
      `manifest 校验失败（未派发任何 agent）:\n${errors.map((e) => `  - ${e}`).join("\n")}`,
    )
  }
  return entries
}
