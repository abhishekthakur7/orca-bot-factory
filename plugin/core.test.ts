// The panel's steps on the made-up machine of fixture.ts.
import * as fs from 'node:fs'
import * as path from 'node:path'
import { assert, test } from 'orca/testing'
import {
  applySouls, botPrompt, botStates, changeStation, FOCUS_FILE, live, openPanel, readFactoryFile, repoInfo, setPaused, startJob,
  stationProblems, takeFocus, teamView, writeFactoryFile, type Env, type Job
} from './core'
import { git, makeMachine, SRC } from './fixture'

const until = (env: Env, kind: Parameters<typeof startJob>[1], repo: string, line?: string) =>
  new Promise<Job>((resolve) => startJob(env, kind, repo, (j) => j.done && resolve(j), line))

test('looks at a repository before and after installing the dev line', async () => {
  const { env, repo, root } = makeMachine()
  try {
    assert.equal((await repoInfo(path.join(root, 'nope'))).problem, 'No such folder.')
    assert.equal((await repoInfo(root)).problem, 'Not a git repository.')
    let info = await repoInfo(repo)
    assert.deepEqual([info.ok, info.slug, info.base, info.installed], [true, 'acme/app', 'main', null])

    const job = await until(env, 'install', repo, 'dev')
    assert.equal(job.code, 0, job.out)
    info = await repoInfo(repo)
    assert.equal(info.installed?.line, 'dev')
    assert.deepEqual(info.missing, ['tools/dev/verify.sh', 'AGENTS.md', '.github/ISSUE_TEMPLATE/factory.md'])
    assert.equal(info.uncommitted, true)
    assert.equal(info.notPushed, true)
    assert.ok(fs.existsSync(path.join(repo, 'factory', 'spec', 'bot-run-log-v1.schema.json')))
    assert.equal(info.installed?.managed, true)
    fs.rmSync(path.join(repo, 'factory', '.factory-version'))
    assert.deepEqual((await repoInfo(repo)).installed, { engine: 'its own copy', line: 'dev', managed: false })
    git(repo, 'symbolic-ref', '--delete', 'refs/remotes/origin/HEAD')
    assert.equal((await repoInfo(repo)).base, 'main')
  } finally {
    fs.rmSync(root, { recursive: true, force: true })
  }
})

test('checks and saves the station table', async () => {
  const { env, repo, root } = makeMachine()
  try {
    await until(env, 'install', repo, 'dev')
    const table = readFactoryFile(repo, 'stations.tsv')!
    assert.deepEqual(stationProblems(table, repo), [])
    const broken = table + 'oops\tDinesh\tBuild\n'
    assert.ok(stationProblems(broken)[0].includes('3 columns'))
    assert.deepEqual(writeFactoryFile(repo, 'stations.tsv', broken).ok, false)
    assert.equal(readFactoryFile(repo, 'stations.tsv'), table)
    const edited = table.replace(/^(build-opus\t[^\t]*\t[^\t]*\t[^\t]*\t[^\t]*\t)[^\t]*/m, '$10 9 * * *')
    assert.deepEqual(writeFactoryFile(repo, 'stations.tsv', edited), { ok: true, problems: [] })
    assert.ok(readFactoryFile(repo, 'stations.tsv')!.includes('0 9 * * *'))
  } finally {
    fs.rmSync(root, { recursive: true, force: true })
  }
})

test('finds the team in Orca, prompts for the missing bots and writes their souls', async () => {
  const { env, repo, root } = makeMachine()
  try {
    await until(env, 'install', repo, 'dev')
    const s = botStates(env, repo)
    assert.equal(s.length, 9)
    const by = Object.fromEntries(s.map((b) => [b.name, b]))
    assert.equal(by.Dinesh.soul, 'other')
    assert.equal(by.Laurie.soul, 'factory')
    assert.equal(by.Monica.home, null)
    assert.ok(by.Dinesh.stations.includes('build-opus'))

    const prompt = botPrompt(env)
    assert.equal(prompt.split('\n').filter((l) => l.includes(' bot create --offer ')).length, 7)
    assert.ok(prompt.includes('--name "Big Head" --purpose "QA: uses the built change'))
    assert.ok(!prompt.includes('"Dinesh"'))

    assert.deepEqual(applySouls(env).applied, ['Dinesh'])
    const d = path.join(env.home, '.orca', 'bots', 'dinesh')
    assert.equal(fs.readFileSync(path.join(d, 'SOUL.orig.md'), 'utf8'), 'Builds things.\n')
    assert.equal(fs.readFileSync(path.join(d, 'SOUL.md'), 'utf8'), fs.readFileSync(path.join(SRC, 'bots', 'dinesh', 'SOUL.md'), 'utf8'))
    assert.deepEqual(applySouls(env).applied, [])
  } finally {
    fs.rmSync(root, { recursive: true, force: true })
  }
})

