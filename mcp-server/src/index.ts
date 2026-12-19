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

import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { z } from "zod";
import { spawn } from "node:child_process";
import { resolve, dirname, relative, basename } from "node:path";
import { fileURLToPath } from "node:url";
import { readFile, readdir, stat } from "node:fs/promises";
import {
  isDirectExecution,
  loadProviderEnvAllowlist,
  providerEnvironment,
  sanitizeAdapterError,
  validateProjectRoot,
} from "../../shared/adapter-runtime.mjs";

const NODE_MAJOR = Number(process.versions.node.split(".")[0]);
if (!Number.isFinite(NODE_MAJOR) || NODE_MAJOR < 20) {
  process.stderr.write(
    `Claude Octopus MCP server requires Node.js >= 20 (found ${process.versions.node}). ` +
      "Upgrade Node.js or the MCP server will not start.\n"
  );
  process.exit(1);
}

const __dirname = dirname(fileURLToPath(import.meta.url));
const PLUGIN_ROOT = resolve(__dirname, "../..");
const ORCHESTRATE_SH = resolve(PLUGIN_ROOT, "scripts/orchestrate.sh");
const DEFAULT_SKILLS_DIR = resolve(PLUGIN_ROOT, "skills");
const PROVIDER_ENV_ALLOWLIST = loadProviderEnvAllowlist(PLUGIN_ROOT);

export const MAX_CAPTURE_BYTES = 16 * 1024 * 1024; // 16 MB per stream
const DEFAULT_TIMEOUT_MS = 300_000;
const DEFAULT_KILL_GRACE_MS = 5_000;
const DEFAULT_HEARTBEAT_INTERVAL_MS = 5_000;

// --- IDE Context State ---

/** Editor context injected by IDE extensions via octopus_set_editor_context */
let editorContext: {
  filename?: string;
  selection?: string;
  cursorLine?: number;
  languageId?: string;
  workspaceRoot?: string;
} = {};

// Security: these env vars must never be overridden via MCP client environment.
// They control security hardening, sandbox modes, and autonomy levels.
const BLOCKED_ENV_VARS = new Set([
  "OCTOPUS_SECURITY_V870",
  "OCTOPUS_AGY_SANDBOX",
  "OCTOPUS_CODEX_SANDBOX",
  "CLAUDE_OCTOPUS_AUTONOMY",
]);

const MAX_SELECTION_LENGTH = 50_000; // 50KB max for editor selection

// --- Helpers ---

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

export type OrchestrateExecutor = (
  file: string,
  args: string[],
  options: SpawnOrchestrateOptions
) => Promise<{ stdout: string; stderr: string }>;

export interface ToolHandlerExtra {
  signal?: AbortSignal;
  _meta?: { progressToken?: string | number };
  sendNotification?: (notification: {
    method: string;
    params?: Record<string, unknown>;
  }) => Promise<void>;
}

function formatLimitNotice(maxBytes: number): string {
  const label =
    maxBytes >= 1024 * 1024 && maxBytes % (1024 * 1024) === 0
      ? `${maxBytes / (1024 * 1024)} MB`
      : `${maxBytes} bytes`;
  return `\n\n[Output truncated: exceeded ${label} capture limit]`;
}

/**
 * Spawn a subprocess with bounded streaming capture (default 16 MB per stream),
 * optional progress heartbeats, and SIGTERM -> SIGKILL timeout/abort cleanup.
 */
