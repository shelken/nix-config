import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs"
import { tmpdir } from "node:os"
import { join, resolve } from "node:path"
import { parseArgs } from "node:util"

export type Target = "pi" | "omp"
export type ToolInfo = { name: string; description: string }
export type Snapshot = {
  systemPrompt: string
  toolsMarkdown: string
  systemPromptChars: number
  activeTools: ToolInfo[]
  error?: string
}
export type DiffStats = {
  added: number
  deleted: number
  body: string
  lineCount: number
  sections: string[]
}
export type TargetReport = {
  target: Target
  pluginChanges: string[]
  base: Snapshot
  head: Snapshot
  promptDiff: DiffStats
  toolsDiff: DiffStats
}

const COMMENT_LIMIT = 58000
const WRAP_WIDTH = 100
const PROBE = resolve(import.meta.dir, "ai_prompt_probe.ts")
const EMPTY_DIFF: DiffStats = { added: 0, deleted: 0, body: "", lineCount: 0, sections: [] }
const failSnap = (error: string): Snapshot => ({
  systemPrompt: "",
  toolsMarkdown: "",
  systemPromptChars: 0,
  activeTools: [],
  error,
})

function exec(
  cmd: string[],
  opts: { cwd?: string; env?: Record<string, string | undefined>; input?: string } = {},
) {
  const res = Bun.spawnSync(cmd, {
    cwd: opts.cwd,
    env: opts.env ? { ...process.env, ...opts.env } : process.env,
    stdin: opts.input !== undefined ? new TextEncoder().encode(opts.input) : undefined,
    stdout: "pipe",
    stderr: "pipe",
  })
  return { status: res.exitCode, stdout: res.stdout.toString(), stderr: res.stderr.toString() }
}

function copyTree(src: string, dst: string) {
  if (existsSync(src)) {
    cpSync(src, dst, {
      recursive: true,
      filter: (p) => !p.endsWith(".test.ts") && !p.endsWith(".md"),
    })
  }
}

function parseVersion(spec: string): [string, string] {
  const clean = spec.replace(/^npm:/, "")
  const at = clean.lastIndexOf("@")
  return at > 0 ? [clean.slice(0, at), clean.slice(at + 1)] : [clean, "unpinned"]
}

function readPlugins(target: Target, tree: string): Map<string, string> {
  const rel =
    target === "pi"
      ? "modules/features/ai/pi/settings.json"
      : "modules/features/ai/omp/plugins/package.json"
  const file = join(tree, rel)
  if (!existsSync(file)) return new Map()
  const data = JSON.parse(readFileSync(file, "utf-8"))
  if (target === "pi") {
    return new Map(
      ((data.packages ?? []) as Array<string | { source: string }>)
        .map((e) => (typeof e === "string" ? e : e.source))
        .filter((s) => s && !s.startsWith("-"))
        .map(parseVersion),
    )
  }
  return new Map(
    Object.entries((data.dependencies ?? {}) as Record<string, string>).map(([name, spec]) => {
      const hash = spec.indexOf("#")
      return [name, hash >= 0 ? spec.slice(hash + 1, hash + 8) : parseVersion(spec)[1]]
    }),
  )
}

function diffPlugins(target: Target, baseTree: string, headTree: string): string[] {
  const [before, after] = [readPlugins(target, baseTree), readPlugins(target, headTree)]
  return [...new Set([...before.keys(), ...after.keys()])].sort().flatMap((name) => {
    const [b, a] = [before.get(name), after.get(name)]
    if (b === a) return []
    if (!b && a) return [`+\`${name}@${a}\``]
    if (b && !a) return [`-\`${name}@${b}\``]
    return [`\`${name}\` \`${b} → ${a}\``]
  })
}

