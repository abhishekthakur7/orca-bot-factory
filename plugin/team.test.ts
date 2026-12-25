// The Team view's table model: parsing, the checks on a row, an edit of one station, the diff and the cron words.
import { assert, test } from 'orca/testing'
import { boardProblems, columnOf, configValues, cronWords, DEFAULT_COLUMNS, editStation, hashText, lineDiff, parseChain, parseStations, rowProblems, slug, stageOf, textDiff, writeTable } from './team'

const T = [
  '# comment\tstays',
  'build-opus\tDinesh\tBuild (Opus)\topus:opus\tmedium\t*/5 * * * *\t10\thas-work.sh opus\tbuilder-opus\t-',
  'check\tGilfoyle\tCheck (large)\tfable:claude-fable-5-2,codex:gpt-6.3-astra,opus:opus\thigh\t*/5 * * * *\t10\t-\tchecker\t-',
  'digest\tLaurie\tDigest\tscript:-\t-\t0 21 * * *\t720\t-\tshipper\tdigest.sh',
  ''
].join('\n')

test('parses stations with their stage, chain and schedule in words', () => {
  const s = parseStations(T)
  assert.deepEqual(s.map((x) => [x.key, x.line, x.stage, x.when]), [
    ['build-opus', 2, 'Build', 'every 5 min'],
    ['check', 3, 'Check', 'every 5 min'],
    ['digest', 4, 'Ship', 'daily 21:00']
  ])
  assert.deepEqual(s[1].chain.map((l) => l.label), ['fable', 'codex', 'opus'])
  assert.equal(s[2].script, true)
  assert.equal(stageOf('medic'), 'Ops')
  assert.equal(stageOf('triage'), 'Plan')
})

test('parses a station that runs on Cursor', () => {
  const s = parseStations(T.replace('opus:opus\tmedium', 'cursor:auto,opus:opus\tmedium'))
  assert.deepEqual(s[0].chain, [{ label: 'cursor', model: 'auto' }, { label: 'opus', model: 'opus' }])
})

test('says schedules in words', () => {
  assert.equal(cronWords('20 8-23 * * *'), 'hourly at :20, 8–23h')
  assert.equal(cronWords('0 18 * * 5'), 'Fri 18:00')
  assert.equal(cronWords('0 9,17 * * *'), 'daily 09:00 and 17:00')
  assert.equal(cronWords('30 8 * * 1'), 'Mon 08:30')
  assert.equal(cronWords('1 2 3 4 5'), '1 2 3 4 5')
})

test('checks the bot, the model chain and the effort of a row', () => {
  const row = (chain: string, effort = 'high', bot = 'Gilfoyle') => ['k', bot, 'n', chain, effort, '*/5 * * * *', '10', '-', 'checker', chain === 'script:-' ? 'ship.sh' : '-']
  const team = ['Gilfoyle', 'Big Head']
  assert.deepEqual(rowProblems(row('fable:claude-fable-5-2,opus:opus'), team), [])
  assert.deepEqual(rowProblems(row('script:-', '-'), team), [])
  assert.match(rowProblems(row('gpt:gpt-6'), team)[0], /model chain "gpt:gpt-6"/)
  assert.match(rowProblems(row('opus:'), team)[0], /model chain/)
  assert.match(rowProblems(row('opus:opus', 'turbo'), team)[0], /effort "turbo"/)
  assert.match(rowProblems(row('script:-', 'low'), team)[0], /script station takes effort -/)
  assert.match(rowProblems(row('opus:opus', 'high', 'Gilfoyl'), team)[0], /bot Gilfoyl is not in the team/)
  assert.deepEqual(rowProblems(row('opus:opus', 'high', 'big head'), team), [])
  assert.equal(parseChain('opus:opus, sonnet:sonnet'), null)
  assert.deepEqual(rowProblems(row('opus:opus,omp:anthropic/claude-opus-5-5'), team), [])
  // Cursor takes its own model ids, and only plain ones: the value ends in a shell script's --model argument.
  assert.deepEqual(parseChain('cursor:auto'), [{ label: 'cursor', model: 'auto' }])
  for (const m of ['auto', 'default', 'grok-4.7', 'composer-2.5', 'claude-opus-5-6', 'gpt-6.2-sol']) assert.deepEqual(rowProblems(row(`cursor:${m},opus:opus`), team), [], m)
  for (const m of ['$(id)', 'a;b', 'a`b`', '"x"', '--force', 'a:b', 'a/b', 'a|b']) assert.match(rowProblems(row(`opus:opus,cursor:${m}`), team).join('\n'), /^Cursor model ".*" must be auto or a model id/, m)
  for (const m of ['', 'a b', 'a\tb', 'a\nb']) assert.match(rowProblems(row(`cursor:${m}`), team)[0], /model chain/, JSON.stringify(m))
  // The cells tick.sh turns into file names, commands and arithmetic take plain names and numbers only.
  const cells = (over: Record<number, string>, chain = 'opus:opus', effort = 'high') => row(chain, effort).map((v, i) => over[i] ?? v)
  assert.match(rowProblems(cells({ 0: '../x' }), team)[0], /key "\.\.\/x" must be a plain name/)
  assert.match(rowProblems(cells({ 6: '10*60' }), team)[0], /grace "10\*60" must be a number/)
  assert.match(rowProblems(cells({ 7: '../../../bin/sh -c id' }), team)[0], /precheck .* without a path/)
  assert.deepEqual(rowProblems(cells({ 7: 'solo.sh check next-pr.sh check small' }), team), [])
  assert.match(rowProblems(cells({ 8: 'a;b' }), team)[0], /section "a;b"/)
  assert.match(rowProblems(cells({ 9: '../x.sh' }, 'script:-', '-'), team)[0], /task .* without a path/)
  assert.match(rowProblems(cells({ 9: '-' }, 'script:-', '-'), team)[0], /task "-" of a script station/)
  assert.deepEqual(parseChain('omp:anthropic/claude-opus-5-5'), [{ label: 'omp', model: 'anthropic/claude-opus-5-5' }])
})

