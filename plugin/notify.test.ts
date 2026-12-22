// What counts as "needs you" on the factory's board, and that the worker tells each item once.
import * as fs from 'node:fs'
import * as path from 'node:path'
import { assert, mockHost, mountWorker, test } from 'orca/testing'
import { makeMachine } from './fixture'
import { messages, needsOf } from './notify'
import { activateWith } from './worker'

const task = (n: number, stuck: string[], extra: object = {}) => ({ ref: `issue#${n}`, title: `Task ${n}`, url: `https://github.com/acme/app/issues/${n}`, stage: 'ready', pr: 0, stuck, stuck_h: 0, ...extra })
const board = (tasks: object[], time = new Date().toISOString()) => JSON.stringify({ schema: 'bot-board/1', time, milestones: [], tasks })

test('issues without design:ok and stuck work need the owner; late or old ideas do not', () => {
  const now = Date.now()
  const needs = needsOf(board([
    task(1, ['no-lane']), task(2, ['parked', 'parked'], { pr: 20, stuck_h: 125 }), task(3, ['stage-old'], { stuck_h: 13 }),
    task(4, ['eta-slipped']), task(5, ['preready-old', 'dep-stuck']), task(6, [])
  ]), now)!
  assert.deepEqual(needs.map((n) => [n.key, n.ref, n.why]), [
    ['design|1', '#1', 'needs design:ok and a size label'],
    ['stuck|2', 'PR #20', 'parked after its check rounds, 5 days'],
    ['stuck|3', '#3', 'no progress, 13h']
  ])
})

test('a board that is missing, broken, of another schema or over a day old says nothing', () => {
  const now = Date.now()
  for (const raw of [null, '{', 'null', '{"schema":"x","tasks":[]}', board([task(1, ['no-lane'])], new Date(now - 25 * 3_600_000).toISOString()), board([task(1, ['no-lane'])], 'soon')])
    assert.equal(needsOf(raw, now), null)
})

test('many new items make one notification per group', () => {
  const m = messages('app', needsOf(board([1, 2, 3, 4, 5].map((n) => task(n, ['no-lane']))), Date.now())!)
  assert.equal(m.length, 1)
  assert.equal(m[0].title, 'app: 5 issues wait for your design:ok')
  assert.equal(m[0].body, '#1 Task 1\n#2 Task 2\n#3 Task 3\n… and 2 more')
})

test('the worker tells each item once, across restarts, and again only after it stopped waiting', async () => {
  const { env, repo, root } = makeMachine()
  const state = path.join(repo, '.git', 'factory')
  fs.mkdirSync(state, { recursive: true })
  const write = (...tasks: object[]) => fs.writeFileSync(path.join(state, 'board.json'), board(tasks))
  const host = mockHost({ results: { 'project.list': { projects: [{ id: 'p', name: 'app', kind: 'git', hostId: 'local', path: repo }], truncated: false } } })
  const start = () => mountWorker({ default: (orca) => activateWith(orca, env) }, { host })
  const shown = () => host.calls.filter((c) => c.method === 'notifications.show').map((c) => (c.params as { title: string }).title)
  const bar = () => host.calls.filter((c) => c.method === 'statusBar.update').at(-1)!.params as { visible: boolean; text: string }
  let worker = await start()
  try {
    assert.equal(await worker.command('bot-factory.needs-you'), 'Nothing needs you right now.')
    write(task(1, ['no-lane']), task(2, ['parked'], { pr: 20 }))
    assert.match(String(await worker.command('bot-factory.needs-you')), /#1 Task 1.*\n- PR #20 Task 2/)
    assert.deepEqual(shown(), ['app: #1 waits for your design:ok', 'app: PR #20 is stuck'])
    assert.deepEqual([bar().visible, bar().text], [true, '2 need you'])

    await worker.deactivate()
    worker = await start()
    await worker.command('bot-factory.needs-you')
    assert.equal(shown().length, 2)

    // An unreadable board is not "nothing waits": the item is not told again when the board is back.
    fs.writeFileSync(path.join(state, 'board.json'), '{')
    await worker.command('bot-factory.needs-you')
    write(task(1, ['no-lane']))
    await worker.command('bot-factory.needs-you')
    assert.equal(shown().length, 2)
    assert.equal(bar().text, '1 needs you')

    write(task(1, []))
    await worker.command('bot-factory.needs-you')
    assert.equal(bar().visible, false)
    write(task(1, ['no-lane']))
    await worker.command('bot-factory.needs-you')
    assert.equal(shown().length, 3)
    assert.deepEqual(worker.refusals, [])
  } finally {
    await worker.deactivate()
    fs.rmSync(root, { recursive: true, force: true })
  }
})
