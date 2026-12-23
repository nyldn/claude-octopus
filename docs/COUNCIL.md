# Council evidence

## Check your roster

Run `/octo:preflight` before a council to check the providers you configured.
When the council provider roster is pinned, preflight checks those seats,
including Claude, and names any seat that is not ready. An unset roster or
`auto` keeps the usual detection behavior. See the
[preflight configuration](../commands/preflight.md). A seat without local
provider detection is reported as not checked.

A sandbox can hide a valid keychain login, network access or files outside
the workspace. Preflight now reports this limitation. Re-run it outside the
sandbox before treating the provider as unauthenticated. A successful local
check still does not prove account entitlement or remaining quota.

## Concurrent seats

Advice, critique and revision phases run up to four seats at once, with one call
per provider. The scheduler scans the roster for an eligible provider when a
slot opens. Usage reservations follow admission order before dispatch; queued
seats consume no calls. Seats for the same provider retain roster order. Each
phase still waits for every selected seat before applying its existing quorum,
grounding and dissent checks.

| Environment variable | Default | Effect |
| --- | --- | --- |
| `OCTOPUS_COUNCIL_MAX_PARALLEL` | `4` | Maximum concurrent seats, also capped by explicit `MAX_PARALLEL` overrides |
| `OCTOPUS_COUNCIL_PROVIDER_MAX_PARALLEL` | `1` | Maximum concurrent calls to each provider |
| `OCTOPUS_COUNCIL_MAX_PARALLEL_<PROVIDER>` | Inherits provider limit | Override for one provider, for example `OCTOPUS_COUNCIL_MAX_PARALLEL_CODEX=2` |

Set `OCTOPUS_COUNCIL_MAX_PARALLEL=1` for serial dispatch. Existing projected-cost
limits and the aggregate deadline apply across workers. Partial responses and
failed-seat diagnostics remain in the run directory after cancellation.

## Wait for the current round

`scripts/helpers/council-wait.sh --run-dir DIR` waits for one exact run and
prints its `summary.json` path. Exit 0 means the artifacts are ready; read the
summary to distinguish success, partial results and failure.

If you ask the Council verdict starter to interpret a result, pass that run's
`summary.json` path. It reads the selected run and its seat files even if
another run finished later.

For repeated rounds, use `--pool DIR --supersede-key KEY` to follow the latest
matching round across session pools. Different runs created in the same UTC
second across session pools are ambiguous: the wait times out with exit 2, and
repeating it does not resolve the tie. Select the intended run with `--run-dir`.
A round already finished when first seen
is held until the invocation's `--settle SECONDS` window ends, default 60,
with the window capped at the timeout minus one polling interval. For example,
`--settle 60 --timeout 10` uses an eight-second window at the default two-second
interval. A round observed running returns when it finishes.
`--since EPOCH` filters creation seconds and skips that hold. An earlier round
created in the same second can still match and return before the new round
appears. Use `--run-dir` when one exact run matters.

The foreground timeout defaults to 570 seconds. Exit 2 means the wait timed out
and the Council round may still be running; repeat the wait to continue.
`--background` removes that bound for a caller running the helper as a background
task. Do not combine it with `--timeout`.

## Provide review evidence

Council file access depends on the provider and dispatch transport. Consultative
CLI seats run in a disposable working-tree copy and can inspect project files
present there. A tracked relative path such as `./src/service.ts` can therefore
be reviewed without inline context when that seat has file tools. File-tool
availability and permission enforcement follow the selected transport.

Pass a readable file with `--context-file` to give every seat the same artifact
bytes without depending on file tools or workspace visibility. Repeat the flag
for each artifact. Council includes its contents in every seat's prompt as
untrusted data. This is useful for artifacts absent from the copied workspace
and seats without file tools.

```text
/octo:council --goal review --context-file ./src/service.ts "Review ./src/service.ts"
```

## Missing artifact context

Council warns before the advice phase when the task names a supported artifact
path and no context file was supplied. Supported forms include `/tmp/plan.md`,
`~/plans/review.diff`, `./src/service.ts`, and `../docs/design.md`. Bare filenames
such as `package.json` and prose without a supported path pass silently. The
check recognizes path text; it does not test whether that path exists, whether
it is present in a copied workspace, or whether the selected seat can read it.
It can warn about a tracked-file review that a CLI seat could perform.

Set `OCTOPUS_COUNCIL_REQUIRE_CONTEXT=1` in the runner environment to return exit
code 2 instead of warning. Strict mode enforces an inline-context policy and can
reject an otherwise workable tracked-file review. Supplying any context file
suppresses this guard. Include every artifact needed for the review; the guard
does not check that supplied files cover all task references.

