// The panel's steps on the made-up machine of fixture.ts.
import * as fs from 'node:fs'
import * as path from 'node:path'
import { assert, test } from 'orca/testing'
import {
  applyLive, applySouls, botPrompt, botStates, changeStation, checks, FOCUS_FILE, live, liveTable, openPanel, readFactoryFile, repoInfo, run, saveTeam, setBotModel, setPaused, startJob,
  stateDir, stationProblems, takeFocus, teamView, writeFactoryFile, type Env, type Job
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

test('reports the Cursor CLI as an optional part of this machine', async () => {
  const { env, root } = makeMachine()
  try {
    // Stand-in commands: `have` answers for Cursor's names (`<command> <argument>`), a name it lacks is not there, and
    // every other program is.
    type Answer = { code: number; out: string }
    const local = (name: string) => path.join(env.home, '.local', 'bin', name)
    const cursor = async (have: Record<string, Answer>) => {
      const asked: string[] = []
      const list = await checks(env, async (cmd, args, _cwd, _ms, signal) => {
        if (!['agent', 'cursor-agent'].includes(path.basename(cmd))) return { code: 0, out: `${cmd} 1.0` }
        assert.equal(signal, 'SIGKILL')
        asked.push(`${cmd} ${args[0]}`)
        return have[`${cmd} ${args[0]}`] ?? { code: 127, out: '' }
      })
      assert.ok(list.filter((c) => c.id !== 'cursor').every((c) => c.ok))
      const row = list.find((c) => c.id === 'cursor')!
      assert.equal(row.optional, true)
      assert.ok(!JSON.stringify(row).includes('@'), JSON.stringify(row))
      return { row, asked }
    }
    const version = { code: 0, out: '2026.12.23-045d656' }
    const signedIn = { code: 0, out: '✓ Logged in as someone@example.com' }
    const grok = { code: 0, out: 'grok 1.0.116 (abc) [stable]' }

    // Both names there and signed in: cursor-agent, the one Orca starts, is the one asked.
    let r = await cursor({ 'cursor-agent --version': version, 'cursor-agent status': signedIn, 'agent --version': version })
    assert.deepEqual([r.row.ok, r.row.detail], [true, '2026.12.23-045d656, signed in'])
    assert.deepEqual(r.asked, ['cursor-agent --version', 'cursor-agent status'])
    // Not on the PATH: the copy in ~/.local/bin is used, for both questions.
    r = await cursor({ [`${local('cursor-agent')} --version`]: version, [`${local('cursor-agent')} status`]: signedIn })
    assert.equal(r.row.ok, true)
    assert.deepEqual(r.asked, ['cursor-agent --version', `${local('cursor-agent')} --version`, `${local('cursor-agent')} status`])
    // Signed out, a failure that names the account, and a status that hangs: never "signed in", and nothing it printed.
    for (const status of [{ code: 0, out: 'Not logged in' }, { code: 1, out: 'Logged in as someone@example.com, but expired' }, { code: 124, out: '' }]) {
      r = await cursor({ 'cursor-agent --version': version, 'cursor-agent status': status })
      assert.deepEqual([r.row.ok, r.row.detail, r.row.fix], [false, '2026.12.23-045d656, not signed in or unknown', 'Run agent login, then agent status'])
    }
    // There, but its version call hangs or prints something else (which is not shown).
    for (const v of [{ code: 124, out: '' }, { code: 0, out: 'hello someone@example.com' }])
      assert.equal((await cursor({ 'cursor-agent --version': v })).row.detail, 'found, but cursor-agent --version did not work')

    // Only Cursor's agent, also when another tool's agent comes first on the PATH.
    for (const have of [{ 'agent --version': version }, { 'agent --version': grok, [`${local('agent')} --version`]: version }]) {
      r = await cursor(have)
      assert.equal(r.row.ok, false)
      assert.match(r.row.detail, /installed as agent only\. Orca starts it as cursor-agent/)
      assert.match(r.row.fix!, /installer again, or link the name cursor-agent/)
    }
    // Another tool's agent, or nothing at all: not installed, and the other tool is not named.
    for (const have of [{ 'agent --version': grok, [`${local('agent')} --version`]: grok }, {}])
      assert.deepEqual((await cursor(have)).row, { id: 'cursor', label: 'Cursor CLI', ok: false, detail: 'not installed (cursor: links are skipped until it is)', fix: 'Install the Cursor CLI, then run agent login', optional: true })
    assert.equal((await run(path.join(root, 'cursor-agent'), ['--version'])).code, 127)

    // A program that hangs and ignores SIGTERM, or never stops printing, is stopped.
    const fake = (name: string, body: string) => {
      fs.writeFileSync(path.join(root, name), `#!/bin/sh\n${body}\n`, { mode: 0o755 })
      return run(path.join(root, name), ['--version'], undefined, 1_000, 'SIGKILL')
    }
    const t = Date.now()
    assert.equal((await fake('hangs', "trap '' TERM\nwhile :; do sleep 0.1; done")).code, 124)
    assert.equal((await fake('chatty', "trap '' TERM PIPE\nwhile :; do echo xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx; done")).code, 124)
    assert.ok(Date.now() - t < 8_000)
  } finally {
    fs.rmSync(root, { recursive: true, force: true })
  }
})

test('the Cursor settings template denies everything the Claude Code one denies', () => {
  const deny = (file: string) => JSON.parse(fs.readFileSync(path.join(SRC, 'bots', file), 'utf8')).permissions.deny as string[]
  const cursor = deny('cursor-cli.json')
  // Cursor's own form of each Claude Code rule: ~ was not tested with Cursor, so the home folder is written out
  // (a placeholder the owner replaces); a command's arguments follow a colon (Cursor ignores the form with a space).
  const same = (rule: string): string | null => {
    const file = /^(Read|Edit)\(~\/(.+)\)$/.exec(rule)
    if (file) return `${file[1] === 'Read' ? 'Read' : 'Write'}(/Users/<you>/${file[2]})`
    const cmd = /^Bash\((\S+)(?: ([^*]+))? \*\)$/.exec(rule)
    if (cmd) return cmd[2] ? `Shell(${cmd[1]}:${cmd[2]}*)` : `Shell(${cmd[1]})`
    // A rule with a star inside its arguments (`git push *--force*`, `gh pr -R * merge *`) is the same glob in both.
    const glob = /^Bash\((\S+) ([^()]*\*[^()]*)\)$/.exec(rule)
    return glob ? `Shell(${glob[1]}:${glob[2]})` : null
  }
  const wanted = deny('claude-settings.json').map(same).filter((r): r is string => r !== null)
  assert.ok(wanted.length >= 30)
  assert.deepEqual(wanted.filter((r) => !cursor.includes(r)), [])
  // Its own additions: Cursor's sign-in and settings files, the bot's own rules file, and every MCP tool.
  for (const r of ['Read(/Users/<you>/.cursor/auth.json)', 'Write(/Users/<you>/.cursor/cli-config.json)', 'Write(/Users/<you>/.cursor/hooks.json)', 'Write(**/.cursor/**)', 'Mcp(*:*)'])
    assert.ok(cursor.includes(r), r)
  // Cursor ignores a relative path. A hook such as RTK's turns `gh …` into `rtk gh …` before the check, so each gh and
  // git rule has a twin.
  assert.deepEqual(cursor.filter((r) => /^(Read|Write)\((?!\/|\*\*\/)/.test(r)), [])
  const twins = cursor.flatMap((r) => (/^Shell\((gh|git):/.test(r) ? [r.replace(/^Shell\((gh|git):/, 'Shell(rtk:$1 ')] : []))
  assert.ok(twins.length >= 10)
  assert.deepEqual(twins.filter((r) => !cursor.includes(r)), [])
  // Only the rule forms Cursor has, and no rule that would let something through.
  assert.ok(cursor.every((r) => /^(Shell|Read|Write|Mcp)\([^()]+\)$/.test(r)))
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(SRC, 'bots', 'cursor-cli.json'), 'utf8')).permissions.allow, [])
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
    assert.deepEqual(s.filter((b) => b.coordinator).map((b) => b.name), ['Monica'])
    assert.match(by.Dinesh.job, /^Turns a ready issue into/)
    // A renamed coordinator (or a team.json from before the mark) is still the coordinator: its folder says so.
    assert.equal(botStates(env, repo, [{ name: 'Mona', folder: 'monicai', role: '', purpose: 'Plans.' }])[0].coordinator, true)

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
    const p = await changeStation(env, repo, 'check', { chain: 'opus:opus,sonnet:sonnet' }, v.hash, false)
    assert.deepEqual([p.ok, p.diff.length], [true, 2])
    assert.equal(readFactoryFile(repo, 'stations.tsv'), before)
    const bad = await changeStation(env, repo, 'check', { chain: 'gpt:gpt-6' }, v.hash, true)
    assert.equal(bad.ok, false)
    assert.match(bad.problems[0], /model chain/)
    assert.ok(v.labels.includes('cursor'))
    assert.equal((await changeStation(env, repo, 'check', { chain: 'cursor:auto,opus:opus' }, v.hash, false)).ok, true)
    assert.match((await changeStation(env, repo, 'check', { chain: 'cursor:$(id)' }, v.hash, true)).problems[0], /Cursor model "\$\(id\)"/)
    assert.match((await changeStation(env, repo, 'check', { chain: 'cursor:auto,opus:opus,cursor:auto' }, v.hash, true)).problems[0], /names cursor:auto twice/)
    assert.equal((await changeStation(env, repo, 'check', {}, v.hash, true)).problems[0], 'nothing changed')
    assert.equal((await changeStation(env, repo, 'check', { cron: '0 9 * * *' }, 'stale:1', true)).conflict, true)
    const ok = await changeStation(env, repo, 'check', { cron: '0 9 * * *', effort: 'medium' }, v.hash, true)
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

test('edits the whole board: bots, columns and stations, saved together and handed to the scheduler at once', async () => {
  const { env, repo, root } = makeMachine()
  try {
    await until(env, 'install', repo, 'dev')
    // factory/ on origin/main, as after Go live.
    git(repo, 'add', 'factory')
    git(repo, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-q', '-m', 'factory')
    git(repo, 'update-ref', 'refs/remotes/origin/main', 'HEAD')
    const v = await teamView(env, repo)
    assert.equal(v.boardSaved, false)
    assert.deepEqual(v.columns.map((c) => c.name), ['Plan', 'Build', 'Check', 'Ship', 'Ops'])
    assert.equal(v.live.active, true)
    assert.equal(v.boardHash, '')
    const all = v.bots.flatMap((b) => b.rows).concat(v.orphans).sort((a, b) => a.line - b.line)
    const rows = all.map((s) => ({ orig: s.key, key: s.key, bot: s.bot, name: s.name, chain: s.chainText, effort: s.effort, cron: s.cron, grace: s.grace, precheck: s.precheck, section: s.section, task: s.task }))
    const board = { bots: v.board.bots.map((b) => ({ ...b })), columns: v.board.columns.map((c) => ({ ...c })), place: {} as Record<string, string> }
    const before = readFactoryFile(repo, 'stations.tsv')!

    // Nothing changed: refused.
    assert.deepEqual((await saveTeam(env, repo, { rows, board, hash: v.hash, boardHash: v.boardHash }, true)).problems, ['nothing changed'])

    // Rename a column, add one, add a bot with a station in it, rename Gilfoyle (his stations follow), drop the digest.
    board.columns[3].name = 'Release'
    board.columns.push({ id: 'growth', name: 'Growth', note: 'marketing', color: 'pnk' })
    board.bots.push({ name: 'Erin', folder: 'erin', role: 'Growth', purpose: 'Writes launch posts.' })
    board.bots.find((b) => b.name === 'Gilfoyle')!.name = 'Gil'
    const next = rows.filter((r) => r.key !== 'digest').map((r) => (r.bot === 'Gilfoyle' ? { ...r, bot: 'Gil' } : r))
    next.push({ key: 'launch-post', bot: 'Erin', name: 'Launch post', chain: 'sonnet:sonnet', effort: 'low', cron: '0 10 * * 1', grace: '720', precheck: '-', section: 'jared', task: 'a launch post' } as typeof rows[number])
    board.place['launch-post'] = 'growth'
    board.place['check'] = 'check' // its default: not written

    // A bad row is refused with nothing written.
    const bad = await saveTeam(env, repo, { rows: [...next, { key: 'Bad Key', bot: 'Nobody', name: 'x', chain: 'gpt:x', effort: 'high', cron: '* *', grace: '10', precheck: '-', section: 'x', task: '-' }], board, hash: v.hash, boardHash: v.boardHash }, true)
    assert.equal(bad.ok, false)
    const probs = bad.problems.join('\n')
    assert.match(probs, /station key "Bad Key"/)
    assert.match(probs, /bot Nobody is not in the team/)
    assert.match(probs, /model chain "gpt:x"/)
    assert.match(probs, /5 cron fields/)
    assert.equal(readFactoryFile(repo, 'stations.tsv'), before)

    const pre = await saveTeam(env, repo, { rows: next, board, hash: v.hash, boardHash: v.boardHash }, false)
    assert.equal(pre.ok, true, pre.problems.join('\n'))
    assert.ok(pre.diff.some((d) => d.kind === '-' && d.text.startsWith('digest\t')))
    assert.ok(pre.diff.some((d) => d.kind === '+' && d.text.startsWith('launch-post\tErin\t')))
    assert.ok(pre.boardDiff.length > 0)
    assert.equal(readFactoryFile(repo, 'stations.tsv'), before)

    const saved = await saveTeam(env, repo, { rows: next, board, hash: v.hash, boardHash: v.boardHash }, true)
    assert.equal(saved.ok, true, saved.problems.join('\n'))
    const after = readFactoryFile(repo, 'stations.tsv')!
    assert.ok(!after.includes('\ndigest\t'))
    assert.ok(after.includes('\ncheck\tGil\tCheck (large)\t'))
    assert.ok(after.startsWith(before.split('\n')[0] + '\n'), 'comments stay')
    const tj = JSON.parse(fs.readFileSync(path.join(repo, 'factory', 'team.json'), 'utf8'))
    assert.deepEqual(tj.place, { 'launch-post': 'growth' })
    assert.deepEqual(Object.keys(tj.bots[0]), ['name', 'folder', 'role', 'purpose'])
    assert.equal(tj.columns[3].name, 'Release')
    assert.ok(tj.bots.some((b: { name: string }) => b.name === 'Erin'))

    // The scheduler gets it at once: a copy beside the git state, over main's table.
    const live = path.join((await stateDir(repo))!, 'live')
    assert.equal(fs.readFileSync(path.join(live, 'stations.tsv'), 'utf8'), after)
    assert.equal(fs.readFileSync(path.join(live, 'stations.base'), 'utf8').trim(), git(repo, 'rev-parse', 'origin/main:factory/stations.tsv'))
    assert.equal(saved.live?.active, true)

    const v2 = await teamView(env, repo)
    assert.equal(v2.boardSaved, true)
    assert.equal(v2.bots.find((b) => b.name === 'Erin')!.rows[0].column, 'growth')
    assert.equal(v2.bots.find((b) => b.name === 'Gil')!.rows.length >= 2, true)
    assert.deepEqual(v2.orphans, [])
    // A stale read is refused.
    assert.equal((await saveTeam(env, repo, { rows: next, board, hash: v.hash, boardHash: v.boardHash }, true)).conflict, true)

    // Once main has the same table, the copy goes.
    git(repo, 'add', 'factory')
    git(repo, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-q', '-m', 'team')
    git(repo, 'update-ref', 'refs/remotes/origin/main', 'HEAD')
    assert.equal((await applyLive(repo)).active, true)
    assert.equal(fs.existsSync(live), false)
    assert.match((await liveTable(repo)).note, /same as origin\/main/)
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

test('sets the model a bot chats on through the orca CLI, by id', async () => {
  const { env, root } = makeMachine()
  const calls = () => fs.readFileSync(path.join(root, 'botset.log'), 'utf8').trim().split('\n')
  try {
    assert.equal(botStates(env).find((b) => b.name === 'Dinesh')!.agent, 'claude')
    assert.equal(botStates(env).find((b) => b.name === 'Monica')!.agent, null)
    const r = await setBotModel(env, 'DINESH', ' opus ', '')
    assert.deepEqual([r.id, r.model, r.effort], ['dinesh', 'opus', 'high'])
    await setBotModel(env, 'Dinesh', '', 'high')
    assert.deepEqual(calls(), ['bot set --bot dinesh --model opus --json', 'bot set --bot dinesh --effort high --json'])
    await assert.rejects(setBotModel(env, 'Dinesh', 'refuse-me', ''), /Invalid launch choice/)
    // Refused before Orca is asked.
    await assert.rejects(setBotModel(env, 'Dinesh', '', ''), /choose a model or an effort/)
    await assert.rejects(setBotModel(env, 'Dinesh', '--bot', ''), /starts with a letter/)
    await assert.rejects(setBotModel(env, 'Dinesh', 'opus', 'huge'), /not one of/)
    await assert.rejects(setBotModel(env, 'Monica', 'opus', ''), /no bot named Monica/)
    assert.equal(calls().length, 3)
  } finally {
    fs.rmSync(root, { recursive: true, force: true })
  }
})