function prepareAndRun(
  target: Target,
  tree: string,
  runDir: string,
  emptyCwd: string,
  bunCache: string,
  model: string,
): Snapshot {
  const [home, outDir] = [join(runDir, "home"), join(runDir, "out")]
  mkdirSync(home, { recursive: true })
  mkdirSync(outDir, { recursive: true })
  const env: Record<string, string | undefined> = {
    HOME: home,
    XDG_DATA_HOME: join(home, ".local/share"),
    XDG_CONFIG_HOME: join(home, ".config"),
    XDG_CACHE_HOME: join(home, ".cache"),
    BUN_INSTALL_CACHE_DIR: bunCache,
    GIT_TERMINAL_PROMPT: "0",
    AI_PROMPT_PROBE_OUT_DIR: outDir,
    AI_PROMPT_PROBE_HOME: home,
  }

  let cmd: string[]
  if (target === "pi") {
    const agent = join(home, ".pi/agent")
    mkdirSync(join(agent, "extensions"), { recursive: true })
    copyTree(join(tree, "modules/features/ai/pi/settings.json"), join(agent, "settings.json"))
    copyTree(join(tree, "modules/features/ai/pi/extensions"), join(agent, "extensions"))
    copyTree(
      join(tree, "modules/features/ai/omp/extensions/subdir-context.ts"),
      join(agent, "extensions/subdir-context.ts"),
    )
    copyTree(
      join(tree, "modules/features/ai/omp/extensions/guard"),
      join(agent, "extensions/guard"),
    )
    const [provider, modelId] = model.includes("/") ? model.split("/", 2) : ["openai", model]
    cmd = [
      "pi",
      "-p",
      "--no-session",
      "--no-mcp",
      "--agent-dir",
      agent,
      "--provider",
      provider,
      "--model",
      modelId,
      "--api-key",
      "dummy",
      "-e",
      PROBE,
      "hi",
    ]
  } else {
    const [plugins, agent] = [join(home, ".omp/plugins"), join(home, ".omp/agent")]
    mkdirSync(plugins, { recursive: true })
    mkdirSync(agent, { recursive: true })
    const pkg = join(tree, "modules/features/ai/omp/plugins/package.json")
    if (existsSync(pkg)) {
      cpSync(pkg, join(plugins, "package.json"))
      const inst = exec(["bun", "install", "--cwd", plugins, "--silent"], {
        env: {
          ...env,
          GIT_CONFIG_COUNT: "2",
          GIT_CONFIG_KEY_0: "url.https://github.com/.insteadOf",
          GIT_CONFIG_VALUE_0: "git+ssh://git@github.com/",
          GIT_CONFIG_KEY_1: "url.https://github.com/.insteadOf",
          GIT_CONFIG_VALUE_1: "ssh://git@github.com/",
        },
      })
      if (inst.status !== 0)
        return failSnap(`bun install 失败: ${(inst.stderr || inst.stdout).slice(-800)}`)
    }
    copyTree(join(tree, "modules/features/ai/omp/config.yml"), join(agent, "config.yml"))
    copyTree(join(tree, "modules/features/ai/omp/extensions"), join(agent, "extensions"))
    cmd = [
      "omp",
      "-p",
      "--no-session",
      "--only-mcp",
      "",
      "--no-lsp",
      "--model",
      model,
      "--api-key",
      "dummy",
      "-e",
      PROBE,
      "hi",
    ]
  }

  const res = exec(cmd, { cwd: emptyCwd, env })
  const metaPath = join(outDir, "meta.json")
  if (!existsSync(metaPath)) {
    return failSnap(
      `${target} 探针失败 (exit=${res.status}): ${(res.stderr || res.stdout).trim().slice(-800) || "(无输出)"}`,
    )
  }
  const meta = JSON.parse(readFileSync(metaPath, "utf-8")) as {
    systemPromptChars: number
    activeTools: ToolInfo[]
  }
  return {
    systemPrompt: readFileSync(join(outDir, "system-prompt.md"), "utf-8"),
    toolsMarkdown: readFileSync(join(outDir, "tools.md"), "utf-8"),
    systemPromptChars: meta.systemPromptChars,
    activeTools: meta.activeTools,
  }
}

export function computeGitDiff(baseText: string, headText: string, scratchDir: string): DiffStats {
  const wrap = (s: string) => {
    const r = exec(["fold", "-s", "-w", String(WRAP_WIDTH)], { input: s })
    return (r.status === 0 ? r.stdout : s).replace(/ +$/gm, "")
  }
  const [attrs, baseFile, headFile] = ["gitattributes", "base.md", "head.md"].map((f) =>
    join(scratchDir, f),
  )
  writeFileSync(attrs, "*.md diff=prompt\n")
  writeFileSync(baseFile, wrap(baseText))
  writeFileSync(headFile, wrap(headText))

  const git = [
    "git",
    "-c",
    `core.attributesfile=${attrs}`,
    "-c",
    "diff.prompt.xfuncname=^(#+ .*|<[a-zA-Z0-9_-]+>)$",
  ]
  const [aStr, dStr] = (
    exec([...git, "diff", "--no-index", "--numstat", baseFile, headFile])
      .stdout.trim()
      .split("\n")[0] ?? ""
  ).split("\t")
  const raw = exec([...git, "diff", "--no-index", "-U3", baseFile, headFile]).stdout.split("\n")
  const idx = raw.findIndex((l) => l.startsWith("@@ "))
  const body = idx >= 0 ? raw.slice(idx).join("\n").trimEnd() : ""
  const sections = [...new Set([...body.matchAll(/^@@ .+ @@ (.+)$/gm)].map((m) => m[1].trim()))]
  return {
    added: Number(aStr) || 0,
    deleted: Number(dStr) || 0,
    body,
    lineCount: body ? body.split("\n").length : 0,
    sections,
  }
}

