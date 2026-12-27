import { mkdtempSync, readFileSync, rmSync } from "node:fs"
import { createConnection } from "node:net"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { SUB_HOME, sleep, type Agent } from "./core.ts"
import {
  createInboxHub,
  formatInboxMessage,
  probeSocket,
  registerInboxAgent,
  waitOverSocket,
} from "./inbox.ts"
import {
  parseAgyModelsOutput,
  parsePiRpcModelsOutput,
  validateAgentModel,
  validateModelSyntax,
} from "./profiles.ts"
import { agyHookEvent, observeHealth } from "./runners.ts"
import { detectBackend } from "./terminals.ts"

function assert(cond: unknown, msg: string): void {
  if (!cond) throw new Error(msg)
}

async function checkCatalogs(): Promise<void> {
  const agyCat = parseAgyModelsOutput(
    "gemini-4-carbon-high  High\ngemini-pro-orchestrator-neon  Neon\n",
  )
  assert(agyCat.get("gemini-4-carbon")?.thinkingOptions.includes("high"), "agy 思考档位解析失败")
  assert(agyCat.get("gemini-pro-orchestrator-neon")?.thinkingOptions.length === 0, "agy 无档位解析失败")
  assert(validateModelSyntax("deepseek/r1:free", "pi") === null, ":free 不应误判为 thinking 后缀")
  assert(validateModelSyntax("cpa/gpt-5.6-terra:high", "pi") !== null, ":high 简写应当被拒绝")

  const piCat = parsePiRpcModelsOutput(
    `${JSON.stringify({
      type: "response",
      command: "get_available_models",
      success: true,
      data: {
        models: [
          {
            provider: "cpa",
            id: "gemini-3.8-flash",
            reasoning: true,
            thinkingLevelMap: { minimal: null, low: "low", high: "high", xhigh: null, max: null },
          },
          { provider: "anthropic", id: "no-think", reasoning: false },
        ],
      },
    })}\n`,
  )
  const loadCatalog = async (runner: "pi" | "agy") => (runner === "pi" ? piCat : agyCat)
  const base: Agent = {
    name: "task",
    runner: "pi",
    model: "cpa/gemini-3.8-flash",
    thinking: "high",
    tools: "read",
    exclude: [],
    description: "",
    body: "",
  }
  assert((await validateAgentModel(base, { isPaseo: true, loadCatalog })) === null, "有效模型校验失败")
  assert(
    (await validateAgentModel({ ...base, thinking: "max" }, { isPaseo: true, loadCatalog })) !== null,
    "非法档位校验失败",
  )
  assert(
    (await validateAgentModel(
      { ...base, model: "anthropic/no-think", thinking: "off" },
      { isPaseo: true, loadCatalog },
    )) === null,
    "无思考模型 off 校验失败",
  )
}

function checkHealthAndHooks(): void {
  const ev = (stopReason: string, errorMessage?: string) =>
    JSON.stringify({ type: "message", message: { role: "assistant", stopReason, errorMessage } })
  assert(observeHealth(ev("stop")).status === "healthy", "健康签名自检失败")
  assert(observeHealth(`${ev("error", "503")}\n${ev("toolUse")}`).status === "healthy", "恢复签名自检失败")
  assert(observeHealth(ev("error", "404")).status === "error", "失效签名自检失败")

  const tmpRun = mkdtempSync(join(tmpdir(), "spawn-subagent-hook-"))
  try {
    const meta = { agentName: "task-agy-t-1", profile: "task-agy", intercom: "host", readOnly: true }
    const first = agyHookEvent(
      "session-start",
      { conversationId: "c1", transcriptPath: "/tmp/t1.jsonl" },
      meta,
      tmpRun,
    )
    const second = agyHookEvent(
      "session-start",
      { conversationId: "c2", transcriptPath: "/tmp/t2.jsonl" },
      meta,
      tmpRun,
    )
    const saved = JSON.parse(readFileSync(join(tmpRun, "root.json"), "utf8"))
    assert("injectSteps" in first && !Object.keys(second).length && saved.conversationId === "c1", "agy root.json 独占创建失败")
  } finally {
    rmSync(tmpRun, { recursive: true, force: true })
  }
}

