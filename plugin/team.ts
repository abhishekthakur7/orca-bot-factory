// The Team view's model of factory/stations.tsv: rows parsed into stations, the checks a row must pass, an edit of
// one station's schedule, model chain, effort or precheck, and the line diff shown before saving. Pure functions:
// core.ts reads and writes the file.

/** Model labels the scheduler knows (tick.sh): `codex` runs on Codex, every other label on Claude. */
export const MODEL_LABELS = ['opus', 'sonnet', 'haiku', 'fable', 'codex'] as const
/** Efforts `orca automations create --effort` takes; `-` for a script station. */
export const EFFORTS = ['low', 'medium', 'high', 'xhigh', 'max'] as const
/** Where a station works, left to right, then the scheduled jobs beside the line. */
export const STAGES = ['Plan', 'Build', 'Check', 'Ship', 'Ops'] as const
export type Stage = (typeof STAGES)[number]

export type Link = { label: string; model: string }
export type Station = {
  /** 1-based line in the file. */
  line: number
  key: string
  bot: string
  name: string
  chain: Link[]
  /** The chain as written (`fable:claude-fable-5-2,opus:opus`). */
  chainText: string
  effort: string
  cron: string
  grace: string
  precheck: string
  section: string
  task: string
  stage: Stage
  /** The schedule in words. */
  when: string
  /** A script station (`script:-`): no model runs. */
  script: boolean
}

/** The stage a PLAYBOOK section works in. */
export function stageOf(section: string): Stage {
  if (section.startsWith('builder')) return 'Build'
  if (section === 'checker' || section === 'reviewer' || section === 'qa' || section === 'qa-mouse') return 'Check'
  if (section === 'shipper') return 'Ship'
  if (['navigator', 'triage', 'stuck', 'architect', 'designer', 'design-lead'].includes(section)) return 'Plan'
  return 'Ops'
}

const DAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
const p2 = (n: string) => n.padStart(2, '0')

/** A cron schedule in a few words (`every 5 min`, `daily 21:00`, `Fri 18:00`, `hourly at :20, 8–23h`). */
export function cronWords(cron: string): string {
  const f = cron.trim().split(/\s+/)
  if (f.length !== 5) return cron
  const [m, h, dom, mon, dow] = f
  if (dom !== '*' || mon !== '*') return cron
  const day = dow === '*' ? '' : dow.split(',').map((d) => (/^\d$/.test(d) ? DAYS[Number(d) % 7] : d)).join(', ')
  const step = /^\*\/(\d+)$/.exec(m)
  if (step && h === '*') return `every ${step[1]} min` + (day ? `, ${day}` : '')
  if (step) return `every ${step[1]} min, ${h.replace('-', '–')}h` + (day ? `, ${day}` : '')
  if (/^\d+$/.test(m) && h === '*') return `hourly at :${p2(m)}` + (day ? `, ${day}` : '')
  if (/^\d+$/.test(m) && /^\d+-\d+$/.test(h)) return `hourly at :${p2(m)}, ${h.replace('-', '–')}h` + (day ? `, ${day}` : '')
  if (/^\d+$/.test(m) && /^[\d,]+$/.test(h)) {
    const times = h.split(',').map((x) => `${p2(x)}:${p2(m)}`).join(' and ')
    return (day ? `${day} ` : 'daily ') + times
  }
  return cron
}

/** The chain column, or null when it is not `label:model[,label:model…]` with known labels (or exactly `script:-`). */
export function parseChain(text: string): Link[] | null {
  if (text === 'script:-') return [{ label: 'script', model: '-' }]
  const out: Link[] = []
  for (const part of text.split(',')) {
    const i = part.indexOf(':')
    if (i <= 0 || i === part.length - 1) return null
    const label = part.slice(0, i)
    const model = part.slice(i + 1)
    if (!(MODEL_LABELS as readonly string[]).includes(label) || /\s/.test(model)) return null
    out.push({ label, model })
  }
  return out.length ? out : null
}

/** The station rows of a table (comments and blank lines left out). Rows with the wrong column count are skipped. */
export function parseStations(text: string): Station[] {
  const out: Station[] = []
  text.split('\n').forEach((l, i) => {
    if (!l.trim() || l.startsWith('#')) return
    const c = l.split('\t')
    if (c.length !== 10) return
    const [key, bot, name, chainText, effort, cron, grace, precheck, section, task] = c
    out.push({
      line: i + 1, key, bot, name, chainText, effort, cron, grace, precheck, section, task,
      chain: parseChain(chainText) ?? [], stage: stageOf(section), when: cronWords(cron), script: chainText === 'script:-'
    })
  })
  return out
}

