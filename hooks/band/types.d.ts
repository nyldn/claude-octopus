// Type contract for the octo band (Claude Code Mod API). The shape mirrors
// schemas/band-state.schema.json, as printed by `octopus band-state --json`.

export type BandProviderStatus =
  | 'available'
  | 'degraded'
  | 'quota_exhausted'
  | 'unavailable'
  | 'unknown'

export type BandState = {
  schema_version: 1
  generated_at: string
  state_dir: string
  workflow: {
    active: boolean
    phase: string | null
    status: string | null
    session_id: string | null
    updated_at: string | null
  }
  spend: {
    total_cost_usd: number
    budget_usd: number | null
    budget_status: 'none' | 'ok' | 'warning' | 'over'
    ledger_coverage: 'complete' | 'absent' | 'unavailable'
    total_calls: number
    total_tokens: number
    by_provider: Record<string, { cost_usd: number; calls: number; tokens: number }>
    source: string | null
    projection?: {
      completed_steps: number
      remaining_steps: number
      avg_cost_per_step: number
      projected_remaining: number
      projected_total: number
      budget_ceiling: number | null
      budget_warning: boolean
      budget_overage: number
    }
  }
  providers: Array<{
    id: string
    status: BandProviderStatus
    source: string
    updated_at: string | null
  }>
  actions: Array<{
    id: 'review' | 'council' | 'budget' | 'details'
    label: string
    command: string
  }>
}

declare module 'claude-code' {
  interface PluginState {
    octo: { band: BandState | null }
  }
}
