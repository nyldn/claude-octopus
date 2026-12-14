// Offline `claude plugin test` cases for hooks/band/register.tsx. The unit test
// tests/unit/test-claude-band.test.mjs stages this file into a disposable plugin.
import { expect, test } from 'claude-code/testing'

const STATE = {
  schema_version: 1,
  generated_at: '2026-12-13T00:00:00.000Z',
  state_dir: '/state',
  workflow: { active: true, phase: 'develop', status: 'running', session_id: 's1', updated_at: null },
  spend: {
    total_cost_usd: 3.5,
    budget_usd: 10,
    budget_status: 'ok',
    ledger_coverage: 'complete',
    total_calls: 4,
    total_tokens: 1000,
    by_provider: { codex: { cost_usd: 3.5, calls: 4, tokens: 1000 } },
    source: 'usage-session.json.log',
  },
  providers: [
    { id: 'codex', status: 'available', source: 'cache', updated_at: null },
    { id: 'gemini', status: 'unavailable', source: 'cache', updated_at: null },
  ],
  actions: [
    { id: 'review', label: 'Review', command: '/octo:review' },
    { id: 'council', label: 'Council', command: '/octo:council' },
    { id: 'budget', label: 'Budget', command: '/octo:usage --view costs' },
    { id: 'details', label: 'Details', command: '/octo:usage' },
  ],
}

const BAND = {
  plugin: 'octo',
  component: 'AbovePrompt',
  props: {
    hasSurvey: false,
    isCollapsed: false,
    isWorking: false,
    maxRows: 10,
    bodyColumns: 100,
    scroll: { offset: 0, bodyRows: 10 },
    view: {},
  },
} as const

const ENV = {
  CLAUDE_PLUGIN_ROOT: '/plugin',
  CLAUDE_PLUGIN_DATA: '/data',
  CLAUDE_CODE_SESSION_ID: 's1',
  CLAUDE_PROJECT_DIR: '/project',
}

function ran(stdout: string, exitCode = 0) {
  return { value: { exitCode, stdout, stderr: '', isStdoutTruncated: false, isStderrTruncated: false } }
}

for (const surface of ['terminal', 'desktop'] as const) {
  test(`${surface}: active workflow, spend, provider health and actions`, async ($, on) => {
    const argv: string[][] = []
    const filled: string[] = []
    on('session.start', (_, e) => ({ cwd: e.cwd }))
    on('process.hookEnv', () => ({ value: ENV }))
    on('process.run', (_, e) => {
      argv.push([...e.argv])
      return ran(JSON.stringify(STATE))
    })
    on('prompt.fill', (_, e) => {
      filled.push(e.text)
      return { isFilled: true, text: e.text, cursor: e.text.length }
    })

    await $.session.start({ cwd: '/project', surface, isInteractive: true })
    expect(argv).toEqual([['/plugin/bin/octopus', 'band-state', '--json']])

    const ui = await $.ui.mount({ ...BAND, surface })
    expect((await ui.find({ type: 'Text', text: /develop \(running\)/ }))?.text).toBe('develop (running)')
    expect((await ui.find({ type: 'Text', text: /\$3\.50 \/ \$10\.00/ }))?.text).toBe('$3.50 / $10.00 ████░░░░░░')
    expect((await ui.find({ type: 'Text', text: /codex/ }))?.text).toBe('● codex')
    expect((await ui.find({ type: 'Text', text: /gemini/ }))?.text).toBe('● gemini')
    for (const key of ['review', 'council', 'budget', 'details']) {
      await ui.press({ key })
    }
    expect(filled).toEqual(['/octo:review', '/octo:council', '/octo:usage --view costs', '/octo:usage'])
    await ui.unmount()
  })
}

test('providers option filters the health row', { options: { providers: 'codex' } }, async ($, on) => {
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('process.hookEnv', () => ({ value: ENV }))
  on('process.run', () => ran(JSON.stringify(STATE)))

  await $.session.start({ cwd: '/project', surface: 'terminal', isInteractive: true })
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /codex/ }))?.text).toBe('● codex')
  expect(await ui.find({ type: 'Text', text: /gemini/ })).toBeUndefined()
  await ui.unmount()
})

