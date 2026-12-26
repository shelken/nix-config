import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  realpathSync,
  rmSync,
  writeFileSync,
} from "node:fs"
import { tmpdir } from "node:os"
import { join, resolve } from "node:path"
import { parseArgs } from "node:util"

type Target = "pi" | "omp"
type ToolInfo = { name?: string; description?: unknown }
type Snapshot = { systemPrompt: string; tools: string }
type PiExtensionApi = {
  on(
    event: string,
    handler: (_event: unknown, ctx: { getSystemPrompt?: () => unknown }) => void,
  ): void
  getActiveTools?(): string[]
  getAllTools?(): ToolInfo[]
}

const COMMENT_BYTE_LIMIT = 58_000
const XFUNCNAME = "^(#+ .*|<[a-z][a-z0-9_-]*>)$"

function normalizePaths(text: string): string {
  const real = (p: string) => {
    try {
      return realpathSync(p)
    } catch {
      return p
    }
  }
  const cwd = process.cwd()
  const home = process.env.HOME ?? ""
  const pairs: [string, string][] = [
    [real(cwd), "<CWD>"],
    [cwd, "<CWD>"],
    [real(home), "<HOME>"],
    [home, "<HOME>"],
  ]
  return pairs.reduce(
    (acc, [needle, token]) => (needle.length > 1 ? acc.replaceAll(needle, token) : acc),
    text,
  )
}

export default function probeExtension(pi: PiExtensionApi): void {
  pi.on("agent_start", (_event, ctx) => {
    const outDir = process.env.AI_PROMPT_PROBE_OUT_DIR
    if (!outDir) process.exit(2)

    const raw = ctx?.getSystemPrompt?.()
    const prompt = normalizePaths(
      Array.isArray(raw) ? raw.join("\n\n") : String(raw ?? ""),
    ).trimEnd()
    if (!prompt) process.exit(3)

    const active = pi.getActiveTools ? new Set(pi.getActiveTools()) : null
    const tools = (pi.getAllTools?.() ?? [])
      .filter(
        (t): t is ToolInfo & { name: string } =>
          Boolean(t.name) && (!active || active.has(t.name!)),
      )
      .sort((a, b) => a.name.localeCompare(b.name))
      .map((t) => `## ${t.name}\n\n${normalizePaths(String(t.description ?? "")).trim()}`)
      .join("\n\n")

    mkdirSync(outDir, { recursive: true })
    writeFileSync(join(outDir, "system-prompt.md"), `${prompt}\n`)
    writeFileSync(join(outDir, "tools.md"), tools ? `${tools}\n` : "")
    process.exit(0)
  })
}