test('reads the scheduler and pauses it', async () => {
  const { env, repo, root } = makeMachine()
  try {
    let l = await live(env, repo)
    assert.deepEqual([l.automation, l.enabled, l.paused], ['a1', true, false])
    await setPaused(repo, true)
    assert.equal((await live(env, repo)).paused, true)
    await setPaused(repo, false)
    l = await live(env, repo)
    assert.equal(l.paused, false)
  } finally {
    fs.rmSync(root, { recursive: true, force: true })
  }
})

test('builds the Team view and saves one station only after checking it', async () => {
  const { env, repo, root } = makeMachine()
  try {
    await until(env, 'install', repo, 'dev')
    const v = await teamView(env, repo)
    assert.equal(v.bots.length, 9)
    assert.deepEqual(v.problems, [])
    assert.deepEqual(v.orphans, [])
    const dinesh = v.bots.find((b) => b.name === 'Dinesh')!
    assert.ok(dinesh.rows.length >= 2 && dinesh.rows.every((r) => r.stage === 'Build'))
    assert.ok(dinesh.avatar?.startsWith('data:image/svg+xml;base64,'))
    assert.equal(v.bots.find((b) => b.name === 'Gavin')!.avatar, null)
    assert.ok(v.limits.some((l) => l.key === 'FACTORY_MAX_ROUNDS' && l.value === '2'))

    // A preview changes nothing; a bad label or bot is refused; a stale read is refused; a good edit is written.
    const before = readFactoryFile(repo, 'stations.tsv')!
    const p = changeStation(env, repo, 'check', { chain: 'opus:opus,sonnet:sonnet' }, v.hash, false)
    assert.deepEqual([p.ok, p.diff.length], [true, 2])
    assert.equal(readFactoryFile(repo, 'stations.tsv'), before)
    const bad = changeStation(env, repo, 'check', { chain: 'gpt:gpt-6' }, v.hash, true)
    assert.equal(bad.ok, false)
    assert.match(bad.problems[0], /model chain/)
    assert.equal(changeStation(env, repo, 'check', {}, v.hash, true).problems[0], 'nothing changed')
    assert.equal(changeStation(env, repo, 'check', { cron: '0 9 * * *' }, 'stale:1', true).conflict, true)
    const ok = changeStation(env, repo, 'check', { cron: '0 9 * * *', effort: 'medium' }, v.hash, true)
    assert.equal(ok.ok, true)
    const after = readFactoryFile(repo, 'stations.tsv')!
    assert.ok(after.includes('\tGilfoyle\tCheck (large)\tfable:claude-fable-5-2,codex:gpt-6.3-astra,opus:opus\tmedium\t0 9 * * *\t'))
    assert.equal(after.split('\n').length, before.split('\n').length)
    assert.equal((await teamView(env, repo)).hash, ok.hash)

    // The Configure step's save now also checks bot names and model labels.
    const renamed = after.replace('\tGilfoyle\tCheck (large)', '\tGilfoyl\tCheck (large)')
    assert.match(writeFactoryFile(repo, 'stations.tsv', renamed, v.bots.map((b) => b.name)).problems.join('\n'), /bot Gilfoyl is not in the team/)
  } finally {
    fs.rmSync(root, { recursive: true, force: true })
  }
})

test('takes a "show this bot" ask once, and opens the Team panel through the orca CLI', async () => {
  const { env, repo, root } = makeMachine()
  try {
    assert.equal(await takeFocus([repo]), null)
    const st = path.join(repo, '.git', 'factory')
    fs.mkdirSync(st, { recursive: true })
    fs.writeFileSync(path.join(st, FOCUS_FILE), JSON.stringify({ bot: 'Dinesh', at: Date.now() }))
    assert.deepEqual(await takeFocus([path.join(root, 'nope'), repo]), { repo, bot: 'Dinesh' })
    assert.equal(await takeFocus([repo]), null)
    fs.writeFileSync(path.join(st, FOCUS_FILE), JSON.stringify({ bot: 'Dinesh', at: Date.now() - 3_600_000 }))
    assert.equal(await takeFocus([repo]), null)
    assert.equal(fs.existsSync(path.join(st, FOCUS_FILE)), false)

    assert.deepEqual(await openPanel(env, 'team'), { opened: true, detail: 'ngoclinh93qt.bot-factory' })
    assert.equal(fs.readFileSync(path.join(root, 'opened.log'), 'utf8').trim(), 'plugin open ngoclinh93qt.bot-factory --panel team --json')
    assert.equal((await openPanel(env, 'nope')).opened, false)
  } finally {
    fs.rmSync(root, { recursive: true, force: true })
  }
})