export function spawnOrchestrate(
  file: string,
  args: string[],
  options: SpawnOrchestrateOptions = {}
): Promise<{ stdout: string; stderr: string }> {
  if (options.signal?.aborted) {
    return Promise.reject(new Error("Command aborted by client"));
  }

  const maxBytes = options.maxBufferBytes ?? MAX_CAPTURE_BYTES;
  const timeoutMs = options.timeout ?? DEFAULT_TIMEOUT_MS;
  const killGraceMs = options.killGraceMs ?? DEFAULT_KILL_GRACE_MS;
  const heartbeatIntervalMs = options.heartbeatIntervalMs ?? DEFAULT_HEARTBEAT_INTERVAL_MS;
  const useProcessGroup = process.platform !== "win32";

  return new Promise((resolvePromise, rejectPromise) => {
    let settled = false;
    let timedOut = false;
    let aborted = false;
    let childClosed = false;

    const stdoutChunks: Buffer[] = [];
    const stderrChunks: Buffer[] = [];
    let stdoutBytes = 0;
    let stderrBytes = 0;
    let stdoutTruncated = false;
    let stderrTruncated = false;

    let timeoutTimer: ReturnType<typeof setTimeout> | undefined;
    let killTimer: ReturnType<typeof setTimeout> | undefined;
    let heartbeatTimer: ReturnType<typeof setInterval> | undefined;
    let heartbeatCount = 0;

    const child = spawn(file, args, {
      cwd: options.cwd,
      env: options.env,
      stdio: ["ignore", "pipe", "pipe"],
      detached: useProcessGroup,
    });

    const isProcessGroupAlive = (pid: number): boolean => {
      try {
        process.kill(-pid, 0);
        return true;
      } catch (err: unknown) {
        return (err as NodeJS.ErrnoException)?.code !== "ESRCH";
      }
    };

    const cleanup = (preserveKillTimer = false) => {
      if (timeoutTimer !== undefined) {
        clearTimeout(timeoutTimer);
        timeoutTimer = undefined;
      }
      if (!preserveKillTimer && killTimer !== undefined) {
        clearTimeout(killTimer);
        killTimer = undefined;
      }
      if (heartbeatTimer !== undefined) {
        clearInterval(heartbeatTimer);
        heartbeatTimer = undefined;
      }
      if (options.signal) {
        options.signal.removeEventListener("abort", onAbort);
      }
    };

    const fallbackDirectKill = (sig: NodeJS.Signals) => {
      if (childClosed) return;
      try {
        child.kill(sig);
      } catch {
        // already exited
      }
    };

    const signalTree = (sig: NodeJS.Signals) => {
      if (process.platform === "win32") {
        if (child.pid !== undefined && !childClosed) {
          try {
            const killer = spawn("taskkill", ["/PID", String(child.pid), "/T", "/F"], {
              stdio: "ignore",
              windowsHide: true,
            });
            killer.on("error", () => {
              fallbackDirectKill(sig);
            });
            killer.on("close", (code) => {
              if (code !== 0) {
                fallbackDirectKill("SIGKILL");
              }
            });
            killer.unref();
            return;
          } catch {
            // Fall through to direct child kill.
          }
        }
        fallbackDirectKill(sig);
        return;
      }

      if (useProcessGroup && child.pid !== undefined) {
        try {
          process.kill(-child.pid, sig);
          return;
        } catch {
          // Process group may already be gone; only fall back to direct child kill
          // if the direct child has not closed yet.
        }
      }
      fallbackDirectKill(sig);
    };

    const terminateChild = () => {
      signalTree("SIGTERM");
      if (killTimer === undefined && process.platform !== "win32") {
        killTimer = setTimeout(() => {
          killTimer = undefined;
          signalTree("SIGKILL");
        }, Math.max(0, killGraceMs));
        killTimer.unref?.();
      }
    };

    const onAbort = () => {
      aborted = true;
      terminateChild();
    };

    if (options.signal) {
      if (options.signal.aborted) {
        onAbort();
      } else {
        options.signal.addEventListener("abort", onAbort, { once: true });
      }
    }

    if (timeoutMs > 0) {
      timeoutTimer = setTimeout(() => {
        timedOut = true;
        terminateChild();
      }, timeoutMs);
      timeoutTimer.unref?.();
    }

    if (options.onProgress && heartbeatIntervalMs > 0) {
      heartbeatTimer = setInterval(() => {
        heartbeatCount += 1;
        try {
          const maybePromise = options.onProgress?.(
            heartbeatCount,
            `Running (${heartbeatCount * Math.round(heartbeatIntervalMs / 1000)}s elapsed)...`
          );
          if (maybePromise && typeof (maybePromise as Promise<void>).catch === "function") {
            (maybePromise as Promise<void>).catch(() => {});
          }
        } catch {
          // ignore notification delivery errors
        }
      }, heartbeatIntervalMs);
      heartbeatTimer.unref?.();
    }

    const collectChunk = (
      chunk: Buffer,
      chunks: Buffer[],
      currentBytes: number,
      alreadyTruncated: boolean
    ): { bytes: number; truncated: boolean } => {
      if (alreadyTruncated) return { bytes: currentBytes, truncated: true };
      const remaining = maxBytes - currentBytes;
      if (chunk.length <= remaining) {
        chunks.push(chunk);
        return { bytes: currentBytes + chunk.length, truncated: false };
      }
      if (remaining > 0) {
        chunks.push(chunk.subarray(0, remaining));
      }
      return { bytes: maxBytes, truncated: true };
    };

    child.stdout?.on("data", (chunk: Buffer | string) => {
      const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
      const next = collectChunk(buf, stdoutChunks, stdoutBytes, stdoutTruncated);
      stdoutBytes = next.bytes;
      stdoutTruncated = next.truncated;
    });

    child.stderr?.on("data", (chunk: Buffer | string) => {
      const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
      const next = collectChunk(buf, stderrChunks, stderrBytes, stderrTruncated);
      stderrBytes = next.bytes;
      stderrTruncated = next.truncated;
    });

    child.on("error", (err) => {
      if (settled) return;
      settled = true;
      childClosed = true;
      cleanup(false);
      rejectPromise(err);
    });

    child.on("close", (code, signal) => {
      if (settled) return;
      settled = true;
      childClosed = true;
      const keepKillEscalation =
        (timedOut || aborted) &&
        useProcessGroup &&
        child.pid !== undefined &&
        isProcessGroupAlive(child.pid);
      cleanup(keepKillEscalation);
      if (keepKillEscalation && killTimer === undefined) {
        signalTree("SIGKILL");
      }

      let stdout = Buffer.concat(stdoutChunks).toString("utf8");
      let stderr = Buffer.concat(stderrChunks).toString("utf8");
      if (stdoutTruncated) stdout += formatLimitNotice(maxBytes);
      if (stderrTruncated) stderr += formatLimitNotice(maxBytes);

      if (timedOut) {
        rejectPromise(new Error(`Command timed out after ${timeoutMs}ms${stderr ? `: ${stderr.slice(0, 500)}` : ""}`));
        return;
      }
      if (aborted) {
        rejectPromise(new Error("Command aborted by client"));
        return;
      }
      if (code !== 0) {
        const reason = signal ? `signal ${signal}` : `exit code ${code}`;
        const detail = (stderr || stdout).trim().slice(0, 1000);
        rejectPromise(new Error(detail ? `Command failed (${reason}): ${detail}` : `Command failed (${reason})`));
        return;
      }
      resolvePromise({ stdout, stderr });
    });
  });
}