async function captureSnapshot(
  target: Target,
  repoDir: string,
  slotDir: string,
  sharedCwd: string,
  probePath: string,
): Promise<Snapshot> {
  const { $ } = await import("bun")
  const absRepo = resolve(repoDir)
  const envOut = (
    await $`nix build --no-link --print-out-paths --override-input secrets path:${absRepo}/tests/stub-secrets ${absRepo}#ai-prompt-env`.text()
  ).trim()

  const homeDir = join(slotDir, "home")
  const rawDir = join(slotDir, "raw")
  mkdirSync(homeDir, { recursive: true })
  mkdirSync(rawDir, { recursive: true })
  await $`cp -rL ${join(envOut, target)}/. ${homeDir}/ && chmod -R u+w ${homeDir}`.quiet()

  if (target === "omp") {
    const ompGitEnv = {
      ...process.env,
      GIT_TERMINAL_PROMPT: "0",
      GIT_CONFIG_COUNT: "2",
      GIT_CONFIG_KEY_0: "url.https://github.com/.insteadOf",
      GIT_CONFIG_VALUE_0: "git+ssh://git@github.com/",
      GIT_CONFIG_KEY_1: "url.https://github.com/.insteadOf",
      GIT_CONFIG_VALUE_1: "ssh://git@github.com/",
    }
    await $`bun install --cwd ${join(homeDir, ".omp/plugins")} --silent`.env(ompGitEnv).quiet()
  }

  const extraEnv = JSON.parse(readFileSync(join(envOut, `${target}.env.json`), "utf8")) as Record<
    string,
    string
  >
  const cmd =
    target === "pi"
      ? [
          "pi",
          "-p",
          "--no-session",
          "--no-mcp",
          "--agent-dir",
          join(homeDir, ".pi/agent"),
          "--provider",
          "openai",
          "--model",
          "gpt-5",
          "--api-key",
          "dummy",
          "-e",
          probePath,
          "hi",
        ]
      : [
          "omp",
          "-p",
          "--no-session",
          "--only-mcp",
          "",
          "--no-lsp",
          "--model",
          "openai/gpt-5",
          "--api-key",
          "dummy",
          "-e",
          probePath,
          "hi",
        ]

  const run = await $`${cmd}`
    .cwd(sharedCwd)
    .env({
      ...process.env,
      ...extraEnv,
      HOME: homeDir,
      XDG_DATA_HOME: join(homeDir, ".local/share"),
      XDG_CONFIG_HOME: join(homeDir, ".config"),
      XDG_CACHE_HOME: join(homeDir, ".cache"),
      AI_PROMPT_PROBE_OUT_DIR: rawDir,
    })
    .nothrow()
    .quiet()

  const log = `${run.stdout.toString()}\n${run.stderr.toString()}`.trim()
  const promptPath = join(rawDir, "system-prompt.md")
  const toolsPath = join(rawDir, "tools.md")
  const installFailed = target === "pi" && /failed to install/i.test(log)

  if (
    run.exitCode !== 0 ||
    !existsSync(promptPath) ||
    !readFileSync(promptPath, "utf8").trim() ||
    installFailed
  ) {
    throw new Error(
      `${target} capture failed (exit=${run.exitCode})\n${log.split("\n").slice(-40).join("\n")}`,
    )
  }

  return {
    systemPrompt: readFileSync(promptPath, "utf8"),
    tools: existsSync(toolsPath) ? readFileSync(toolsPath, "utf8") : "",
  }
}

const escapeHtml = (text: string) =>
  text.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;")