for (const [name, answer] of [
  ['a failing command', () => ran('', 1)],
  ['malformed JSON', () => ran('{not json')],
  ['a wrong schema version', () => ran(JSON.stringify({ ...STATE, schema_version: 2 }))],
  ['a command that cannot start', () => { throw new Error('spawn failed') }],
  ['negative spend', () => ran(JSON.stringify({ ...STATE, spend: { ...STATE.spend, total_cost_usd: -1, budget_usd: 1 } }))],
  ['negative budget', () => ran(JSON.stringify({ ...STATE, spend: { ...STATE.spend, total_cost_usd: 1, budget_usd: -5 } }))],
  ['infinite spend', () => ran(JSON.stringify(STATE).replace('"total_cost_usd":3.5', '"total_cost_usd":1e999'))],
  ['missing ledger_coverage', () => {
    const { ledger_coverage: _drop, ...spend } = STATE.spend
    return ran(JSON.stringify({ ...STATE, spend }))
  }],
  ['invalid ledger_coverage', () => ran(JSON.stringify({ ...STATE, spend: { ...STATE.spend, ledger_coverage: 'partial' } }))],
] as const) {
  test(`empty band on ${name}`, async ($, on) => {
    on('session.start', (_, e) => ({ cwd: e.cwd }))
    on('process.hookEnv', () => ({ value: ENV }))
    on('process.run', answer)

    await $.session.start({ cwd: '/project', surface: 'terminal', isInteractive: true })
    const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
    expect(await ui.find({ type: 'Button' })).toBeUndefined()
    expect(await ui.find({ type: 'Text', text: /octo/ })).toBeUndefined()
    await ui.unmount()
  })
}

test('relative CLAUDE_PLUGIN_ROOT skips execution and renders empty band', async ($, on) => {
  let runs = 0
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('process.hookEnv', () => ({ value: { ...ENV, CLAUDE_PLUGIN_ROOT: '.' } }))
  on('process.run', () => {
    runs += 1
    return ran(JSON.stringify(STATE))
  })

  await $.session.start({ cwd: '/project', surface: 'terminal', isInteractive: true })
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect(runs).toBe(0)
  expect(await ui.find({ type: 'Button' })).toBeUndefined()
  await ui.unmount()
})

test('unavailable ledger without fallback marks spend unavailable instead of $0.00', async ($, on) => {
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('process.hookEnv', () => ({ value: ENV }))
  on('process.run', () => ran(JSON.stringify({
    ...STATE,
    spend: { ...STATE.spend, total_cost_usd: 0, budget_usd: 10, budget_status: 'ok', ledger_coverage: 'unavailable', source: null },
  })))

  await $.session.start({ cwd: '/project', surface: 'terminal', isInteractive: true })
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /\[ledger unavailable\]/ }))?.text)
    .toBe('spend unavailable / $10.00 [ledger unavailable]')
  expect(await ui.find({ type: 'Text', text: /\$0\.00/ })).toBeUndefined()
  await ui.unmount()
})

test('unavailable ledger without budget or fallback marks spend unavailable', async ($, on) => {
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('process.hookEnv', () => ({ value: ENV }))
  on('process.run', () => ran(JSON.stringify({
    ...STATE,
    spend: { ...STATE.spend, total_cost_usd: 0, budget_usd: null, budget_status: 'none', ledger_coverage: 'unavailable', source: null },
  })))

  await $.session.start({ cwd: '/project', surface: 'terminal', isInteractive: true })
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /\[ledger unavailable\]/ }))?.text)
    .toBe('spend unavailable [ledger unavailable]')
  expect(await ui.find({ type: 'Text', text: /\$0\.00/ })).toBeUndefined()
  await ui.unmount()
})

test('unavailable ledger with fallback spend still flags incomplete coverage', async ($, on) => {
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('process.hookEnv', () => ({ value: ENV }))
  on('process.run', () => ran(JSON.stringify({
    ...STATE,
    spend: { ...STATE.spend, total_cost_usd: 4.2, budget_usd: 10, budget_status: 'ok', ledger_coverage: 'unavailable', source: 'metrics-session.json' },
  })))

  await $.session.start({ cwd: '/project', surface: 'terminal', isInteractive: true })
  const ui = await $.ui.mount({ ...BAND, surface: 'terminal' })
  expect((await ui.find({ type: 'Text', text: /\[ledger unavailable\]/ }))?.text)
    .toBe('$4.20 / $10.00 [ledger unavailable]')
  await ui.unmount()
})

test('band_enabled false hides the band and runs nothing', { options: { band_enabled: false } }, async ($, on) => {
  let runs = 0
  on('session.start', (_, e) => ({ cwd: e.cwd }))
  on('process.hookEnv', () => ({ value: ENV }))
  on('process.run', () => {
    runs += 1
    return ran(JSON.stringify(STATE))
  })

  await $.session.start({ cwd: '/project', surface: 'desktop', isInteractive: true })
  const ui = await $.ui.mount({ ...BAND, surface: 'desktop' })
  expect(runs).toBe(0)
  expect(await ui.find({ type: 'Button' })).toBeUndefined()
  await ui.unmount()
})