export async function runOrchestrate(
  command: string,
  prompt: string,
  projectRoot: string,
  flags: string[] = [],
  postFlags: string[] = [],
  executor: OrchestrateExecutor = spawnOrchestrate,
  extra?: ToolHandlerExtra
): Promise<{ text: string; isError: boolean }> {
  // Global flags MUST come before the command; subcommand flags go after
  const args = [...flags, command, ...postFlags, prompt];
  const progressToken = extra?._meta?.progressToken;
  const onProgress =
    progressToken !== undefined && extra?.sendNotification
      ? (progress: number, message: string) =>
          extra.sendNotification!({
            method: "notifications/progress",
            params: { progressToken, progress, message: `octopus ${command}: ${message}` },
          })
      : undefined;

  try {
    const effectiveProjectRoot = await validateProjectRoot(projectRoot);
    const { stdout, stderr } = await executor(ORCHESTRATE_SH, args, {
      cwd: effectiveProjectRoot,
      timeout: DEFAULT_TIMEOUT_MS,
      maxBufferBytes: MAX_CAPTURE_BYTES,
      signal: extra?.signal,
      onProgress,
      env: {
        // Security: only forward required env vars, not the full process.env
        PATH: process.env.PATH,
        HOME: process.env.HOME,
        TMPDIR: process.env.TMPDIR,
        SHELL: process.env.SHELL,
        USER: process.env.USER,
        // The shared list covers every supported adapter. The shell dispatch
        // plan forwards only the credential selected for the current seat.
        ...providerEnvironment(PROVIDER_ENV_ALLOWLIST),
        // Octopus config — explicit allowlist (never forward security-governing vars)
        ...Object.fromEntries(
          Object.entries(process.env).filter(([k]) =>
            (k.startsWith("CLAUDE_OCTOPUS_") || k.startsWith("OCTOPUS_")) &&
            !BLOCKED_ENV_VARS.has(k)
          )
        ),
        CLAUDE_OCTOPUS_MCP_MODE: "true",
        // IDE context — injected by octopus_set_editor_context tool
        ...(editorContext.filename && { OCTOPUS_IDE_FILENAME: editorContext.filename }),
        ...(editorContext.selection && { OCTOPUS_IDE_SELECTION: editorContext.selection }),
        ...(editorContext.cursorLine !== undefined && { OCTOPUS_IDE_CURSOR_LINE: String(editorContext.cursorLine) }),
        ...(editorContext.languageId && { OCTOPUS_IDE_LANGUAGE: editorContext.languageId }),
        OCTOPUS_PROJECT_DIR: effectiveProjectRoot,
      },
    });
    return { text: stdout || stderr || "Command completed with no output.", isError: false };
  } catch (error: unknown) {
    const sanitized = sanitizeAdapterError(error);
    return { text: `Error executing ${command}: ${sanitized}`, isError: true };
  }
}

