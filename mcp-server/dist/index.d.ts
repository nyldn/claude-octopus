#!/usr/bin/env node
/**
 * Claude Octopus MCP Server
 *
 * Exposes Claude Octopus workflows (Double Diamond phases, debate, review)
 * as MCP tools that MCP clients such as Claude.ai and Cursor can consume.
 *
 * This server delegates to the existing orchestrate.sh infrastructure,
 * preserving all existing behavior without duplication.
 *
 * Command mapping (MCP tool → orchestrate.sh command):
 *   octopus_discover → probe
 *   octopus_define   → grasp
 *   octopus_develop  → tangle
 *   octopus_deliver  → ink
 *   octopus_embrace  → embrace
 *   octopus_debate   → grapple
 *   octopus_council  → council
 *   octopus_review   → codex-review
 *   octopus_security → squeeze
 *
 * IDE integration tools:
 *   octopus_set_editor_context → Inject IDE state (file, selection, cursor) into orchestration
 */
import { z } from "zod";
export declare const MAX_CAPTURE_BYTES: number;
export interface SpawnOrchestrateOptions {
    cwd?: string;
    env?: NodeJS.ProcessEnv;
    timeout?: number;
    maxBufferBytes?: number;
    killGraceMs?: number;
    heartbeatIntervalMs?: number;
    signal?: AbortSignal;
    onProgress?: (progress: number, message: string) => void | Promise<void>;
}
export type OrchestrateExecutor = (file: string, args: string[], options: SpawnOrchestrateOptions) => Promise<{
    stdout: string;
    stderr: string;
}>;
export interface ToolHandlerExtra {
    signal?: AbortSignal;
    _meta?: {
        progressToken?: string | number;
    };
    sendNotification?: (notification: {
        method: string;
        params?: Record<string, unknown>;
    }) => Promise<void>;
}
/**
 * Spawn a subprocess with bounded streaming capture (default 16 MB per stream),
 * optional progress heartbeats, and SIGTERM -> SIGKILL timeout/abort cleanup.
 */
export declare function spawnOrchestrate(file: string, args: string[], options?: SpawnOrchestrateOptions): Promise<{
    stdout: string;
    stderr: string;
}>;
export declare function truncateSelection(selection: string): string;
export declare function runOrchestrate(command: string, prompt: string, projectRoot: string, flags?: string[], postFlags?: string[], executor?: OrchestrateExecutor, extra?: ToolHandlerExtra): Promise<{
    text: string;
    isError: boolean;
}>;
interface SkillMeta {
    name: string;
    description: string;
    file: string;
}
export declare function clearSkillMetadataCache(): void;
export declare function getSkillMetadataCacheStats(): {
    hits: number;
    misses: number;
};
export declare function loadSkillMetadata(skillsDir?: string): Promise<SkillMeta[]>;
export declare const COUNCIL_TOOL_SCHEMA: {
    prompt: z.ZodString;
    project_root: z.ZodString;
    goal: z.ZodOptional<z.ZodEnum<{
        advice: "advice";
        decision: "decision";
        plan: "plan";
        implement: "implement";
        review: "review";
    }>>;
    domain: z.ZodOptional<z.ZodEnum<{
        auto: "auto";
        architecture: "architecture";
        product: "product";
        security: "security";
        business: "business";
        research: "research";
        docs: "docs";
    }>>;
    style: z.ZodOptional<z.ZodEnum<{
        balanced: "balanced";
        adversarial: "adversarial";
        implementation: "implementation";
        executive: "executive";
        "red-team": "red-team";
    }>>;
    depth: z.ZodOptional<z.ZodEnum<{
        quick: "quick";
        standard: "standard";
        deep: "deep";
    }>>;
    members: z.ZodOptional<z.ZodEnum<{
        3: "3";
        auto: "auto";
        5: "5";
        7: "7";
    }>>;
    persona: z.ZodOptional<z.ZodString>;
    implement: z.ZodOptional<z.ZodEnum<{
        never: "never";
        "after-approval": "after-approval";
        "plan-only": "plan-only";
    }>>;
    worktree: z.ZodOptional<z.ZodEnum<{
        auto: "auto";
        on: "on";
        off: "off";
    }>>;
    benchmark: z.ZodOptional<z.ZodEnum<{
        auto: "auto";
        on: "on";
        off: "off";
    }>>;
    providers: z.ZodOptional<z.ZodString>;
    max_cost: z.ZodOptional<z.ZodString>;
    dry_run: z.ZodOptional<z.ZodBoolean>;
    json: z.ZodOptional<z.ZodBoolean>;
    output_dir: z.ZodOptional<z.ZodString>;
};
export declare const REVIEW_TOOL_SCHEMA: {
    project_root: z.ZodString;
    target: z.ZodOptional<z.ZodString>;
    focus: z.ZodOptional<z.ZodArray<z.ZodEnum<{
        architecture: "architecture";
        security: "security";
        style: "style";
        correctness: "correctness";
        performance: "performance";
        tests: "tests";
    }>>>;
    provenance: z.ZodOptional<z.ZodEnum<{
        autonomous: "autonomous";
        unknown: "unknown";
        "human-authored": "human-authored";
        "ai-assisted": "ai-assisted";
    }>>;
    autonomy: z.ZodOptional<z.ZodEnum<{
        supervised: "supervised";
        "semi-autonomous": "semi-autonomous";
        autonomous: "autonomous";
    }>>;
    publish: z.ZodOptional<z.ZodEnum<{
        auto: "auto";
        never: "never";
        ask: "ask";
    }>>;
    debate: z.ZodOptional<z.ZodEnum<{
        auto: "auto";
        on: "on";
        off: "off";
    }>>;
};
export {};