const signed = (n: number) => (n === 0 ? "0" : `${n > 0 ? "+" : ""}${n.toLocaleString("en-US")}`)
const fence = (s: string) =>
  "`".repeat(Math.max(3, ...(s.match(/`+/g) ?? []).map((m) => m.length + 1)))

function diffBlock(diff: DiffStats, label: string, inlineLimit: number): string {
  const f = fence(diff.body)
  const block = `${f}diff\n${diff.body}\n${f}`
  return diff.lineCount <= inlineLimit
    ? block
    : `<details>\n<summary>${label}（+${diff.added} / -${diff.deleted} 行，共 ${diff.lineCount} 行）</summary>\n\n${block}\n\n</details>`
}

function toolBullets(base: ToolInfo[], head: ToolInfo[]): string[] {
  const [b, a] = [
    new Map(base.map((t) => [t.name, t.description])),
    new Map(head.map((t) => [t.name, t.description])),
  ]
  const fmt = (icon: string, label: string, names: string[]) =>
    names.length ? `- ${icon} ${label}：${names.map((n) => `\`${n}\``).join("、")}` : ""
  return [
    fmt("🟢", "新增", [...a.keys()].filter((k) => !b.has(k)).sort()),
    fmt("🔴", "移除", [...b.keys()].filter((k) => !a.has(k)).sort()),
    fmt("🟡", "变更", [...a.keys()].filter((k) => b.has(k) && b.get(k) !== a.get(k)).sort()),
  ].filter(Boolean)
}

export function renderComment(
  reports: TargetReport[],
  meta: { baseRef: string; headRef: string; model: string; runUrl?: string },
): { full: string; comment: string; truncated: boolean } {
  const lines = [
    "## 🧩 AI 插件系统提示词变更",
    "",
    "> [!TIP]",
    `> 基线 \`${meta.baseRef.slice(0, 7)}\` → \`${meta.headRef.slice(0, 7)}\`｜隔离空工作区（仅含插件与内置扩展，排除本机 \`AGENTS.md\` / 全局 skills / MCP）｜基准模型 \`${meta.model}\``,
    "",
    "| Harness | 插件变更 | 提示词字数 / Token | 行变动 | 受影响区块 | 活跃工具 |",
    "| --- | --- | --- | --- | --- | --- |",
  ]

  for (const r of reports) {
    const plugins = r.pluginChanges.join("<br>") || "仅本地扩展/配置"
    if (r.base.error || r.head.error) {
      lines.push(`| **\`${r.target}\`** | ${plugins} | ⚠️ 采样失败 | - | - | - |`)
      continue
    }
    const d = r.head.systemPromptChars - r.base.systemPromptChars
    const chars =
      d === 0
        ? `\`${r.head.systemPromptChars.toLocaleString("en-US")}\`（无变化）`
        : `\`${r.base.systemPromptChars.toLocaleString("en-US")} → ${r.head.systemPromptChars.toLocaleString("en-US")}\` (**\`${signed(d)}\`** / \`~${signed(Math.round(d / 4))} tok\`)`
    const rows = r.promptDiff.lineCount
      ? `\`+${r.promptDiff.added} / -${r.promptDiff.deleted}\``
      : "`0`"
    const secs =
      r.promptDiff.sections
        .slice(0, 4)
        .map((s) => `\`${s}\``)
        .join(" ") || "-"
    const td = r.head.activeTools.length - r.base.activeTools.length
    const tools =
      td === 0 && !r.toolsDiff.lineCount
        ? `\`${r.head.activeTools.length}\`（无变化）`
        : `\`${r.base.activeTools.length} → ${r.head.activeTools.length}\` (\`${signed(td)}\`)`
    lines.push(`| **\`${r.target}\`** | ${plugins} | ${chars} | ${rows} | ${secs} | ${tools} |`)
  }

  for (const r of reports) {
    lines.push("", `### \`${r.target}\``, "")
    if (r.base.error || r.head.error) {
      lines.push("> [!WARNING]")
      if (r.base.error) lines.push(`> **base**：\`${r.base.error.replaceAll("\n", " ")}\``)
      if (r.head.error) lines.push(`> **head**：\`${r.head.error.replaceAll("\n", " ")}\``)
      continue
    }
    if (!r.promptDiff.lineCount && !r.toolsDiff.lineCount) {
      lines.push("> [!NOTE]", "> 系统提示词与活跃工具描述均无变化。")
      continue
    }
    if (r.promptDiff.lineCount) {
      lines.push(
        `#### 系统提示词（\`+${r.promptDiff.added} / -${r.promptDiff.deleted}\` 行，按 ${WRAP_WIDTH} 列软折行）`,
        "",
        diffBlock(r.promptDiff, "展开系统提示词 Diff", 45),
        "",
      )
    } else {
      lines.push("> [!NOTE]", "> 系统提示词正文无变化（仅活跃工具变动）。", "")
    }
    if (r.toolsDiff.lineCount) {
      lines.push(
        `#### 活跃工具（\`+${r.toolsDiff.added} / -${r.toolsDiff.deleted}\` 行）`,
        "",
        ...toolBullets(r.base.activeTools, r.head.activeTools),
        "",
        diffBlock(r.toolsDiff, "展开工具描述 Diff", 25),
      )
    }
  }

  const full = `${lines.join("\n").trimEnd()}\n`
  if (full.length <= COMMENT_LIMIT) return { full, comment: full, truncated: false }
  const note = meta.runUrl
    ? `\n\n> [!WARNING]\n> Diff 超过 GitHub 评论上限，完整内容见 [Job Summary](${meta.runUrl})。\n`
    : "\n\n> [!WARNING]\n> Diff 超过 GitHub 评论上限，已截断。\n"
  return { full, comment: `${full.slice(0, COMMENT_LIMIT - note.length)}${note}`, truncated: true }
}

function main() {
  const { values } = parseArgs({
    options: {
      base: { type: "string" },
      head: { type: "string" },
      targets: { type: "string" },
      output: { type: "string" },
      summary: { type: "string" },
      "run-url": { type: "string" },
      model: { type: "string", default: "openai/gpt-5" },
    },
  })
  if (!values.base || !values.head || !values.targets || !values.output) {
    console.error(
      "用法: bun utils/script/ai_prompt_diff.ts --base <sha> --head <sha> --targets <pi,omp> --output <file>",
    )
    process.exit(1)
  }
  const targets = values.targets
    .split(",")
    .map((t) => t.trim())
    .filter((t): t is Target => t === "pi" || t === "omp")
  const root = mkdtempSync(join(tmpdir(), "ai-prompt-diff-"))
  const [baseTree, headTree, emptyCwd, bunCache] = ["base", "head", "cwd", "cache"].map((d) =>
    join(root, d),
  )
  mkdirSync(emptyCwd, { recursive: true })
  mkdirSync(bunCache, { recursive: true })

  try {
    for (const [dir, ref] of [
      [baseTree, values.base],
      [headTree, values.head],
    ]) {
      if (exec(["git", "worktree", "add", "--detach", dir, ref]).status !== 0)
        throw new Error(`checkout 失败: ${ref}`)
    }
    const reports = targets.map((target) => {
      const base = prepareAndRun(
        target,
        baseTree,
        join(root, `${target}-b`),
        emptyCwd,
        bunCache,
        values.model,
      )
      const head = prepareAndRun(
        target,
        headTree,
        join(root, `${target}-h`),
        emptyCwd,
        bunCache,
        values.model,
      )
      const [pDir, tDir] = [join(root, `${target}-p`), join(root, `${target}-t`)]
      mkdirSync(pDir, { recursive: true })
      mkdirSync(tDir, { recursive: true })
      return {
        target,
        pluginChanges: diffPlugins(target, baseTree, headTree),
        base,
        head,
        promptDiff:
          base.error || head.error
            ? EMPTY_DIFF
            : computeGitDiff(base.systemPrompt, head.systemPrompt, pDir),
        toolsDiff:
          base.error || head.error
            ? EMPTY_DIFF
            : computeGitDiff(base.toolsMarkdown, head.toolsMarkdown, tDir),
      }
    })
    const rendered = renderComment(reports, {
      baseRef: values.base,
      headRef: values.head,
      model: values.model,
      runUrl: values["run-url"],
    })
    writeFileSync(values.output, rendered.comment)
    if (values.summary) writeFileSync(values.summary, rendered.full, { flag: "a" })
  } finally {
    exec(["git", "worktree", "remove", "--force", baseTree])
    exec(["git", "worktree", "remove", "--force", headTree])
    rmSync(root, { recursive: true, force: true })
  }
}

if (import.meta.main) main()