interface SkillMeta {
  name: string;
  description: string;
  file: string;
}

interface SkillCacheEntry {
  rootMtimeMs: number;
  watchedMtimes: Array<{ path: string; mtimeMs: number; size: number }>;
  skills: SkillMeta[];
}

const skillMetadataCache = new Map<string, SkillCacheEntry>();
let skillCacheHits = 0;
let skillCacheMisses = 0;

export function clearSkillMetadataCache(): void {
  skillMetadataCache.clear();
  skillCacheHits = 0;
  skillCacheMisses = 0;
}

export function getSkillMetadataCacheStats(): { hits: number; misses: number } {
  return { hits: skillCacheHits, misses: skillCacheMisses };
}

async function findSkillFilesAndDirs(
  directory: string
): Promise<{ files: string[]; dirs: string[] }> {
  let entries;
  try {
    entries = await readdir(directory, { withFileTypes: true });
  } catch {
    return { files: [], dirs: [] };
  }

  const sorted = entries.sort((a, b) => a.name.localeCompare(b.name));
  const subResults = await Promise.all(
    sorted.map(async (entry) => {
      const fullPath = resolve(directory, entry.name);
      if (entry.isDirectory()) {
        const sub = await findSkillFilesAndDirs(fullPath);
        return { files: sub.files, dirs: [fullPath, ...sub.dirs] };
      }
      if (entry.isFile() && entry.name === "SKILL.md") {
        return { files: [fullPath], dirs: [] };
      }
      return { files: [], dirs: [] };
    })
  );

  const files: string[] = [];
  const dirs: string[] = [];
  for (const res of subResults) {
    files.push(...res.files);
    dirs.push(...res.dirs);
  }
  return { files, dirs };
}

async function isSkillCacheValid(
  targetDir: string,
  entry: SkillCacheEntry
): Promise<boolean> {
  try {
    const rootStat = await stat(targetDir);
    if (rootStat.mtimeMs !== entry.rootMtimeMs) return false;
    const checks = await Promise.all(
      entry.watchedMtimes.map(async (item) => {
        try {
          const st = await stat(item.path);
          return st.mtimeMs === item.mtimeMs && st.size === item.size;
        } catch {
          return false;
        }
      })
    );
    return checks.every(Boolean);
  } catch {
    return false;
  }
}

