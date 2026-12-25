// Updating a repository's factory after the plugin itself was updated: update.sh against a local origin, and the worker
// offering it once, and never doing it by itself.
import { execFileSync, spawnSync } from 'node:child_process'
import * as fs from 'node:fs'
import * as path from 'node:path'
import { assert, mockHost, mountWorker, test } from 'orca/testing'
import { git, makeMachine, SRC } from './fixture'
import { olderThan, pluginVersion } from './core'
import { activateWith } from './worker'

/** The fixture's repo with a real (local) origin and a factory from an older version on its main. */
function liveRepo() {
  const m = makeMachine()
  const bare = path.join(m.root, 'github.com', 'acme', 'app.git')
  execFileSync('git', ['init', '-q', '--bare', '-b', 'main', bare])
  git(m.repo, 'config', 'user.name', 't')
  git(m.repo, 'config', 'user.email', 't@t')
  git(m.repo, 'remote', 'set-url', 'origin', bare)
  execFileSync('bash', [path.join(SRC, 'install.sh'), m.repo], { stdio: 'pipe' })
  const f = (p: string) => path.join(m.repo, 'factory', p)
  // As an early release left it: no version line, no record; an old script and an old playbook.
  fs.writeFileSync(f('.factory-version'), 'engine abc\nline dev\n')
  fs.rmSync(f('.factory-files'))
  fs.writeFileSync(f('bin/nhip-watch.sh'), '#!/bin/sh\n# old\n')
  // A playbook as an early release shipped it (its hash is in lines-shipped.sha256), named by its commit: the repository has no version tags.
  fs.writeFileSync(f('PLAYBOOK.md'), git(SRC, 'show', '9f61619be6519b3115fc0aa280e7929a2bc2318d:lines/dev/PLAYBOOK.md') + '\n')
  fs.appendFileSync(f('stations.tsv'), '# my note\n')
  git(m.repo, 'add', '-A')
  git(m.repo, 'commit', '-q', '-m', 'factory')
  git(m.repo, 'push', '-q', 'origin', 'main')
  const onMain = (p: string) => git(bare, 'show', `main:factory/${p}`)
  const update = () => {
    const r = spawnSync('bash', [path.join(SRC, 'update.sh'), m.repo], { env: { ...process.env, ORCA: m.env.orca, HOME: m.env.home }, encoding: 'utf8' })
    return { code: r.status, out: r.stdout + r.stderr }
  }
  return { ...m, bare, onMain, update, f }
}
const src = (p: string) => fs.readFileSync(path.join(SRC, p), 'utf8').trim()
const version = pluginVersion({ home: '', orca: '', src: SRC })

test('versions compare by number, and one from before versions were recorded is older', () => {
  assert.deepEqual([olderThan('', '0.6.0'), olderThan('0.9.0', '0.10.0'), olderThan('0.6.0', '0.6.0'), olderThan('1.0.0', '0.9.9')], [true, true, false, false])
})

