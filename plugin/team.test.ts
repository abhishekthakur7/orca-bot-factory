// The Team view's table model: parsing, the checks on a row, an edit of one station, the diff and the cron words.
import { assert, test } from 'orca/testing'
import { configValues, cronWords, editStation, hashText, lineDiff, parseChain, parseStations, rowProblems, stageOf } from './team'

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

test('says schedules in words', () => {
  assert.equal(cronWords('20 8-23 * * *'), 'hourly at :20, 8–23h')
  assert.equal(cronWords('0 18 * * 5'), 'Fri 18:00')
  assert.equal(cronWords('0 9,17 * * *'), 'daily 09:00 and 17:00')
  assert.equal(cronWords('30 8 * * 1'), 'Mon 08:30')
  assert.equal(cronWords('1 2 3 4 5'), '1 2 3 4 5')
})

test('checks the bot, the model chain and the effort of a row', () => {
  const row = (chain: string, effort = 'high', bot = 'Gilfoyle') => ['k', bot, 'n', chain, effort, '*/5 * * * *', '10', '-', 'checker', '-']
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
