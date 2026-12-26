import { mkdirSync, realpathSync, writeFileSync } from "node:fs"
import { join } from "node:path"

type Tool = { name?: string; description?: string }
type Api = {
  on: (event: string, fn: (_e: unknown, ctx: unknown) => void) => void
  getAllTools?: () => Tool[]
  getActiveTools?: () => string[]
}

const real = (p: string) => {
  try {
    return realpathSync(p)
  } catch {
    return p
  }
}

export default function (pi: Api): void {
  pi.on("agent_start", (_e, ctx) => {
    const out = process.env.AI_PROMPT_PROBE_OUT_DIR
    if (!out) process.exit(2)
    const home = process.env.AI_PROMPT_PROBE_HOME ?? process.env.HOME ?? ""
    const cwd = process.cwd()
    const pairs: Array<[string, string]> = [
      [real(cwd), "<CWD>"],
      [cwd, "<CWD>"],
      [real(home), "<HOME>"],
      [home, "<HOME>"],
    ]
    const clean = (s: string) =>
      pairs.reduce((acc, [a, b]) => (a.length > 1 ? acc.split(a).join(b) : acc), s)
    const raw = (ctx as { getSystemPrompt?: () => string | string[] })?.getSystemPrompt?.()
    const prompt = `${clean(Array.isArray(raw) ? raw.join("\n\n") : String(raw ?? "")).trimEnd()}\n`
    const active = pi.getActiveTools ? new Set(pi.getActiveTools()) : null
    const tools = (pi.getAllTools?.() ?? [])
      .filter(
        (t): t is { name: string; description?: string } =>
          Boolean(t.name) && (!active || active.has(t.name!)),
      )
      .sort((a, b) => a.name.localeCompare(b.name))

    mkdirSync(out, { recursive: true })
    writeFileSync(join(out, "system-prompt.md"), prompt)
    writeFileSync(
      join(out, "tools.md"),
      `${tools.map((t) => `## ${t.name}\n\n${clean(String(t.description ?? "")).trim()}`).join("\n\n")}\n`,
    )
    writeFileSync(join(out, "tool-count"), `${tools.length}\n`)
    process.exit(0)
  })
}