test('edits one station and keeps every other byte', () => {
  const after = editStation(T, 'check', { cron: ' 0  9 * * * ', chain: 'opus:opus , sonnet:sonnet', effort: 'medium' })
  const d = lineDiff(T, after)
  assert.deepEqual(d.map((x) => [x.kind, x.line]), [['-', 3], ['+', 3]])
  assert.equal(d[1].text, 'check\tGilfoyle\tCheck (large)\topus:opus,sonnet:sonnet\tmedium\t0 9 * * *\t10\t-\tchecker\t-')
  assert.equal(after.split('\n').filter((l, i) => i !== 2).join('\n'), T.split('\n').filter((l, i) => i !== 2).join('\n'))
  assert.throws(() => editStation(T, 'nope', { cron: '* * * * *' }), /no station nope/)
  assert.throws(() => editStation(T, 'check', { precheck: 'a\tb' }), /tabs/)
  assert.throws(() => editStation(T, 'check', { cron: '  ' }), /empty/)
  assert.notEqual(hashText(T), hashText(after))
})

test('reads the safety limits of config.sh', () => {
  const c = 'FACTORY_MAX_ROUNDS=2          # safety\nFACTORY_PROTECTED_PATHS="factory/ .github/"\nFACTORY_TZ="${FACTORY_TZ:-Asia/Ho_Chi_Minh}"\n'
  assert.deepEqual(configValues(c, ['FACTORY_MAX_ROUNDS', 'FACTORY_PROTECTED_PATHS', 'FACTORY_TZ', 'FACTORY_NONE']), [
    { key: 'FACTORY_MAX_ROUNDS', value: '2' },
    { key: 'FACTORY_PROTECTED_PATHS', value: 'factory/ .github/' },
    { key: 'FACTORY_TZ', value: 'Asia/Ho_Chi_Minh' }
  ])
})

test('writes the editor rows into the table: kept rows keep their bytes, removed rows go, new rows follow the last station', () => {
  const rows = parseStations(T).map((s) => ({ orig: s.key, key: s.key, bot: s.bot, name: s.name, chain: s.chainText, effort: s.effort, cron: s.cron, grace: s.grace, precheck: s.precheck, section: s.section, task: s.task }))
  assert.equal(writeTable(T, rows), T)
  const next = rows.filter((r) => r.key !== 'check').map((r) => (r.key === 'digest' ? { ...r, key: 'digest-night', cron: '0 23 * * *' } : r))
  next.push({ key: 'post', bot: 'Jared', name: 'Post', chain: 'sonnet:sonnet , haiku:haiku', effort: 'low', cron: '0 9 * * 1', grace: '', precheck: '-', section: 'jared', task: '-' } as (typeof rows)[number])
  const after = writeTable(T, next)
  assert.deepEqual(after.split('\n'), [
    '# comment\tstays',
    T.split('\n')[1],
    'digest-night\tLaurie\tDigest\tscript:-\t-\t0 23 * * *\t720\t-\tshipper\tdigest.sh',
    'post\tJared\tPost\tsonnet:sonnet,haiku:haiku\tlow\t0 9 * * 1\t-\t-\tjared\t-',
    ''
  ])
  assert.throws(() => writeTable(T, [{ ...next[0], task: 'a\tb' }]), /tabs/)
  const d = textDiff(T, after)
  assert.deepEqual(d.map((x) => x.kind + x.line), ['-3', '-4', '+3', '+4'])
})

test('places stations in columns and checks a board', () => {
  const board = { bots: [{ name: 'A', folder: 'a', role: '', purpose: '' }], columns: DEFAULT_COLUMNS, place: { x: 'ops' } }
  assert.equal(columnOf(board, 'x', 'builder-opus'), 'ops')
  assert.equal(columnOf(board, 'y', 'builder-opus'), 'build')
  assert.equal(columnOf({ columns: [{ id: 'only', name: 'Only', note: '', color: 'blu' }], place: {} }, 'y', 'builder-opus'), 'only')
  assert.deepEqual(boardProblems(board), [])
  const bad = boardProblems({ bots: [{ name: 'A', folder: 'a', role: '', purpose: '' }, { name: 'a', folder: 'a', role: '', purpose: '' }], columns: [{ id: 'X', name: '', note: '', color: 'gold' }], place: { k: 'nope' } })
  assert.equal(bad.length, 5, bad.join('\n'))
  assert.equal(slug('Big Head'), 'big-head')
})
