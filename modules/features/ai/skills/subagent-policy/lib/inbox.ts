import { spawn as spawnProcess } from "node:child_process"
import { createHash } from "node:crypto"
import { existsSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs"
import { createConnection, createServer, type Socket } from "node:net"
import { dirname, join } from "node:path"
import { AGY_HOST_ENV, CliError, INTERCOM_ROOT, SUB_HOME, sleep } from "./core.ts"

export type TerminalHost = { intercom: string; isAgyHost: boolean }
export type RegisteredAgentMeta = { agentName: string; id: string; profile: string; slug: string }
export type InboxMessage = {
  from: string
  fromId: string
  text: string
  at: string
  id?: string
  profile?: string
  slug?: string
  agent?: string
}

const INBOX_IDLE_MS = 30 * 60_000
const INBOX_BOOT_TIMEOUT_MS = 10_000
const INBOX_PROBE_TIMEOUT_MS = 500
const INBOX_POLL_MS = 50

export function resolveTerminalHost(): TerminalHost {
  const piId = process.env.PI_INTERCOM_SESSION_ID?.trim()
  if (piId) return { intercom: piId, isAgyHost: false }
  const agyId = process.env[AGY_HOST_ENV]?.trim()
  if (agyId) return { intercom: agyId, isAgyHost: true }
  throw new CliError("context", `需要 PI_INTERCOM_SESSION_ID（或在 agy 会话中提供 ${AGY_HOST_ENV}）`)
}

export function inboxSocketPath(sessionId: string): string {
  const hash = createHash("sha256").update(sessionId).digest("hex").slice(0, 16)
  return join(SUB_HOME, "tmp", "inbox", `${hash}.sock`)
}

function readJsonLines(socket: Socket, onMessage: (msg: any) => void): void {
  socket.setEncoding("utf8")
  let buf = ""
  socket.on("data", (chunk: string) => {
    buf += chunk
    for (let nl = buf.indexOf("\n"); nl >= 0; nl = buf.indexOf("\n")) {
      const line = buf.slice(0, nl).trim()
      buf = buf.slice(nl + 1)
      if (!line) continue
      try {
        onMessage(JSON.parse(line))
      } catch {}
    }
  })
}

export function probeSocket(sockPath: string): Promise<boolean> {
  return new Promise((resolve) => {
    const s = createConnection(sockPath)
    const done = (ok: boolean) => {
      s.destroy()
      resolve(ok)
    }
    s.setTimeout(INBOX_PROBE_TIMEOUT_MS, () => done(false))
    s.once("connect", () => done(true))
    s.once("error", () => done(false))
  })
}

function enrichMessage(
  msg: InboxMessage,
  registry: ReadonlyMap<string, RegisteredAgentMeta>,
): InboxMessage {
  if (msg.agent) return msg
  const trimmed = msg.text.trimStart()
  const tagMatch = trimmed.match(/^\[([^\]]+)\][ \t]*\r?\n?/)
  const tag = tagMatch?.[1]
  const meta = (tag ? registry.get(tag) : undefined) ?? registry.get(msg.from)
  if (!meta) return msg
  const text = tag === meta.agentName && tagMatch ? trimmed.slice(tagMatch[0].length) : msg.text
  return { ...msg, id: meta.id, profile: meta.profile, slug: meta.slug, agent: meta.agentName, text }
}

export function formatInboxMessage(m: InboxMessage): string {
  const header =
    m.id && m.profile && m.slug ? `[id=${m.id} | ${m.profile} · ${m.slug}]` : `from: ${m.from}`
  return `${header}\n${m.text}`
}

