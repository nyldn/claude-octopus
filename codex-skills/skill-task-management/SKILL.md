---
name: skill-task-management
description: "Manage tasks with Claude Code native tools — use to track TODOs, delegate work, and monitor progress"
metadata:
  short-description: "Track tasks and dependencies using available host tools"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$skill-task-management` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


# Task Management & Orchestration (v7.23.0+)

## Overview

Systematic task orchestration for multi-step work, progress checkpointing, and seamless task resumption across sessions.

**Core principle:** Track → Checkpoint → Resume → Complete.

**v7.23.0 Migration:** This skill now uses native Claude Code host subagent tools:
- `TaskCreate` - Create new tasks
- `TaskUpdate` - Update task status/details
- `TaskList` - View all tasks
- `TaskGet` - Get specific task details

**Benefits:**
- ✅ Tasks show in native Claude Code UI
- ✅ Better progress tracking and visualization
- ✅ Consistent with Claude Code conventions
- ✅ No dependency on external task plan tool tool


## When to Use

**Use this skill when user wants to:**
- Add items to the todo list
- Save current progress for later continuation
- Resume previously saved work
- Checkpoint progress in long-running tasks
- Proceed to next steps in a workflow
- Continue from where they left off

**Do NOT use for:**
- Creating git commits (use skill-finish-branch)
- Simple todo list queries ("what's on my list?")
- Task completion that involves pushing code


## Core Capabilities

### 1. Adding Tasks to Todo List

When user says "add to the todo's" or similar:

```markdown
**What would you like to add to the todo list?**

I'll help you capture this task. Please provide:
- Task description (what needs to be done)
- Any dependencies or prerequisites
- Priority (if applicable)
```

**After getting details, use TaskCreate to add:**

```javascript
TaskCreate({
  subject: "[Brief task description]",
  description: "[Detailed description including dependencies and context]",
  activeForm: "Working on [task description]"
})
```

**Then confirm to user:**

```
✅ Task created: [Task description]

View all tasks with TaskList or use /tasks command.
```


### 2. Saving Progress / Checkpointing

When user says "save progress" or "checkpoint this":

#### Step 1: Assess Current State

```bash
# Check git status
git status

# Check current branch
git branch --show-current

# Check uncommitted work
git diff --stat
```

#### Step 2: Create Progress Checkpoint

**Option A: Git-based checkpoint (if git repo)**

Use this option when the user requests a Git checkpoint. From the repository
root, inspect staged and unstaged changes and review the contents of any new
files. Confirm the individual paths to commit with the user. If a file mixes
checkpoint changes with unrelated edits, use the task checkpoint until those
changes can be separated. For a rename, include both the old and new path. Use the
task checkpoint if a path contains a line break or matches the closing marker.

```bash
# Replace the example line with the confirmed paths, one per line, relative to the
# repository root. Paste them unquoted and unescaped; this block never expands them.
CHECKPOINT_FILES=()
while IFS= read -r checkpoint_file; do
  CHECKPOINT_FILES+=("$checkpoint_file")
done <<'OCTO_CHECKPOINT_PATHS'
path/to/checkpoint-file
OCTO_CHECKPOINT_PATHS
[[ -n "${CHECKPOINT_FILES[0]:-}" ]] || exit 1

for checkpoint_file in "${CHECKPOINT_FILES[@]}"; do
  if [[ -f "$checkpoint_file" || -L "$checkpoint_file" ]]; then
    git --literal-pathspecs add --intent-to-add -- "$checkpoint_file" || exit 1
  elif [[ -e "$checkpoint_file" || "$(git cat-file -t "HEAD:$checkpoint_file" 2>/dev/null)" != blob ]]; then
    printf 'Checkpoint needs an individual file path: %s\n' "$checkpoint_file" >&2
    exit 1
  fi
done

git --literal-pathspecs commit --only -m "WIP: [description of current state]

Progress checkpoint - work in progress
Not ready for review or merge