## Source quote checks

Council can match distinctive response quotes against bounded source reads.
Injected instruction files do not count as source evidence. Excluded basenames
include `CLAUDE.md`, `AGENTS.md`, `CLAUDE-OCTO.md`, `AGENTS-OCTO.md`, `GEMINI.md`,
`copilot-instructions.md`, `cursor.md`, and `cursorrules.md`, regardless of case
or directory. Existing hidden-path, private-file, symlink and scan limits apply.

By default, a matching source quote is sufficient for the content-match check.
To require a nearby filename mention as well, set
`OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=N` to a positive integer. Unset or
`0` retains the default. Values are capped at the response size limit.

The mention must have a basename reached by the bounded source scan, and one
quote occurrence must fall within `N` characters of that mention. Fenced lines
use their own response offsets. Duplicate source content can match before the
named file; scanning continues within the existing budgets to resolve names.

By default, a short approval is exempt from the grounding check, so a terse
"no findings. VERDICT: APPROVE" counts toward quorum. Set
`OCTOPUS_COUNCIL_REQUIRE_GROUNDED_APPROVE=1` to mark an APPROVE blind when it
has no resolving source `path:line` and no verified quote, at any length.
Citations of documentation files (`.md`, `.mdx`, `.markdown`, `.txt`, `.rst`)
do not count. The rule needs a live evidence root and is skipped in fixture
mode. `summary.json` reports it as `quorum.grounded_approve_required`.

This option tightens the content-match signal. Basename resolution and proximity
do not prove that the quote came from that exact file or that a seat read it.
Validated citations and the council's other grounding paths still apply.

## Citation quote verification

Evidence-path grounding resolves citations relative to the evidence root first.
If the written path is missing, a bare filename or path suffix can resolve when
exactly one eligible file under the root matches, including files in hidden
directories. For example, `pr-watchdog.yml:249` can resolve to
`.github/workflows/pr-watchdog.yml:249`. Nested checkouts with their own `.git`
entry are excluded from suffix matching. Ambiguous repository suffixes remain
unresolved. Line numbers past the end of a file do not validate an evidence-path
entry.

Quote verification checks the written path first, then a uniquely matching
attached context file, then a unique repository suffix. It evaluates ambiguity
separately in the attached context list and the repository index. A unique
context match takes precedence even when the repository suffix is ambiguous;
multiple context matches can still fall back to a unique repository suffix.
Quote matching checks file contents and can succeed despite an out-of-range
cited line number.

An existing unsafe path or directory is rejected before suffix matching, so
a citation cannot silently refer to another file. Direct symlinks to files
inside the evidence root keep their existing behavior.

Council also checks specific code quotes beside `path:line` citations against
the cited files and reviewed diff. A seat whose checked quotes are fabricated
receives `invalid-ungrounded` and cannot count toward approval. An attributed
quote that fails verification also rejects the seat, even if other quotes match.
Direct citation lead-ins include `reads`, `defines` and `declares`, including
the base and past forms of `define` and `declare`. Modifiers such as `reads
exactly` retain attribution within the same clause. Proposal lead-ins still
mark the following quote as a suggestion rather than current source.

