// Thin, read-only Octopus band above the Claude Code prompt.
// Data comes only from the cache-only `octopus band-state --json`; nothing here
// probes providers. Every helper that takes `$` is a top-level declaration
// because `claude plugin validate` rejects closures over `$` inside register.
import { atom, read, update } from 'claude-code'
import type { EngineInterface, PluginOptions, Register } from 'claude-code'

import type { BandState } from './types'

const band = atom({ plugin: 'octo', key: 'band' } as const, null)

const RUN_TIMEOUT_MS = 5000
const REFRESH_DEBOUNCE_MS = 250
const BAR_CELLS = 10
const LEDGER_COVERAGES = new Set(['complete', 'absent', 'unavailable'])
const STATUS_COLOR: Record<string, string> = {
  available: 'success',
  degraded: 'warning',
  quota_exhausted: 'warning',
  unavailable: 'error',
}

// userConfig `boolean` may arrive as a boolean or its string form.
function bandEnabled(options: PluginOptions): boolean {
  const value = options.band_enabled
  if (value === false) return false
  if (typeof value === 'string') {
    const normalized = value.trim().toLowerCase()
    if (normalized === 'false' || normalized === '0') return false
  }
  return true
}

// userConfig `multiple: true` arrives as an array or a comma/space separated string.
function providerFilter(options: PluginOptions): string[] {
  const value = options.providers
  const items = Array.isArray(value) ? value : typeof value === 'string' ? value.split(/[\s,]+/) : []
  return items.map(item => String(item).trim()).filter(Boolean)
}

