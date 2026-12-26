import { mkdirSync, realpathSync, writeFileSync } from "node:fs"
import { join } from "node:path"

type ToolLike = { name?: string; description?: string }
type AgentApi = {
  on: (event: string, handler: (event: unknown, ctx: unknown) => void) => void
  getAllTools?: () => ToolLike[]
  getActiveTools?: () => string[]
}

const safeReal = (p: string): string => {
  try {
    return realpathSync(p)
  } catch {
    return p
  }
}

export default function (pi: AgentApi): void {
  pi.on("agent_start", (_event, ctx) => {
    const outDir = process.env.AI_PROMPT_PROBE_OUT_DIR
    if (!outDir) process.exit(2)
    const raw = (
      ctx as { getSystemPrompt?: () => string | string[] } | undefined
    )?.getSystemPrompt?.()
    const home = process.env.AI_PROMPT_PROBE_HOME ?? process.env.HOME ?? ""
    const cwd = process.cwd()
    const pairs: Array<[string, string]> = [
      [safeReal(cwd), "<CWD>"],
      [cwd, "<CWD>"],
      [safeReal(home), "<HOME>"],
      [home, "<HOME>"],
    ]
    const clean = (s: string) =>
      pairs.reduce((acc, [from, to]) => (from.length > 1 ? acc.split(from).join(to) : acc), s)

    const prompt = `${clean(Array.isArray(raw) ? raw.join("\n\n") : String(raw ?? "")).trimEnd()}\n`
    const activeSet = pi.getActiveTools ? new Set(pi.getActiveTools()) : null
    const activeTools = (pi.getAllTools?.() ?? [])
      .filter(
        (t): t is { name: string; description?: string } =>
          Boolean(t.name) && (!activeSet || activeSet.has(t.name!)),
      )
      .map((t) => ({ name: t.name, description: clean(String(t.description ?? "")).trim() }))
      .sort((a, b) => a.name.localeCompare(b.name))

    mkdirSync(outDir, { recursive: true })
    writeFileSync(join(outDir, "system-prompt.md"), prompt)
    writeFileSync(
      join(outDir, "tools.md"),
      `${activeTools.map((t) => `## ${t.name}\n\n${t.description}`).join("\n\n")}\n`,
    )
    writeFileSync(
      join(outDir, "meta.json"),
      JSON.stringify({ systemPromptChars: prompt.length, activeTools }, null, 2),
    )
    process.exit(0)
  })
}