export async function loadSkillMetadata(
  skillsDir: string = DEFAULT_SKILLS_DIR
): Promise<SkillMeta[]> {
  const targetDir = resolve(skillsDir);
  const cached = skillMetadataCache.get(targetDir);
  if (cached && (await isSkillCacheValid(targetDir, cached))) {
    skillCacheHits += 1;
    return cached.skills.map((s) => ({ ...s }));
  }

  skillCacheMisses += 1;
  let rootMtimeMs = 0;
  try {
    rootMtimeMs = (await stat(targetDir)).mtimeMs;
  } catch {
    return [];
  }

  const { files, dirs } = await findSkillFilesAndDirs(targetDir);
  const relativeBase = targetDir === DEFAULT_SKILLS_DIR ? PLUGIN_ROOT : targetDir;

  // Snapshot directory and file metadata BEFORE reading file contents so a
  // concurrent edit during readFile can never be paired with a newer stat and
  // cached as stale data (eliminates the TOCTOU cache race).
  const watchedStats = await Promise.all(
    [...dirs, ...files].map(async (itemPath) => {
      const st = await stat(itemPath);
      return { path: itemPath, mtimeMs: st.mtimeMs, size: st.size };
    })
  );

  const parsed = await Promise.all(
    files.map(async (file): Promise<SkillMeta | null> => {
      const content = await readFile(file, "utf-8");
      const normalized = content.replace(/^\uFEFF/, "").replace(/\r\n?/g, "\n");
      const frontmatterMatch = normalized.match(/^---\n([\s\S]*?)\n---(?:\n|$)/);
      if (!frontmatterMatch) return null;

      const fm = frontmatterMatch[1];
      const name =
        fm.match(/^name:\s*(.+)$/m)?.[1]?.trim().replace(/^["']|["']$/g, "") ??
        (basename(dirname(file)) || basename(file, ".md") || "unknown");
      const description =
        fm.match(/^description:\s*["']?(.+?)["']?\s*$/m)?.[1]?.trim() ??
        "No description";

      return { name, description, file: relative(relativeBase, file) };
    })
  );

  const skills = parsed.filter((s): s is SkillMeta => s !== null);
  skillMetadataCache.set(targetDir, {
    rootMtimeMs,
    watchedMtimes: watchedStats,
    skills,
  });

  return skills.map((s) => ({ ...s }));
}

// --- Server Setup ---

const server = new McpServer({
  name: "claude-octopus",
  version: "1.0.0",
});
const registerTool = server.tool.bind(server) as (...args: unknown[]) => void;
type ToolParams = Record<string, any>;
const projectRootSchema = z
  .string()
  .describe("Absolute root directory of the project for this call");

// --- Double Diamond Phase Tools ---

registerTool(
  "octopus_discover",
  "Run the Discover (Probe) phase — multi-provider research using Codex and Antigravity CLIs for broad exploration of a topic.",
  { prompt: z.string().describe("The topic or question to research"), project_root: projectRootSchema },
  async ({ prompt, project_root }: ToolParams, extra?: ToolHandlerExtra) => {
    const { text, isError } = await runOrchestrate("probe", prompt, project_root, [], [], spawnOrchestrate, extra);
    return { content: [{ type: "text" as const, text }], isError };
  }
);

registerTool(
  "octopus_define",
  "Run the Define (Grasp) phase — consensus building on requirements, scope, and approach.",
  { prompt: z.string().describe("The requirements or scope to define"), project_root: projectRootSchema },
  async ({ prompt, project_root }: ToolParams, extra?: ToolHandlerExtra) => {
    const { text, isError } = await runOrchestrate("grasp", prompt, project_root, [], [], spawnOrchestrate, extra);
    return { content: [{ type: "text" as const, text }], isError };
  }
);

registerTool(
  "octopus_develop",
  "Run the Develop (Tangle) phase — implementation with quality gates and multi-provider validation.",
  {
    prompt: z.string().describe("What to implement"),
    project_root: projectRootSchema,
    quality_threshold: z
      .number()
      .min(0)
      .max(100)
      .default(75)
      .describe("Minimum quality score to pass (0-100)"),
  },
  async ({ prompt, project_root, quality_threshold }: ToolParams, extra?: ToolHandlerExtra) => {
    const flags = quality_threshold !== undefined && quality_threshold !== 75
      ? ["-q", `${quality_threshold}`]
      : [];
    const { text, isError } = await runOrchestrate("tangle", prompt, project_root, flags, [], spawnOrchestrate, extra);
    return { content: [{ type: "text" as const, text }], isError };
  }
);

registerTool(
  "octopus_deliver",
  "Run the Deliver (Ink) phase — final validation, adversarial review, and delivery.",
  { prompt: z.string().describe("What to validate and deliver"), project_root: projectRootSchema },
  async ({ prompt, project_root }: ToolParams, extra?: ToolHandlerExtra) => {
    const { text, isError } = await runOrchestrate("ink", prompt, project_root, [], [], spawnOrchestrate, extra);
    return { content: [{ type: "text" as const, text }], isError };
  }
);

registerTool(
  "octopus_embrace",
  "Run the full Double Diamond workflow (Discover → Define → Develop → Deliver) end-to-end.",
  {
    prompt: z.string().describe("The full task or project to execute"),
    project_root: projectRootSchema,
    autonomy: z
      .enum(["supervised", "semi-autonomous", "autonomous"])
      .default("supervised")
      .describe("How much human oversight to apply"),
  },
  async ({ prompt, project_root, autonomy }: ToolParams, extra?: ToolHandlerExtra) => {
    const flags = [`--autonomy`, autonomy];
    const { text, isError } = await runOrchestrate("embrace", prompt, project_root, flags, [], spawnOrchestrate, extra);
    return { content: [{ type: "text" as const, text }], isError };
  }
);

// --- Utility Tools ---

registerTool(
  "octopus_debate",
  "Run a structured AI debate between Claude, Sonnet, Antigravity, and Codex on a topic.",
  {
    question: z.string().describe("The question or topic to debate"),
    project_root: projectRootSchema,
    rounds: z
      .number()
      .min(1)
      .max(10)
      .default(1)
      .describe("Number of debate rounds"),
    mode: z
      .enum(["cross-critique", "blinded"])
      .default("cross-critique")
      .describe("Evaluation mode: cross-critique (ACH falsification) or blinded (independent evaluation, prevents anchoring bias)"),
  },
  async ({ question, project_root, rounds, mode }: ToolParams, extra?: ToolHandlerExtra) => {
    // orchestrate.sh grapple parses -r/--mode AFTER the subcommand, not as global flags
    const postFlags = [`-r`, `${rounds}`, `--mode`, mode];
    const { text, isError } = await runOrchestrate("grapple", question, project_root, [], postFlags, spawnOrchestrate, extra);
    return { content: [{ type: "text" as const, text }], isError };
  }
);

export const COUNCIL_TOOL_SCHEMA = {
  prompt: z.string().describe("Council task or decision"),
  project_root: projectRootSchema,
  goal: z
    .enum(["advice", "decision", "plan", "implement", "review"])
    .optional()
    .describe("Goal mode"),
  domain: z
    .enum(["auto", "architecture", "product", "security", "business", "research", "docs"])
    .optional()
    .describe("Domain for persona selection"),
  style: z
    .enum(["balanced", "adversarial", "implementation", "executive", "red-team"])
    .optional()
    .describe("Discussion style"),
  depth: z
    .enum(["quick", "standard", "deep"])
    .optional()
    .describe("Depth preset"),
  members: z
    .enum(["auto", "3", "5", "7"])
    .optional()
    .describe("Seat count (overrides depth)"),
  persona: z
    .string()
    .optional()
    .describe("Pinned personas (comma-separated)"),
  implement: z
    .enum(["never", "after-approval", "plan-only"])
    .optional()
    .describe("Implementation gate"),
  worktree: z
    .enum(["auto", "on", "off"])
    .optional()
    .describe("Worktree mode"),
  benchmark: z
    .enum(["auto", "on", "off"])
    .optional()
    .describe("Benchmark routing mode"),
  providers: z
    .string()
    .optional()
    .describe("auto or comma-separated providers (e.g. claude,codex)"),
  max_cost: z
    .string()
    .optional()
    .describe("USD budget cap (e.g. 2.00)"),
  dry_run: z
    .boolean()
    .optional()
    .describe("Preview selection and cost without dispatch"),
  json: z
    .boolean()
    .optional()
    .describe("Output summary.json"),
  output_dir: z
    .string()
    .optional()
    .describe("Artifact output directory"),
};

registerTool(
  "octopus_council",
  "Run multi-LLM council with personas, budget caps, synthesis, and veto gates.",
  COUNCIL_TOOL_SCHEMA,
  async ({
    prompt,
    project_root,
    goal,
    domain,
    style,
    depth,
    members,
    persona,
    implement,
    worktree,
    benchmark,
    providers,
    max_cost,
    dry_run,
    json,
    output_dir,
  }: ToolParams, extra?: ToolHandlerExtra) => {
    const postFlags: string[] = [];
    const add = (flag: string, value: string | undefined) => {
      if (value !== undefined && value !== "") postFlags.push(flag, value);
    };

    add("--goal", goal);
    add("--domain", domain);
    add("--style", style);
    add("--depth", depth);
    add("--members", members);
    add("--persona", persona);
    add("--implement", implement);
    add("--worktree", worktree);
    add("--benchmark", benchmark);
    add("--providers", providers);
    add("--max-cost", max_cost);
    add("--output-dir", output_dir);
    if (dry_run) postFlags.push("--dry-run");
    if (json) postFlags.push("--json");

    const { text, isError } = await runOrchestrate("council", prompt, project_root, [], postFlags, spawnOrchestrate, extra);
    return { content: [{ type: "text" as const, text }], isError };
  }
);

export const REVIEW_TOOL_SCHEMA = {
  project_root: projectRootSchema,
  target: z
    .string()
    .optional()
    .describe("Review target: staged, working-tree, PR #, or file"),
  focus: z
    .array(z.enum(["correctness", "security", "performance", "architecture", "style", "tests"]))
    .optional()
    .describe("Focus areas (default: correctness)"),
  provenance: z
    .enum(["human-authored", "ai-assisted", "autonomous", "unknown"])
    .optional()
    .describe("Code origin (raises rigor for AI/autonomous)"),
  autonomy: z
    .enum(["supervised", "semi-autonomous", "autonomous"])
    .optional()
    .describe("Autonomy level (default: supervised)"),
  publish: z
    .enum(["ask", "auto", "never"])
    .optional()
    .describe("Inline PR comment posting (default: ask)"),
  debate: z
    .enum(["auto", "on", "off"])
    .optional()
    .describe("Debate contested findings (default: auto)"),
};

registerTool(
  "octopus_review",
  "Run multi-LLM code review (Codex, Antigravity, Claude, Perplexity) with REVIEW.md and PR comment support.",
  REVIEW_TOOL_SCHEMA,
  async ({ project_root, target, focus, provenance, autonomy, publish, debate }: ToolParams, extra?: ToolHandlerExtra) => {
    // Build JSON profile and dispatch to review_run() via code-review command
    const profile = JSON.stringify({
      target: target ?? "staged",
      focus: focus ?? ["correctness"],
      provenance: provenance ?? "unknown",
      autonomy: autonomy ?? "supervised",
      publish: publish ?? "ask",
      debate: debate ?? "auto",
    });
    const { text, isError } = await runOrchestrate("code-review", profile, project_root, [], [], spawnOrchestrate, extra);
    return { content: [{ type: "text" as const, text }], isError };
  }
);

registerTool(
  "octopus_security",
  "Run comprehensive security audit with OWASP compliance and vulnerability detection.",
  {
    project_root: projectRootSchema,
    target: z
      .string()
      .describe("File path, directory, or description of what to audit"),
  },
  async ({ project_root, target }: ToolParams, extra?: ToolHandlerExtra) => {
    // orchestrate.sh uses "squeeze" for security audits
    const { text, isError } = await runOrchestrate("squeeze", target, project_root, [], [], spawnOrchestrate, extra);
    return { content: [{ type: "text" as const, text }], isError };
  }
);

// --- IDE Integration Tools ---

registerTool(
  "octopus_set_editor_context",
  "Inject IDE editor state (active file, selection, cursor position) into Octopus workflows. Call this before running any workflow tool to give Octopus awareness of what the user is working on in their IDE.",
  {
    filename: z
      .string()
      .optional()
      .describe("Absolute path to the active editor file"),
    selection: z
      .string()
      .optional()
      .describe("Currently selected text in the editor"),
    cursor_line: z
      .number()
      .optional()
      .describe("Current cursor line number (1-based)"),
    language_id: z
      .string()
      .optional()
      .describe("Language identifier of the active file (e.g., typescript, python, rust)"),
    workspace_root: z
      .string()
      .optional()
      .describe("Root directory of the current IDE workspace"),
  },
  async ({ filename, selection, cursor_line, language_id, workspace_root }: ToolParams) => {
    // Validate paths — reject path traversal attempts
    for (const [label, value] of [["filename", filename], ["workspace_root", workspace_root]] as const) {
      if (value && /\.\.[\\/]/.test(value)) {
        return {
          content: [{ type: "text" as const, text: `Error: ${label} cannot contain '..'` }],
          isError: true,
        };
      }
    }

    // Truncate oversized selections to prevent env var size exhaustion
    const safeSel = selection && selection.length > MAX_SELECTION_LENGTH
      ? selection.slice(0, MAX_SELECTION_LENGTH)
      : selection;

    editorContext = {
      filename,
      selection: safeSel,
      cursorLine: cursor_line,
      languageId: language_id,
      workspaceRoot: workspace_root,
    };

    const parts: string[] = [];
    if (filename) parts.push(`file: ${filename}`);
    if (cursor_line) parts.push(`line: ${cursor_line}`);
    if (language_id) parts.push(`lang: ${language_id}`);
    if (safeSel) parts.push(`selection: ${safeSel.length} chars`);
    if (workspace_root) parts.push(`workspace: ${workspace_root}`);

    return {
      content: [
        {
          type: "text" as const,
          text: `Editor context updated: ${parts.join(", ") || "cleared"}`,
        },
      ],
      isError: false,
    };
  }
);

// --- Introspection Tools ---

registerTool(
  "octopus_list_skills",
  "List all available Claude Octopus skills with their descriptions.",
  {},
  async () => {
    const skills = await loadSkillMetadata();
    const listing = skills
      .map((s) => `- **${s.name}**: ${s.description}`)
      .join("\n");
    return {
      content: [
        {
          type: "text" as const,
          text: `# Claude Octopus Skills (${skills.length} available)\n\n${listing}`,
        },
      ],
    };
  }
);

registerTool(
  "octopus_status",
  "Check Claude Octopus provider availability and configuration status.",
  { project_root: projectRootSchema },
  async ({ project_root }: ToolParams, extra?: ToolHandlerExtra) => {
    const { text, isError } = await runOrchestrate("status", "", project_root, [], [], spawnOrchestrate, extra);
    return { content: [{ type: "text" as const, text }], isError };
  }
);

// --- Start Server ---

async function main() {
  // SECURITY: stdio transport is scoped to the spawning process (local IDE only).
  // If switching to HTTP/SSE/WebSocket, add bearer token authentication.
  const transport = new StdioServerTransport();
  await server.connect(transport);
}

if (isDirectExecution(import.meta.url)) {
  main().catch((error) => {
    console.error("Failed to start MCP server:", error);
    process.exit(1);
  });
}