export function createInboxHub(sockPath: string, onIdle?: () => void, idleMs = INBOX_IDLE_MS) {
  const queue: InboxMessage[] = []
  const registry = new Map<string, RegisteredAgentMeta>()
  const sockets = new Set<Socket>()
  let waiter: { socket: Socket; want: number; inFlight: InboxMessage[]; acked: boolean } | null =
    null
  let idleTimer: ReturnType<typeof setTimeout> | null = null
  let bound = false

  const armIdle = () => {
    if (idleTimer) clearTimeout(idleTimer)
    if (!onIdle) return
    idleTimer = setTimeout(() => (waiter ? armIdle() : onIdle()), idleMs)
    idleTimer.unref()
  }

  const flush = () => {
    while (waiter && waiter.inFlight.length < waiter.want && queue.length > 0) {
      if (!waiter.socket.writable || waiter.socket.destroyed) {
        waiter.socket.destroy()
        return
      }
      const msg = queue.shift()!
      waiter.inFlight.push(msg)
      waiter.socket.write(`${JSON.stringify(msg)}\n`)
    }
  }

  const server = createServer((socket) => {
    sockets.add(socket)
    armIdle()
    socket.on("error", () => socket.destroy())
    readJsonLines(socket, (cmd) => {
      if (cmd?.register && typeof cmd.register.agentName === "string") {
        registry.set(cmd.register.agentName, cmd.register as RegisteredAgentMeta)
        for (let i = 0; i < queue.length; i++) queue[i] = enrichMessage(queue[i]!, registry)
        socket.end(`${JSON.stringify({ ok: true })}\n`)
      } else if (typeof cmd?.want === "number" && cmd.want > 0) {
        if (waiter) {
          socket.end(`${JSON.stringify({ error: "已有等待端连接当前收件箱" })}\n`)
          return
        }
        waiter = { socket, want: cmd.want, inFlight: [], acked: false }
        flush()
      } else if (cmd?.ack === true && waiter?.socket === socket) {
        waiter.acked = true
        waiter = null
        socket.end()
        armIdle()
      }
    })
    socket.on("close", () => {
      sockets.delete(socket)
      if (waiter?.socket !== socket) return
      if (!waiter.acked && waiter.inFlight.length > 0) queue.unshift(...waiter.inFlight)
      waiter = null
      armIdle()
    })
  })

  return {
    listen: () =>
      new Promise<void>((resolve, reject) => {
        mkdirSync(dirname(sockPath), { recursive: true })
        rmSync(sockPath, { force: true })
        server.once("error", reject)
        server.listen(sockPath, () => {
          server.off("error", reject)
          server.on("error", () => {})
          bound = true
          armIdle()
          resolve()
        })
      }),
    push: (msg: InboxMessage) => {
      queue.push(enrichMessage(msg, registry))
      armIdle()
      flush()
    },
    close: async () => {
      if (idleTimer) clearTimeout(idleTimer)
      for (const s of sockets) s.destroy()
      if (!bound) return
      bound = false
      await new Promise<void>((r) => server.close(() => r()))
      rmSync(sockPath, { force: true })
    },
  }
}

async function connectIntercomMailbox(sessionId: string, onMessage: (msg: InboxMessage) => void) {
  const mod = (rel: string) => {
    const full = join(INTERCOM_ROOT, rel)
    if (!existsSync(full)) throw new Error(`缺少 pi-intercom 模块（${full}）`)
    return full
  }
  const [{ IntercomClient }, { spawnBrokerIfNeeded }, { loadConfig }] = await Promise.all([
    import(mod(join("broker", "client.ts"))),
    import(mod(join("broker", "spawn.ts"))),
    import(mod("config.ts")),
  ])
  const icfg = loadConfig()
  await spawnBrokerIfNeeded(icfg.brokerCommand, icfg.brokerArgs)
  const client = new IntercomClient()
  client.on("message", (from: any, message: any) => {
    onMessage({
      from: String(from?.name ?? "unknown"),
      fromId: String(from?.id ?? ""),
      text: String(message?.content?.text ?? message?.text ?? ""),
      at: new Date().toISOString(),
    })
  })
  const now = Date.now()
  await client.connect(
    {
      name: "agy-host",
      cwd: process.cwd(),
      model: "agy-host",
      pid: process.pid,
      startedAt: now,
      lastActivity: now,
      status: "idle",
    },
    sessionId,
  )
  return client
}

