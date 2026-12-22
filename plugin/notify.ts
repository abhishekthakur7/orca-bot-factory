// What waits for the owner, read from the board the factory writes itself (<git common dir>/factory/board.json,
// bot-board/1): ready issues no lane can claim without design:ok, and work that is stuck. Reads files only; the
// worker shows the notifications and remembers what it has told.
import * as fs from 'node:fs'
import * as path from 'node:path'

export type Need = {
  /** Stays the same for as long as the item waits, so it is told once. */
  key: string
  group: 'design' | 'stuck'
  /** "PR #513", or "#448" for an issue. */
  ref: string
  title: string
  /** Why it is stuck, in the factory's words. */
  why: string
  url: string
}
export type RepoNeeds = { repo: string; state: string; needs: Need[] }

const DAY = 86_400_000
/** A board older than this (the scheduler is paused, the Mac was off) no longer says what waits now. */
const STALE_MS = DAY
// The stuck kinds that stop work until someone decides. A slipped ETA, an old idea or a stuck dependency stay in the
// daily stuck report.
const STUCK: Record<string, string> = {
  parked: 'parked after its check rounds',
  'needs-human-old': 'needs a decision',
  'max-rounds': 'sent back too many times',
  'stage-old': 'no progress'
}

const text = (v: unknown, max: number) => (typeof v === 'string' ? v.replace(/\s+/g, ' ').trim().slice(0, max) : '')

/** What waits for the owner on one board, or null when it cannot say (no board, another schema, too old). */
export function needsOf(raw: string | null, now: number): Need[] | null {
  let b: { schema?: unknown; time?: unknown; tasks?: unknown }
  try {
    b = JSON.parse(raw ?? '')
  } catch {
    return null
  }
  if (!b || b.schema !== 'bot-board/1' || !Array.isArray(b.tasks)) return null
  const at = Date.parse(String(b.time))
  if (!(now - at <= STALE_MS)) return null
  const out: Need[] = []
  for (const t of b.tasks as Record<string, unknown>[]) {
    const m = /^issue#(\d+)$/.exec(String(t?.ref))
    if (!m || !Array.isArray(t.stuck)) continue
    const base = { title: text(t.title, 120), url: /^https:\/\//.test(String(t.url)) ? text(t.url, 300) : '' }
    if (t.stuck.includes('no-lane')) out.push({ ...base, key: `design|${m[1]}`, group: 'design', ref: `#${m[1]}`, why: 'needs design:ok and a size label' })
    const kind = Object.keys(STUCK).find((k) => (t.stuck as unknown[]).includes(k))
    if (kind) {
      const hours = typeof t.stuck_h === 'number' && t.stuck_h > 0 ? `, ${t.stuck_h >= 48 ? `${Math.floor(t.stuck_h / 24)} days` : `${Math.round(t.stuck_h)}h`}` : ''
      // The key names the issue, so a PR opened later for the same stuck work is not told again.
      out.push({ ...base, key: `stuck|${m[1]}`, group: 'stuck', ref: typeof t.pr === 'number' && t.pr > 0 ? `PR #${t.pr}` : `#${m[1]}`, why: STUCK[kind] + hours })
    }
  }
  return out
}

export function readBoard(state: string): string | null {
  try {
    return fs.readFileSync(path.join(state, 'board.json'), 'utf8')
  } catch {
    return null
  }
}

const NAMED = 3
const more = (n: number) => (n > NAMED ? `\n… and ${n - NAMED} more` : '')

/** At most one notification per group for the items not told yet. */
export function messages(name: string, fresh: Need[]): { title: string; body: string }[] {
  const out: { title: string; body: string }[] = []
  const design = fresh.filter((n) => n.group === 'design')
  const stuck = fresh.filter((n) => n.group === 'stuck')
  if (design.length)
    out.push({
      title: design.length === 1 ? `${name}: ${design[0].ref} waits for your design:ok` : `${name}: ${design.length} issues wait for your design:ok`,
      body: design.slice(0, NAMED).map((n) => `${n.ref} ${n.title}`.trim()).join('\n') + more(design.length)
    })
  if (stuck.length)
    out.push({
      title: stuck.length === 1 ? `${name}: ${stuck[0].ref} is stuck` : `${name}: ${stuck.length} items are stuck`,
      body: stuck.slice(0, NAMED).map((n) => `${n.ref} ${n.title} (${n.why})`).join('\n') + more(stuck.length)
    })
  return out
}

/** The full list, for the command behind the status bar item. */
export function listNeeds(all: RepoNeeds[]): string {
  const lines = all.filter((r) => r.needs.length).flatMap((r) => [`${path.basename(r.repo)}:`, ...r.needs.map((n) => `- ${n.ref} ${n.title}: ${n.why}${n.url ? ` ${n.url}` : ''}`)])
  return lines.length ? lines.join('\n') : 'Nothing needs you right now.'
}