Current state:
- [What's completed]
- [What's in progress]
- [What's next]

Co-Authored-By: Claude Sonnet 4.6 <noreply@anthropic.com>" -- "${CHECKPOINT_FILES[@]}" || exit 1
```

If Git refuses the checkpoint, report the failure and keep the work available
for retry.

**Option B: Task-based checkpoint (preferred for tracking)**

Create checkpoint task with detailed state:

```javascript
TaskCreate({
  subject: "Checkpoint: [Brief description]",
  description: `
📍 CHECKPOINT: ${new Date().toISOString()}

Completed:
✓ [Task 1]
✓ [Task 2]

In Progress:
⚙️ [Current task with details]

Next Steps:
- [ ] [Next task 1]
- [ ] [Next task 2]
- [ ] [Next task 3]

Context:
- Branch: ${branchName}
- Last commit: ${lastCommit}
- Files changed: ${filesChanged}
  `,
  activeForm: "Checkpoint saved"
})
```

#### Step 3: Update Existing Tasks

Mark completed tasks as done:

```javascript
// For each completed task
TaskUpdate({
  taskId: "[task-id]",
  status: "completed"
})
```

Mark current task as in_progress:

```javascript
TaskUpdate({
  taskId: "[current-task-id]",
  status: "in_progress"
})
```

#### Step 4: Provide Resume Instructions

```markdown
✅ Progress saved!

To resume this work:
1. Run: git checkout [branch-name]
2. View tasks: TaskList
3. Say: "resume tasks" or "pick up where we left off"

Current state:
- Branch: [branch-name]
- Tasks: [X completed, Y in progress, Z pending]
- Last checkpoint: [timestamp]
```


### 3. Resuming Tasks

When user says "resume tasks" or "pick up where we left off":

#### Step 1: Load Task State

```javascript
// Get all tasks
const tasks = TaskList()

// Filter by status
const completed = tasks.filter(t => t.status === 'completed')
const inProgress = tasks.filter(t => t.status === 'in_progress')
const pending = tasks.filter(t => t.status === 'pending')

// Find checkpoint task (if exists)
const checkpoint = tasks.find(t => t.subject.startsWith('Checkpoint:'))
```

#### Step 2: Check Git State

```bash
# Check for WIP commits
git log --oneline -10 | grep WIP

# Check current branch
git branch --show-current

# Check git status
git status
```

#### Step 3: Present Current State

```markdown
📋 **Resuming from last checkpoint**

**Branch:** [branch-name]
**Last checkpoint:** [timestamp from WIP commit or checkpoint task]

**Completed:** (${completed.length} tasks)
${completed.map(t => `✓ ${t.subject}`).join('\n')}

**In Progress:** (${inProgress.length} tasks)
${inProgress.map(t => `⚙️ ${t.subject}`).join('\n')}

**Next Steps:** (${pending.length} tasks)
${pending.map((t, i) => `${i + 1}. [ ] ${t.subject}`).join('\n')}

**Would you like me to:**
1. Continue work?
2. Modify the plan?
3. See more details about current state?
```

#### Step 4: Execute Based on Choice

- If "continue work" → Refresh task state. Resume the only in-progress task if
  it is unblocked, or start the first unblocked pending task if none is in progress:
  ```javascript
  const currentTasks = TaskList()
  const active = currentTasks.filter(t => t.status === 'in_progress')
  if (active.length > 1) {
    console.log('Multiple tasks are in progress. Choose which task to resume.')
    return
  }
  if (active.length === 1) {
    const task = active[0]
    if (task.blockedBy?.length) {
      console.log(`Task ${task.id} is blocked by ${task.blockedBy.join(', ')}.`)
    } else {
      console.log(`Proceeding with: ${task.subject}`)
    }
    return
  }

  const currentPending = currentTasks.filter(t => t.status === 'pending')
  const nextTask = currentPending.find(t => !t.blockedBy?.length)
  if (nextTask) {
    const started = TaskUpdate({ taskId: nextTask.id, status: 'in_progress' })
    if (started?.success === false) {
      throw new Error(`Could not start task ${nextTask.id}.`)
    }
    const verified = TaskList().find(task => task.id === nextTask.id)
    if (verified?.status !== 'in_progress' || verified.blockedBy?.length) {
      throw new Error(`Could not confirm start of task ${nextTask.id}.`)
    }
    console.log(`Proceeding with: ${verified.subject}`)
  } else if (currentPending.length) {
    console.log('All pending tasks are blocked. Resolve their dependencies before continuing.')
  } else {
    console.log('No pending tasks to resume.')
  }
  ```

  Begin work only after the task tool confirms that the same task is in progress
  and has no blockers. If the update or confirmation fails, report it and stop.
  A retry can resume a task whose start was saved before the confirmation failed.
  When several tasks are in progress, ask which one to resume. Refresh that
  exact task and confirm it is still in progress and unblocked before working.

  When every pending task is blocked, report the blockers and stop without
  starting work. Do not remove dependencies to make a task eligible.

- If "modify the plan" → Use AskUserQuestion to understand changes, then update tasks

- If "see more details" → Show git diff, file changes, recent commits, task descriptions


### 4. Proceeding to Next Steps

When user says "proceed to next steps":

#### Step 1: Check Current Task Status

```javascript
const tasks = TaskList()
const currentTask = tasks.find(t => t.status === 'in_progress')

if (currentTask) {
  console.log(`Current task: ${currentTask.subject}`)
  console.log(`Status: ${currentTask.status}`)
}
```

#### Step 2: Complete Current and Move Forward

Check that the current task's work meets its acceptance criteria, or obtain
the user's confirmation that it is complete. Set `confirmedCompletedTaskId`
to that task's ID only when you have completion evidence. If the task is
unfinished or its state is uncertain, resume it or report what blocks it.

```javascript
// Completing the current task can unblock a dependent task.
if (currentTask) {
  if (typeof confirmedCompletedTaskId === 'undefined' || confirmedCompletedTaskId !== currentTask.id) {
    throw new Error(`Completion has not been confirmed for task ${currentTask.id}.`)
  }
  const completion = TaskUpdate({
    taskId: currentTask.id,
    status: 'completed'
  })
  if (completion?.success === false) {
    throw new Error(`Could not complete task ${currentTask.id}.`)
  }
}

const refreshedTasks = TaskList()
if (currentTask) {
  if (!refreshedTasks.some(task => task.id === currentTask.id && task.status === 'completed')) {
    throw new Error(`Could not confirm completion of task ${currentTask.id}.`)
  }
  console.log(`✓ ${currentTask.subject}`)
}

const activeTask = refreshedTasks.find(task => task.status === 'in_progress')
if (activeTask) {
  throw new Error(`Task ${activeTask.id} is still in progress. Resume it or report what blocks it.`)
}

const currentPending = refreshedTasks.filter(t => t.status === 'pending')
const nextTask = currentPending.find(t => !t.blockedBy?.length)

if (nextTask) {
  // Mark as in progress
  const started = TaskUpdate({
    taskId: nextTask.id,
    status: 'in_progress'
  })
  if (started?.success === false) {
    throw new Error(`Could not start task ${nextTask.id}.`)
  }
  if (!TaskList().some(task => task.id === nextTask.id && task.status === 'in_progress' && !task.blockedBy?.length)) {
    throw new Error(`Could not confirm start of task ${nextTask.id}.`)
  }
  console.log(`\n⚙️ ${nextTask.subject}`)
  console.log(`\nProceeding with: ${nextTask.description}`)
} else if (currentPending.length) {
  for (const task of currentPending) {
    console.log(`Task ${task.id} is blocked by ${task.blockedBy.join(', ')}.`)
  }
} else {
  console.log('No pending tasks to start.')
}
```

#### Step 3: Execute Next Task

Begin work only if the start readback confirms the task is `in_progress` and has no blockers.
If a task update fails or its new status cannot be confirmed, report the failure
and stop. On retry, check the task's latest status and dependencies. Resume an
unblocked `in_progress` task if its work is unfinished. If it is blocked, report
the blockers. Completion still requires evidence that the work is done. If all
pending tasks are blocked, report the blockers and stop.


## Migration from task plan tool (v7.22.x → v7.23.0+)

### For Users with Existing .md Todo Files

If you have existing `.claude/todos.md` or similar files:

#### Option 1: Automatic Migration

```bash
# Run migration script
"${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/migrate-todos.sh"
```

This will:
1. Parse existing .md todo files
2. Convert to TaskCreate calls
3. Preserve task order and status
4. Archive old .md files to `.claude/archived-todos/`

#### Option 2: Manual Migration

For each todo item in your .md file:

```markdown
<!-- Old format in todos.md -->
- [ ] Implement user authentication
- [x] Set up database
- [ ] Create API endpoints
```

Convert to:

```javascript
// New format using native tasks
TaskCreate({
  subject: "Implement user authentication",
  description: "Create auth system with JWT tokens",
  activeForm: "Implementing authentication"
})

TaskCreate({
  subject: "Set up database",
  description: "Configure PostgreSQL and run migrations",
  activeForm: "Setting up database"
})
// Mark as completed since it was [x]
TaskUpdate({ taskId: "...", status: "completed" })

TaskCreate({
  subject: "Create API endpoints",
  description: "Build REST API for user operations",
  activeForm: "Creating API endpoints"
})
```

### Backward Compatibility

**Opt-out for users who prefer old system:**

Create `.claude/claude-octopus.local.md` with:

```yaml
use_native_tasks: false

# Claude Octopus Local Configuration

This project uses legacy task plan tool tool instead of native Task management.
```

When `use_native_tasks: false`, skill falls back to task plan tool behavior.


## Integration with Other Skills

### With skill-finish-branch

```
User: "save progress and prepare for PR"

1. Use skill-task-management to checkpoint (create tasks for current state)
2. Then use skill-finish-branch to prepare PR
```

### With flow-develop

```
User: "add implementation of auth system to todos"

1. Use skill-task-management to add high-level task
2. Use flow-develop to break down and implement
3. Update tasks as work progresses
```

### With skill-debug

```
User: "checkpoint this, I found a bug"

1. Use skill-task-management to save current progress (checkpoint task)
2. Use skill-debug to investigate the bug
3. Return to saved checkpoint after fix
```


## Best Practices

### 1. Clear Task Subjects and Descriptions

**Good task:**
```javascript
TaskCreate({
  subject: "Implement token refresh with 15-minute expiration",
  description: `
Create token refresh endpoint that:
- Validates refresh token from secure HTTP-only cookie
- Issues new access token with 15min expiry
- Rotates refresh token for security
- Returns 401 if refresh token invalid/expired

Dependencies: OAuth provider setup must be complete
  `,
  activeForm: "Implementing token refresh logic"
})
```

**Poor task:**
```javascript
TaskCreate({
  subject: "Do auth stuff",
  description: "Fix things",
  activeForm: "Working"
})
```

### 2. Use Task Dependencies

For tasks with prerequisites:

```javascript
// First task
TaskCreate({
  subject: "Set up OAuth provider configuration",
  description: "Configure Auth0 application settings",
  activeForm: "Configuring OAuth provider"
})

// Dependent task
TaskCreate({
  subject: "Implement token refresh endpoint",
  description: "Create /auth/refresh endpoint",
  activeForm: "Implementing refresh endpoint",
  addBlockedBy: ["1"]  // Blocked by task #1
})
```

### 3. Context Preservation in Checkpoints

When checkpointing, always include:
- What's completed (prevents re-doing work)
- What's in progress (enables quick resume)
- What's next (provides clear path forward)
- Why decisions were made (preserves reasoning)

Example checkpoint task:

```javascript
TaskCreate({
  subject: "Checkpoint: Auth implementation 70% complete",
  description: `
📍 CHECKPOINT: 2026-02-03T14:30:00Z

Completed:
✓ OAuth provider configuration (Auth0)
✓ Token exchange endpoint (/auth/login)
✓ User session middleware

In Progress:
⚙️ Token refresh logic (70% done)
  - Validation complete
  - Token rotation TODO
  - Cookie handling TODO

Next:
- [ ] Complete token rotation logic
- [ ] Add logout endpoint
- [ ] Add session expiration handling
- [ ] Write integration tests

Branch: feature/auth-system
Last commit: abc123f "Add session middleware"

Decisions Made:
- Using Auth0 (rationale: enterprise-grade, handles complexity)
- 15-minute access token expiry (security vs UX balance)
- HTTP-only cookies for refresh tokens (XSS protection)
  `,
  activeForm: "Checkpoint saved"
})
```


## Common Patterns

### Pattern 1: End-of-Day Checkpoint

```
User: "save progress, I'm done for today"

Action:
1. Create WIP commit with current state
2. Create checkpoint task with completed/pending breakdown
3. Mark in-progress tasks with current status
4. Provide resume instructions for tomorrow
```

### Pattern 2: Context Switch

```
User: "checkpoint this, need to work on something else"

Action:
1. Save current branch state (WIP commit)
2. Create checkpoint task with detailed context
3. Mark current task as pending (will resume later)
4. Ready for resume when user returns
```

### Pattern 3: Collaboration Handoff

```
User: "save progress for Claude to pick up"

Action:
1. Create comprehensive checkpoint task
2. Document all context and decisions
3. Mark in-progress tasks with current state
4. Ensure new session can load task state and resume seamlessly
```


## Red Flags - Don't Do This

| Action | Why It's Wrong |
|--------|----------------|
| Checkpoint without documenting context | Next session won't know what was happening |
| Skip WIP commit for code changes | Lose work if something breaks |
| Generic "proceed to next" without checking TaskList | Might skip incomplete work |
| Vague task subjects/descriptions | Unclear what needs to be done |
| Resume without showing TaskList state | User doesn't know where they are |
| Create tasks without activeForm | No progress indication in UI |


## Quick Reference

| User Intent | Skill Action | Tool Used |
|-------------|--------------|-----------|
| "add to todos" | Gather details, create task | TaskCreate |
| "save progress" | Create a checkpoint task. Create a WIP commit when requested. | TaskCreate, git |
| "resume tasks" | Load task state, show status, ask direction | TaskList |
| "proceed to next" | Complete current, start next | TaskUpdate |
| "checkpoint this" | Create detailed checkpoint task | TaskCreate |


## Task Status Workflow

```
pending → in_progress → completed
                ↓
              deleted (if no longer needed)
```

**Best practices:**
- Create tasks in `pending` state
- Mark `in_progress` when starting work
- Mark `completed` only when fully done
- Use `deleted` for cancelled/obsolete tasks


## The Bottom Line

```
Task management → Clear state + Easy resume + Native UI
Otherwise → Lost context + Duplicate work + No visibility
```

**Track everything. Checkpoint frequently. Resume seamlessly. Use native tools.**


## Example: Full Workflow

```javascript
// User: "add implementing auth to my todos"

// Step 1: Create main task
TaskCreate({
  subject: "Implement user authentication system",
  description: `
Build complete auth system with:
- OAuth 2.0 (Auth0 provider)
- JWT token management
- Refresh token rotation
- Session middleware
- Logout functionality
  `,
  activeForm: "Planning authentication implementation"
})

// User works on it...

// User: "save progress for tomorrow"

// Step 2: Create checkpoint
TaskCreate({
  subject: "Checkpoint: Auth implementation in progress",
  description: `
📍 Checkpoint: 2026-02-03T18:30:00Z

Completed:
✓ OAuth configuration
✓ Login endpoint

In Progress:
⚙️ Token refresh (50%)

Next:
- [ ] Complete refresh logic
- [ ] Add logout
- [ ] Write tests

Branch: feature/auth
Commit: abc123f
  `,
  activeForm: "Checkpoint saved"
})

// Step 3: Update main task status
TaskUpdate({
  taskId: "1",
  status: "in_progress"
})

// User: "resume tasks" (next day)

// Step 4: Load and present state
const tasks = TaskList()
// Present: "You have 1 in_progress task, last checkpoint 2026-02-03T18:30:00Z"
// Show details from checkpoint task

// User: "continue"

// Step 5: Resume work
const currentTask = tasks.find(t => t.status === 'in_progress')
// Begin working on token refresh where they left off
```