export async function ensureAgyInbox(sessionId: string, entryScript: string): Promise<void> {
  const sockPath = inboxSocketPath(sessionId)
  if (await probeSocket(sockPath)) return

  mkdirSync(dirname(sockPath), { recursive: true })
  const errPath = `${sockPath}.err`
  const startedAt = Date.now()
  spawnProcess(process.execPath, [entryScript, "_inbox", sessionId], {
    detached: true,
    stdio: "ignore",
  }).unref()

  while (Date.now() < startedAt + INBOX_BOOT_TIMEOUT_MS) {
    if (await probeSocket(sockPath)) return
    if (existsSync(errPath)) {
      try {
        if (statSync(errPath).mtimeMs >= startedAt - INBOX_POLL_MS) {
          throw new CliError("context", readFileSync(errPath, "utf8").trim() || "收件箱启动失败")
        }
      } catch (e: any) {
        if (e.code !== "ENOENT") throw e
      }
    }
    await sleep(INBOX_POLL_MS)
  }
  throw new CliError("context", `收件箱启动超时（${INBOX_BOOT_TIMEOUT_MS / 1000}s）`)
}

export function registerInboxAgent(sockPath: string, meta: RegisteredAgentMeta): Promise<void> {
  return new Promise((resolve) => {
    const s = createConnection(sockPath)
    const done = () => {
      s.destroy()
      resolve()
    }
    s.setTimeout(INBOX_PROBE_TIMEOUT_MS, done)
    s.once("error", done)
    s.once("connect", () => s.write(`${JSON.stringify({ register: meta })}\n`))
    s.once("close", done)
  })
}

export async function runInboxDaemon(sessionId: string): Promise<void> {
  const sockPath = inboxSocketPath(sessionId)
  const errPath = `${sockPath}.err`
  if (await probeSocket(sockPath)) return

  let client: Awaited<ReturnType<typeof connectIntercomMailbox>> | null = null
  let hub: ReturnType<typeof createInboxHub> | null = null
  try {
    let stopResolve!: () => void
    const stopPromise = new Promise<void>((r) => (stopResolve = r))
    hub = createInboxHub(sockPath, stopResolve)
    // EXTERNAL: pi-intercom broker 强制同 sessionId 仅允许单活连接
    client = await connectIntercomMailbox(sessionId, (m) => hub!.push(m))
    client.on("disconnected", stopResolve)
    process.once("SIGINT", stopResolve)
    process.once("SIGTERM", stopResolve)
    await hub.listen()
    rmSync(errPath, { force: true })
    await stopPromise
  } catch (e: any) {
    if (e?.name === "IntercomSessionHeldError") {
      for (let i = 0; i < 10; i++) {
        if (await probeSocket(sockPath)) return
        await sleep(INBOX_POLL_MS)
      }
    } else if (await probeSocket(sockPath)) {
      return
    }
    try {
      writeFileSync(errPath, String(e?.message ?? e))
    } catch {}
    process.exitCode = 1
  } finally {
    await hub?.close().catch(() => {})
    await client?.disconnect().catch(() => {})
  }
}

export function waitOverSocket(
  sockPath: string,
  count: number,
  timeoutMs: number,
): Promise<InboxMessage[]> {
  return new Promise((resolve, reject) => {
    const s = createConnection(sockPath)
    const items: InboxMessage[] = []
    let ackSent = false
    let settled = false
    const finish = (err?: Error) => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      process.off("SIGINT", onSig)
      process.off("SIGTERM", onSig)
      if (err) {
        s.destroy()
        reject(err)
      } else {
        resolve(items)
      }
    }
    const onSig = (sig: NodeJS.Signals) => finish(new Error(`wait 中断（收到 ${sig}）`))
    const timer = setTimeout(
      () =>
        finish(
          new Error(
            `wait 超时（${Math.round(timeoutMs / 1000)}s 内收到 ${items.length}/${count} 条回传）`,
          ),
        ),
      timeoutMs,
    )
    process.once("SIGINT", onSig)
    process.once("SIGTERM", onSig)
    s.once("error", (e) => finish(new Error(`连接收件箱失败（${e.message}）`)))
    s.once("connect", () => s.write(`${JSON.stringify({ want: count })}\n`))
    readJsonLines(s, (msg) => {
      if (settled || ackSent) return
      if (typeof msg?.error === "string") return finish(new Error(msg.error))
      items.push(msg as InboxMessage)
      if (items.length >= count) {
        ackSent = true
        s.write(`${JSON.stringify({ ack: true })}\n`)
      }
    })
    s.once("close", () =>
      finish(ackSent ? undefined : new Error(`收件箱连接中断（已收到 ${items.length}/${count} 条）`)),
    )
  })
}
