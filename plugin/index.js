/**
 * Session HUD — Host half.
 *
 * Publishes the active Session's status for the Touch Bar companion app: one
 * small JSON file, rewritten on a timer and read by a native AppKit process.
 * Everything comes from live Host state — the agent registry for attached
 * Sessions, their event logs for token usage and the model route, and the
 * approval waterfall — so the file needs no browser and adds no model
 * requests.
 *
 * Cost is computed per model message from DeepSeek's published per-million
 * prices in CNY, using the peak/off-peak window that applied when that message
 * was recorded (peak: Beijing time, weekdays 09:00–12:00 and 14:00–18:00;
 * every other moment is off-peak at half price). Public holidays are not
 * modelled: add them to {@link HOLIDAYS} to correct those days.
 */
import { mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join } from 'node:path'

/** Services the feed needs. Credentials stay optional: the feed must work without them. */
export const inject = ['agents', 'sessionController', 'std:timer']

/**
 * DeepSeek list prices in CNY per million tokens, as `[off-peak, peak]`.
 * Source: https://api-docs.deepseek.com/zh-cn/quick_start/pricing (2026-12).
 * Cache writes bill as cache-miss input; cache reads bill as cache-hit input.
 */
const PRICES = {
  'deepseek-flash': { hit: [0.02, 0.04], miss: [1, 2], out: [4, 8] },
  'deepseek-v4-pro': { hit: [0.15, 0.3], miss: [4.5, 9], out: [13.5, 27] },
}

/** Fallback route when a Session has not recorded a request header yet. */
const FALLBACK_MODEL = 'deepseek-flash'

/** Beijing-time public holidays (YYYY-MM-DD); extend when the calendar changes. */
const HOLIDAYS = new Set()

/** Format one timestamp's Beijing weekday and clock. */
const SHANGHAI_CLOCK = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Asia/Shanghai',
  weekday: 'short',
  year: 'numeric',
  month: '2-digit',
  day: '2-digit',
  hour: '2-digit',
  minute: '2-digit',
  hourCycle: 'h23',
})

/**
 * Classify one moment as DeepSeek's peak or off-peak window.
 * @param time - Unix epoch milliseconds.
 * @returns 'peak' inside the weekday windows, otherwise 'offpeak'.
 */
function rateAt(time) {
  const parts = SHANGHAI_CLOCK.formatToParts(new Date(time))
  const read = type => parts.find(part => part.type === type)?.value ?? ''
  const weekday = read('weekday')
  if (weekday === 'Sat' || weekday === 'Sun') return 'offpeak'
  if (HOLIDAYS.has(`${read('year')}-${read('month')}-${read('day')}`)) return 'offpeak'
  const minutes = Number(read('hour')) * 60 + Number(read('minute'))
  const peak = (minutes >= 9 * 60 && minutes < 12 * 60)
    || (minutes >= 14 * 60 && minutes < 18 * 60)
  return peak ? 'peak' : 'offpeak'
}

/**
 * Price one usage record under the route and window that produced it.
 * @returns the price in CNY, or null for a model the table does not cover.
 */
function costOf(usage, model, time) {
  const table = PRICES[model]
  if (table === undefined) return null
  const index = rateAt(time) === 'peak' ? 1 : 0
  const missInput = (usage.inputTokens ?? 0) + (usage.cacheWriteTokens ?? 0)
  const hitInput = usage.cacheReadTokens ?? 0
  const output = usage.outputTokens ?? 0
  return (missInput * table.miss[index] + hitInput * table.hit[index] + output * table.out[index]) / 1_000_000
}

/** Per-Session fold state, keyed by Session id. */
function freshState() {
  return {
    cursor: 0,
    title: null,
    model: null,
    input: 0,
    cacheRead: 0,
    cacheWrite: 0,
    output: 0,
    cost: 0,
    last: null,
  }
}

/**
 * Fold one Session's new events into its accumulated usage.
 * @param state - mutable fold state for the Session.
 * @param events - events committed since `state.cursor`.
 */
function foldEvents(state, events) {
  for (const event of events) {
    if (event.type === 'session/title') {
      const title = event.data?.title
      if (typeof title === 'string') state.title = title
      continue
    }
    if (event.type === 'request/header') {
      const model = event.data?.header?.config?.model
      if (typeof model === 'string' && model !== '') state.model = model
      continue
    }
    if (event.type !== 'assistant/message') continue
    const usage = event.data?.usage
    if (usage === undefined || usage === null) continue
    const cost = costOf(usage, state.model ?? FALLBACK_MODEL, event.time)
    state.input += usage.inputTokens ?? 0
    state.cacheRead += usage.cacheReadTokens ?? 0
    state.cacheWrite += usage.cacheWriteTokens ?? 0
    state.output += usage.outputTokens ?? 0
    state.cost = state.cost === null || cost === null ? null : state.cost + cost
    state.last = {
      cost,
      time: event.time,
      model: state.model ?? FALLBACK_MODEL,
      input: usage.inputTokens ?? 0,
      cacheRead: usage.cacheReadTokens ?? 0,
      cacheWrite: usage.cacheWriteTokens ?? 0,
      output: usage.outputTokens ?? 0,
    }
  }
}