test('update.sh puts the new version on main, keeps edited files, replaces unedited ones, and leaves the owner’s work alone', () => {
  const m = liveRepo()
  try {
    fs.writeFileSync(path.join(m.repo, 'mine.txt'), 'not committed')
    const r = m.update()
    assert.equal(r.code, 0, r.out)
    assert.equal(m.onMain('bin/nhip-watch.sh'), src('engine/bin/nhip-watch.sh'))
    assert.equal(m.onMain('PLAYBOOK.md'), src('lines/dev/PLAYBOOK.md'))
    assert.ok(m.onMain('stations.tsv').endsWith('# my note'))
    assert.match(r.out, /Kept because you edited them[^]*factory\/stations\.tsv/)
    assert.ok(!/factory\/PLAYBOOK\.md/.test(r.out))
    assert.match(m.onMain('.factory-version'), new RegExp(`^version ${version.replaceAll('.', '\\.')}$`, 'm'))
    assert.ok(git(m.bare, 'show', '--name-only', '--format=', 'main').split('\n').every((p) => p.startsWith('factory/')))
    assert.match(r.out, /Your checkout is up to date too/)
    assert.equal(fs.readFileSync(path.join(m.repo, 'mine.txt'), 'utf8'), 'not committed')
    assert.equal(git(m.repo, 'worktree', 'list').split('\n').length, 1)
    // The scheduler exists on this machine, so its pieces are refreshed too.
    assert.ok(fs.existsSync(path.join(m.env.home, '.orca', 'factory-watch', 'app', 'nhip-watch.sh')), r.out)

    const head = git(m.bare, 'rev-parse', 'main')
    const again = m.update()
    assert.deepEqual([again.code, git(m.bare, 'rev-parse', 'main')], [0, head])
    assert.match(again.out, /already has this version/)

    // An edit to a file that was replaced is seen as an edit from now on.
    fs.appendFileSync(m.f('PLAYBOOK.md'), 'my rule\n')
    fs.writeFileSync(m.f('.factory-version'), 'engine abc\nline dev\nversion 99.0.0\n')
    git(m.repo, 'commit', '-qam', 'edit')
    git(m.repo, 'push', '-q', 'origin', 'main')
    const newer = m.update()
    assert.equal(newer.code, 1)
    assert.match(newer.out, /already runs 99\.0\.0/)
    fs.writeFileSync(m.f('.factory-version'), 'engine abc\nline dev\nversion 0.0.9\n')
    git(m.repo, 'commit', '-qam', 'older')
    git(m.repo, 'push', '-q', 'origin', 'main')
    fs.appendFileSync(m.f('RUN.md'), 'local\n')
    assert.equal(m.update().code, 0)
    assert.ok(m.onMain('PLAYBOOK.md').endsWith('my rule'))
    assert.ok(fs.readFileSync(m.f('RUN.md'), 'utf8').endsWith('local\n'))
  } finally {
    fs.rmSync(m.root, { recursive: true, force: true })
  }
})

test('a refused push leaves main as it was and puts the update on a branch', () => {
  const m = liveRepo()
  try {
    const hook = path.join(m.bare, 'hooks', 'update')
    fs.writeFileSync(hook, '#!/bin/sh\n[ "$1" != refs/heads/main ] || { echo protected; exit 1; }\n')
    fs.chmodSync(hook, 0o755)
    const head = git(m.bare, 'rev-parse', 'main')
    const r = m.update()
    assert.equal(r.code, 3, r.out)
    assert.equal(git(m.bare, 'rev-parse', 'main'), head)
    assert.ok(git(m.bare, 'show', `bot-factory/update-${version}:factory/.factory-version`).includes(`version ${version}`))
  } finally {
    fs.rmSync(m.root, { recursive: true, force: true })
  }
})

test('the worker tells once that an update is ready, and never updates a repository by itself', async () => {
  const m = liveRepo()
  const host = mockHost({ results: { 'project.list': { projects: [{ id: 'p', name: 'app', kind: 'git', hostId: 'local', path: m.repo }], truncated: false } } })
  const start = () => mountWorker({ default: (orca) => activateWith(orca, m.env, 1) }, { host })
  const shown = () => host.calls.filter((c) => c.method === 'notifications.show').map((c) => (c.params as { title: string }).title)
  const until = async (ok: () => boolean) => {
    for (let i = 0; i < 300 && !ok(); i++) await new Promise((r) => setTimeout(r, 100))
  }
  const head = git(m.bare, 'rev-parse', 'main')
  let worker = await start()
  try {
    await until(() => shown().length > 0)
    assert.deepEqual(shown(), [`app: factory ${version} is ready`])
    assert.equal(git(m.bare, 'rev-parse', 'main'), head)
    const o = (await worker.request('overview.get', { repo: m.repo })) as { update: object }
    assert.deepEqual(o.update, { version, ready: true, auto: false })
    await worker.deactivate()
    worker = await start()
    await new Promise((r) => setTimeout(r, 1500))
    assert.equal(shown().length, 1)

    assert.deepEqual(worker.refusals, [])
    // Turning it on is refused, and an older stored choice is not followed: nothing is pushed, nothing more is told.
    await assert.rejects(worker.request('update.auto', { repo: m.repo, on: true }), /turned off in this copy/)
    assert.deepEqual(await worker.request('update.auto', { repo: m.repo, on: false }), { auto: false })
    await new Promise((r) => setTimeout(r, 1500))
    assert.equal(shown().length, 1)
    assert.equal(git(m.bare, 'rev-parse', 'main'), head)
    const after = (await worker.request('overview.get', { repo: m.repo })) as { update: object }
    assert.deepEqual(after.update, { version, ready: true, auto: false })
  } finally {
    await worker.deactivate()
    fs.rmSync(m.root, { recursive: true, force: true })
  }
})