/** Problems with one row's chain, effort and bot. `bots` is the team (names, any case); without it the bot is not checked. */
export function rowProblems(c: string[], bots?: readonly string[]): string[] {
  const out: string[] = []
  const [, bot, , chain, effort] = c
  if (bots && !bots.some((b) => b.toLowerCase() === bot.toLowerCase())) out.push(`bot ${bot} is not in the team (bots/team.json)`)
  const links = parseChain(chain)
  if (!links) out.push(`model chain "${chain}" needs label:model pairs separated by commas, labels from ${MODEL_LABELS.join(', ')} (or script:-)`)
  if (chain === 'script:-' ? effort !== '-' : !(EFFORTS as readonly string[]).includes(effort))
    out.push(chain === 'script:-' ? `a script station takes effort -, not ${effort}` : `effort "${effort}" is not one of ${EFFORTS.join(', ')}`)
  return out
}

export type StationEdit = { cron?: string; chain?: string; effort?: string; precheck?: string }

/** The table with one station's schedule, chain, effort or precheck replaced; every other byte kept. */
export function editStation(text: string, key: string, edit: StationEdit): string {
  const lines = text.split('\n')
  const i = lines.findIndex((l) => !l.startsWith('#') && l.split('\t')[0] === key)
  if (i < 0) throw Object.assign(new Error(`no station ${key}`), { code: 'invalid_params' })
  const c = lines[i].split('\t')
  const clean = (v: string | undefined, name: string) => {
    if (v === undefined) return undefined
    const t = v.trim()
    if (!t || /[\t\n\r]/.test(t)) throw Object.assign(new Error(`${name} cannot be empty or hold tabs or line breaks`), { code: 'invalid_params' })
    return t.replace(/ {2,}/g, ' ')
  }
  const cron = clean(edit.cron, 'schedule')
  const chain = clean(edit.chain, 'model chain')?.replace(/\s*,\s*/g, ',')
  const effort = clean(edit.effort, 'effort')
  const precheck = clean(edit.precheck, 'precheck')
  if (cron !== undefined) c[5] = cron
  if (chain !== undefined) c[3] = chain
  if (effort !== undefined) c[4] = effort
  if (precheck !== undefined) c[7] = precheck
  lines[i] = c.join('\t')
  return lines.join('\n')
}

export type DiffLine = { kind: '-' | '+'; line: number; text: string }

/** The lines that differ between two versions of a table that has the same number of lines (an edit never adds one). */
export function lineDiff(before: string, after: string): DiffLine[] {
  const a = before.split('\n')
  const b = after.split('\n')
  const out: DiffLine[] = []
  for (let i = 0; i < Math.max(a.length, b.length); i++) {
    if (a[i] === b[i]) continue
    if (a[i] !== undefined) out.push({ kind: '-', line: i + 1, text: a[i] })
    if (b[i] !== undefined) out.push({ kind: '+', line: i + 1, text: b[i] })
  }
  return out
}

/** A short, stable fingerprint of a file's text, so a save can refuse when the file changed since it was read. */
export function hashText(text: string): string {
  let h = 2166136261
  for (let i = 0; i < text.length; i++) h = Math.imul(h ^ text.charCodeAt(i), 16777619) >>> 0
  return h.toString(16).padStart(8, '0') + ':' + text.length
}

/** The safety limits of config.sh the Team view shows but never edits (only the owner changes them, by hand). */
export const SAFETY_KEYS = ['FACTORY_MAX_ROUNDS', 'FACTORY_PROTECTED_PATHS', 'FACTORY_WIP_PRS', 'FACTORY_WIP_OPUS', 'FACTORY_WIP_SONNET', 'FACTORY_TZ'] as const

/** `KEY="value"` / `KEY=value` / `KEY="${KEY:-value}"` lines of config.sh, for the keys asked. */
export function configValues(text: string, keys: readonly string[]): { key: string; value: string }[] {
  const out: { key: string; value: string }[] = []
  for (const k of keys) {
    const m = new RegExp(`^${k}=("[^"]*"|\\S*)`, 'm').exec(text)
    if (!m) continue
    let v = m[1].replace(/^"|"$/g, '')
    const d = /^\$\{[A-Z_]+:-(.*)\}$/.exec(v)
    if (d) v = d[1]
    out.push({ key: k, value: v })
  }
  return out
}