/** Prefer a Session awaiting approval, then the most recently active one. */
function pick(rows) {
  if (rows.length === 0) return null
  const waiting = rows.filter(row => row.waiting)
  const ranked = waiting.length > 0 ? waiting : rows
  return ranked.reduce((best, row) => (row.updatedAt > best.updatedAt ? row : best))
}

/** Read the Session the browser last reported as visible, if still fresh. */
function readViewId(path) {
  try {
    const data = JSON.parse(readFileSync(path, 'utf8'))
    const id = data?.id
    const ts = Number(data?.ts)
    if (typeof id === 'string' && id !== '' && Number.isFinite(ts) && Date.now() - ts < 30_000) return id
  } catch {
    // No file, unreadable JSON, or a stale beacon: fall back to the activity pick.
  }
  return null
}

/** Approximate a whole-Session cost from its aggregate usage at one instant. */
function approximateCost(usage, time) {
  return costOf({
    inputTokens: usage.uncachedInputTokens ?? 0,
    cacheReadTokens: usage.cacheReadTokens ?? 0,
    cacheWriteTokens: usage.cacheWriteTokens ?? 0,
    outputTokens: usage.outputTokens ?? 0,
  }, FALLBACK_MODEL, time)
}

/** Build the feed row of a Session known only from a list summary. */
function summaryRow(summary, approvals) {
  const values = summary.projections?.values ?? {}
  const usage = values.tokenUsage
  return {
    id: summary.sessionId,
    title: typeof values.title === 'string' ? values.title : null,
    cwd: summary.cwd ?? null,
    running: summary.running === true,
    waiting: (approvals.get(summary.sessionId) ?? 0) > 0,
    updatedAt: Number(summary.updatedAt) || Date.now(),
    model: FALLBACK_MODEL,
    rate: rateAt(Date.now()),
    tokens: {
      input: usage?.uncachedInputTokens ?? 0,
      cacheRead: usage?.cacheReadTokens ?? 0,
      cacheWrite: usage?.cacheWriteTokens ?? 0,
      output: usage?.outputTokens ?? 0,
    },
    cost: usage === undefined ? null : approximateCost(usage, Date.now()),
    last: null,
  }
}

/** DeepSeek balance endpoint; authenticated with the configured API key. */
const BALANCE_URL = 'https://api.deepseek.com/user/balance'
/** Credential reference the API-key provider reads by default. */
const BALANCE_REF = 'DEEPSEEK_API_KEY'
/** Balance is cached this long; the endpoint is not free to hammer. */
const BALANCE_TTL_MS = 60_000

/**
 * Start the status feed.
 * @param ctx - Host plugin context.
 */