function isObject(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function isNonNegativeFinite(value: unknown): value is number {
  return typeof value === 'number' && Number.isFinite(value) && value >= 0
}

function isAbsolutePath(value: string): boolean {
  return value.startsWith('/') || /^[A-Za-z]:[\\/]/.test(value) || value.startsWith('\\\\')
}

// Accepts only the band-state v1 shape the renderer reads; anything else is no band.
function parseBandState(stdout: string): BandState | null {
  let data: unknown
  try {
    data = JSON.parse(stdout)
  } catch {
    return null
  }
  if (!isObject(data) || data.schema_version !== 1) return null
  const { workflow, spend, providers, actions } = data
  if (!isObject(workflow) || typeof workflow.active !== 'boolean') return null
  if (!isObject(spend) || !isNonNegativeFinite(spend.total_cost_usd)) return null
  if (spend.budget_usd !== null && !isNonNegativeFinite(spend.budget_usd)) return null
  if (typeof spend.ledger_coverage !== 'string' || !LEDGER_COVERAGES.has(spend.ledger_coverage)) return null
  if (spend.source !== null && typeof spend.source !== 'string') return null
  if (!Array.isArray(providers) || !providers.every(p => isObject(p) && typeof p.id === 'string' && typeof p.status === 'string')) return null
  if (!Array.isArray(actions) || !actions.every(a => isObject(a) && typeof a.label === 'string' && typeof a.command === 'string' && a.command.startsWith('/'))) return null
  return data as BandState
}

function bandStateCommand(root: string, platform?: string): string[] {
  const activePlatform = platform ?? (typeof process !== 'undefined' ? process.platform : '')
  if (activePlatform === 'win32') {
    const trimmed = root.replace(/[\\/]+$/, '')
    const winSep = trimmed.includes('\\') || /^[A-Za-z]:/.test(trimmed) ? '\\' : '/'
    return ['node', `${trimmed}${winSep}scripts${winSep}band-state.mjs`, '--json']
  }
  const sep = root.endsWith('/') || root.endsWith('\\') ? '' : '/'
  return [`${root}${sep}bin/octopus`, 'band-state', '--json']
}

async function loadBandState($: EngineInterface): Promise<BandState | null> {
  try {
    const env = await $.process.hookEnv()
    const root = env.CLAUDE_PLUGIN_ROOT
    if (!root || !isAbsolutePath(root)) return null
    const ran = await $.process.run(bandStateCommand(root), {
      cwd: env.CLAUDE_PROJECT_DIR || undefined,
      env: { ...env, CLAUDE_SESSION_ID: env.CLAUDE_CODE_SESSION_ID ?? '' },
      timeoutMs: RUN_TIMEOUT_MS,
    })
    if (ran.exitCode !== 0 || ran.isStdoutTruncated) return null
    return parseBandState(ran.stdout)
  } catch {
    return null
  }
}

type RefreshTracker = {
  lastAt: number
  inFlight: boolean
  pending: boolean
  timer: ReturnType<typeof setTimeout> | null
  latestShell?: EngineInterface | null
}

async function refreshBand($: EngineInterface, tracker?: RefreshTracker, force = false): Promise<void> {
  if (tracker) {
    tracker.latestShell = $
    if (tracker.inFlight) {
      tracker.pending = true
      return
    }
    const now = Date.now()
    if (!force && tracker.lastAt > 0 && now - tracker.lastAt < REFRESH_DEBOUNCE_MS) {
      tracker.pending = true
      if (tracker.timer === null) {
        const delay = Math.max(0, REFRESH_DEBOUNCE_MS - (now - tracker.lastAt))
        tracker.timer = setTimeout(() => {
          tracker.timer = null
          if (!tracker.pending || tracker.inFlight) return
          tracker.pending = false
          const latestShell = tracker.latestShell ?? $
          void refreshBand(latestShell, tracker, true)
        }, delay)
        if (typeof tracker.timer === 'object' && tracker.timer !== null && 'unref' in tracker.timer) {
          ;(tracker.timer as { unref?: () => void }).unref?.()
        }
      }
      return
    }
    if (tracker.timer !== null) {
      clearTimeout(tracker.timer)
      tracker.timer = null
    }
    tracker.pending = false
    tracker.inFlight = true
  }

  let runTrailing = false
  try {
    const state = await loadBandState($)
    if (tracker) tracker.lastAt = Date.now()
    await update($, band, () => state)
  } finally {
    if (tracker) {
      tracker.inFlight = false
      if (tracker.pending) {
        tracker.pending = false
        if (tracker.timer !== null) {
          clearTimeout(tracker.timer)
          tracker.timer = null
        }
        runTrailing = true
      }
    }
  }
  if (runTrailing) {
    const latestShell = tracker?.latestShell ?? $
    await refreshBand(latestShell, tracker, true)
  }
}

function money(value: number): string {
  return `$${value.toFixed(2)}`
}

function spendBar(spent: number, budget: number): string {
  const raw = budget > 0 ? Math.round((spent / budget) * BAR_CELLS) : BAR_CELLS
  const filled = Math.max(0, Math.min(BAR_CELLS, raw))
  return '█'.repeat(filled) + '░'.repeat(BAR_CELLS - filled)
}

function spendText(spend: BandState['spend']): string {
  if (spend.ledger_coverage === 'unavailable') {
    const amount = spend.source ? money(spend.total_cost_usd) : 'spend unavailable'
    if (spend.budget_usd !== null) {
      return `${amount} / ${money(spend.budget_usd)} [ledger unavailable]`
    }
    return spend.source ? `${amount} spent [ledger unavailable]` : `${amount} [ledger unavailable]`
  }
  if (spend.budget_usd !== null) {
    return `${money(spend.total_cost_usd)} / ${money(spend.budget_usd)} ${spendBar(spend.total_cost_usd, spend.budget_usd)}`
  }
  return `${money(spend.total_cost_usd)} spent`
}

function drawBand($: EngineInterface, e: Parameters<EngineInterface['ui']['resolve']>[0], state: BandState, shown: string[]) {
  const { Box, Button, Text } = $.ui.resolve(e)
  const { workflow, spend } = state
  const phase = workflow.active
    ? `${workflow.phase ?? 'workflow'}${workflow.status ? ` (${workflow.status})` : ''}`
    : 'idle'
  const providers = shown.length ? state.providers.filter(p => shown.includes(p.id)) : state.providers
  const ledgerUnavailable = spend.ledger_coverage === 'unavailable'
  const budgetColor = spend.budget_status === 'over'
    ? 'error'
    : spend.budget_status === 'warning' || ledgerUnavailable
      ? 'warning'
      : undefined
  const spendLine = spendText(spend)

  return (
    <Box flexDirection="column">
      <Box flexDirection="row" gap={1}>
        <Text bold>octo</Text>
        <Text dimColor={!workflow.active}>{phase}</Text>
        {spend.budget_usd !== null || ledgerUnavailable ? (
          <Text color={budgetColor}>{spendLine}</Text>
        ) : (
          <Text dimColor>{spendLine}</Text>
        )}
        {providers.map(p => (
          <Text color={STATUS_COLOR[p.status] ?? 'subtle'}>● {p.id}</Text>
        ))}
      </Box>
      <Box flexDirection="row" gap={1}>
        {state.actions.map(action => (
          <Button key={action.id} label={action.label} onPress={() => $.prompt.fill({ text: action.command })} />
        ))}
      </Box>
    </Box>
  )
}

export const register: Register = (on, options) => {
  // Disabled: register nothing, so no band and no child process.
  if (!bandEnabled(options)) return
  const shown = providerFilter(options)
  const tracker: RefreshTracker = { lastAt: 0, inFlight: false, pending: false, timer: null, latestShell: null }

  on('session.start', async ($, e, next) => {
    const started = await next(e)
    await refreshBand($, tracker, true)
    return started
  })

  on('turn.complete', async ($, e, next) => {
    const done = await next(e)
    await refreshBand($, tracker, false)
    return done
  })

  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    if (e.props.hasSurvey) return next(e)
    const state = await read($, band)
    if (!state) return next(e)
    return drawBand($, e, state, shown)
  })
}