function parseTools(markdown: string): Map<string, string> {
  const matches = [...markdown.matchAll(/^## (.+)$/gm)]
  return new Map(
    matches.map((match, idx) => {
      const start = (match.index ?? 0) + match[0].length
      const end = idx + 1 < matches.length ? matches[idx + 1].index : markdown.length
      return [match[1].trim(), markdown.slice(start, end).trim()]
    }),
  )
}

function porcelainToHtml(porcelain: string): string {
  const lines: string[] = []
  let buf = ""
  let inHunk = false

  for (const line of porcelain.split("\n")) {
    if (line.startsWith("@@")) {
      if (buf) lines.push(buf)
      buf = ""
      inHunk = true
      lines.push(`<i>${escapeHtml(line)}</i>`)
    } else if (!inHunk) {
      continue
    } else if (line === "~") {
      lines.push(buf)
      buf = ""
    } else if (line.startsWith("-")) {
      buf += `<del>${escapeHtml(line.slice(1))}</del>`
    } else if (line.startsWith("+")) {
      buf += `<b><ins>${escapeHtml(line.slice(1))}</ins></b>`
    } else if (line.startsWith(" ")) {
      buf += escapeHtml(line.slice(1))
    }
  }
  if (buf) lines.push(buf)
  return lines.join("\n").trim()
}

export async function renderPromptDiffReport(options: {
  target: Target
  baseSha: string
  headSha: string
  base: Snapshot
  head: Snapshot
  workDir: string
}): Promise<{ full: string; overflowSummary: string }> {
  const { $ } = await import("bun")
  const { target, baseSha, headSha, base, head, workDir } = options
  const header = `### 🧩 \`${target}\` 系统提示词变更（\`${baseSha.slice(0, 7)}\` → \`${headSha.slice(0, 7)}\`）`

  const wrap = (text: string) =>
    text
      .split("\n")
      .map((line) =>
        line.length <= 100
          ? line.trimEnd()
          : line.replace(/.{1,100}(?:\s+|$)/g, (chunk) => `${chunk.trimEnd()}\n`).trimEnd(),
      )
      .join("\n")

  const baseDir = join(workDir, "base/wrapped")
  const headDir = join(workDir, "head/wrapped")
  mkdirSync(baseDir, { recursive: true })
  mkdirSync(headDir, { recursive: true })

  const attrsFile = join(workDir, "gitattributes")
  writeFileSync(attrsFile, "*.md diff=prompt\n")
  writeFileSync(join(baseDir, "system-prompt.md"), wrap(base.systemPrompt))
  writeFileSync(join(headDir, "system-prompt.md"), wrap(head.systemPrompt))
  writeFileSync(join(baseDir, "tools.md"), wrap(base.tools))
  writeFileSync(join(headDir, "tools.md"), wrap(head.tools))

  const gitDiff = async (left: string, right: string, args: string[]) =>
    (
      await $`git -C ${workDir} -c core.attributesfile=${attrsFile} -c diff.prompt.xfuncname=${XFUNCNAME} diff --no-index ${args} ${left} ${right}`
        .nothrow()
        .quiet()
    ).stdout.toString()

  const cleanDiff = (raw: string) =>
    raw
      .split("\n")
      .filter((line) => !line.startsWith("diff --git ") && !line.startsWith("index "))
      .map((line) => line.replace(/^(---|\+\+\+) ([ab])\/(base|head)\/wrapped\//, "$1 $2/"))
      .join("\n")
      .trim()

  const promptDiff = cleanDiff(
    await gitDiff("base/wrapped/system-prompt.md", "head/wrapped/system-prompt.md", ["-U3"]),
  )
  const toolsDiff = cleanDiff(
    await gitDiff("base/wrapped/tools.md", "head/wrapped/tools.md", ["-U3"]),
  )

  if (!promptDiff && !toolsDiff) {
    const empty = `${header}\n\n> [!NOTE]\n> 系统提示词与活跃工具无变化。\n`
    return { full: empty, overflowSummary: empty }
  }

  const baseTools = parseTools(base.tools)
  const headTools = parseTools(head.tools)
  const addedTools = [...headTools.keys()].filter((name) => !baseTools.has(name)).sort()
  const removedTools = [...baseTools.keys()].filter((name) => !headTools.has(name)).sort()
  const modifiedTools = [...headTools.keys()]
    .filter((name) => baseTools.has(name) && baseTools.get(name) !== headTools.get(name))
    .sort()

  const promptLines = promptDiff.split("\n")
  const addedCount = promptLines.filter(
    (line) => line.startsWith("+") && !line.startsWith("+++"),
  ).length
  const removedCount = promptLines.filter(
    (line) => line.startsWith("-") && !line.startsWith("---"),
  ).length
  const promptSections = [
    ...new Set(
      promptLines.map((line) => line.match(/^@@ [^@]+ @@\s+(.+)$/)?.[1]?.trim()).filter(Boolean),
    ),
  ]
  const toolBadges = [
    ...addedTools.map((name) => `\`+ ${name}\``),
    ...modifiedTools.map((name) => `\`~ ${name}\``),
    ...removedTools.map((name) => `\`- ${name}\``),
  ]

  const summaryTable = [
    "| 文件 | 变更统计 | 涉及区块 / 工具 |",
    "| --- | --- | --- |",
    promptDiff
      ? `| \`system-prompt.md\` | \`+${addedCount} / -${removedCount}\` | ${promptSections.map((s) => `\`${s}\``).join("、") || "正文段落"} |`
      : "| `system-prompt.md` | 无变化 | — |",
    toolsDiff
      ? `| \`tools.md\` | \`+${addedTools.length}\` 新增 · \`~${modifiedTools.length}\` 修改 · \`-${removedTools.length}\` 移除 | ${toolBadges.join("、") || "格式微调"} |`
      : "| `tools.md` | 无变化 | — |",
  ].join("\n")

  const blocks: string[] = [header, summaryTable]

  if (addedTools.length || removedTools.length || modifiedTools.length) {
    const toolLines: string[] = ["#### 活跃工具变更"]
    if (addedTools.length)
      toolLines.push(`- **新增**：${addedTools.map((name) => `\`${name}\``).join("、")}`)
    if (removedTools.length)
      toolLines.push(`- **移除**：${removedTools.map((name) => `\`${name}\``).join("、")}`)
    if (modifiedTools.length) {
      const diffDir = join(workDir, "tool-diffs")
      mkdirSync(diffDir, { recursive: true })
      const items: string[] = []
      for (const name of modifiedTools) {
        const leftPath = join(diffDir, "left.md")
        const rightPath = join(diffDir, "right.md")
        writeFileSync(leftPath, `${wrap(baseTools.get(name) ?? "")}\n`)
        writeFileSync(rightPath, `${wrap(headTools.get(name) ?? "")}\n`)
        items.push(
          `**\`${name}\`**\n<pre>${porcelainToHtml(await gitDiff(leftPath, rightPath, ["--word-diff=porcelain", "-U1"]))}</pre>`,
        )
      }
      const openAttr = modifiedTools.length <= 5 ? " open" : ""
      toolLines.push(
        `<details${openAttr}>\n<summary><b>工具词级对比</b>（${modifiedTools.length} 个修改）</summary>\n\n${items.join("\n\n")}\n\n</details>`,
      )
    }
    blocks.push(toolLines.join("\n\n"))
  }

  if (promptDiff) {
    const wordHtml = porcelainToHtml(
      await gitDiff("base/wrapped/system-prompt.md", "head/wrapped/system-prompt.md", [
        "--word-diff=porcelain",
        "-U1",
      ]),
    )
    const openAttr = wordHtml.split("\n").length <= 45 ? " open" : ""
    blocks.push(
      `#### 系统提示词词级对比\n\n<details${openAttr}>\n<summary><b>展开词级对比</b>（删除线 = 移除，加粗下划线 = 新增）</summary>\n\n<pre>${wordHtml}</pre>\n\n</details>`,
    )
  }

  const rawDiff = [promptDiff, toolsDiff].filter(Boolean).join("\n\n")
  const longestFence = (rawDiff.match(/`+/g) ?? []).reduce(
    (max, run) => Math.max(max, run.length),
    0,
  )
  const fence = "`".repeat(Math.max(3, longestFence + 1))
  blocks.push(
    `<details>\n<summary>查看完整原始 Diff（${rawDiff.split("\n").length} 行，100 列折行）</summary>\n\n${fence}diff\n${rawDiff}\n${fence}\n\n</details>`,
  )

  return { full: `${blocks.join("\n\n")}\n`, overflowSummary: `${header}\n\n${summaryTable}` }
}

async function main(): Promise<void> {
  const { values } = parseArgs({
    options: {
      target: { type: "string" },
      base: { type: "string" },
      head: { type: "string" },
      "base-sha": { type: "string" },
      "head-sha": { type: "string" },
      output: { type: "string" },
      summary: { type: "string" },
      "run-url": { type: "string" },
    },
  })

  const target = values.target
  if (target !== "pi" && target !== "omp")
    throw new Error(`--target must be 'pi' or 'omp', got: ${String(target)}`)
  if (!values.base || !values.head || !values["base-sha"] || !values["head-sha"]) {
    throw new Error("Missing required flags: --base, --head, --base-sha, --head-sha")
  }

  const workDir = mkdtempSync(join(tmpdir(), `ai-prompt-diff-${target}-`))
  const sharedCwd = join(workDir, "cwd")
  mkdirSync(sharedCwd, { recursive: true })

  try {
    const probePath = resolve(import.meta.filename)
    const base = await captureSnapshot(
      target,
      values.base,
      join(workDir, "base"),
      sharedCwd,
      probePath,
    )
    const head = await captureSnapshot(
      target,
      values.head,
      join(workDir, "head"),
      sharedCwd,
      probePath,
    )
    const { full, overflowSummary } = await renderPromptDiffReport({
      target,
      baseSha: values["base-sha"],
      headSha: values["head-sha"],
      base,
      head,
      workDir,
    })

    if (values.summary) writeFileSync(values.summary, full, { flag: "a" })
    const commentBody =
      Buffer.byteLength(full, "utf8") <= COMMENT_BYTE_LIMIT
        ? full
        : `${overflowSummary}\n\n> [!WARNING]\n> 完整 Diff 超过评论上限，请查看 [Job Summary](${values["run-url"] ?? ""})。\n`

    if (values.output) writeFileSync(values.output, commentBody)
    else process.stdout.write(commentBody)
  } finally {
    rmSync(workDir, { recursive: true, force: true })
  }
}

if (import.meta.main) {
  await main()
}