The verifier recognizes inline code, backtick or tilde fenced blocks and
blockquotes. Inline code spans use matching backtick-run widths, preserve
embedded runs of other widths and normalize line endings to spaces.
Marker lines with malformed info strings also open a quote block,
matching verdict parsing. Backticks in an info string cannot hide source quotes.
Closing fences must use the opening marker and at least its width;
an unterminated fence extends to the end of the response. Whole-line
inline backticks inside blockquotes are formatting; backticks within source
expressions remain literal. A blockquote counts as one quote unit, including
any inline spans inside it. It checks
removed and added lines from attached diff context and `git diff` against
`OCTOPUS_COUNCIL_DIFF_BASE`, which defaults to `HEAD`. Repository textconv,
external diff drivers, clean/process filters and fsmonitor commands are disabled.
Filter driver names are read within a 64 KiB budget and overridden for the
diff, including drivers selected by `.git/info/attributes` or a configured
attributes file. Failed or oversized configuration lookup, or a driver name
containing `=`, leaves the diff unavailable. Quotes of proposed
code, commands the reviewer ran, unattributed prose, unreadable files or
unresolved paths are unverifiable rather than fabricated. A command explicitly
attributed to source still undergoes verification, including shell-fenced code.
A proposal lead-in can precede its
quote across blank lines; another nonempty line ends that local context.
Explicit negative source claims such as "does not contain" stay unverifiable.
They cannot count as verified source quotations, even if the quoted text exists.
The unattributed-prose exemption covers inline spans and blockquotes. Attributed
prose and code-shaped blockquotes still undergo source verification.
Ordinary sentence punctuation and
dotted names within prose do not make it a code quote. Plain-text spans explicitly
attributed to source still undergo verification. A truncated diff sets
`diff_truncated`; a failed or timed-out Git diff sets `diff_unavailable`.
Unmatched quotes remain unverifiable when diff evidence is incomplete. A plain
evidence directory without a Git worktree has no default diff to check.
Git diff capture stops after 8 MiB plus one truncation byte,
terminates and reaps an oversized producer, and retains a ten-second deadline.
Distinct citations share a sorted path suffix index instead of scanning every
indexed file for each missing path. Directory entries stream within a 50,000-entry
budget. Suffix inference stays unresolved when the index reaches its entry or
depth limit, or a directory cannot be scanned. Direct paths and attached context
files still resolve independently. Only units with specific, checkable variants
bound to a resolving citation consume the 256-unit matching limit. Short inline
identifiers, distant uncited spans and unresolved citations do not count.
`quotes_omitted` reports checkable units beyond that limit.
Any omitted units cause `invalid-ungrounded`, even if
earlier quotes verify. Responses above 1 MiB set `response_oversized` and also
receive `invalid-ungrounded`. Neither limit labels unchecked quotes fabricated.
A crashed or timed-out verifier sets `verification_failed` and rejects the seat
without labeling its quotes fabricated. The whole verifier runs under a fixed
15-second portable process-group budget, including parsing and evidence reads.
Missing supervision also fails closed. Malformed grounding reports reject
the seat. Partial output from a failed verifier is discarded. Without Python,
the prior prose fallback remains available and does not validate evidence.
A multi-line quote can verify as a whole or when two thirds of its specific
lines match, including matches against either side of the diff. Mixed diff fences
must meet that threshold separately for removed and retained or added portions.
Short nonempty portions require a whole-portion match. File headers are paired
before a hunk; `+++` and `---` within hunks or headerless excerpts retain the
source's increment or decrement operators.
Git's `\ No newline at end of file` marker is metadata in diff fences. It neither
counts as quoted source nor consumes a hunk line.
Removed-only diff fences undergo the same fabrication checks. Context-file diff
evidence requires unified hunk headers and stays within their declared line counts;
Markdown rules and bullets outside hunks are not removed source.
Empty context lines emitted by Git's `diff.suppressBlankEmpty` setting consume
one line on each side, only while both sides have remaining hunk capacity.
A match in any cited file or the reviewed diff verifies a quote; exact file
attribution is not proven. These checks cannot establish that a provider read
the source.

Grounding reports retain quote counts and classifications, without copying
provider excerpts into `summary.json`. The `unverified_samples` field remains an
empty array for schema compatibility, including when redaction tools are absent.

Reusing a retained response as the chair requires a fresh contribution record
with `valid-grounded` or `valid-unverified` validation. A prior responded record
for the same persona cannot admit a response that now lacks a verdict or whose
contribution record is unavailable or malformed. Valid reuse preserves response
counts and the non-chair vote.

Preliminary checks may share a cached report. Contribution records always run
verification again, including when cited files, attached context contents or a
resolved diff change without a configuration change. Advice and chair fallback
use each contribution's fresh report for admission, including retained chair
responses, before updating response counts, chair presence or provider and
model-family votes. Votes use the contribution's serialized verdict;
a rejected or unavailable record cannot contribute to quorum. Verification and
evidence digest collection use separate reads, so the record is not an atomic snapshot.
Keep review evidence unchanged while council validates and records responses.

Rejected dispatched chair fallbacks retain their contribution record, grounding
report and response while trying the next fallback. They cannot establish chair
presence or increase response counts. Failed-attempt diagnostics remain available
for rejected fallbacks, including when the last retry exits zero.

Evidence-rejected advice seats retain `blind` status and remain in
`quorum.blind_seats`, but their warning reports a grounding verification failure.
Inspect `seats[].contribution.grounding` and the response for verifier failures,
verification limits or unverified source quotes. Provider mode/model and file-read
guidance applies to other blind seats.

For a committed change, set `OCTOPUS_COUNCIL_DIFF_BASE` to the reviewed base
in the runner environment, or attach the reviewed diff with `--context-file`.
The default `HEAD` covers uncommitted working-tree changes. Council accepts
general review tasks, so it cannot infer a committed review's base from the task
text. For example, attach a diff produced against the intended base:

```bash
git diff --no-ext-diff --no-textconv origin/main -- > /tmp/reviewed.diff
```