export function apply(ctx) {
  const stateDir = join(homedir(), '.dsh', 'state')
  const file = join(stateDir, 'session-hud.json')
  const viewFile = join(stateDir, 'touchbar-view.json')
  const intervalMs = 1000

  /** Sessions with an approval request currently pending, by count. */
  const approvals = new Map()
  /** Last event time per Session, used to rank equally-idle Sessions. */
  const activity = new Map()
  /** Per-Session usage fold. */
  const usage = new Map()

  const adjust = (sessionId, delta) => {
    if (sessionId === undefined) return
    const next = (approvals.get(sessionId) ?? 0) + delta
    if (next <= 0) approvals.delete(sessionId)
    else approvals.set(sessionId, next)
  }

  // Observe the approval waterfall without owning the decision: hand the
  // original promise back and clear the marker when it settles.
  ctx.on('approval/request', (request, next) => {
    const sessionId = request?.agent?.session?.id
    adjust(sessionId, 1)
    const decision = next()
    const settle = () => { adjust(sessionId, -1) }
    decision.then(settle, settle)
    return decision
  })

  ctx.on('session/event', (session) => {
    if (session?.id !== undefined) activity.set(session.id, Date.now())
  })
  ctx.on('session/disposed', (session) => {
    if (session?.id === undefined) return
    activity.delete(session.id)
    usage.delete(session.id)
  })

  /** Last successfully read account balance. */
  let balance = null
  let balanceAt = 0
  let balanceInFlight = false

  const refreshBalance = async () => {
    if (balanceInFlight || Date.now() - balanceAt < BALANCE_TTL_MS) return
    balanceInFlight = true
    try {
      const credentials = ctx.get?.('credentials')
      if (credentials === undefined) return
      const credential = await credentials.resolve(BALANCE_REF)
      if (credential === undefined || credential.value === '') return
      const response = await fetch(BALANCE_URL, {
        headers: { authorization: `Bearer ${credential.value}`, accept: 'application/json' },
        signal: AbortSignal.timeout(5_000),
      })
      if (!response.ok) return
      const body = await response.json()
      const infos = Array.isArray(body?.balance_infos) ? body.balance_infos : []
      const info = infos.find(item => item?.currency === 'CNY') ?? infos[0]
      if (info === undefined) return
      balance = {
        currency: typeof info.currency === 'string' ? info.currency : 'CNY',
        total: Number(info.total_balance) || 0,
        granted: Number(info.granted_balance) || 0,
        toppedUp: Number(info.topped_up_balance) || 0,
        available: body?.is_available !== false,
        at: Date.now(),
      }
      balanceAt = Date.now()
    } catch {
      // Balance is best-effort; an unreachable endpoint must not disturb the feed.
    } finally {
      balanceInFlight = false
    }
  }

  /** Latest summary of a viewed Session that is not live, keyed by Session id. */
  const coldRows = new Map()
  let coldAt = 0

  let lastWritten = ''
  let warned = false

  const rowOf = (agent) => {
    const session = agent.session
    const header = session.header ?? {}
    const state = usage.get(session.id) ?? freshState()
    usage.set(session.id, state)
    if (state.cursor < session.seq) {
      try {
        foldEvents(state, session.snapshotEvents(state.cursor, session.seq))
        state.cursor = session.seq
      } catch (error) {
        if (!warned) {
          warned = true
          ctx.logger?.warn?.('session-hud: cannot read session events', error)
        }
      }
    }
    return {
      id: session.id,
      title: state.title,
      cwd: header.cwd ?? null,
      running: agent.status === 'running',
      waiting: (approvals.get(session.id) ?? 0) > 0,
      updatedAt: activity.get(session.id) ?? header.createdAt ?? 0,
      model: state.model ?? FALLBACK_MODEL,
      rate: rateAt(Date.now()),
      tokens: {
        input: state.input,
        cacheRead: state.cacheRead,
        cacheWrite: state.cacheWrite,
        output: state.output,
      },
      cost: state.cost,
      last: state.last,
    }
  }

  const publish = () => {
    let rows
    try {
      rows = ctx.agents.list()
        .filter(agent => agent?.session?.header?.origin !== 'subagent')
        .map(agent => rowOf(agent))
    } catch (error) {
      if (!warned) {
        warned = true
        ctx.logger?.warn?.('session-hud: cannot read live agents', error)
      }
      return
    }

    const viewId = readViewId(viewFile)
    const viewed = viewId === null
      ? undefined
      : rows.find(row => row.id === viewId) ?? coldRows.get(viewId)
    if (viewed !== undefined && !rows.some(row => row.id === viewed.id)) rows = [...rows, viewed]

    const payload = {
      v: 3,
      ts: Date.now(),
      currency: 'CNY',
      balance,
      session: viewed ?? pick(rows),
      counts: {
        live: rows.length,
        running: rows.filter(row => row.running).length,
        waiting: rows.filter(row => row.waiting).length,
      },
    }
    const text = JSON.stringify(payload)
    if (text === lastWritten) return
    lastWritten = text
    try {
      mkdirSync(dirname(file), { recursive: true })
      const temporary = `${file}.${process.pid}.tmp`
      writeFileSync(temporary, `${text}\n`, { mode: 0o600 })
      renameSync(temporary, file)
    } catch (error) {
      if (!warned) {
        warned = true
        ctx.logger?.warn?.('session-hud: cannot publish status', error)
      }
    }
  }

  ctx.effect(() => {
    void refreshBalance()
    publish()
    return ctx.interval(publish, intervalMs)
  }, 'session-hud: status feed')

  ctx.effect(() => ctx.interval(() => { void refreshBalance() }, BALANCE_TTL_MS), 'session-hud: balance poll')

  // A viewed Session that no live Agent owns cannot be summarized from the
  // live registry; read it from the Session list, at most every few seconds.
  ctx.effect(() => ctx.interval(() => {
    const viewId = readViewId(viewFile)
    if (viewId === null) return
    let live = false
    try {
      live = ctx.agents.list().some(agent => agent?.session?.id === viewId)
    } catch {
      return
    }
    if (live) {
      coldRows.delete(viewId)
      return
    }
    if (coldRows.has(viewId) || Date.now() - coldAt < 3_000) return
    coldAt = Date.now()
    void ctx.sessionController.list({}, AbortSignal.timeout(8_000)).then(({ items }) => {
      const summary = items.find(item => item.sessionId === viewId)
      if (summary === undefined) return
      coldRows.set(viewId, summaryRow(summary, approvals))
    }).catch(() => {
      // A failed cold read leaves the previous row in place.
    })
  }, 1_500), 'session-hud: cold session lookup')

  // Status and approval transitions are the interesting moments; refresh now
  // rather than waiting for the next tick.
  ctx.on('agent/status', () => { publish() })
}
