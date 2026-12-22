// The Bot Factory worker: answers the panel by running this repository's own install script, the
// factory's scripts and the orca CLI on this machine (see plugin/core.ts). It sends nothing anywhere
// itself; the scripts it starts talk to GitHub through gh, as they do when you run them by hand.
import type { OrcaWorkerApi } from 'orca/worker'
import {
  applySouls, botPrompt, botStates, changeStation, checks, defaultEnv, EDITABLE, lines, live, openPanel, readFactoryFile, repoInfo,
  saveTeam, setBotModel, setPaused, startJob, takeFocus, teamNames, teamView, writeFactoryFile, type ChatModel, type Editable, type Env, type Job, type JobKind
} from './core'

const KINDS: JobKind[] = ['install', 'tests', 'github', 'golive']
const LAST_REPO = 'lastRepo'
const BOT_MODELS = 'botModels'
const bad = (message: string) => Object.assign(new Error(message), { code: 'invalid_params' })

export function activateWith(orca: OrcaWorkerApi, env: Env): void {
  const jobs = new Map<string, Job>()
  const running = (repo: string) => [...jobs.values()].find((j) => j.repo === repo && !j.done)
  const repoArg = async (repo: unknown) => {
    if (typeof repo !== 'string' || !repo) throw bad('choose a repository')
    const info = await repoInfo(repo)
    if (!info.ok) throw bad(info.problem ?? 'not a usable repository')
    return info
  }
  const fileArg = (name: unknown): Editable => {
    if (!EDITABLE.includes(name as Editable)) throw bad('not an editable file')
    return name as Editable
  }

  const localRepos = async (): Promise<{ name: string; path: string }[]> => {
    try {
      if (!orca.host.has('project.list')) return []
      const r = await orca.host.call('project.list', {})
      // Only repos on this machine: the scripts run here. Orca marks them hostId "local" (or none).
      return r.projects.filter((p) => p.kind === 'git' && !p.hidden && (!p.hostId || p.hostId === 'local')).map((p) => ({ name: p.name, path: p.path }))
    } catch (e) {
      orca.log(`project.list failed: ${e instanceof Error ? e.message : String(e)}`)
      return []
    }
  }
  const remember = async (repo: string) => {
    if ((await orca.storage.get(LAST_REPO)) !== repo) await orca.storage.set(LAST_REPO, repo)
  }

  orca.panels.handle('repos.list', async () => ({ repos: await localRepos() }))

  orca.panels.handle('overview.get', async ({ repo }) => {
    const info = repo ? await repoInfo(repo) : null
    if (info?.ok) await remember(repo)
    return {
      repo: info,
      lines: lines(env),
      bots: botStates(env, info?.installed ? repo : undefined),
      live: info?.installed ? await live(env, repo) : null,
      jobs: [...jobs.values()].filter((j) => j.repo === repo).slice(-6)
    }
  })

  orca.panels.handle('checks.get', async () => ({ checks: await checks(env) }))

  orca.panels.handle('file.get', async ({ repo, name }) => {
    await repoArg(repo)
    return { text: readFactoryFile(repo, fileArg(name)) }
  })

  orca.panels.handle('file.save', async ({ repo, name, text }) => {
    await repoArg(repo)
    if (typeof text !== 'string' || text.length > 200_000) throw bad('text is too long')
    return writeFactoryFile(repo, fileArg(name), text, teamNames(env, repo))
  })

  orca.panels.handle('job.start', async ({ repo, kind, line }) => {
    const info = await repoArg(repo)
    if (!KINDS.includes(kind)) throw bad('unknown job')
    if (running(repo)) throw Object.assign(new Error('another step is still running'), { code: 'conflict' })
    if (kind !== 'install' && !info.installed) throw bad('install the factory first')
    if (kind === 'install' && line && !lines(env).includes(line)) throw bad('unknown line')
    if (kind === 'install' && info.installed && !info.installed.managed) throw bad('this factory/ was not installed by Bot Factory; update it by hand')
    if (kind === 'golive' && (info.uncommitted || info.notPushed)) throw bad('commit and push factory/ first')
    const job = startJob(env, kind, repo, (j) => {
      jobs.set(j.id, j)
      orca.panels.post('job.changed', j)
    }, line)
    jobs.set(job.id, job)
    return job
  })

  orca.panels.handle('bots.prompt', async () => ({ prompt: botPrompt(env) }))
  orca.panels.handle('bots.applySouls', async () => applySouls(env))

  orca.panels.handle('team.get', async ({ repo }) => {
    const pick = typeof repo === 'string' && repo ? repo : await orca.storage.get(LAST_REPO)
    if (typeof pick !== 'string' || !pick) return null
    const info = await repoArg(pick)
    if (!info.installed) return null
    await remember(pick)
    return teamView(env, pick)
  })

  orca.panels.handle('team.station', async ({ repo, key, edit, hash, apply }) => {
    const info = await repoArg(repo)
    if (!info.installed) throw bad('install the factory first')
    if (typeof key !== 'string' || typeof hash !== 'string' || !edit || typeof edit !== 'object') throw bad('name a station and its change')
    const e: Record<string, string> = {}
    for (const k of ['cron', 'chain', 'effort', 'precheck'] as const) {
      const v = (edit as Record<string, unknown>)[k]
      if (v === undefined) continue
      if (typeof v !== 'string' || v.length > 400) throw bad(`${k} must be a short text`)
      e[k] = v
    }
    return changeStation(env, repo, key, e, hash, Boolean(apply))
  })

  orca.panels.handle('team.save', async ({ repo, rows, board, hash, boardHash, apply }) => {
    const info = await repoArg(repo)
    if (!info.installed) throw bad('install the factory first')
    if (typeof hash !== 'string' || typeof boardHash !== 'string') throw bad('send the fingerprints the Team view read')
    if (!Array.isArray(rows) || rows.length > 500 || !board || typeof board !== 'object') throw bad('send the stations and the board')
    const short = (v: unknown, max = 400) => {
      if (v === undefined || v === null) return ''
      if (typeof v !== 'string' || v.length > max) throw bad('every field must be a short text')
      return v
    }
    const F = ['key', 'bot', 'name', 'chain', 'effort', 'cron', 'grace', 'precheck', 'section', 'task'] as const
    const cleanRows = rows.map((r) => {
      if (!r || typeof r !== 'object') throw bad('a station must be an object')
      const o: Record<string, string> = {}
      for (const f of F) o[f] = short((r as Record<string, unknown>)[f], f === 'task' ? 1000 : 400)
      const orig = (r as Record<string, unknown>).orig
      return { ...o, ...(typeof orig === 'string' && orig ? { orig } : {}) } as Parameters<typeof saveTeam>[2]['rows'][number]
    })
    const b = board as Record<string, unknown>
    if (!Array.isArray(b.bots) || !Array.isArray(b.columns) || b.bots.length > 100 || b.columns.length > 30) throw bad('the board needs bots and columns')
    const cleanBoard = {
      bots: b.bots.map((x) => ({ name: short(x?.name, 60), folder: short(x?.folder, 60), role: short(x?.role, 120), purpose: short(x?.purpose, 600) })),
      columns: b.columns.map((x) => ({ id: short(x?.id, 40), name: short(x?.name, 60), note: short(x?.note, 120), color: short(x?.color, 20) })),
      place: Object.fromEntries(Object.entries(b.place && typeof b.place === 'object' ? (b.place as Record<string, unknown>) : {}).slice(0, 500).map(([k, v]) => [k.slice(0, 80), short(v, 40)]))
    }
    return saveTeam(env, repo, { rows: cleanRows, board: cleanBoard, hash, boardHash }, Boolean(apply))
  })

  const botModels = async () => {
    const v = await orca.storage.get(BOT_MODELS)
    return (v && typeof v === 'object' ? v : {}) as Record<string, ChatModel>
  }
  orca.panels.handle('bot.models', botModels)

  orca.panels.handle('bot.setModel', async ({ name, model, effort }) => {
    if (typeof name !== 'string' || !name || typeof model !== 'string' || typeof effort !== 'string') throw bad('name a bot, a model and an effort')
    const { id, ...set } = await setBotModel(env, name, model, effort)
    // Orca has the change already: failing to remember it here must not read as a failed change.
    try {
      await orca.storage.set(BOT_MODELS, { ...(await botModels()), [id]: set })
    } catch (e) {
      orca.log(`could not remember the model of ${name}: ${e instanceof Error ? e.message : String(e)}`)
    }
    return { id, ...set }
  })

  orca.panels.handle('team.focus', async () => {
    const list = (await localRepos()).map((r) => r.path)
    const last = await orca.storage.get(LAST_REPO)
    if (typeof last === 'string' && last && !list.includes(last)) list.push(last)
    const f = await takeFocus(list)
    if (f) await remember(f.repo)
    return f
  })

  orca.panels.handle('team.open', async () => openPanel(env, 'team'))

  orca.panels.handle('live.pause', async ({ repo, paused }) => {
    await repoArg(repo)
    await setPaused(repo, Boolean(paused))
    return live(env, repo)
  })
}

export default function activate(orca: OrcaWorkerApi): void {
  activateWith(orca, defaultEnv())
}