```text
/octo:council --goal review --context-file /tmp/reviewed.diff "Review the attached change"
```

Counts appear in each seat's `grounding` object in `summary.json`. Set
`OCTOPUS_COUNCIL_QUOTE_VERIFY=0` to disable citation quote verification.

## Bounded seat reading

Seat prompts tell seats to read only the files and diffs named in the task or
supplied by the council, plus a file they cite when they open it to check a
specific finding. They are told not to list, search or explore the rest of the
repository. The instruction follows the task and role fields and precedes the
research, attached files, and peer responses. Set
`OCTOPUS_COUNCIL_BOUNDED_READING=0` to remove it.

## Token usage and cost

Claude and Codex seats report their real token usage. When a council runs,
Claude seats use `--output-format json` and Codex seats use `--json`. The
council turns that output back into the answer text and appends one line per
dispatch to `usage.jsonl` in the run directory.

`summary.json` reports:

- `usage.total`: dispatches, `input_tokens`, `cache_read_tokens`,
  `cache_write_tokens`, `output_tokens`, `reasoning_tokens`, `cost_usd` and
  `cost_complete`.
- `usage.by_phase`: the same totals for advice, critique, revision and chair
  synthesis.
- `usage.dispatches`: each recorded dispatch.
- `seats[].usage`: the totals for that seat's persona across all phases.

Some models charge more for a request above an input limit. Codex reports only
a total for each turn. When a total, including cached input, is above the
limit, the seat is first recorded at the lower rate. The council's summary then
reads the size of each request from the session file in `CODEX_HOME` (`~/.codex`
by default). The lower rate stays if the seat ran more than one turn, or if the
file is missing, takes over 5 seconds to read or does not match the total. In that
case `cost_source` is `estimated-list-price-minimum` and `cost_complete` is `false`.

`input_tokens` excludes cache reads and writes. For Codex, `reasoning_tokens`
is included in `output_tokens`.
Claude reports its own `total_cost_usd`. Codex cost is estimated from list
prices, using each model's listed cached-input rate, or a tenth of the input
price when none is listed. Set `OCTOPUS_CODEX_CACHED_INPUT_RATIO` to use a fixed
share of the input price instead. Antigravity seats do not report usage, so
the round total does not include them. Set `OCTOPUS_COUNCIL_SEAT_USAGE=0` to run
seats with plain text output.

## Claude seat prompt caching

Set `OCTOPUS_COUNCIL_CLAUDE_USER_SETTINGS=0` to opt eligible native Claude seats
into prompt cache isolation. If the user settings file is absent or contains
only plugin and marketplace settings, Council adds
`--setting-sources project,local` and `--strict-mcp-config`. This can exclude
user plugins, their hooks, and configured MCP servers. Leave the setting unset
if your seats rely on those integrations. Explicit settings-source and MCP
arguments take precedence.

Council keeps user settings when the file contains environment variables,
credential helpers, permission rules, hooks, or any other settings it cannot
safely exclude. Claude seats launched under a Codex host still follow that
host's project/local settings policy.

## Chair fallback

When the chair's answer is rejected, the council tries synthesis-capable
personas in order. For each persona, it checks for an accepted advice response
before dispatching that persona with the same prompt and evidence. A successful
dispatch can finish the search before a later response would be reused. The
default limit is one new dispatch per run. Set
`OCTOPUS_COUNCIL_CHAIR_FALLBACK_MAX` to change the limit. A value of 0 disables
new dispatches, and 5 permits up to five. `summary.json` reports the count as
`quorum.chair_fallback_attempts`.

## Failed provider diagnostics

A failed council seat retains redacted diagnostics in `stderr/<seat>.log`.
Its `summary.json` record names the failure code, detail and diagnostic file.
Failed retries retain earlier attempt evidence; an accepted response removes
the diagnostic capture.

Failed synchronous provider calls also log a redacted stdout tail. This keeps
errors such as "Not logged in" visible when a CLI writes warnings to stderr
and its actual error to stdout. `OCTOPUS_SYNC_FAILURE_OUTPUT_TAIL_BYTES` sets
the tail length, with a default of 2000 bytes. Accepted values are decimal
integers from 1 through 65536 without a sign or leading zeroes. Invalid values
use the default. Disallowed control bytes are removed before redaction, preserving
tabs, carriage returns and newlines. Redaction and credential checks run before
truncation; their failure omits provider output from the log. The same checks protect stderr
diagnostics and the whole seat-failure record, including provider-derived reasons.
The logger preserves literal backslashes in messages after
certification, so provider text cannot introduce control bytes through escape
interpretation.