async function checkInboxSocket(): Promise<void> {
  const sock = join(SUB_HOME, "tmp", "inbox", `check-${process.pid}.sock`)
  const hub = createInboxHub(sock)
  await hub.listen()
  try {
    await createInboxHub(sock).close()
    assert(await probeSocket(sock), "未绑定 hub.close 不应删掉活 socket")

    await registerInboxAgent(sock, { agentName: "a1", id: "42", profile: "task-ds", slug: "demo" })
    hub.push({ from: "s1", fromId: "1", text: "[a1]\n[a2]\nfirst", at: "t1" })
    await registerInboxAgent(sock, { agentName: "a2", id: "99", profile: "reviewer-gpt", slug: "other" })
    hub.push({ from: "s2", fromId: "2", text: "second", at: "t2" })

    const r1 = await waitOverSocket(sock, 1, 1_000)
    assert(
      formatInboxMessage(r1[0]!) === "[id=42 | task-ds · demo]\n[a2]\nfirst",
      "inbox 元数据富化与防二次改写失败",
    )

    let timedOut = false
    try {
      await waitOverSocket(sock, 2, 100)
    } catch {
      timedOut = true
    }
    assert(timedOut, "inbox 超时自检未触发")

    await new Promise<void>((resolve, reject) => {
      const killer = createConnection(sock)
      killer.once("error", reject)
      killer.once("connect", () => killer.write(`${JSON.stringify({ want: 1 })}\n`))
      killer.once("data", () => {
        killer.destroy()
        resolve()
      })
    })
    await sleep(30)

    const w1 = waitOverSocket(sock, 2, 1_000)
    await sleep(20)
    let secondRejected = false
    try {
      await waitOverSocket(sock, 1, 500)
    } catch {
      secondRejected = true
    }
    assert(secondRejected, "并发第二 waiter 拒绝失败")
    hub.push({ from: "s3", fromId: "3", text: "third", at: "t3" })
    const r2 = await w1
    assert(r2.length === 2 && r2[0]!.text === "second" && r2[1]!.text === "third", "inbox 强断回滚失败")

    const longUtf8 = "中文多字节边界校验🚀".repeat(8_000)
    hub.push({ from: "u", fromId: "u", text: longUtf8, at: "tu" })
    const rUtf8 = await waitOverSocket(sock, 1, 2_000)
    assert(rUtf8[0]!.text === longUtf8, "inbox 大块多字节 UTF-8 解码失败")
  } finally {
    await hub.close()
  }
}

function checkBackendDetection(): void {
  assert(detectBackend({ KITTY_WINDOW_ID: "7" }) === "kitty", "原生 Kitty 识别失败")
  assert(
    detectBackend({ TERM_PROGRAM: "kitty", TERN_PANE: "244813135890", KITTY_WINDOW_ID: "7" }) === "kitty",
    "Tern 内嵌 Kitty 时应优先识别 Kitty",
  )
  assert(
    detectBackend({ TERM_PROGRAM: "tern", KITTY_WINDOW_ID: "7" }) === "tern",
    "Tern 存在 KITTY_WINDOW_ID 时不应误判为 Kitty",
  )
  assert(
    detectBackend({ TERN_PANE: "244813135890", KITTY_WINDOW_ID: "7" }) === "tern",
    "TERN_PANE 存在时应优先于 Kitty",
  )
  assert(
    detectBackend({ PASEO_AGENT_ID: "a1", TERN_PANE: "244813135890", KITTY_WINDOW_ID: "7" }) === "paseo",
    "Paseo 优先级应高于 Tern",
  )
  assert(
    detectBackend({ HC_TERMINAL_ID: "h1", TERN_PANE: "244813135890" }) === "hc",
    "Herdr.app(hc) 优先级应高于 Tern",
  )
  assert(
    detectBackend({ HERDR_PANE_ID: "r1", TERN_PANE: "244813135890" }) === "herdr",
    "旧 Herdr 优先级应高于 Tern",
  )
  let threw = false
  try {
    detectBackend({})
  } catch {
    threw = true
  }
  assert(threw, "无后端环境变量时应报 context 错误")
}

export async function runBuiltinChecks(): Promise<void> {
  checkBackendDetection()
  checkHealthAndHooks()
  await checkCatalogs()
  await checkInboxSocket()
}
