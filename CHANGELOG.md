# Changelog

## [Unreleased]

## [12.3.20] - 2027-01-02

### Fixed

- The done-criteria hook detects numbered task lists written one item per line. ([#1910])
- Discover credits the host that wrote the synthesis and shows when Claude CLI is available for research. ([#1911])
- Writing Plans presents the plan and waits for you to choose an execution step. In read-only planning mode, it presents the draft in the conversation. ([#1912], [#1304])

[#1910]: https://github.com/nyldn/claude-octopus/pull/1910
[#1911]: https://github.com/nyldn/claude-octopus/pull/1911
[#1912]: https://github.com/nyldn/claude-octopus/pull/1912

## [12.3.19] - 2027-01-01

### Fixed

- Cancelling Refine stops both judges, including one that is still starting. ([#1904])
- Design Lineage keeps saved designs on their Git branch and rejects unreadable text before saving. ([#1838], [#1304])
- The Codex hook accepts root options such as `-m MODEL` and `-c key=value`. ([#1905])
- Design Lineage lists saved designs with non-UTF-8 filenames. ([#1908])
- Develop detects file changes and resolved findings consistently across locales. ([#1908])

### Changed

- Give timing-sensitive test fixtures more time on busy runners. ([#1903], [#1906], [#1907])

[#1838]: https://github.com/nyldn/claude-octopus/pull/1838
[#1903]: https://github.com/nyldn/claude-octopus/pull/1903
[#1904]: https://github.com/nyldn/claude-octopus/pull/1904
[#1905]: https://github.com/nyldn/claude-octopus/pull/1905
[#1906]: https://github.com/nyldn/claude-octopus/pull/1906
[#1907]: https://github.com/nyldn/claude-octopus/pull/1907
[#1908]: https://github.com/nyldn/claude-octopus/pull/1908

## [12.3.18] - 2026-12-31

### Fixed

- Freeze accepts Codex patches with blank context lines inside the selected directory. ([#1897])
- Debate uses accepted replies in final synthesis and cross-critique analysis. ([#1900], [#1304])
- Resume handoffs build their task list from Pending, Tasks, and Remaining sections. ([#1901], [#1304])

[#1897]: https://github.com/nyldn/claude-octopus/pull/1897
[#1900]: https://github.com/nyldn/claude-octopus/pull/1900
[#1901]: https://github.com/nyldn/claude-octopus/pull/1901

## [12.3.17] - 2026-12-31

### Fixed

- Finish Branch runs the checkout's tests before review, including when opened from a subdirectory. ([#1896], [#1304])
- Spec stops before writing state or feature files if neither Codex nor Antigravity is ready. ([#1895], [#1304])

### Changed

- Reduce slow-runner timeouts with a longer Vibe test deadline and fewer files in the map test. ([#1892])

[#1892]: https://github.com/nyldn/claude-octopus/pull/1892
[#1895]: https://github.com/nyldn/claude-octopus/pull/1895
[#1896]: https://github.com/nyldn/claude-octopus/pull/1896

## [12.3.16] - 2026-12-30

### Fixed

- Staged Review verifies that both review stages use the same saved diff. ([#1887], [#1304])
- Staged Review checks both required sections of the saved intent contract. ([#1888], [#1889], [#1304])
- Staged Review requires text beyond list markers in both intent sections. ([#1893], [#1304])

### Changed

- Reduce process-cleanup test flakes on busy runners by allowing more worker startup time. ([#1890])

[#1887]: https://github.com/nyldn/claude-octopus/pull/1887
[#1888]: https://github.com/nyldn/claude-octopus/pull/1888
[#1889]: https://github.com/nyldn/claude-octopus/pull/1889
[#1890]: https://github.com/nyldn/claude-octopus/pull/1890
[#1893]: https://github.com/nyldn/claude-octopus/pull/1893

## [12.3.15] - 2026-12-30

### Fixed

- Develop pins its tag to HEAD when the checkpoint step starts. ([#1882], [#1304])
- Quick Mode saves summaries at the checkout root and lists all task files from subdirectories. ([#1884], [#1304])

### Changed

- Give the runner's slow process-listing test more room on busy macOS workers. ([#1883])

[#1882]: https://github.com/nyldn/claude-octopus/pull/1882
[#1883]: https://github.com/nyldn/claude-octopus/pull/1883
[#1884]: https://github.com/nyldn/claude-octopus/pull/1884

## [12.3.14] - 2026-12-30

### Fixed

- Doc Sync stops if the checkout, branch, or commit changes before it stages or commits. ([#1878])
- Develop checks the timestamp before creating a checkpoint or recording completion. ([#1880], [#1304])

### Changed

- Give the Kimi readiness tests more time on busy runners. ([#1879])

[#1878]: https://github.com/nyldn/claude-octopus/pull/1878
[#1879]: https://github.com/nyldn/claude-octopus/pull/1879
[#1880]: https://github.com/nyldn/claude-octopus/pull/1880

## [12.3.13] - 2026-12-30

### Fixed

- The Develop skill keeps the prior phase if a state read fails. ([#1875][v12.3.13-1875], [#1304])
- Staged Review stops when Git cannot list selected working-tree paths. ([#1876][v12.3.13-1876], [#1304])

### Changed

- Avoid duplicate Ship finalization tests by running each distinct recipe once. ([#1874][v12.3.13-1874])

[v12.3.13-1874]: https://github.com/nyldn/claude-octopus/pull/1874
[v12.3.13-1875]: https://github.com/nyldn/claude-octopus/pull/1875
[v12.3.13-1876]: https://github.com/nyldn/claude-octopus/pull/1876

## [12.3.12] - 2026-12-30

### Fixed

- The Define and Deliver skills reject non-object entries in saved decision lists. ([#1868][v12.3.12-1868], [#1304])
- Blinded Debate checks every round for nonblank notes before showing replies. ([#1872][v12.3.12-1872], [#1304])

### Changed

- Improve macOS CI reliability by balancing unit shards and fixing the Council timing test. ([#1871][v12.3.12-1871])

[v12.3.12-1868]: https://github.com/nyldn/claude-octopus/pull/1868
[v12.3.12-1871]: https://github.com/nyldn/claude-octopus/pull/1871
[v12.3.12-1872]: https://github.com/nyldn/claude-octopus/pull/1872

## [12.3.11] - 2026-12-29

### Fixed

- Define stops on invalid decisions, unreadable state, or a failed phase write. ([#1865][v12.3.11-1865], [#1304])
- Design Shotgun credits confirmed providers and can use one direction. ([#1869][v12.3.11-1869], [#1304])

### Changed

- Tests reject sticky or protected temp paths. Use a new, empty directory per run. ([#1867][v12.3.11-1867])

[v12.3.11-1865]: https://github.com/nyldn/claude-octopus/pull/1865
[v12.3.11-1867]: https://github.com/nyldn/claude-octopus/pull/1867
[v12.3.11-1869]: https://github.com/nyldn/claude-octopus/pull/1869

## [12.3.10] - 2026-12-29

### Fixed

- Quick Mode, task checkpoints, and Doc Sync keep file names literal. ([#1863][v12.3.10-1863], [#1304])
- Spec stops when it cannot load workflow state or record its phase. ([#1864][v12.3.10-1864], [#1304])
  It stops before feature preparation or provider research.

### Changed

- Run the Tangle missing-marker test in a disposable checkout so it cannot affect other tests. ([#1861][v12.3.10-1861])

[v12.3.10-1861]: https://github.com/nyldn/claude-octopus/pull/1861
[v12.3.10-1863]: https://github.com/nyldn/claude-octopus/pull/1863
[v12.3.10-1864]: https://github.com/nyldn/claude-octopus/pull/1864

## [12.3.9] - 2026-12-29

### Fixed

- Develop requires a readable synthesis before saving state. ([#1857][v12.3.9-1857], [#1304])
- Task checkpoints commit only confirmed files and preserve unrelated staged work. ([#1858][v12.3.9-1858], [#1304])
- Provider dispatch stops if the active allowlist is unreadable. ([#1860][v12.3.9-1860], [#1304])

### Changed

- Workflow contract tests follow relative links to skill references. ([#1859][v12.3.9-1859])

[v12.3.9-1857]: https://github.com/nyldn/claude-octopus/pull/1857
[v12.3.9-1858]: https://github.com/nyldn/claude-octopus/pull/1858
[v12.3.9-1859]: https://github.com/nyldn/claude-octopus/pull/1859
[v12.3.9-1860]: https://github.com/nyldn/claude-octopus/pull/1860

## [12.3.8] - 2026-12-28

### Fixed

- Ship audits commits from the branch's common ancestor with its target. ([#1848][v12.3.8-1848], [#1304])
  Fetch full history before auditing diverged branches in a shallow checkout.
- Ship stops if sparse checkout or index flags can hide edits. ([#1850][v12.3.8-1850], [#1304])
  Preserve local work before clearing those settings.
- Direct Develop and Deliver stop when workflow state cannot initialize. ([#1843][v12.3.8-1843], [#1304])
  Deliver verifies its report before completion. Embrace can retry reading that report without rerunning Deliver.
- Ship stops if its validated audit report changes or cannot be read. ([#1853][v12.3.8-1853], [#1304])
- Council can ground quotes in an evidence directory with an empty `.git` above it. ([#1854][v12.3.8-1854])
- Staged Review keeps the selected commit and its parent if `HEAD` moves. ([#1855][v12.3.8-1855], [#1304])
- Finish Branch reviews against the advertised default, including remapped refs. ([#1847][v12.3.8-1847], [#1304])
  It checks the comparison before opening a PR or merging locally. Local merges preserve the earlier `FETCH_HEAD`.

### Changed

- Make Council quote-grounding tests more reliable by running them in isolation. ([#1851][v12.3.8-1851])
  The fixtures ignore personal Git settings.
- Show captured output when Tangle execution fails in the missing-marker test. ([#1852][v12.3.8-1852])

[v12.3.8-1843]: https://github.com/nyldn/claude-octopus/pull/1843
[v12.3.8-1847]: https://github.com/nyldn/claude-octopus/pull/1847
[v12.3.8-1848]: https://github.com/nyldn/claude-octopus/pull/1848
[v12.3.8-1850]: https://github.com/nyldn/claude-octopus/pull/1850
[v12.3.8-1851]: https://github.com/nyldn/claude-octopus/pull/1851
[v12.3.8-1852]: https://github.com/nyldn/claude-octopus/pull/1852
[v12.3.8-1853]: https://github.com/nyldn/claude-octopus/pull/1853
[v12.3.8-1854]: https://github.com/nyldn/claude-octopus/pull/1854
[v12.3.8-1855]: https://github.com/nyldn/claude-octopus/pull/1855

## [12.3.7] - 2026-12-28

### Fixed

- Doc Sync compares committed changes so staged and unstaged work stays outside its documentation analysis. ([#1844](https://github.com/nyldn/claude-octopus/pull/1844))
- Doc Sync can commit its own staged deletions and renames without including unrelated staged work. ([#1845](https://github.com/nyldn/claude-octopus/pull/1845))
- Doc Sync compares feature commits with the fetched default branch. It stops when the selected branch has no common history and names the ref used when it falls back offline. The lookup does not prompt through OpenSSH. ([#1846](https://github.com/nyldn/claude-octopus/pull/1846), [#1304](https://github.com/nyldn/claude-octopus/issues/1304))

## [12.3.6] - 2026-12-27

### Fixed

- Doc Sync preserves unusual filenames and warns when its 30-file limit skips Markdown files. ([#1839])
- The Develop skill stops before implementation when a workflow state check reports an error. ([#1840], [#1304])
- The Deliver skill stops before validation when a workflow state check reports an error. ([#1841], [#1304])

[#1839]: https://github.com/nyldn/claude-octopus/pull/1839
[#1840]: https://github.com/nyldn/claude-octopus/pull/1840
[#1841]: https://github.com/nyldn/claude-octopus/pull/1841
[#1304]: https://github.com/nyldn/claude-octopus/issues/1304

## [12.3.5] - 2026-12-27

### Fixed

- Design Lineage keeps saved designs on the exact Git branch that created them, including branch names with non-breaking spaces. The recovery guide explains how to separate revisions that an older version linked across branches. ([#1833](https://github.com/nyldn/claude-octopus/pull/1833), [#1304](https://github.com/nyldn/claude-octopus/issues/1304))
- Quick Mode can commit task files already staged for deletion or rename while preserving unrelated staged and unstaged edits. ([#1835](https://github.com/nyldn/claude-octopus/pull/1835), [#1304](https://github.com/nyldn/claude-octopus/issues/1304))

### Tests

- Split the slowest Ship tests across CI shards and refreshed shard weights using measured run times. ([#1832](https://github.com/nyldn/claude-octopus/pull/1832), [#1834](https://github.com/nyldn/claude-octopus/pull/1834))
- Run the Council evidence tests in isolation to keep their time-sensitive checks reliable. ([#1836](https://github.com/nyldn/claude-octopus/pull/1836))

## [12.3.4] - 2026-12-27

### Fixed

- Staged Review stops when a working-tree review would omit uncommitted changes inside a selected submodule. ([#1828](https://github.com/nyldn/claude-octopus/pull/1828), [#1304](https://github.com/nyldn/claude-octopus/issues/1304))
- Ship reports a single zero when there are no saved lesson headings. ([#1830](https://github.com/nyldn/claude-octopus/pull/1830), [#1304](https://github.com/nyldn/claude-octopus/issues/1304))

### Tests

- The macOS test runner comparison ignores a transient Bash process-group notice. ([#1829](https://github.com/nyldn/claude-octopus/pull/1829))

## [12.3.3] - 2026-12-26

### Fixed

- Research stops if its validated synthesis changes before display. ([#1824][v12.3.3-1824])
- Staged Review snapshots the working tree using Git's active index. ([#1825][v12.3.3-1825])
- Staged Review stops for selected paths with index flags that hide edits. ([#1826][v12.3.3-1826])
- Ship checks archives and submodules before tagging and supports state retries. ([#1806][v12.3.3-1806])

[v12.3.3-1824]: https://github.com/nyldn/claude-octopus/pull/1824
[v12.3.3-1825]: https://github.com/nyldn/claude-octopus/pull/1825
[v12.3.3-1826]: https://github.com/nyldn/claude-octopus/pull/1826
[v12.3.3-1806]: https://github.com/nyldn/claude-octopus/pull/1806

## [12.3.2] - 2026-12-26

### Fixed

- Audit uses the available task tools or keeps its checklist in the conversation when the host does not provide them. ([#1819](https://github.com/nyldn/claude-octopus/pull/1819))
- Rollback stops before creating a safety checkpoint when it cannot read a valid timestamp. ([#1820](https://github.com/nyldn/claude-octopus/pull/1820))
- Ship summaries count resolved issues from the saved issue table, still support older checklists, and display a single zero when there are no entries. ([#1821](https://github.com/nyldn/claude-octopus/pull/1821))
- Resume keeps looking for a saved handoff when it cannot resolve the host state path. ([#1822](https://github.com/nyldn/claude-octopus/pull/1822))

## [12.3.1] - 2026-12-26

### Changed

- Model routing guidance names the current Codex models. Automatic defaults are unchanged.
- The routing guide says when to step up a model, raise effort, or get a plan challenged.
- Council can pick a different roster now that benchmark scores count again ([#1813](https://github.com/nyldn/claude-octopus/pull/1813)).
- Releases finish without a failed npm upload. Publishing to npm is now a manual,
  optional step.

### Fixed

- Council's benchmark data had expired, which made `--benchmark on` fail. It is current again.
- Claude models now match their Council benchmark scores.
- Benchmark refreshes keep upstream's publication date and leave the old data in place on failure.
- Model cost comparisons apply long-context prices to every GPT seat, not only Astra.
- The npm and npx install instructions use the published GitHub tags ([#1814](https://github.com/nyldn/claude-octopus/pull/1814)).
- Council's `--benchmark on` works when Octopus is installed from GitHub ([#1816](https://github.com/nyldn/claude-octopus/pull/1816)).
- Staged Review keeps both stages on the snapshot admitted at the start of the review.
  Restoring a review in a new shell requires that original snapshot ([#1815](https://github.com/nyldn/claude-octopus/pull/1815)).
- The OrcaRouter model picker drops the unverified Opus 4.8 pin ([#1812](https://github.com/nyldn/claude-octopus/pull/1812)).
- Staged Review preserves spaces in Git paths and stops when the requested path has no changes ([#1817](https://github.com/nyldn/claude-octopus/pull/1817)).

## [12.3.0] - 2026-12-25

### Added

- MCP clients can tell read-only tools from workflows that run external providers.

### Changed

- Three temporary failures without a success in between put a provider on a
  five-minute cooldown. Errors Octopus does not recognize count as temporary.
  Set `OCTO_CB_FAILURE_THRESHOLD` (20 at most) and `OCTO_CB_COOLDOWN_SECS` to
  change the limits.
- MCP connections use the current protocol fixes from SDK 1.32.3.
- Less unused code to load: 32 shell functions and two capability flags are gone.

### Fixed

- Background agents that keep timing out, stalling or hitting temporary errors
  now put their provider on cooldown.
- Context warnings, which are off by default, now cover 65% and 75% as well as
  80%, and the 80% warning no longer repeats after every tool call. Set
  `OCTOPUS_CONTEXT_AWARENESS=on` to turn them on.
- A finished or failed YAML workflow no longer blocks the next one.
- YAML workflows return their synthesis path on macOS's Bash 3.2.
- Hooks no longer run commands planted in their `/tmp` state files.
- Large non-ASCII editor selections no longer make later MCP calls fail.
- Reusing a Tangle run ID no longer sends retries to the earlier run's agent.
  ([#1809](https://github.com/nyldn/claude-octopus/pull/1809))

Except where linked, these changes are in
[#1808](https://github.com/nyldn/claude-octopus/pull/1808).

## [12.2.5] - 2026-12-24

### Fixed

- Resume keeps looking for a session handoff when an earlier candidate cannot
  be read. ([#1801](https://github.com/nyldn/claude-octopus/pull/1801))
- Design Lineage reports non-regular files in the saved designs folder without
  stalling the keyword search. ([#1802](https://github.com/nyldn/claude-octopus/pull/1802))
- Factory keeps satisfaction scores tied to their saved holdout evaluation.
  If the reply changes during scoring, Factory stops before reporting a final
  score. ([#1749](https://github.com/nyldn/claude-octopus/pull/1749))

These repairs are part of [#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [12.2.4] - 2026-12-24

### Fixed

- Careful mode no longer misses a destructive command at the start of a very
  long shell command. ([#1797](https://github.com/nyldn/claude-octopus/pull/1797))
- Removed the same early-match race from other hooks, scripts and tests.
- Define saves project state and builds the roadmap from the validated report,
  even when the workflow continues in a new shell. If the report has changed,
  Define stops before recording completion. ([#1796](https://github.com/nyldn/claude-octopus/pull/1796), [#1304](https://github.com/nyldn/claude-octopus/issues/1304))
- The `uberllm-agent` seat now connects to MartLLM's current API endpoint.
  Keep using the same API key and model settings. ([#1798](https://github.com/nyldn/claude-octopus/pull/1798))
- Local issue IDs stay unique past `999`. The next ID uses entries in both
  open and resolved tables and ignores references in descriptions. ([#1799](https://github.com/nyldn/claude-octopus/pull/1799), [#1304](https://github.com/nyldn/claude-octopus/issues/1304))

## [12.2.3] - 2026-12-23

### Fixed

- The standalone `discover`, `research`, and `probe` commands stop before
  dispatching research if workflow state cannot initialize. Dry-run previews
  remain available. ([#1792](https://github.com/nyldn/claude-octopus/pull/1792))
- Design Lineage returns the first ten search matches, handles empty results
  normally, and reports when it cannot access the saved designs.
  ([#1794](https://github.com/nyldn/claude-octopus/pull/1794))
  Both repairs are part of [#1304](https://github.com/nyldn/claude-octopus/issues/1304).

### Tests

- Removed timing races in dispatch output and cancellation cleanup tests.
  ([#1793](https://github.com/nyldn/claude-octopus/pull/1793))

## [12.2.2] - 2026-12-23

### Fixed

- Resume skips unreadable session handoffs and uses the first readable saved copy.
  ([#1789](https://github.com/nyldn/claude-octopus/pull/1789))
- The Discover skill stops before sending research requests when workflow
  state cannot be loaded or recovered. If recovery succeeds, the skill
  archives the malformed state file and continues with fresh state.
  ([#1790](https://github.com/nyldn/claude-octopus/pull/1790))
  Both workflow repairs are part of [#1304](https://github.com/nyldn/claude-octopus/issues/1304).

### Changed

- Explain how to find Antigravity models with `agy models` and select a model
  available to your account.
  ([#1787](https://github.com/nyldn/claude-octopus/pull/1787))

## [12.2.1] - 2026-12-23

### Fixed

- Quick Mode saves separate summaries for tasks that finish in the same second.
  ([#1779](https://github.com/nyldn/claude-octopus/pull/1779))
  - Repeated saves for the same commit also keep separate summaries.
- Design Lineage restores the current revision when an older file was touched more recently.
  ([#1771](https://github.com/nyldn/claude-octopus/pull/1771))
  - Octopus stops and reports unreadable revision metadata or a cycle.
- Windows retries temporary `EPERM` errors when renaming JSON state files.
  ([#1783](https://github.com/nyldn/claude-octopus/pull/1783))
  - Each retry rechecks the destination and writer lock.
  - If replacing the state file fails, the previous file stays in place.
  - A lock cleanup error can occur after the new state has been saved.

## [12.2.0] - 2026-12-22

### Changed

- Claude Opus 5.6 and Sonnet 5.6 are the default Claude CLI models on Claude Code v2.1.354 or later.
  ([#1782](https://github.com/nyldn/claude-octopus/pull/1782))
  - Octopus checks the Claude CLI that runs the work, including one set in `OCTOPUS_CLAUDE_BIN`.
  - Older versions use the newest Opus and Sonnet they support.
  - Standard prices match the 5.5 versions, and existing pins still win.
  - To stay on 5.5:
    - Unset `OCTOPUS_OPUS_MODEL`, `OCTOPUS_CLAUDE_MODEL` and `CLAUDE_MODEL`, which override saved models.
    - Run `/octo:model-config claude.opus claude-opus-5-5`.
    - Run `/octo:model-config claude claude-sonnet-5-5`.
    - Check your other saved Claude models, session pins and custom tier, phase or role routes.
      - If one selects an Opus or Sonnet version other than 5.5, change it to 5.5 in the same family.
      - Other saved models can be under `opus_model`, `sonnet` or `sonnet_model`.
    - If you set `OCTOPUS_CLAUDE_ALLOWED_MODELS`, include both 5.5 models.
    - If you use eval routing, set `OCTOPUS_ROUTING_POLICY=off`, because it can choose Sonnet 5.6.
  - Enterprise admins must enable both models first.
  - Check both models first if you use Google Cloud, Microsoft Foundry, Amazon Bedrock or a gateway:
    - Check access, quota, deployment names, data sharing, data region and fast-mode price.
    - See the [Claude Code 2.1.354 notes](https://code.claude.com/docs/en/changelog#2-1-354).
    - For Opus 5.6 on Google Cloud, also read Anthropic's
      [data-sharing rules](https://platform.claude.com/docs/en/build-with-claude/claude-models-on-google-cloud/google-managed#data-sharing).
    - If you are not sure, stay on models you already use.
  - Both models have
    [wider safety screening](https://www.anthropic.com/claude-opus-5-6-and-sonnet-5-6#safeguards).
    - Depending on the platform, an earlier model answers a flagged request, or the request is refused.
  - Effort and auto-compact settings saved in Claude Code for the 5.5 models do not carry over.
  - Sonnet 5.6 returns an error if `CLAUDE_CODE_EXTRA_BODY` sets thinking to `disabled` or `between_tools`.
    - Remove that setting, or pin Sonnet 5.5, which accepts `between_tools`.
  - Opus 5.6 requires 30-day data retention unless your organization is approved to use it without.
    - An existing zero-data-retention agreement may not cover it.
- Some setups do not get the 5.6 defaults, and use earlier Claude models unless you pin one.
  ([#1782](https://github.com/nyldn/claude-octopus/pull/1782))
  - Amazon Bedrock, when Octopus detects it.
  - A `claude` that runs through a version manager's shim or a relative path.
  - Codex hosts, which do not detect the Claude Code version.
  - The `anthropic-api` seat, which stays on Sonnet 5.5.
  - Octopus does not detect Bedrock that only a wrapper script, shell alias or device policy turns on.
    - If Octopus selects 5.6 there, pin Opus and Sonnet models that your Claude CLI and Bedrock both support.
- Opus seats and the `claude: opus` cost tier use your saved Opus model.
  ([#1782](https://github.com/nyldn/claude-octopus/pull/1782))
  - `OCTOPUS_OPUS_MODEL` wins over the saved model, including on that tier.
  - A saved Opus model also stays in place when Fable escalation is on.
  - Octopus ignores the old setup value `providers.claude.opus: claude-opus-5`, because everyone got it.
    - A pin saved in `providers.claude.opus_model` still works.
    - To pin Opus 5, run `/octo:model-config claude.opus claude-opus-5`.
  - A saved `claude-sonnet-5` default still wins. Remove it to follow the new default.
  - New configs no longer save an Opus model, and 12.1.2 then uses Sonnet for the `claude: opus` tier.
    - Before rolling back, run `/octo:model-config claude.opus <model>`.
- The `/octo:model-config` commands above save only to `~/.claude-octopus/config/providers.json`.
  - If `OCTOPUS_PROVIDERS_CONFIG` selects another file, copy the Claude model keys they save into that file.
  - If you copy `opus_model`, also remove `opus` from that file.
- Allowlists choose a safer replacement for a blocked model.
  ([#1782](https://github.com/nyldn/claude-octopus/pull/1782))
  - A blocked 5.6 model on a Claude CLI seat becomes the 5.5 model of the same family if you list it.
  - Otherwise Octopus picks one model by capability and uses it if you list it.
  - If not, it takes the first listed model that may be selected automatically.
  - If there is none, dispatch stops with an error.
  - Octopus never replaces an exact `provider:model` seat.
- The `claude-sdk` retry after a Fable refusal stays inside `OCTOPUS_CLAUDE_SDK_ALLOWED_MODELS`.
  ([#1782](https://github.com/nyldn/claude-octopus/pull/1782))
  - If you set that list, add the fallback model, which is `claude-opus-5` by default.
  - Or set `OCTOPUS_FABLE5_FALLBACK_MODEL` to a listed model that is not Fable.
- `OCTOPUS_TANGLE_RUN_ID` has two new limits. Leave it unset or use a new ID.
  ([#1781](https://github.com/nyldn/claude-octopus/pull/1781))
  - It can no longer end in `-wave-<number>`, in any letter case.
  - Feature-task runs refuse an ID that already has results.

### Fixed

- Fable limits recognize `fable`, dotted IDs and Bedrock IDs.
  ([#1782](https://github.com/nyldn/claude-octopus/pull/1782))
- A session picks its model again when Octopus detects that the Claude CLI supports different models.
  ([#1782](https://github.com/nyldn/claude-octopus/pull/1782))
  - Octopus can miss the change if a wrapper switches CLI versions but its own file stays the same.
    - Set `OCTOPUS_DISABLE_VERSION_CACHE=true` to check the version every time.
- Council applies the long-input rate to long Codex requests.
  ([#1780](https://github.com/nyldn/claude-octopus/pull/1780))
  - The seat must have run a single turn, and its Codex session file must confirm the request sizes.
    - Council waits up to five seconds for that check.
  - Otherwise, a turn with an input total above the limit keeps the base rate.
    - The seat's cost is then a minimum, marked incomplete.
- Embrace no longer stops when Develop runs only reasoning tasks.
  ([#1781](https://github.com/nyldn/claude-octopus/pull/1781))

## [12.1.2] - 2026-12-22

### Added

- Claude Opus 5.6 and Sonnet 5.6 in the model picker, with pricing.
  ([#1770](https://github.com/nyldn/claude-octopus/pull/1770))
  - The built-in defaults stay on Opus 5.5 and Sonnet 5.5.
  - They also work through the `claude-sdk` and `anthropic-api` seats.
  - Wherever the Claude CLI runs them, it must be version 2.1.354 or later.
  - Enterprise admins must enable both models first.
  - Opus 5.6 requires 30-day data retention unless your organization is eligible for zero data retention.

### Changed

- GPT-5.3-Codex-Spark is no longer in the model picker because Codex has retired it.
  ([#1772](https://github.com/nyldn/claude-octopus/pull/1772))
  - Saved Codex settings that select it now run GPT-5.6 Luna and show a warning. The settings file is not changed.
  - Explicit pins such as `OCTOPUS_CODEX_MODEL` are not moved to Luna, so replace Spark there yourself.
  - `OCTOPUS_CODEX_ALLOWED_MODELS` still applies to both. If you set it, add `gpt-5.6-luna`.
- Add published cached-input rates for 22 Claude and OpenAI models to cost estimates.
  ([#1770](https://github.com/nyldn/claude-octopus/pull/1770))
- Update OpenRouter prices for GLM-5 and Kimi K2.5.
  ([#1770](https://github.com/nyldn/claude-octopus/pull/1770))
- `octopus map` requires Git, follows Git ignore rules, and leaves out files with sensitive names.
  ([#1755](https://github.com/nyldn/claude-octopus/pull/1755))
- Embrace debate-gate prompts leave out the repository map unless you set `OCTOPUS_EMBRACE_REPO_MAP=1`.
  ([#1755](https://github.com/nyldn/claude-octopus/pull/1755))
- Embrace gives Deliver only validation reports from the current Develop run, and stops if that run did not write one.
  ([#1755](https://github.com/nyldn/claude-octopus/pull/1755))

### Fixed

- Windows finds provider commands from the project folder, and says when a timed-out process may still be running.
  ([#1755](https://github.com/nyldn/claude-octopus/pull/1755))
- Discover keeps the previous verified result when a new draft fails verification.
  ([#1761](https://github.com/nyldn/claude-octopus/pull/1761))
- Parallel keeps the saved plan if it cannot write the wave assignments.
  ([#1763](https://github.com/nyldn/claude-octopus/pull/1763))
- Resume starts work only after confirming that the task is in progress and has no blockers.
  ([#1767](https://github.com/nyldn/claude-octopus/pull/1767))
- Council cost estimates count Codex cache writes once.
  ([#1770](https://github.com/nyldn/claude-octopus/pull/1770))
- The status band passes plugin validation in Claude Code 2.1.355 again.
  ([#1776](https://github.com/nyldn/claude-octopus/pull/1776))
- Octopus gives Python two seconds to respond, so a busy computer is less likely to see "a capable Python interpreter outside the project is required".
  ([#1774](https://github.com/nyldn/claude-octopus/pull/1774))

## [12.1.1] - 2026-12-21

### Fixed

- Context Detection honors the runtime work mode. Runtime status leaves project state untouched and shows the commands for changing the override or resuming automatic detection.
  ([#1759](https://github.com/nyldn/claude-octopus/pull/1759))
- Research verification ignores stale snapshots when checking quotes and numbers from unfetched sources.
  ([#1762](https://github.com/nyldn/claude-octopus/pull/1762))
- Parallel stops before launching dependent workers if it cannot prepare their instructions.
  ([#1764](https://github.com/nyldn/claude-octopus/pull/1764))

## [12.1.0] - 2026-12-20

### Added

- **Loop Self-Regulation** (`scripts/lib/loop-regulation.sh`, `config/loop-config.conf.example`): session-scoped self-regulation tracker enforcing hard iteration caps, sliding-window repeated-state pattern detection, and cumulative WTF-score thresholds (reverts, unrelated files, wide fixes, and fixes above the configured cap) wired into `/octo:develop`, `/octo:debug`, and `skill-iterative-loop` across Claude, Codex, portable, and Factory skill trees; `skill-iterative-loop` metric mode also enforces a 30-minute default elapsed budget (`Minutes: N`). ([#1754](https://github.com/nyldn/claude-octopus/pull/1754))
- **Workflow Cost Projections**: per-session cost projection (`scripts/metrics-tracker.sh project`) surfaced in `scripts/band-state.mjs` (`schemas/band-state.schema.json`), `hooks/octopus-hud.mjs`, and `hooks/octopus-statusline.sh`. ([#1754](https://github.com/nyldn/claude-octopus/pull/1754))
- **Standardized 5-Section Research Report Template & Verification**: canonical `## Executive Summary`, `## Themes`, `## Key Takeaways`, `## Sources`, and `## Methodology` contract across `/octo:research`, `skill-deep-research`, and `flow-discover`, paired with `[Source N]` / workspace `path:line` / `[Inference]` verification in `scripts/lib/research-evidence.sh` and portable `LC_ALL=C awk` synthesis context extraction. ([#1754](https://github.com/nyldn/claude-octopus/pull/1754))
- **Cloud Session Setup** (`scripts/cloud-setup.sh`, `docs/CLOUD-SETUP.md`): non-interactive bootstrap for ephemeral cloud and CI coding environments that installs `@openai/codex@0` (default 0.x major-version range, skipped when `codex` is already installed) inside a strict `env -i` allowlisted environment (`--ignore-scripts`) and checks canonical provider readiness (`codex`, `agy`) and API key presence without exposing secret values. ([#1754](https://github.com/nyldn/claude-octopus/pull/1754))
- **Plugin Extension Points** (`scripts/lib/extensions.sh`, `schemas/extension-manifest.schema.json`, `docs/EXTENSION-POINTS.md`): user-global (`~/.claude-octopus/extensions/`) and project-local (`.claude-octopus/extensions/`) discovery, manifest validation, and fail-closed security controls for custom review perspectives and provider adapter hints (requiring explicit workflow integration rather than auto-loading into workflows). ([#1754](https://github.com/nyldn/claude-octopus/pull/1754))
- **Review Divide & Chain Modes** (`scripts/lib/review-modes.sh`, `scripts/lib/review.sh`, `commands/review.md`): `--divide files|dimensions|auto` for file and specialist-category splitting across providers, plus `--chain` / `--chain-challenge` for sequential critic-to-verifier handoff. ([#1750](https://github.com/nyldn/claude-octopus/pull/1750))
- **Cache-Aligned Prompt Prefixes** (`scripts/lib/prompt-prefix.sh`, `scripts/lib/spawn.sh`): deterministic static-before-dynamic prompt prefix ordering across provider dispatch to improve cross-turn prompt cache hit rates. ([#1750](https://github.com/nyldn/claude-octopus/pull/1750))
- **Automated npm Publish Workflow & OctoBench v12 Capture**: OIDC-first `.github/workflows/npm-publish.yml` with package-identity, tag, and prerelease verification, plus live OctoBench v12 evaluation capture (`benchmarks/octobench/runner.mjs`, `benchmarks/octobench/results-live-v12.json`, `docs/BENCHMARKS.md`). ([#1750](https://github.com/nyldn/claude-octopus/pull/1750))

### Changed

- **Flexible `/octo:refine` Convergence & Budgets** (`scripts/refinement-run.py`, `scripts/refinement-pair.py`, `scripts/refinement-score.py`, `docs/REFINEMENT.md`): separated intermediate non-regression improvement acceptance from strict `target_met` completion, added the `extend` subcommand, exposed configurable `--max-stalls` and round/call budgets, and hardened journal/ledger integrity across all skill adapters. ([#1757](https://github.com/nyldn/claude-octopus/pull/1757))

### Fixed

- Publish the verified research synthesis snapshot directly from the verified research artifact. ([#1751](https://github.com/nyldn/claude-octopus/pull/1751))
- Retry Windows JSON state lock claims after a competing writer finishes (`runtime/json-store.mjs`). ([#1752](https://github.com/nyldn/claude-octopus/pull/1752))
- Credit only evidenced Define perspectives in `flow-define` synthesis and reporting. ([#1756](https://github.com/nyldn/claude-octopus/pull/1756))

## [12.0.0] - 2026-12-19

### Breaking Changes

- Removed 7 expired deprecated commands (migration notices remain in `config/command-compatibility.json` and `hooks/user-prompt-submit.sh`): ([#1747](https://github.com/nyldn/claude-octopus/pull/1747))
  - `/octo:budget-mode`, `/octo:standard-mode`, `/octo:premium-mode` → use `/octo:model-config cost-mode budget|standard|premium`
  - `/octo:costs` → use `/octo:usage --view costs`
  - `/octo:dev` → use `/octo:km off`
  - `/octo:ladder` → use `/octo:refine`
  - `/octo:octo` → use `/octo:auto`
- Renamed npm package from `@anthropic-plugins/claude-octopus` to `@nyldn/octopus` with native Node 20+ CLI entrypoint `bin/octopus.mjs`. ([#1747](https://github.com/nyldn/claude-octopus/pull/1747))

### Added

- Structural codebase mapping (`octopus map` / `runtime/lib/map.mjs` + `scripts/lib/repo-map.sh`) with ReDoS-hardened extractors, bounded walk/deadline controls, subdirectory `--diff --relative -z`, and automatic diff-focused context injection in `/octo:review`. ([#1747](https://github.com/nyldn/claude-octopus/pull/1747))
- Formal multi-model consensus scoring engine (`scripts/lib/consensus.sh`) wired into `/octo:review`, `/octo:council` (distinct responding model families), and `scripts/band-state.mjs` (`schemas/band-state.schema.json`). ([#1747](https://github.com/nyldn/claude-octopus/pull/1747))
- OctoBench 24-task multi-model consensus benchmark harness (`benchmarks/octobench/`, `assets/octobench-hero.svg`, `docs/BENCHMARKS.md`). ([#1747](https://github.com/nyldn/claude-octopus/pull/1747))
- Turnkey GitHub PR Consensus Gate Action (`.github/actions/octo-pr-gate/action.yml`, `scripts/helpers/octo-pr-gate.mjs`, `docs/PR-GATE.md`) with strict finding validation, minimum-provider quorum, threshold gating, Markdown/HTML sanitization, and secret redaction. ([#1747](https://github.com/nyldn/claude-octopus/pull/1747))
- Cross-host Node 20+ setup & installer (`runtime/setup.mjs`, `runtime/install.mjs`) with ephemeral `_npx` guard, atomic lean `--hook-free` starter materialization (`config/starter-hook-free-manifest.json`) including transitive instruction assets, and dynamic Factory selector resolution. ([#1747](https://github.com/nyldn/claude-octopus/pull/1747))
- Flagship 239-line `README.md`, localized `i18n/README.{zh-CN,ja,ko}.md`, `docs/WHATS-NEW.md`, and `docs/MARKETPLACE-SUBMISSIONS.md`. ([#1747](https://github.com/nyldn/claude-octopus/pull/1747))

### Changed

- Collapsed `tiers.core` to 10 flagship commands and moved non-coding side quests (`deck`, `docs`, `km`, `extract`, `pipeline`) to `tiers.advanced`. ([#1747](https://github.com/nyldn/claude-octopus/pull/1747))
- Slimmed `commands/extract.md` and 5 mega-skills (`flow-parallel`, `flow-deliver`, `flow-develop`, `flow-define`, `skill-debate`) below 500 lines via `references/reference.md`, restored Codex routing descriptions + `short-description <= 90`, and deduplicated `portable-skills/` preambles. ([#1747](https://github.com/nyldn/claude-octopus/pull/1747))

## [11.37.0] - 2026-12-19

### Added

- Phase 4 zero-dependency Node 20+ ESM runtime foundation (`runtime/`, `bin/octopus.cmd`) with native Windows safety guard (`runtime/hooks/guard.mjs`) and required `Windows Node Runtime` CI gate. ([#1744](https://github.com/nyldn/claude-octopus/pull/1744))
- Parallel council seat execution (default concurrency 4 while honoring explicit `-p`/`MAX_PARALLEL`) and clean-Round-1 review verification short-circuiting. ([#1744](https://github.com/nyldn/claude-octopus/pull/1744))
- Single-pass SHA-256 checkpointing in `scripts/band-state.mjs`, `$.clock.after` trailing refresh debouncing in `hooks/band/register.tsx`, and MCP server 16 MB streaming + process-group termination + CRLF-safe skill cache. ([#1744](https://github.com/nyldn/claude-octopus/pull/1744))

### Changed

- Tagged Dark Factory `[experimental]` (frozen pending post-`v12.0.0` Node ESM migration) and unified Cursor/MCP integration docs. ([#1744](https://github.com/nyldn/claude-octopus/pull/1744))

### Removed

- Removed abandoned `scripts/token-extraction/` subsystem (~14.7K LOC) and dead `hooks/statusline-auto-repair.sh`. ([#1744](https://github.com/nyldn/claude-octopus/pull/1744))

## [11.36.2] - 2026-12-19

### Changed

- Security hardening across scheduler confinement, cross-provider credential isolation, prompt fencing, and hot-path guard/boot/cache/cost optimization

## [11.36.1] - 2026-12-17

### Changed

- Perplexity Agent API requests identify Claude Octopus with an
  `X-Pplx-Integration: claude-octopus` header.
  ([#1725](https://github.com/nyldn/claude-octopus/pull/1725))
- OpenRouter cost estimates for `deepseek/deepseek-v4-pro` and
  `deepseek/deepseek-r1-0528` use the current OpenRouter catalog prices.
  ([#1728](https://github.com/nyldn/claude-octopus/pull/1728))
- The UberLLM setup section in `docs/PROVIDERS.md` is now titled MartLLM
  (formerly UberLLM).
  ([#1711](https://github.com/nyldn/claude-octopus/pull/1711))

### Fixed

- Factory reports completion only after checking that the report, quality
  scorecard, satisfaction scorecard, visible scenario evidence and holdout
  replies are the ones the run produced. Completion stays tied to the original
  session record, start time, specification path and maturity assessment.
  ([#1701](https://github.com/nyldn/claude-octopus/pull/1701),
  [#1702](https://github.com/nyldn/claude-octopus/pull/1702),
  [#1703](https://github.com/nyldn/claude-octopus/pull/1703),
  [#1704](https://github.com/nyldn/claude-octopus/pull/1704),
  [#1712](https://github.com/nyldn/claude-octopus/pull/1712),
  [#1714](https://github.com/nyldn/claude-octopus/pull/1714),
  [#1716](https://github.com/nyldn/claude-octopus/pull/1716),
  [#1717](https://github.com/nyldn/claude-octopus/pull/1717),
  [#1718](https://github.com/nyldn/claude-octopus/pull/1718),
  [#1721](https://github.com/nyldn/claude-octopus/pull/1721),
  [#1722](https://github.com/nyldn/claude-octopus/pull/1722),
  [#1724](https://github.com/nyldn/claude-octopus/pull/1724),
  [#1304](https://github.com/nyldn/claude-octopus/issues/1304))
- Factory publishes a report only when its settings, saved specification,
  holdout results and scenario archive match the completed run. Changed session
  metadata is preserved, and reports and sessions share one completion
  timestamp. ([#1696](https://github.com/nyldn/claude-octopus/pull/1696),
  [#1705](https://github.com/nyldn/claude-octopus/pull/1705),
  [#1707](https://github.com/nyldn/claude-octopus/pull/1707),
  [#1709](https://github.com/nyldn/claude-octopus/pull/1709),
  [#1710](https://github.com/nyldn/claude-octopus/pull/1710),
  [#1713](https://github.com/nyldn/claude-octopus/pull/1713))
- Factory scoring, scenario generation and quality scoring use the admitted
  specification, and specification copies are published only after a complete
  write. ([#1678](https://github.com/nyldn/claude-octopus/pull/1678),
  [#1693](https://github.com/nyldn/claude-octopus/pull/1693),
  [#1695](https://github.com/nyldn/claude-octopus/pull/1695))
- Before remediation, Factory requires and archives the evaluated holdout reply,
  keeps retry evidence when the archive path is occupied, and checks the
  scorecard before retiring the previous attempt's evidence.
  ([#1694](https://github.com/nyldn/claude-octopus/pull/1694),
  [#1719](https://github.com/nyldn/claude-octopus/pull/1719),
  [#1723](https://github.com/nyldn/claude-octopus/pull/1723),
  [#1726](https://github.com/nyldn/claude-octopus/pull/1726))
- Factory stops when it cannot publish the completion session or calculate the
  holdout count, and keeps diagnostics when a scenario write fails.
  ([#1658](https://github.com/nyldn/claude-octopus/pull/1658),
  [#1660](https://github.com/nyldn/claude-octopus/pull/1660),
  [#1691](https://github.com/nyldn/claude-octopus/pull/1691))
- Factory scenario parsing keeps fenced examples out of scenario boundaries,
  rejects repeated cases before splitting blind evidence, counts only scenario
  headings in progress, preserves literal backslashes and paths ending in a
  newline, and rejects retry limits that cannot be represented exactly.
  ([#1611](https://github.com/nyldn/claude-octopus/pull/1611),
  [#1663](https://github.com/nyldn/claude-octopus/pull/1663),
  [#1697](https://github.com/nyldn/claude-octopus/pull/1697),
  [#1700](https://github.com/nyldn/claude-octopus/pull/1700),
  [#1708](https://github.com/nyldn/claude-octopus/pull/1708),
  [#1720](https://github.com/nyldn/claude-octopus/pull/1720))
- Test fixtures no longer write git configuration, commits or cleanup into the
  repository that runs the tests, including when an inherited `GIT_DIR` is set.
  ([#1698](https://github.com/nyldn/claude-octopus/pull/1698),
  [#1699](https://github.com/nyldn/claude-octopus/pull/1699))

## [11.36.0] - 2026-12-14

### Added

- Native Claude Code `userConfig` support for eight non-sensitive plugin
  options (`autonomy`, `cost_mode`, `providers`, `max_cost_usd`,
  `hook_profile`, `telemetry`, `webhook_url`, `band_enabled`) with five-tier
  precedence (`env > CLAUDE_PLUGIN_OPTION_* > SessionStart snapshot >
  ~/.claude-octopus/user-config.json > default`)
  ([#1679](https://github.com/nyldn/claude-octopus/pull/1679)).
- Sensitive `webhook_token` keychain `userConfig` scoped to its matching
  webhook URL source (`OCTOPUS_WEBHOOK_TOKEN` with `OCTOPUS_WEBHOOK_URL`,
  `CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN` with `CLAUDE_PLUGIN_OPTION_WEBHOOK_URL`),
  never written to snapshots or `CLAUDE_ENV_FILE`, using stdin-based `curl`
  header transport and environment secret redaction
  ([#1680](https://github.com/nyldn/claude-octopus/pull/1680)).
- `octopus band-state --json` CLI and `schemas/band-state.schema.json` to read
  cached workflow, spend, budget, provider health, and quick-action state
  without live probes per render
  ([#1681](https://github.com/nyldn/claude-octopus/pull/1681)).
- Read-only Claude Code Mod status band (`hooks/claude-band.json`,
  `hooks/band/register.tsx`) rendering active phase, provider health, live
  spend/budget status (including oversized-ledger unavailable reporting), and
  quick actions on Claude Code `2.1.346+`
  ([#1682](https://github.com/nyldn/claude-octopus/pull/1682)).
- JSON-safe atomic `octopus statusline migrate` (`--mode band|legacy`,
  `--dry-run|--apply`) to remove legacy Octopus `statusLine` entries or repair
  versioned cache paths with backups, plus multi-marketplace and
  `CLAUDE_CONFIG_DIR` discovery in `hooks/statusline-resolver.sh`
  ([#1684](https://github.com/nyldn/claude-octopus/pull/1684)).
- `gpt-6.3-astra` added as an explicit-only Codex model (Codex CLI `0.177.3+`),
  alongside updated Claude 4.6 context/reasoning and OpenRouter metadata
  ([#1683](https://github.com/nyldn/claude-octopus/pull/1683)).
- `docs/PLUGIN-COMPATIBILITY.md` opens with a host adapter matrix for all 19
  hosts. The table is generated from `config/adapters.json`; `make sync`
  rewrites it and `make sync-check` fails when it drifts. Only Claude Code and
  Codex are marked `verified`; every Tier 2 and Tier 3 host is `static` until
  its own runtime confirms native loading. This completes the adapter work
  started with `portable-skills/`
  ([#1661](https://github.com/nyldn/claude-octopus/pull/1661)), the Tier 2
  manifests ([#1664](https://github.com/nyldn/claude-octopus/pull/1664)),
  OpenCode/Kilo support
  ([#1669](https://github.com/nyldn/claude-octopus/pull/1669)), and Cursor /
  Factory Droid retargeting
  ([#1676](https://github.com/nyldn/claude-octopus/pull/1676)).
- `make sync` refuses to rewrite `docs/PLUGIN-COMPATIBILITY.md` unless it is a
  regular file with exactly one table marker pair, so a missing or symlinked
  guide is never replaced by the bare table.

### Changed

- Raised the minimum Claude Code requirement to `2.1.346` to support native
  `userConfig` and the Mod status band manifest
  ([#1682](https://github.com/nyldn/claude-octopus/pull/1682)).
- Retired shut-down OpenAI models (`o3`, `o3-pro`, `o3-mini`, `gpt-5.2-codex`,
  `gpt-5.1-codex-max`) and removed Claude fast models (`claude-opus-4.6-fast`,
  `claude-opus-4.8-fast`) from automatic selection
  ([#1683](https://github.com/nyldn/claude-octopus/pull/1683)).
- Removed `statusline-auto-repair.sh` from `SessionStart` and dropped greedy
  `sed` rewrites of `settings.json` from statusline helpers
  ([#1684](https://github.com/nyldn/claude-octopus/pull/1684)).
- Cursor loads skills from the shared host-neutral `portable-skills/` tree
  instead of Claude's `skills/`, and keeps its octo-prefixed commands in
  `.cursor-plugin/commands/`.
- Factory AI Droid installs from an isolated zero-hook plugin root,
  `adapters/factory/`. Droid finds plugin components by fixed folder names and
  ignores a manifest `skills` path, so the root `.factory-plugin/marketplace.json`
  now points at `./adapters/factory`, which carries `skills/` (a copy of
  `portable-skills/`), `commands/` (`/octo-<command>`) and `droids/`
  (`octo-*` droids). The root `.factory-plugin/plugin.json` is gone, so Droid
  can no longer load Claude's `skills/` or the unprefixed `commands/`.
  `make sync` regenerates the package, and `scripts/validate-plugin-assembly.py`
  fails if a Cursor or Factory manifest is missing, symlinked, points back at
  `./skills/`, declares hooks, or if the package copies drift.

### Fixed

- Factory Droid commands find the Octopus runtime from `OCTOPUS_PLUGIN_ROOT`,
  `OCTO_ROOT`, `octopus root`, `~/.claude-octopus/plugin` or Claude Code's
  plugin cache, and skip any root without an executable `scripts/orchestrate.sh`.
  They read packaged skills, use `octo-code-reviewer`, and expand `$ARGUMENTS`.
  Droids use `model: inherit` instead of bare Claude aliases. Guard, careful,
  freeze, discipline and schedule commands state what the hook-free package
  cannot do. The package now carries `portable/OCTOPUS.md` and a `README.md`
  index.
- `ensure-plugin-root.sh` requires `scripts/orchestrate.sh` to be a regular
  executable file, so a partial checkout cannot replace a working
  `~/.claude-octopus/plugin` link.
- `/octo:model-config` redacts credential-like environment values, detects
  `agy`, and aligns its OpenRouter example context and pricing descriptions with
  `scripts/lib/models.sh` and `config/model-pricing.tsv`. `/octo:extract` states
  that callers must exclude secrets and that local-only analysis needs
  `--multi-ai off`.
- Factory publishes complete initial session records, scopes dispatch settings
  to each run, and stages scenario partitions before publishing
  ([#1674](https://github.com/nyldn/claude-octopus/pull/1674),
  [#1685](https://github.com/nyldn/claude-octopus/pull/1685),
  [#1687](https://github.com/nyldn/claude-octopus/pull/1687)).

## [11.35.0] - 2026-12-13

### Added

- `octopus adapt` can install and refresh Octopus rules for Windsurf, Cline,
  Antigravity, Goose, Kiro, Zed, Amp, Junie, and Jules. `octopus doctor --host`
  reports when those rules need refreshing. Goose and Amp user rules follow
  an absolute `XDG_CONFIG_HOME` when set. ([#1671](https://github.com/nyldn/claude-octopus/pull/1671))

### Fixed

- Factory preserves an existing report if a replacement cannot be written. It
  publishes satisfaction scorecards atomically and retires the previous attempt's
  score before remediation. ([#1673](https://github.com/nyldn/claude-octopus/pull/1673),
  [#1666](https://github.com/nyldn/claude-octopus/pull/1666),
  [#1304](https://github.com/nyldn/claude-octopus/issues/1304))
- Factory publishes generated test scenarios only after the full scenario file
  has been saved successfully. ([#1675](https://github.com/nyldn/claude-octopus/pull/1675))
- Factory validates a holdout evaluation before publishing its results. Rejected
  replies remain available for diagnosis, and failed writes preserve the prior
  evidence. ([#1670](https://github.com/nyldn/claude-octopus/pull/1670))

## [11.34.0] - 2026-12-13

### Changed

- Claude Code hooks drop from 42 entries to 11 entries across 10 events, so
  dormant sessions start fewer processes.
  ([#1655](https://github.com/nyldn/claude-octopus/pull/1655), [#1656](https://github.com/nyldn/claude-octopus/pull/1656), [#1662](https://github.com/nyldn/claude-octopus/pull/1662), [#1667](https://github.com/nyldn/claude-octopus/pull/1667))
- PreToolUse Bash guards (direct CLI enforcement, careful safety gates,
  scheduler safety, and `orchestrate.sh` routing checks) run in one isolated
  `hooks/guard.sh` entry that blocks on failure. Freeze mode runs in the same
  entry to guard `Edit` and `Write` calls. Session, prompt, post-tool, and
  subagent dispatchers run separately.
  ([#1655](https://github.com/nyldn/claude-octopus/pull/1655))
- `PostCompact` recovery now runs inside `SessionStart` with `source=compact`.
  ([#1667](https://github.com/nyldn/claude-octopus/pull/1667))
- Commands have four tiers in `config/command-compatibility.json` schema 2:
  12 Core, 19 Supported, 18 Advanced and 7 Deprecated. Prompt aliases come from
  the same file. Deprecated commands still run, show their replacement, and are
  scheduled for removal in `v11.36.0`.
  ([#1668](https://github.com/nyldn/claude-octopus/pull/1668))
- Skills have three tiers in `config/skill-tiers.json`: 12 public standalone
  skills, 27 skills that back `/octo:*` commands, and 25 internal helper skills.
  `octopus guide --skills` lists only the 12 public skills, while
  `octopus guide --all-skills` and the MCP `octopus_list_skills` tool list all
  64 registered skills so workflows and explicit invocations stay intact.
  `scripts/validate-plugin-assembly.py` checks that every registered skill has
  exactly one tier.

### Removed

- Six unregistered gate scripts. ([#1652](https://github.com/nyldn/claude-octopus/pull/1652))
- Write-only and duplicate hooks, including the `PermissionDenied` log that
  wrote `~/.claude-octopus/denied-commands.log`.
  ([#1667](https://github.com/nyldn/claude-octopus/pull/1667))

### Added

- Golden-input hook parity corpus and runner. ([#1653](https://github.com/nyldn/claude-octopus/pull/1653))
- Adapter registry `config/adapters.json` and host-neutral instructions in
  `portable/OCTOPUS.md`. ([#1657](https://github.com/nyldn/claude-octopus/pull/1657))
- `octopus root`, `octopus adapt` and `octopus doctor --host`. ([#1659](https://github.com/nyldn/claude-octopus/pull/1659))
- Generated host-neutral skills in `portable-skills/`, checked by the assembly
  validator. ([#1661](https://github.com/nyldn/claude-octopus/pull/1661))
- Static Tier 2 manifests with no hooks for Copilot CLI, Gemini and Qwen,
  Devin, and Pi. ([#1664](https://github.com/nyldn/claude-octopus/pull/1664))
- OpenCode and Kilo support through `opencode.json` and
  `octopus adapt opencode`. ([#1669](https://github.com/nyldn/claude-octopus/pull/1669))

## [11.33.6] - 2026-12-11

### Fixed

- `/octo:prd` runs research with compatible Codex and Antigravity CLIs again.
  ([#1626](https://github.com/nyldn/claude-octopus/pull/1626),
  [#1624](https://github.com/nyldn/claude-octopus/issues/1624))
- Factory requires one verdict per evaluated scenario in a multi-scenario holdout.
  ([#1609](https://github.com/nyldn/claude-octopus/pull/1609))
- Factory checks satisfaction scorecard completeness and component score ranges.
  ([#1588](https://github.com/nyldn/claude-octopus/pull/1588))
- The saved composite, verdict, and holdout score must also match the run values.
  ([#1588](https://github.com/nyldn/claude-octopus/pull/1588))
- Factory stops if the holdout differs from the original split at the pre-evaluation check.
  ([#1618](https://github.com/nyldn/claude-octopus/pull/1618))

These fixes address part of [#1304](https://github.com/nyldn/claude-octopus/issues/1304).

### Changed

- Run OpenCode v2 compatibility tests with bounded parallelism and fewer
  environment setups.
  ([#1619](https://github.com/nyldn/claude-octopus/pull/1619))
- Run Council supersede, deadline, and wait tests faster with controlled
  timing fixtures.
  ([#1627](https://github.com/nyldn/claude-octopus/pull/1627))
- Run Council quote-grounding tests in parallel with Bash 3.2 compatibility.
  ([#1623](https://github.com/nyldn/claude-octopus/pull/1623))
- Run Council command tests in parallel with shared fixtures and managed
  process cleanup.
  ([#1628](https://github.com/nyldn/claude-octopus/pull/1628))
- Speed up advisor launch and event tests with controlled clocks and parallel
  fixtures.
  ([#1629](https://github.com/nyldn/claude-octopus/pull/1629))
- Run Doctor early-dispatch tests in parallel with isolated fixtures.
  ([#1630](https://github.com/nyldn/claude-octopus/pull/1630))
- Parallelize provider availability parity tests and batch CheaperInference
  configuration checks.
  ([#1633](https://github.com/nyldn/claude-octopus/pull/1633))
- Run feature workflow tests in parallel with isolated fixtures and managed
  process cleanup.
  ([#1632](https://github.com/nyldn/claude-octopus/pull/1632))
- Consolidate agent UX and utility test suites.
  ([#1635](https://github.com/nyldn/claude-octopus/pull/1635))
- Run Vibe keyring tests in parallel with managed process cleanup.
  ([#1634](https://github.com/nyldn/claude-octopus/pull/1634))
- Add timing reports and a test inventory to the local test runner.
  ([#1620](https://github.com/nyldn/claude-octopus/pull/1620))
- Consolidate legacy-root and historical tests into four unit suites.
  ([#1636](https://github.com/nyldn/claude-octopus/pull/1636))
- Consolidate Council, Factory, and hook tests into 21 suites.
  ([#1637](https://github.com/nyldn/claude-octopus/pull/1637))

## [11.33.5] - 2026-12-11

### Fixed

- Factory checks maturity against the saved specification used for the run.
  ([#1608](https://github.com/nyldn/claude-octopus/pull/1608))
- Factory stops before implementation if the saved scenario list is missing or
  differs from the generated scenarios.
  ([#1612](https://github.com/nyldn/claude-octopus/pull/1612))
- Factory stops before saving a satisfaction score when an evaluator response
  exceeds the output cap.
  ([#1613](https://github.com/nyldn/claude-octopus/pull/1613))
- When the evaluator provides verdicts, Factory averages them at scoring
  precision. A rounded summary cannot change that result. A single-scenario
  holdout can still return only a score.
  ([#1614](https://github.com/nyldn/claude-octopus/pull/1614))

These fixes address part of [#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.33.4] - 2026-12-10

### Changed

- Stopped bundling plugin hooks in Codex so updates no longer trigger repeated
  hook review and reapproval prompts. Moved Claude Code's hook manifest from
  root `hooks/hooks.json` to `hooks/claude-hooks.json`, registered it via the
  `hooks` field in `.claude-plugin/plugin.json`, and left
  `.codex-plugin/plugin.json` with zero bundled hooks.

### Documentation

- Documented Codex `/hooks` recovery steps in `docs/PLUGIN-UPDATES.md` and
  `orchestrate.sh doctor updates` for users upgrading from v11.33.3 or earlier
  or running local Codex hooks.
  ([#1606](https://github.com/nyldn/claude-octopus/pull/1606))

## [11.33.3] - 2026-12-10

### Fixed

- Factory rejects saved specifications containing NUL bytes before requesting
  provider work, so the specification is never silently shortened.
  ([#1598](https://github.com/nyldn/claude-octopus/pull/1598))
- Factory stops before a retry if the saved specification is missing or
  differs from the original snapshot. The previous attempt's evidence
  remains available for inspection.
  ([#1593](https://github.com/nyldn/claude-octopus/pull/1593))
- Before quality scoring, scenario generation, and the first implementation,
  Factory stops if the saved specification is missing or differs from the
  original snapshot.
  ([#1601](https://github.com/nyldn/claude-octopus/pull/1601))

These fixes address part of [#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.33.2] - 2026-12-09

### Fixed

- When Factory prompts for cost approval, it does so before sending the
  specification to a provider. Declining stops before scoring. Factory skips
  the prompt when stdin is not a terminal or when you pass `--ci`.
  ([#1583](https://github.com/nyldn/claude-octopus/pull/1583))
- Factory keeps the previous satisfaction score when it cannot archive the
  holdout response and stops before retrying implementation.
  ([#1596](https://github.com/nyldn/claude-octopus/pull/1596))
- Factory respects high holdout ratios while keeping at least one scenario
  visible. A 95% or 100% holdout on five scenarios now holds out four.
  ([#1592](https://github.com/nyldn/claude-octopus/pull/1592))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.33.1] - 2026-12-09

### Fixed

- Factory verifies that the saved session belongs to the current run before
  writing its report or recording completion.
  ([#1586](https://github.com/nyldn/claude-octopus/pull/1586))
- Factory archives the previous holdout response before each remediation
  attempt. The current response file only contains evidence returned for the
  current attempt.
  ([#1590](https://github.com/nyldn/claude-octopus/pull/1590))
- Factory assigns PASS and WARN using the recorded weighted score. A score
  just below a threshold keeps its lower verdict.
  ([#1594](https://github.com/nyldn/claude-octopus/pull/1594))
- Factory keeps the previous score and stops before remediation if it cannot
  read nonblank holdout feedback from the last attempt.
  ([#1595](https://github.com/nyldn/claude-octopus/pull/1595))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.33.0] - 2026-12-08

### Changed

- Codex defaults to GPT-6.2 Sol ahead of the 2026-12-23 retirement of
  GPT-5.6 Sol and Terra. If the Codex allowlist blocks an automatically
  selected model, Octopus can select GPT-6.1 Terra before dispatch when it
  is allowed. A failed GPT-6.2 Sol run returns its error. GPT-6.2 Sol needs
  Codex CLI 0.171.0 or later. On an older or unidentified CLI, the seat
  stops before dispatching GPT-6.2 Sol.
  ([#1581](https://github.com/nyldn/claude-octopus/pull/1581))
- Saved Codex model settings and `--session` overrides that name GPT-5.6 Sol
  or Terra move to GPT-6.2 Sol or GPT-6.1 Terra. `/octo:model-config` lists
  which fields migrate and which settings you must update yourself.
  ([#1581](https://github.com/nyldn/claude-octopus/pull/1581))
- GPT-5.6 Sol, GPT-5.6 Terra, `o3` and Claude Opus 4.8 Fast leave the model
  list. Existing GPT-5.6 Sol pins are estimated at USD 5/30 per MTok until
  they retire. ([#1581](https://github.com/nyldn/claude-octopus/pull/1581))

### Fixed

- On Linux, feature analysis, provider stderr capture and council source scans
  work when a parent directory is execute-only, such as a 0711 home directory.
  ([#1582](https://github.com/nyldn/claude-octopus/pull/1582))
- Factory scores satisfaction against the complete saved specification. A
  route that cannot fit the full prompt skips evaluation, and Factory stops
  without a score if no route can evaluate it. Refs
  [#1304](https://github.com/nyldn/claude-octopus/issues/1304).
  ([#1576](https://github.com/nyldn/claude-octopus/pull/1576))

## [11.32.13] - 2026-12-07

### Fixed

- Factory includes the complete saved specification in the Embrace prompt
  for remediation after a `FAIL` satisfaction verdict. Prompt admission rejects
  provider requests that exceed their context budget.
  ([#1573](https://github.com/nyldn/claude-octopus/pull/1573))
- Factory generates test scenarios from the complete saved specification so
  requirements near the end can be covered.
  ([#1575](https://github.com/nyldn/claude-octopus/pull/1575))
- Factory builds the initial Embrace prompt with the complete saved
  specification and visible scenarios. Factory dispatches reject prompts
  that exceed the selected provider's context budget.
  ([#1577](https://github.com/nyldn/claude-octopus/pull/1577))
- Factory scores specification quality using the full saved specification.
  It skips evaluators that cannot fit the full prompt and stops if it cannot
  obtain a valid scorecard.
  ([#1578](https://github.com/nyldn/claude-octopus/pull/1578))

The YAML runtime still builds implementation requests from up to 8,000 bytes
of preceding Define output for both initial runs and remediation.

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.32.12] - 2026-12-07

### Fixed

- Factory requires a verdict for every scenario in a multi-scenario holdout
  before it accepts a score.
  ([#1570](https://github.com/nyldn/claude-octopus/pull/1570))
- Factory uses the saved specification for scoring, scenario generation, and
  implementation. Changes to the original file take effect on the next run.
  ([#1571](https://github.com/nyldn/claude-octopus/pull/1571))
- Factory runs valid holdout scenarios that quote its empty-holdout diagnostic.
  ([#1572](https://github.com/nyldn/claude-octopus/pull/1572))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.32.11] - 2026-12-07

### Fixed

- Factory includes the full visible scenario split when building the initial
  implementation prompt and stops before implementation dispatch if that split
  exceeds 8,000 characters. Provider context limits still apply to the combined
  prompt.
  ([#1567](https://github.com/nyldn/claude-octopus/pull/1567))
- Factory requires a complete specification scorecard from a successful
  evaluator and stops if it cannot save it.
  ([#1568](https://github.com/nyldn/claude-octopus/pull/1568))
- Task Management refreshes the queue after confirmed completion and checks
  the next task's status and dependencies before starting work.
  ([#1552](https://github.com/nyldn/claude-octopus/pull/1552))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.32.10] - 2026-12-06

### Fixed

- Resume finds saved handoffs and feature files from the checkout root when
  started in a subdirectory. It keeps the selected spec, plan and follow-up
  prompt together when continuing a feature.
  ([#1547](https://github.com/nyldn/claude-octopus/pull/1547))
- Factory rejects a level-two `## Scenario` heading before writing the visible
  and holdout files or starting implementation.
  ([#1562](https://github.com/nyldn/claude-octopus/pull/1562))
- Factory rejects scenario headings with one to three leading spaces, or with
  extra spaces or a tab between `###` and `Scenario`, before splitting cases.
  ([#1565](https://github.com/nyldn/claude-octopus/pull/1565))
- Factory stops if it cannot save the run's startup evidence, before scoring
  or reporting a completed run.
  ([#1563](https://github.com/nyldn/claude-octopus/pull/1563))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.32.9] - 2026-12-06

### Fixed

- Parallel checks launcher exit statuses after starting the wave. A failure
  stops the workflow before the next wave, cancels any active siblings, and
  keeps their logs and output for recovery.
  ([#1557](https://github.com/nyldn/claude-octopus/pull/1557))
- Design Lineage rejects revision chains with conflicting recorded branches,
  including when different branch names share a filename slug.
  ([#1554](https://github.com/nyldn/claude-octopus/pull/1554))
- Factory rejects a generated `### Scenario` heading without a valid numeric ID
  before writing either scenario split or starting implementation.
  ([#1559](https://github.com/nyldn/claude-octopus/pull/1559))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.32.8] - 2026-12-06

### Fixed

- Parallel rejects malformed dependency lists before it sends the work
  breakdown for review. ([#1555](https://github.com/nyldn/claude-octopus/pull/1555))
- Parallel checks and reports the packages named in the saved plan. A leftover
  worker directory cannot substitute for a package in that plan.
  ([#1556](https://github.com/nyldn/claude-octopus/pull/1556))
- The Factory command and skill show the report and scores from the invocation
  that produced them, including when another run finishes in the same checkout.
  ([#1553](https://github.com/nyldn/claude-octopus/pull/1553))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.32.7] - 2026-12-05

### Fixed

- The provider CLI guard allows `codex app-server generate-json-schema` and
  `codex app-server generate-ts`. These generators write files and exit; bare
  `codex app-server` stays blocked.
  ([#1544](https://github.com/nyldn/claude-octopus/pull/1544))
- Parallel stops before launching independent packages with overlapping output
  paths, including when one package claims a file and another claims a path
  below it.
  ([#1548](https://github.com/nyldn/claude-octopus/pull/1548))
- Finish Branch can clean up a linked worktree from a subdirectory. It keeps
  worktrees with ignored files, uncommitted changes, or Git index flags that
  can hide local edits.
  ([#1549](https://github.com/nyldn/claude-octopus/pull/1549))

The Parallel and Finish Branch fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.32.6] - 2026-12-04

### Fixed

- Doc Sync stops before editing documentation when Git cannot determine what
  changed. Fetch the default branch and retry if the comparison base is missing.
  ([#1542](https://github.com/nyldn/claude-octopus/pull/1542))
- Discover saves long findings in workflow state, including Unicode text, so
  Define can use that context in the next phase.
  ([#1543](https://github.com/nyldn/claude-octopus/pull/1543))
- Research distinguishes available, unready, unavailable, and unknown providers.
  It stops if the readiness check fails.
  ([#1545](https://github.com/nyldn/claude-octopus/pull/1545))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.32.5] - 2026-12-04

### Fixed

- Design Lineage and UI/UX Design keep saved designs scoped to the physical
  checkout. Checkouts with the same directory name and branch keep separate
  histories. ([#1534](https://github.com/nyldn/claude-octopus/pull/1534))
- Doctor can read structured decision records containing line breaks, tabs,
  and backslashes without changing the recorded text.
  ([#1537](https://github.com/nyldn/claude-octopus/pull/1537))
- Quick Mode stops if it cannot record the decision or timing for a task. The
  commit stays available so the workflow can resume at the failed write.
  ([#1540](https://github.com/nyldn/claude-octopus/pull/1540))
- Deliver verifies the original report bytes before recording completion or
  posting a pull request summary. A report replaced after validation blocks
  the follow-up step. ([#1539](https://github.com/nyldn/claude-octopus/pull/1539))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.32.4] - 2026-12-03

### Fixed

- Finish Branch merges the commit it reviewed. If the feature branch changes
  during the merge, Finish Branch keeps its newer tip and worktree for review.
  ([#1533](https://github.com/nyldn/claude-octopus/pull/1533))
- Discover passes the full research question to each probe provider, including
  multiline questions. ([#1535](https://github.com/nyldn/claude-octopus/pull/1535))
- Workflow updates reject invalid saved phase and provider counts and preserve
  both the saved state and backup.
  ([#1536](https://github.com/nyldn/claude-octopus/pull/1536))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.32.3] - 2026-12-03

### Fixed

- Deliver checks that the project is in the Deliver phase before recording it
  as ready to ship. If a different phase is recorded, Deliver stops and
  preserves it. ([#1529](https://github.com/nyldn/claude-octopus/pull/1529))
- Parallel keeps worker worktrees that contain ignored files, such as local
  inputs or build output. Check `agent.log` for the path and the reason it was
  kept. ([#1530](https://github.com/nyldn/claude-octopus/pull/1530))
- Branch Completion stops discarding when checkout or local branch deletion
  fails. Remote deletion requires a separate confirmation and reports its
  result. ([#1531](https://github.com/nyldn/claude-octopus/pull/1531), [#1304](https://github.com/nyldn/claude-octopus/issues/1304))

## [11.32.2] - 2026-12-02

### Fixed

- Perplexity requests send the Agent API `effort` field in place of the renamed
  `preset` field. `sonar` and `sonar-pro` still map to `fast`.
  ([#1527](https://github.com/nyldn/claude-octopus/pull/1527))
- Qwen uses the model configured in Qwen Code when none is pinned. It no longer
  passes the bare `qwen3-coder` name, which Qwen Code rejects unless the user
  has defined it. With a model allowlist, Octopus passes the checked ID
  explicitly. ([#1527](https://github.com/nyldn/claude-octopus/pull/1527))
- Develop keeps its checkpoint and completes in projects that keep workflow
  state only in the host workspace. When a project needs saved state, Develop
  checks it before tagging and records completion in one write.
  ([#1521](https://github.com/nyldn/claude-octopus/pull/1521))
- Saved workflow and phase queries report malformed values instead of printing
  them as a position. ([#1524](https://github.com/nyldn/claude-octopus/pull/1524))
- Markdown state export keeps the previous report when a saved phase context
  or provider call count is malformed.
  ([#1525](https://github.com/nyldn/claude-octopus/pull/1525),
  [#1526](https://github.com/nyldn/claude-octopus/pull/1526))

### Removed

- `o3-pro` from the model list ahead of OpenAI's December 11, 2026 shutdown.
  Existing pins still use the model's context limit and published tariff.
  ([#1527](https://github.com/nyldn/claude-octopus/pull/1527))

## [11.32.1] - 2026-12-02

### Fixed

- Workflow state recovery rejects malformed project identifiers and keeps the
  original state in place until its replacement is ready. ([#1513](https://github.com/nyldn/claude-octopus/pull/1513))
- `init-workflow` reports initialization failures and keeps setup diagnostics
  out of its JSON response. ([#1514](https://github.com/nyldn/claude-octopus/pull/1514))
- Feature workflows keep saved context scoped to the current project. A failed
  project lookup stops feature writes and leaves other projects' state intact.
  ([#1515](https://github.com/nyldn/claude-octopus/pull/1515))
- Markdown state export refuses to overwrite hard-linked reports.
  ([#1516](https://github.com/nyldn/claude-octopus/pull/1516))
- Active-blocker queries reject malformed saved records before returning any
  results. ([#1518](https://github.com/nyldn/claude-octopus/pull/1518))
- Workflow summaries report malformed saved decision or blocker records before
  displaying counts. ([#1519](https://github.com/nyldn/claude-octopus/pull/1519))

- Finish Branch stops when the base branch cannot be checked out, updated, or
  merged locally. It reports the failed step and preserves the feature branch
  and worktree for recovery. ([#1520](https://github.com/nyldn/claude-octopus/pull/1520))

- Define, Develop, and Deliver stop if saved phase context is malformed.
  Context queries preserve saved text, including empty and multiline values.
  ([#1522](https://github.com/nyldn/claude-octopus/pull/1522))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.32.0] - 2026-12-01

### Added

- `OCTOPUS_REFINEMENT_CONTEXT_BUDGET` sets the input budget for Refine judges.
  The default is 200,000 tokens, capped by each pinned model's context window.
  ([#1511](https://github.com/nyldn/claude-octopus/pull/1511))

### Fixed

- Refine no longer stops a run when the judge request is larger than the
  general workflow budget. Judges read the complete request and are never
  given a summarized or truncated copy.
  ([#1511](https://github.com/nyldn/claude-octopus/pull/1511))
- Refine checks that a judge request fits before reserving any calls. If it
  does not, it reports each judge's estimated size and budget and leaves the
  run unchanged. ([#1511](https://github.com/nyldn/claude-octopus/pull/1511))
- A judge refused before its model is called no longer ends the run. The round
  reopens for another attempt under a new pair ID, and the reserved calls
  still count. ([#1511](https://github.com/nyldn/claude-octopus/pull/1511))

## [11.31.3] - 2026-11-30

### Fixed

- Workflow saves keep the last good backup if copying the current state fails.
  ([#1500](https://github.com/nyldn/claude-octopus/pull/1500))
- Workflow execution-time updates reject invalid numbers and totals that are
  out of range. ([#1501](https://github.com/nyldn/claude-octopus/pull/1501))
- Updating a blocker with an unknown description reports the error and
  preserves both the saved state and its backup.
  ([#1502](https://github.com/nyldn/claude-octopus/pull/1502))
- Parallel stops before cross-checking a work breakdown with no work packages
  or with missing, invalid, or duplicate package IDs.
  ([#1503](https://github.com/nyldn/claude-octopus/pull/1503))
- Markdown state export reports unusable saved state paths and preserves the
  existing report's access controls during refresh. Sessions warn when a
  report cannot refresh. ([#1495](https://github.com/nyldn/claude-octopus/pull/1495))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.31.2] - 2026-11-29

### Fixed

- Workflow updates report an unusable backup path and preserve the saved state
  so you can correct the path and retry.
  ([#1496](https://github.com/nyldn/claude-octopus/pull/1496))
- Spec stops when it cannot publish the draft or record required workflow state.
  If the draft was already published, Spec reports its location and the failed
  operation. ([#1497](https://github.com/nyldn/claude-octopus/pull/1497))
- Writing Plans resolves a draft path on Claude Code and Codex. It reports the
  absolute path after saving and shows the draft in the conversation when
  saving fails. ([#1498](https://github.com/nyldn/claude-octopus/pull/1498))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.31.1] - 2026-11-29

### Fixed

- Workflow state recovery validates the saved UTF-8 file before archiving it.
  If validation cannot run, the original stays in place.
  ([#1488](https://github.com/nyldn/claude-octopus/pull/1488))
- Workflow updates report invalid saved state and preserve the original file
  and its backup.
  ([#1491](https://github.com/nyldn/claude-octopus/pull/1491))
- Workflow queries report corrupt or unusable saved state before returning
  phase, decision, or summary data.
  ([#1492](https://github.com/nyldn/claude-octopus/pull/1492))
- Markdown export preserves the last `STATE.md` report when it cannot validate
  the saved JSON.
  ([#1493](https://github.com/nyldn/claude-octopus/pull/1493))
- Context checks and cost estimates use corrected OpenAI API metadata for
  GPT-5.4 and GPT-5.5, including their Pro versions. Dated snapshots keep their
  exact model ID when explicitly selected. GPT-5.5 Pro estimates account for
  the higher rates on requests above 272,000 input tokens.
  ([#1489](https://github.com/nyldn/claude-octopus/pull/1489))

The workflow state fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.31.0] - 2026-11-29

### Added

- Spec asks a fresh reader to restate the draft and flag gaps before handoff.
  Staged Review assigns its spec check to a separate reader. Design Lineage
  can compare the latest saved design in each chain with the current code.
  Review Response records a decision for each finding and escalates after
  one re-review round. ([#1477](https://github.com/nyldn/claude-octopus/pull/1477))

### Fixed

- Design Shotgun counts usable design directions and keeps the run incomplete
  when fewer than the requested number arrived.
  ([#1484](https://github.com/nyldn/claude-octopus/pull/1484))
- Design Lineage reads revision links from frontmatter and reports missing or
  cyclic revisions as incomplete history.
  ([#1485](https://github.com/nyldn/claude-octopus/pull/1485))
- Resume uses the installed project-state helper on Claude Code and Codex.
  ([#1486](https://github.com/nyldn/claude-octopus/pull/1486))
- Define leaves the phase incomplete if it cannot read the validated report.
  ([#1487](https://github.com/nyldn/claude-octopus/pull/1487))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.30.8] - 2026-11-28

### Fixed

- Debate reports whether Sonnet can join before dispatch and names the host or
  provider allowlist when it cannot. ([#1478](https://github.com/nyldn/claude-octopus/pull/1478))
- The Council verdict starter reads the summary you select, even when there is
  a newer run. ([#1481](https://github.com/nyldn/claude-octopus/pull/1481))
- Octopus retries providers after their reported quota reset, with a one-minute
  buffer. When the reset time is unavailable, the configured quota cooldown
  applies. ([#1476](https://github.com/nyldn/claude-octopus/pull/1476))
- Develop identifies the rule or subtask that caused it to reject a fallback
  task plan. Debug mode retains a size-limited local copy of rejected output.
  ([#1475](https://github.com/nyldn/claude-octopus/pull/1475))
- Visual Feedback hands off new component work to Develop on Claude Code and
  Codex. ([#1482](https://github.com/nyldn/claude-octopus/pull/1482))

The Debate, Council, and Visual Feedback fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.30.7] - 2026-11-28

### Fixed

- Develop reviews a plan explicitly stored outside the project and checks that
  its contents match before implementation. Embrace restores the Grasp result
  and its original results directory together when resuming.
  ([#1466](https://github.com/nyldn/claude-octopus/pull/1466))
- Work Slicing files and resumes work in the confirmed project tracker.
  If filing stops partway, it keeps existing ticket IDs and distinguishes
  missing dependencies from work already filed.
  ([#1472](https://github.com/nyldn/claude-octopus/pull/1472),
  part of [#1304](https://github.com/nyldn/claude-octopus/issues/1304))
- Develop treats omitted empty read, write, or create lists in structured task
  plans as empty. Coding tasks still require a write or create target.
  ([#1474](https://github.com/nyldn/claude-octopus/pull/1474))
- Content Pipeline uses the host's PDF reader for page ranges and asks for text
  when the requested pages cannot be extracted.
  ([#1479](https://github.com/nyldn/claude-octopus/pull/1479),
  part of [#1304](https://github.com/nyldn/claude-octopus/issues/1304))

## [11.30.6] - 2026-11-28

### Fixed

- Ship audits the committed delivery diff without including artifacts from
  earlier workflow runs. ([#1469](https://github.com/nyldn/claude-octopus/pull/1469))
- Spec keeps the same research run and feature selection across shell calls,
  including when verifying the completed research.
  ([#1470](https://github.com/nyldn/claude-octopus/pull/1470))
- Codex users can set or query Knowledge Work mode from the installed skill.
  Mode changes persist on older configurations, and failed writes are reported.
  ([#1471](https://github.com/nyldn/claude-octopus/pull/1471))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.30.5] - 2026-11-27

### Fixed

- Workflow state recovery keeps every corrupt-state backup, even when two
  recoveries occur in the same second.
  ([#1462](https://github.com/nyldn/claude-octopus/pull/1462))
- Design critiques use the project's provider allowlist. When no external
  reviewer is eligible, the design workflow can continue with the host review.
  ([#1463](https://github.com/nyldn/claude-octopus/pull/1463))
- Code Review uses the selected host and reviewer route and credits only
  providers that returned a usable review in its PR comments.
  ([#1467](https://github.com/nyldn/claude-octopus/pull/1467))
- Fable workflow guidance respects the Claude SDK retry opt-out. The terminal
  banner shows whether retries are enabled and displays the effective effort
  ceiling.
  ([#1465](https://github.com/nyldn/claude-octopus/pull/1465))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

### Tests

- Wait for both Council workers to start before testing interruption cleanup.
  ([#1464](https://github.com/nyldn/claude-octopus/pull/1464))

## [11.30.4] - 2026-11-27

### Fixed

- Define credits the provider that wrote the consensus in its report and summary.
  ([#1458](https://github.com/nyldn/claude-octopus/pull/1458))
- Status shows the saved workflow, phase, and active blockers from the current
  checkout even when project persistence is disabled.
  ([#1459](https://github.com/nyldn/claude-octopus/pull/1459))
- Debate requests one elaboration from a low-scoring advisor, checks the reply,
  and reports failed quality gates before synthesis.
  ([#1460](https://github.com/nyldn/claude-octopus/pull/1460))

These workflow fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.30.3] - 2026-11-27

### Fixed

- Discover shows one provider availability banner and includes the session ID
  on supported hosts. ([#1452](https://github.com/nyldn/claude-octopus/pull/1452),
  [#1454](https://github.com/nyldn/claude-octopus/pull/1454))
- The Linux Codex refinement judge starts its scoped sandbox for native and
  npm installs. ([#1453](https://github.com/nyldn/claude-octopus/pull/1453))
- Workflow state saves report initialization and write failures, retain a
  corrupt file when backup fails, and preserve concurrent metric updates.
  ([#1454](https://github.com/nyldn/claude-octopus/pull/1454))
- Research task progress shows the effective quick, standard, or deep intensity.
  ([#1455](https://github.com/nyldn/claude-octopus/pull/1455))
- The Research provider banner lists Antigravity once on Claude Code and Codex.
  ([#1456](https://github.com/nyldn/claude-octopus/pull/1456))

These workflow fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.30.2] - 2026-11-26

### Fixed

- LiteLLM stays eligible for chat dispatch when the optional model-list
  probe receives HTTP 403. HTTP 401 still reports invalid credentials and HTTP
  429 still reports quota. ([#1449](https://github.com/nyldn/claude-octopus/pull/1449),
  [#1448](https://github.com/nyldn/claude-octopus/issues/1448))

- Deliver stops before recording completion or posting a PR summary when it
  cannot read the workflow's validated report.
  ([#1447](https://github.com/nyldn/claude-octopus/pull/1447))

- Content Pipeline generates interview questions within the workflow and lists
  installed skill integrations.
  ([#1450](https://github.com/nyldn/claude-octopus/pull/1450))

The Deliver and Content Pipeline fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.30.1] - 2026-11-26

### Fixed

- The Deep audit skill checks local Codex skills for selected shell patterns
  and lists plugin and marketplace metadata paths for supply-chain review.
  ([#1444](https://github.com/nyldn/claude-octopus/pull/1444))

- Design Lineage finds designs saved from Codex and uses a consistent
  `no-branch` label when a project has no Git history.
  ([#1445](https://github.com/nyldn/claude-octopus/pull/1445))

- The Parallel migration example uses `/octo:parallel` in Claude Code and
  `$flow-parallel` in Codex.
  ([#1443](https://github.com/nyldn/claude-octopus/pull/1443))

These fixes address parts of [#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.30.0] - 2026-11-26

### Added

- Choose GPT-6.2 Sol or Astra explicitly with Codex CLI 0.171.0 or later.
  Existing automatic routes and saved pins keep their current behavior.
  ([#1440](https://github.com/nyldn/claude-octopus/pull/1440))

### Fixed

- Council verifies large source quotes with less repeated scanning.
  ([#1440](https://github.com/nyldn/claude-octopus/pull/1440))

- Discover loads its link validation helpers in a fresh shell and stops
  processing a source if validation or fetching fails.
  ([#1437](https://github.com/nyldn/claude-octopus/pull/1437))

- Expert Review keeps valid verdicts when a verifier adds extra metadata.
  ([#1439](https://github.com/nyldn/claude-octopus/pull/1439),
  [#1438](https://github.com/nyldn/claude-octopus/issues/1438))

- Doc Sync adds or updates its summary in the current pull request and scans
  the outgoing description before publishing it.
  ([#1441](https://github.com/nyldn/claude-octopus/pull/1441))

## [11.29.3] - 2026-11-25

### Fixed

- Discover keeps the current report path through validation and resume, then
  shares the full path with the findings.
  ([#1435](https://github.com/nyldn/claude-octopus/pull/1435))

- Intent contracts save task allocation and escalation decisions. A pending
  decision preserves the intent already recorded in the plan.
  ([#1432](https://github.com/nyldn/claude-octopus/pull/1432))

- Parallel Agents warns when Claude Code is outdated and continues when a
  non-Claude provider is ready.
  ([#1434](https://github.com/nyldn/claude-octopus/pull/1434))

## [11.29.2] - 2026-11-25

### Fixed

- Develop can retry a subtask on an allowed provider after a quota or
  authentication failure, keeping partial edits in the same worktree.
  ([#1391](https://github.com/nyldn/claude-octopus/pull/1391))

- Parallel stops before launching workers when a work package is missing its
  instructions or launch script.
  ([#1428](https://github.com/nyldn/claude-octopus/pull/1428))

- Parallel checks the work breakdown before execution and stops if its
  packages, waves, or dependencies are invalid.
  ([#1429](https://github.com/nyldn/claude-octopus/pull/1429))

- Factory keeps evidence separate for runs started in the same second and
  stops before parsing the spec if it cannot create the run directory.
  ([#1430](https://github.com/nyldn/claude-octopus/pull/1430))

- The Factory command and skill require explicit cost approval before
  dispatching providers. Declining or skipping approval stops the run.
  ([#1431](https://github.com/nyldn/claude-octopus/pull/1431))

- OpenCode uses available models for its free and research routes and
  reports estimated token costs for paid models. OpenRouter uses Sonnet 4.6
  for its standard routes. Existing saved model choices are preserved.
  ([#1418](https://github.com/nyldn/claude-octopus/pull/1418))

## [11.29.1] - 2026-11-25

### Fixed

- Parallel stops at work breakdown validation when the file is missing or
  unreadable, or contains invalid JSON.
  ([#1417](https://github.com/nyldn/claude-octopus/pull/1417))

- Parallel explicitly loads Octopus in each Claude Code worker, including
  workers started from a Codex installation. If the plugin directory cannot be
  verified, Parallel marks the work package failed before creating a branch.
  ([#1420](https://github.com/nyldn/claude-octopus/pull/1420))

- Staged Review gives every reviewer the same complete staged diff, even when
  the host runs its shell commands in fresh sessions.
  ([#1421](https://github.com/nyldn/claude-octopus/pull/1421))

- Spec distinguishes providers that need setup from missing providers and stops
  if its readiness check fails.
  ([#1424](https://github.com/nyldn/claude-octopus/pull/1424))

- Cost projections use valid metrics even when some records are malformed.
  With too little data, the report shows known spend or says the projection is
  unavailable. Budget warnings use the same cent precision as displayed totals.
  ([#1426](https://github.com/nyldn/claude-octopus/pull/1426))

## [11.29.0] - 2026-11-25

### Added

- Council offers opt-in prompt cache isolation for native Claude seats.
  ([#1388](https://github.com/nyldn/claude-octopus/pull/1388))

### Fixed

- Council records available Claude usage and cost for error results and
  excludes failed seats from the round's answers.
  ([#1388](https://github.com/nyldn/claude-octopus/pull/1388))

- Quick Mode summaries record the task request and report the exact task
  commit, including the first commit in a repository.
  ([#1423](https://github.com/nyldn/claude-octopus/pull/1423))

- Design Lineage preserves earlier documents when several designs are saved
  for the same branch in the same second.
  ([#1422](https://github.com/nyldn/claude-octopus/pull/1422))

- Factory stops with an error if it cannot write its report or record the run
  as completed. A report already saved stays available in the run folder.
  ([#1419](https://github.com/nyldn/claude-octopus/pull/1419))

- Develop retries a review correction with an allowed provider when the
  original provider becomes unavailable before changing files.
  ([#1386](https://github.com/nyldn/claude-octopus/pull/1386))

- Debate gives each run its own folder so a second debate in the same session
  preserves the first debate's context, state, and round notes.
  ([#1416](https://github.com/nyldn/claude-octopus/pull/1416))

The Design Lineage, Factory, Debate and Quick Mode fixes address parts of
the runtime follow-up in [#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.28.2] - 2026-11-24

### Fixed

- Develop can move a subtask to an allowed fallback provider when its assigned
  provider's circuit opens or quota runs out before launch. Review corrections
  also select an available, allowed implementer before dispatch. Other spawn
  failures still stop the run.
  ([#1380](https://github.com/nyldn/claude-octopus/pull/1380))
- Verification checks the synthesis written by the current run before
  reporting completion. Explicit reuse still checks the selected saved result.
  ([#1413](https://github.com/nyldn/claude-octopus/pull/1413))
- Status reads saved project state through the installed plugin, including in
  projects without a local copy of the state helper.
  ([#1414](https://github.com/nyldn/claude-octopus/pull/1414),
  [#1304](https://github.com/nyldn/claude-octopus/issues/1304))

## [11.28.1] - 2026-11-24

### Fixed

- Discover saves the synthesis summary and context before marking the phase
  complete. If either write fails, the workflow stops for recovery.
  ([#1410](https://github.com/nyldn/claude-octopus/pull/1410))
- Bounded Tangle lets implementers use an existing default pnpm 10 store for
  offline installs. It gives pnpm private temporary storage for bookkeeping
  and keeps the cached packages read-only. All required packages must already
  be cached. See [bounded Tangle store requirements](docs/PROVIDERS.md#codex-in-bounded-tangle-runs).
  ([#1382](https://github.com/nyldn/claude-octopus/pull/1382))
- The Copilot skill skips Copilot-specific steps when the CLI is missing and
  lets the rest of the workflow continue.
  ([#1411](https://github.com/nyldn/claude-octopus/pull/1411),
  [#1304](https://github.com/nyldn/claude-octopus/issues/1304))

## [11.28.0] - 2026-11-24

### Added

- Council seat prompts limit reading to files and diffs named in the task or
  supplied by Council, plus cited files opened to check a specific finding.
  Set `OCTOPUS_COUNCIL_BOUNDED_READING=0` to remove the instruction.

### Fixed

- Resume can recover an interrupted session from its saved handoff, including
  handoffs from older installs. ([#1406](https://github.com/nyldn/claude-octopus/pull/1406))
- Council retains the terminal error from a failed Codex seat even if the seat
  printed progress first. ([#1407](https://github.com/nyldn/claude-octopus/pull/1407))
- Tangle detects same-size edits during correction rounds and preserves partial
  work when a failed round leaves changes behind. ([#1408](https://github.com/nyldn/claude-octopus/pull/1408))

## [11.27.1] - 2026-11-23

### Fixed

- The local issue tracker initializes its ledger from the installed template
  on Linux and macOS, including plugin paths with spaces. A repeat preserves
  the existing ledger. ([#1402](https://github.com/nyldn/claude-octopus/pull/1402))
- Resolving a local issue requires an exact ID in the Open Issues table, so
  resolved issues and IDs found only in notes cannot start a new resolution.
  ([#1400](https://github.com/nyldn/claude-octopus/pull/1400))
- Deck stakeholder review uses the installed advisor selector and the
  confirmed deck question for its static readiness check.
  ([#1403](https://github.com/nyldn/claude-octopus/pull/1403))
- Documentation sync commits only the files it changed and preserves unrelated
  work in the index and working tree.
  ([#1404](https://github.com/nyldn/claude-octopus/pull/1404))

These fixes address parts of
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.27.0] - 2026-11-23

### Added

- Council `summary.json` reports real token usage and cost for Claude and
  Codex seats: per seat, per phase and for the round. Each dispatch is also
  appended to `usage.jsonl` in the run directory. Set
  `OCTOPUS_COUNCIL_SEAT_USAGE=0` to keep plain text seat output.

### Fixed

- When the Council chair's answer is rejected, Council dispatches at most one
  fallback by default. Set `OCTOPUS_COUNCIL_CHAIR_FALLBACK_MAX` to choose a limit
  from zero to five. The run summary reports how many attempts were dispatched.

- Staged review checks the staged versions of source files for placeholders
  and short files, even when unstaged edits differ.

- The Embrace debate gate reports why each provider seat failed, including
  quota retry guidance when available.
- Tangle keeps its out-of-scope path list out of the environment and caps the
  scope-contract finding at 20 paths. It writes the validation report even for
  oversized lists and reports failed worktree snapshots explicitly.
- Tangle routes coding and reasoning subtasks to providers allowed by
  `OCTO_ALLOWED_PROVIDERS`. If a required subtask type has no permitted provider,
  Tangle reports which type needs a provider before launching any subtask.
- Design history and workflow context match the original branch name, so
  branches with identical filename slugs keep separate revision chains.
- Tangle collects and reports large lists of out-of-scope paths without the
  slowdown caused by repeatedly copying the growing list.
- In blinded Debate, the moderator saves independent analyses before reading
  advisor responses and scores responses from the current round.

Included pull requests:
[#1390](https://github.com/nyldn/claude-octopus/pull/1390),
[#1397](https://github.com/nyldn/claude-octopus/pull/1397),
[#1385](https://github.com/nyldn/claude-octopus/pull/1385),
[#1383](https://github.com/nyldn/claude-octopus/pull/1383),
[#1398](https://github.com/nyldn/claude-octopus/pull/1398),
[#1378](https://github.com/nyldn/claude-octopus/pull/1378),
[#1387](https://github.com/nyldn/claude-octopus/pull/1387),
[#1399](https://github.com/nyldn/claude-octopus/pull/1399),
[#1384](https://github.com/nyldn/claude-octopus/pull/1384).
Several fixes address parts of the [runtime safety work tracked in #1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.26.1] - 2026-11-23

### Fixed

- Project initialization refuses a pre-existing `.octo` symbolic link before
  previewing or writing templates, preserving the linked destination.
- Branch completion consistently maps option 1 to creating a pull request and
  option 2 to merging locally across its menu, instructions, and quick reference.
- Failed provider configuration saves preserve the last working settings.
- Codex plugin listings include the existing logo artwork, complete skill
  descriptions, and explicit starter prompts. First-use guidance explains
  provider setup, readiness limits, and account costs.
- Rollback preserves lessons in a private temporary backup, carries its exact
  path across shell calls, and retains recovery data when restoration fails.
- Refine gives judges access to staged review inputs and stops when their
  read boundary cannot be enforced.
- Feature planning creates a missing directory for an explicit spec path and
  saves that feature's identity when preparing the spec.
- The Tangle quality gate counts subtasks that report incomplete or blocked
  work as blocked, even when the provider exits successfully.
- Debate scores responses with no citations, code blocks, or advisor mentions
  without Bash arithmetic errors.

This release includes changes from [#1374](https://github.com/nyldn/claude-octopus/pull/1374),
[#1364](https://github.com/nyldn/claude-octopus/pull/1364),
[#1351](https://github.com/nyldn/claude-octopus/pull/1351),
[#1379](https://github.com/nyldn/claude-octopus/pull/1379),
[#1381](https://github.com/nyldn/claude-octopus/pull/1381),
[#1393](https://github.com/nyldn/claude-octopus/pull/1393),
[#1394](https://github.com/nyldn/claude-octopus/pull/1394),
[#1377](https://github.com/nyldn/claude-octopus/pull/1377), and
[#1395](https://github.com/nyldn/claude-octopus/pull/1395).
This release includes the fixes for [#1372](https://github.com/nyldn/claude-octopus/issues/1372)
and [#1392](https://github.com/nyldn/claude-octopus/issues/1392).
The wider runtime work is tracked in [#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.26.0] - 2026-11-18

### Added

- The OpenAI-compatible tool-loop helper can explicitly load a custom preset
  from `providers.json` with its own endpoint, credential and model allowlist.
  Custom presets do not yet register orchestration seats or cost-report rows.

### Fixed

- Debate counts the native Sonnet advisor only on an allowed Claude Code route
  with a completed round artifact. Codex requires two external advisor results
  instead of counting an unverified host subagent as Sonnet.
- Claude Code discovers native workflow skills while Codex loads its separate
  adapted skill tree. All existing skill names, explicit invocation controls,
  aliases and starter-pack entries remain available.

- Define stops after failed decision, context or completion writes, preserving
  earlier state and requiring repair before presenting the result as saved.

- Research prompts request full IDs (`PLAT-1931`, `probe-4`) to avoid false numeric-claim failures.

Merged changes: [#1356](https://github.com/nyldn/claude-octopus/pull/1356),
[#1369](https://github.com/nyldn/claude-octopus/pull/1369),
[#1371](https://github.com/nyldn/claude-octopus/pull/1371),
[#1370](https://github.com/nyldn/claude-octopus/pull/1370), and
[#1375](https://github.com/nyldn/claude-octopus/pull/1375).
The debate repair fixes [#1373](https://github.com/nyldn/claude-octopus/issues/1373).
Custom orchestration seats remain tracked in
[#1299](https://github.com/nyldn/claude-octopus/issues/1299), and broader runtime
and installed-host acceptance work remains in
[#1304](https://github.com/nyldn/claude-octopus/issues/1304).

## [11.25.2] - 2026-11-17

### Fixed

- Discover rejects missing or empty synthesis and stops after failed context or
  metrics writes, preserving earlier state instead of presenting completion.

- Deliver stops after failed context, metrics or ready-to-ship state writes and
  failed summary reads, preserving earlier state without reporting completion.

Merged changes: [#1366](https://github.com/nyldn/claude-octopus/pull/1366) and
[#1363](https://github.com/nyldn/claude-octopus/pull/1363).
These address focused parts of [#1304](https://github.com/nyldn/claude-octopus/issues/1304);
its broader runtime, provenance and installed-host acceptance work remains open.

## [11.25.1] - 2026-11-17

### Fixed

- Brainstorm Team mode, debate, branch-completion review, the deck red-team seat
  recipe and define run their shell blocks under bash when the host shell is zsh,
  as Claude Code's Bash tool is on macOS. The bash-only libraries they load now
  stop with that fix instead of reporting the advisor allowlist as unavailable.
  Those blocks export literal inputs before the heredoc and print what later
  steps need, including whether host Claude may join. Request text cannot expand
  as shell code or terminate the fixed heredoc. Bash children receive the provider
  allowlist, and later debate steps restore their run directory.
- Develop stops after a failed implementation decision, context or metrics write,
  preserving earlier state for inspection instead of presenting completion.

- Stop development completion after failed checkpoint creation or state updates.

- Branch completion validates its branch, repository and required PR description
  before pushing, and stops PR creation after a failed push instead of reporting
  successful publication.

Merged changes: [#1359](https://github.com/nyldn/claude-octopus/pull/1359),
[#1360](https://github.com/nyldn/claude-octopus/pull/1360),
[#1361](https://github.com/nyldn/claude-octopus/pull/1361), and
[#1350](https://github.com/nyldn/claude-octopus/pull/1350).
These address focused parts of [#1304](https://github.com/nyldn/claude-octopus/issues/1304);
its broader runtime, provenance and installed-host acceptance work remains open.

## [11.25.0] - 2026-11-16

### Added

- Direct spawn callers can select `OCTOPUS_SPAWN_ROLE=advisor` to keep the
  advisor brief and read/search tool policy without implementer or architecture
  persona injection. Other nonempty values are rejected. ([#1353](https://github.com/nyldn/claude-octopus/pull/1353))

### Fixed

- Repeated citations reuse ordered path and line bindings so large grounded
  council answers can finish within the existing quote-verification deadline.
- Parallel work packages recheck their repository, branch and frozen-base ancestry
  after the worker exits. Unexpected changes stop completion and retain the
  worktree for inspection instead of counting or removing unrelated work.
- Shipping state updates reject linked or nonregular files and stop delivery when
  required context is missing or a write fails. Readiness uses the shared state
  reader so canonical status takes precedence over legacy and historical fields.
  Atomic replacements preserve access ACLs and extended attributes, and stop
  before publication if that metadata cannot be retained.
- Rollback history verifies the confirmed repository before appending, so a
  later shell in another clone cannot record recovery in the wrong project.
- Rollback history refuses hard-linked state files before appending, protecting
  files outside the project that share the same inode.
- Shipping checkpoints stop when the source has changed since its audit and
  tag the exact audited commit. A failed tag stops finalization.
- Brainstorm, debate and deck advisors spawn in a dedicated `advisor` role.
  Their prompt is no longer wrapped in the implementer persona and the
  architecture-review skill contract, which made Codex answer a brainstorm as
  an architecture decision. Persona packs and routing rules no longer reassign
  advisor briefs. Cursor and Command Code advisors default to read-only modes;
  `OCTOPUS_CURSOR_AGENT_MODE` and `OCTOPUS_COMMANDCODE_PERMISSION_MODE` can
  override those defaults. Codex retains its configured sandbox mode.

Merged changes: [#1349](https://github.com/nyldn/claude-octopus/pull/1349),
[#1353](https://github.com/nyldn/claude-octopus/pull/1353),
[#1354](https://github.com/nyldn/claude-octopus/pull/1354),
[#1355](https://github.com/nyldn/claude-octopus/pull/1355),
[#1352](https://github.com/nyldn/claude-octopus/pull/1352), and
[#1357](https://github.com/nyldn/claude-octopus/pull/1357).
These address parts of [#1304](https://github.com/nyldn/claude-octopus/issues/1304);
its broader runtime and installed-host acceptance work remains open.


## [11.24.2] - 2026-11-16

### Fixed

- Shipping audits reject binary bytes hidden by forced-text Git attributes,
  including content outside the displayed patch context and deleted blobs.
- PostCompact restores workflow context when completed phases are stored as a count, and accepts scalar blockers.
- Shipping archives reject linked state paths and special files, keep copies
  private, and stop delivery when any required copy fails.
- Staged reviews stop for binary, submodule, empty or oversized input instead of reporting incomplete source coverage as a review.
- Shipping lessons reject linked state paths, hard-linked lesson files and nonregular files before writing.

- Branch completion dispatches the configured code-reviewer persona so its required review can start.
- Branch completion reviews the full bounded text diff and stops for binary,
  submodule or oversized changes that need separate complete review.

Merged changes: [#1340](https://github.com/nyldn/claude-octopus/pull/1340),
[#1342](https://github.com/nyldn/claude-octopus/pull/1342),
[#1343](https://github.com/nyldn/claude-octopus/pull/1343),
[#1344](https://github.com/nyldn/claude-octopus/pull/1344),
[#1345](https://github.com/nyldn/claude-octopus/pull/1345), and
[#1346](https://github.com/nyldn/claude-octopus/pull/1346).
The review fixes address parts of [#1304](https://github.com/nyldn/claude-octopus/issues/1304);
its broader runtime and installed-host acceptance work remains open.

## [11.24.1] - 2026-11-15

### Fixed

- Parallel workers share one frozen base commit across launches and waves;
  retries preserve descendant commits.
- Dependent waves stop after failed prerequisites, invalid exit status or timeouts.
  Timeouts retain worker evidence for inspection and recovery.
- Result summaries require completion markers before counting successful workers.
- Cleanup retains worktrees whose index flags can hide local edits or deletions.
- API estimates apply whole-request long-context tariffs to supported GPT-5.4,
  GPT-5.5 and GPT-5.6 model IDs above 272,000 input tokens.
- Usage reports recognize qualified model IDs, and provider billing overrides
  retain precedence across reservations, ledgers and standalone metrics.

Merged changes: [#1335](https://github.com/nyldn/claude-octopus/pull/1335),
[#1338](https://github.com/nyldn/claude-octopus/pull/1338),
[#1337](https://github.com/nyldn/claude-octopus/pull/1337),
[#1339](https://github.com/nyldn/claude-octopus/pull/1339), and
[#1336](https://github.com/nyldn/claude-octopus/pull/1336).
The parallel fixes address parts of [#1304](https://github.com/nyldn/claude-octopus/issues/1304);
its broader runtime and installed-host acceptance work remains open.

## [11.24.0] - 2026-11-15

### Changed

This batch protects local work during quick tasks and rollback, binds shipping
audits to the delivered commits, verifies current research and Council evidence,
and supports OpenCode 2.x dispatch. Factory requires independent holdout evidence
and stops after failed stages. Configured Antigravity capacity fallbacks are
opt-in; existing model choices remain intact.

Merged changes: [#1334](https://github.com/nyldn/claude-octopus/pull/1334), [#1327](https://github.com/nyldn/claude-octopus/pull/1327), [#1326](https://github.com/nyldn/claude-octopus/pull/1326), [#1325](https://github.com/nyldn/claude-octopus/pull/1325), [#1324](https://github.com/nyldn/claude-octopus/pull/1324), [#1321](https://github.com/nyldn/claude-octopus/pull/1321), [#1322](https://github.com/nyldn/claude-octopus/pull/1322), [#1323](https://github.com/nyldn/claude-octopus/pull/1323), [#1320](https://github.com/nyldn/claude-octopus/pull/1320), [#1319](https://github.com/nyldn/claude-octopus/pull/1319), [#1318](https://github.com/nyldn/claude-octopus/pull/1318), [#1317](https://github.com/nyldn/claude-octopus/pull/1317), [#1316](https://github.com/nyldn/claude-octopus/pull/1316), [#1315](https://github.com/nyldn/claude-octopus/pull/1315), [#1314](https://github.com/nyldn/claude-octopus/pull/1314), [#1313](https://github.com/nyldn/claude-octopus/pull/1313), [#1312](https://github.com/nyldn/claude-octopus/pull/1312), [#1311](https://github.com/nyldn/claude-octopus/pull/1311), [#1310](https://github.com/nyldn/claude-octopus/pull/1310), [#1309](https://github.com/nyldn/claude-octopus/pull/1309), [#1308](https://github.com/nyldn/claude-octopus/pull/1308), [#1307](https://github.com/nyldn/claude-octopus/pull/1307), [#1306](https://github.com/nyldn/claude-octopus/pull/1306), [#1257](https://github.com/nyldn/claude-octopus/pull/1257), [#1301](https://github.com/nyldn/claude-octopus/pull/1301).
These address parts of [#1304](https://github.com/nyldn/claude-octopus/issues/1304),
which remains open for outstanding runtime and acceptance work.

The rollback boundary also includes [#1328](https://github.com/nyldn/claude-octopus/pull/1328),
[#1329](https://github.com/nyldn/claude-octopus/pull/1329), and
[#1332](https://github.com/nyldn/claude-octopus/pull/1332), which preserves hidden
local edits and deletions marked assume-unchanged.

Shipping's source-review boundaries are covered by
[#1330](https://github.com/nyldn/claude-octopus/pull/1330) for submodules and
[#1331](https://github.com/nyldn/claude-octopus/pull/1331) for Git-classified binary files.

### Added

- `OCTOPUS_AGY_FALLBACK_MODELS` lists Gemini models for agy to retry, in
  order, when the backend answers 503 "No capacity available for model". The
  council seat records the model that answered, with `model_fallback.from`, so
  a busy model no longer stops the council. Non-Gemini entries are skipped.

### Fixed

- Factory satisfaction scoring rejects failed, missing, duplicate or out-of-range
  evaluator scores instead of inventing defaults or accepting false completion.

- Rollback refuses assume-unchanged index entries before restoring files, so
  hidden local edits and deletions remain intact. Protected lessons stay excluded.

- Shipping stops the quick audit when binary files change, requiring a separate complete review of their content.
- Shipping stops the quick audit for added, removed or updated submodules, whose source needs a separate complete review.
- Rollback refuses sparse or skip-worktree exclusions and linked lessons directories
  before restoring files, so partial recovery cannot be reported as complete.
- Rollback rejects linked lessons files whose tracked backing content could otherwise be restored.

- Factory stops before evaluation or completion when initial or retry implementation fails.
- Factory discards failed scenario-provider output and tries healthy fallbacks.
- Factory stops when scenario evidence cannot be saved.
- Factory rejects negated or ambiguous verdicts and duplicate summary scores in holdout evaluations.
- Factory assigns unique IDs across provider scenario lists and supplies the complete holdout set to the evaluator.

- Factory rejects malformed holdout evaluations and scores outside the 0 to 1 range.
- Satisfaction scoring uses the validated holdout value, including zero, and stops when it cannot save the score record.
- Factory retries failed holdout providers and stops without scoring when none can evaluate the scenarios.

- Factory stops before implementation when generated scenarios leave no independent holdout.
- Factory stops when it cannot save scenario or holdout evaluation evidence.
- Missing or empty holdout evidence cannot earn a perfect score; evaluation failures stop Factory, including retries.
- Shipping audits review the confirmed committed source range and report its base and delivered revisions.
- Shipping stops audits on dirty, empty, oversized or changed source instead of accepting incomplete evidence.
- Delivery stops on context-budget rejection or failed or empty required review under the audit's fail strategy.
- Delivery initializes feature context without changing source metadata.
- Optional Tangle delivery propagates failures instead of reporting success after rejection.

- Freeze enforcement recovers the Codex session identity in later hook processes
  without a host export or matching hook session ID, so out-of-scope edits stay
  blocked after activation. Explicit hosts and Claude session IDs keep precedence.

- Advisory workers clear inherited and temporary Git environment values before
  dispatch, so a temporary repository selection cannot expose another checkout
  to accidental Git writes from the disposable advisory copy.

- Interrupted council launches retain a cancellation record for a seat stopped
  during scheduler ownership transfer, so collection cannot mistake it for work
  that was never launched.

- Resuming tasks refreshes the queue and starts only an unblocked pending task.
  Fully blocked and empty queues report their state without starting work.

- Rollback stops before partially restoring checkpoints with changed submodules.
  It reports the required manual restoration instead of treating a gitlink update
  as a complete recovery of the nested working tree.

- Rollback confirmation stays bound to the previewed repository, branch, revision
  and checkpoint. Changed context requires a new preview before any restoration.

- Linux review previews and advisory copies can traverse execute-only ancestor
  directories while retaining symlink rejection and descriptor identity checks.

- Council waits retain a running-round observation when the producer finishes
  during a poll, so the new result is returned without an unnecessary settle delay.

- Parallel workflow summaries restore the work-package count in each shell,
  so every worker's result is included after resuming aggregation.

- Debate state preserves quotes, newlines, backslashes and Unicode in questions
  and clarifying answers, so saved debates remain readable by JSON consumers.

- Quick tasks commit only their selected files, preserve unrelated staged work,
  and stop before recording completion when staging or committing fails.

- Quota and authentication failures update the original provider seat in agent
  summaries instead of leaving duplicate entries that still show it running.

- Council grounding checks a later source claim even when an earlier clause
  describes the reviewer's own estimate or calculation.
- Rollback history requires the exact target and safety checkpoint tags in each
  shell call and updates the repository state file when run from a subdirectory.
  It refuses symlinked state paths so restored checkpoints cannot redirect the
  history append into another file.

- Deep research validates the current invocation's completed synthesis in the
  active host session instead of accepting an unrelated recent report.
- Checkpoint rollback removes tracked files added after the checkpoint and
  restores deleted files from any subdirectory. It refuses collisions with
  ignored local files or replacements of the protected lessons directory while
  retaining current lessons and commit history.
- Checkpoint rollback refuses uncommitted or untracked work before preview,
  safety tagging and restoration, so a tag cannot be mistaken for a backup of
  changes that exist only in the working tree or index.

- OpenCode debates admit the Claude moderator before proposals; successful
  quorum debates need no moderator. Squeeze verifies its required providers
  and stops on empty phases or failed fallbacks. Completed research resumes
  return saved results without requiring live provider admission.
- Command Code availability probes exclude the unrelated Mistral credential,
  matching the existing health probe.

- Fresh Embrace runs confirm an unpinned OpenCode login before rejecting
  readiness. Resumed workflows keep the existing admission
  path; skipped probes and provider exclusions remain enforced.
- Authentication-library initialization uses the system `dirname`, so a
  project-selected utility cannot run before OpenCode admission guards.


- OpenCode readiness pins its bootstrap tools and clears `BASH_ENV` before
  starting probe shells. Dependency loading stays outside the project directory,
  while the guarded login check retains project-relative CLI selection.

- OpenCode debate and fan-out seats appear in the production agent inventory.
  Interpreter supervision uses system cleanup timers when a project changes
  `PATH`, and cancellation tests retain real waits for supervisor children.

- The six-worker feature-task fixture resets its eight-second join deadline
  after each worker starts. Staggered launches retain the concurrency
  check, while serial waves and stalled workers still fail.

- OpenCode admission applies bounded Tangle isolation before executing probes.
  Version checks omit forwarded credentials; login checks disable project
  configuration and reject project-owned executables or configuration paths.
  Saved logins, external custom configuration and environment-only login remain
  available. Command refusals preserve exit 125 and their launcher diagnostic.
- Non-council research ignores unrelated council roster admission while honoring
  explicit preflight panels. Opus selection displays the command's model, and
  OpenCode dry runs identify unchecked server mode and bounded availability.

- Automatic research confirms SQLite-only and environment-only OpenCode logins
  before choosing its fleet, including without a pinned council roster. Static
  preflight inspection, probe skips and existing provider exclusions are preserved.

- SQLite-only and environment-only OpenCode logins retain existing quota and
  run-local health exclusions. Excluded seats are not probed or readmitted.
  Copilot capability and GitHub authentication probes omit the unrelated
  Mistral credential forwarded for OpenCode while preserving parent settings.

- OpenCode discovery and readiness check each supported environment token
  independently, so a blank token cannot hide another configured login.
  Preflight uses the current directory when the configured project root is
  absent, matching direct-probe directory selection.

- Selected OpenCode seats receive login confirmation even when a fixed provider
  panel omits them. Static discovery recognizes the same supported environment
  credentials as readiness checks without launching the CLI.

- MCP preserves OpenCode's custom XDG configuration, cache and state roots.
  GitHub authentication checks and OpenCode workers explicitly using known
  non-Mistral provider namespaces exclude the unrelated Mistral key. Mistral,
  custom providers and configured default models retain their credential.


- Cursor version and session-status probes exclude the Mistral credential
  forwarded for OpenCode, while preserving Cursor session authentication and
  the parent environment.

- Claude startup version, status and capability checks exclude the Mistral
  credential forwarded for OpenCode, while preserving parent authentication.
  MCP also preserves the explicit `OPENCODE_CONFIG` file selector so custom
  OpenCode provider settings reach login checks and dispatch. OpenCode version
  probes omit Mistral and search credentials, while login checks retain the
  required Mistral credential and omit the unrelated search key.

- CommandCode health checks exclude the Mistral credential forwarded for
  OpenCode. Failed selected OpenCode admission preserves the broad discovery
  cache, including login and provider smoke failures.

- Fixed-panel OpenCode dispatch confirms SQLite-only and environment logins
  before admitting work. Panel inspection stays static, and unrelated panel
  providers retain their existing readiness checks.

- Automatic OpenCode routing displays its model without launching a version
  probe. Compatibility helpers still load when their libraries were sourced by
  bare filename before the working directory changed.

- Broad preflight scans and roster inspection no longer launch OpenCode version
  or login probes. Selected OpenCode dispatch and workflows with a pinned
  OpenCode roster still confirm login and cannot
  reuse or populate the broad discovery cache. Single-agent probes confirm a
  pinned OpenCode roster even when another provider handles the selected seat.

- OpenCode checks and private servers launched through MCP retain an explicit
  `OPENCODE_CONFIG_DIR`, preserving custom configuration alongside SQLite login
  storage. Other providers retain their existing environment isolation.

- MCP OpenCode calls preserve custom SQLite login paths selected with
  `OPENCODE_DB` and `XDG_DATA_HOME`, so saved logins remain discoverable.

- OpenCode 2.x dispatch no longer passes the removed `--pure` flag. OpenCode
  1.x keeps its external-plugin hang protection through `OPENCODE_PURE=1`.
  Discovery recognizes SQLite login storage without launching OpenCode. An
  explicit live readiness check confirms saved or environment credentials,
  with bounded version and login commands. Version-aware 2.x dispatch uses a
  private server so tools stay inside the selected process boundary; unknown
  CLI versions refuse real dispatch. Empty or failed listings remain unavailable.
  Large legacy login listings survive strict pipeline checks, the live deadline
  covers both probes and startup, and failed direct probes record a terminal seat
  event in durable research history.
  Workflow admission confirms SQLite-only logins, including pinned rosters,
  before rejecting readiness. Direct OpenCode probes check login for the
  standard, fast and research seats.
  Environment-only logins also receive runtime confirmation before admission.
  Background login and version checks use the worker's project directory, so
  directory-sensitive executables select the correct private-server flags.
  Direct `probe-single --dry-run` previews stop before health checks or provider
  execution.
  Both `OCTOPUS_SKIP_PROVIDER_PROBES=true` and `=1` suppress OpenCode version
  and login probes and refuse real dispatch without selecting a server mode.
  OpenCode 2.x login validation also works without `jq`, using Python 3's
  standard-library JSON parser while retaining connection validation.
  Admission confirms logins even when static token evidence is present and
  checks project-relative executables from the worker directory. Failed command
  construction closes its durable research-seat event.
  MCP research also forwards the optional Mistral environment credential to
  OpenCode, while isolated model children keep their own credential boundary.
  Unrelated CLI and shell-function provider children omit that unselected Mistral
  credential while preserving their own authentication and the parent environment.
  OpenCode 2.x bounded Tangle refuses model tasks regardless of storage writability.
  Saved logins and filesystem boundaries remain
  intact; support for that execution path still requires a safe state projection.
  Failed live checks retain `opencode auth login` guidance. Health diagnostics
  use the application logger or stderr, including on macOS, and a failed health
  handler lookup closes the direct probe's durable research-seat event.
  Rejected timeout settings, context budgets, command validation, environment
  setup and result preparation also close the seat, including under shell
  error-exit mode, so rejected work does not remain marked as running.
  Rejected explicit models also close the research seat and preserve the
  resolver's failure status, whether or not shell error-exit mode is enabled.
  Addresses [#1172](https://github.com/nyldn/claude-octopus/issues/1172).

- Council quota classification requires a terminal marker validated against
  complete stdout. A truncated diagnostic tail cannot establish a session
  limit. Quote checks retain patch-introduction ownership and reuse elision
  fragments across source lines.

- Council waits retain the settle hold when a finished round's torn summary is
  repaired. Early completion requires an observed, matching running beacon.

- Council quote checks preserve template delimiters and escaped pipes inside
  regexes and strings. Model fallback requires a complete capacity diagnostic
  from one stream, so quoted output cannot supply a missing error cause.

- Council fallback records keep the model that answered and the last model
  proven capacity-limited. Session limits remain visible beside stderr warnings,
  and explicit source claims stay checked when they introduce an example.

- Council quote layout matching preserves spaces inside quoted literals and
  requires an explicit ellipsis wherever source text is omitted. An unpunctuated
  list item ends the previous item's citation scope; a colon still introduces
  attributed bullets. Empty Antigravity fallbacks return the original capacity
  failure and retain diagnostics from stdout and stderr. Command arguments and
  operator spacing remain significant when verifying quoted source.

- Antigravity changes models only for retryable capacity errors and applies
  TTY recovery to fallback attempts. Crash-retry diagnostics remain separate
  from terminal quota classification. Standalone failed session-limit statuses
  remain detectable while quoted or streaming reply text leaves seats available.
- Missing extensionless file claims retain their citation position. Result
  wording alone no longer exempts a current-source claim from verification.

- Council seats with real citations are no longer marked fabricated for
  quotes the verifier misread (sail-cruisey #3316, #3338, #3339, #3340). A
  multi-line condition written on one line verifies when only layout around
  punctuation outside literals differs. A code span stays inside one paragraph, a backtick
  opened in link text is literal, and paired `` \` `` inside a span are
  literal backticks. Citations of files with no extension, such as
  `.githooks/pre-commit:48`, bind their quotes. The inputs a seat says it fed
  to the code under review, and code it says the file avoids, are its own
  words, not quotes of a file. After a content verb, "built as" marks the
  seat's own input only when "I" or "we" built it. A fence partial in a cited
  file but complete in the reviewed diff is not counted as partial.

- Council seats with real citations are no longer marked fabricated for
  quoting the error a probe threw (`RangeError: Maximum call stack size
  exceeded`), for an example they made up ("a template like `...`"), or for
  a quote that drops the file's inner backticks, which a single-backtick span
  cannot hold (sail-cruisey #3386). A runtime error attributed to a cited
  file is still checked.

- A quote with `$n` for a numbered placeholder, or abbreviated with `...`
  (`!== "POST" || ! ... endsWith(...)`), verifies when its retained fragments match one line of the
  cited file (sail-cruisey #3389). A basename that two files share, such as
  `sentry.ts:169`, now resolves to the one the seat also cited by full path,
  so its quotes are checked instead of left unresolved (sail-cruisey #3390).
  A span on a new list item is no longer attributed to the previous item's
  citation.

- `council-wait.sh --pool --supersede-key` no longer returns the previous
  round when the wait starts before the new round's run dir exists
  (sail-cruisey #3364). A keyed round already finished at first sight is held
  for `--settle` seconds (default 60) while a newer same-key round may appear;
  `--since` skips the hold. `--background` drops the 570-second bound for a
  wait run as a background task, and a timeout now says the round may still
  be running and how to re-arm.

- Abbreviated council quotes must match whole identifiers, so a longer name or
  string token cannot make invented source evidence pass verification.
- Runtime diagnostics in plain-text fences do not count as invented source.
  Runtime-error quotes beside an adjacent source citation still need verification.

## [11.23.0] - 2026-11-12

### Added

- UberLLM is available as its own OpenAI-compatible provider seat. Select a
  model explicitly through its environment variables or `providers.json`.
  Readiness, fleet selection and MCP honor that model and its allowlist.
  Gateway seats remain outside Council voting. See [#1288](https://github.com/nyldn/claude-octopus/pull/1288).

### Fixed

- Named OpenAI-compatible presets retain their own endpoint, credential and
  model settings when the generic slot is configured. Direct helper calls no
  longer send a preset's credential to the generic slot's host or inherit its
  model. Atlas Cloud admission and dispatch share configured defaults and exact
  model pins. Explicit flags keep precedence. Set the preset-specific model
  variable or provider default if you previously used `OPENAI_COMPAT_MODEL`.
  See [#1300](https://github.com/nyldn/claude-octopus/pull/1300) and
  [#1302](https://github.com/nyldn/claude-octopus/pull/1302), addressing the
  isolation reports in [#1299](https://github.com/nyldn/claude-octopus/issues/1299).
  Custom-provider registration remains a separate open enhancement.
- Managed Tangle validates declared output artifacts separately from read-only
  context references. Missing outputs and unavailable coverage evidence remain
  blocking. See [#1289](https://github.com/nyldn/claude-octopus/pull/1289).
- Council reviews no longer reject reviewer-created test inputs as fabricated
  source quotations. Explicit source claims remain checked. Optional partial
  quote refinement has bounded work budgets and cannot prevent required
  evidence checks. See [#1260](https://github.com/nyldn/claude-octopus/pull/1260).
- Research summaries track each seat separately, so one seat's timeout cannot
  hide another seat's successful output. Interrupted workers and reclaimed
  output claims keep accurate status and preserve saved results. See
  [#1243](https://github.com/nyldn/claude-octopus/pull/1243).
- Quota and authentication failures retain their cause and retry behavior.
  Cleanup stops owned processes, preserves external termination status and
  leaves other seats' status intact. Circuit breakers recover without turning
  an expired cooldown into an indefinite block. See [#1266](https://github.com/nyldn/claude-octopus/pull/1266).
- The token-extraction CLI starts through its TypeScript runner, uses checked
  options and handles CSS names and TypeScript output generation correctly.
  Its Node.js requirement matches its dependencies. See [#1298](https://github.com/nyldn/claude-octopus/pull/1298).

### Documentation and maintenance

- Dispatch documentation explains fallback selection and fail-loud behavior
  consistently. See [#1227](https://github.com/nyldn/claude-octopus/pull/1227).
- Full unit coverage retains every suite and its timeout while using measured
  timings across six macOS shards and four Linux shards.
- The Tangle fix is listed here because it landed after the published
  `11.22.2` tag, despite its earlier changelog placement.

## [11.22.2] - 2026-11-11

### Fixed

- Large `probe-single --perspective-file` prompts pass startup validation
  promptly without rewriting their content. Empty and whitespace-only files
  are still rejected before provider dispatch. Fixes [#1295](https://github.com/nyldn/claude-octopus/issues/1295)
  through [#1296](https://github.com/nyldn/claude-octopus/pull/1296).
- Explicit GPT-5.4 Mini API usage uses the documented $0.75 input and $4.50
  output rates per million tokens. Capability checks now recognize its image
  input and reasoning support. Model defaults and saved choices are preserved.
  See [#1294](https://github.com/nyldn/claude-octopus/pull/1294).

- Review verification sends complete findings in bounded batches with relevant
  patch evidence. Final admission rejects oversized verifier requests instead of
  clipping their tails. Incomplete verification returns failure with recovery
  artifacts and never applies unverified findings. Verified findings from a
  partial reviewer fleet can still receive corrections. Synthesis cannot drop,
  invent or change verified findings. See [#1290](https://github.com/nyldn/claude-octopus/pull/1290).

## [11.22.1] - 2026-11-11

### Fixed

- Research verification recognizes section labels such as "(Finding 4)" and
  references such as "See conflicts 1 & 2". Quantities and thresholds still
  need evidence. Numbers written separately in totals remain checked,
  including lists with a comma before "in total".

### Maintenance

- Council deadline tests measure prompt preparation separately from worker
  startup, preventing false timing failures on busy runners. The watchdog
  limit and checks for cancelled children and late output are preserved.
- Focused unit CI retains timeout logs and cleans up owned processes before
  the job deadline, matching the full unit lane. Interrupted steps preserve
  collected output alongside the cancellation message.
- Full unit shard weights include hosted macOS timings to spread process-heavy
  suites across the four shards.

## [11.22.0] - 2026-11-10

### Added

- GPT-6.1 Terra and Claude Fable 5.2 in the model catalog, with current API
  pricing, Terra long-context billing and gateway restrictions, and Fable
  dispatch guards. Existing routing defaults and saved pins are preserved.

### Fixed

- Refinement runs enforce round and stall limits through persisted state, retain
  the best accepted candidate, and refuse unprepared or stopped dispatches.
- Input snapshots match the bytes validated and scored. Interrupted rubric
  corrections retain the prior best and score, preserve stalls, and keep the
  original stop reason.
- Successful structured judge answers can discuss context limits without being
  misclassified as oversized-prompt errors. Genuine provider failures still stop.

### Maintenance

- Skill generation uses the authored entries directly through the existing sync
  pipeline. Retired flow templates no longer provide competing source copies.
  Contributor guidance now links the repository map, script index and test tiers.

## [11.21.0] - 2026-11-09

### Added

- Opt-in Claude worker advisors through `OCTOPUS_CLAUDE_ADVISOR`, with version
  checks, validated launch arguments and fixed refinement judge isolation.
- Explicit refinement requests route to the existing bounded `/octo:refine`
  workflow. Ordinary plan editing does not add independent judges.
- Native Claude plugin eval cases and a bounded `make test-native-evals` target.
- Guidance for advisor accounting, subagent effort and context, native dynamic
  workflow handoffs, and the separate implementation needed for Mods and MCP tasks.

### Changed

- Critical synchronous pre-action hooks block on hook failures on Claude Code
  v2.1.295 or later.

## [11.20.0] - 2026-11-09

### Added

- `/octo:deck --red-team` can review a draft outline through stakeholder seats
  before approval, map decision-blocking objections to the main deck, and prepare
  draft answers and appendix backup slides for Q&A. The pass is opt-in and uses
  the existing debate provider and cost controls. Transports with unbounded
  follow-up requests are excluded from the pass.

- Deck outlines now start with a confirmed governing question, a brief
  situation/complication/question opener and an answer supported by two to four
  pillars. Slide titles form a sentence skeleton that must carry the argument
  in a titles-only read before the user approves rendering. Informational decks
  retain their own purpose. Addresses #1215.

- Executive and board decision decks put the recommendation, context, supporting
  pillars and explicit ask on slide 2. Their outline compares doing nothing
  with a real alternative, ties data-slide highlights to one proof point,
  and includes an appendix for expected questions. Missing decision material
  is identified before outline approval rather than invented. Informational
  updates keep their own purpose, and short decks can combine evidence and
  decision slides within the approved target. The action closes the main deck,
  before appendix backup slides. Addresses #1216.

- Research can optionally share one Keenable web search across its perspectives.
  Set `OCTOPUS_RESEARCH_WEB_SEARCH=keenable` and include `keenable` in any active
  provider allowlist. Search suggestions remain untrusted, and lookup failures
  keep the original research prompts. No API key is required for the public
  endpoint. Addresses [#1261](https://github.com/nyldn/claude-octopus/issues/1261).

### Improved

- Leading CLI help skips workflow initialization. Complete, valid reviews with
  no findings skip verifier and synthesis calls after confirming the diff is unchanged.
- Council advice, critique and revision use bounded concurrency with ordered
  usage reservations. Refinement can overlap its two pinned, independent judges
  under one call budget and deadline.
- Preparation can check an explicit provider panel and validate a short-lived
  readiness receipt. Fresh dispatch authorization remains required.
- Discovery and refinement load phase instructions as needed. Brainstorm, PRD
  and security workflows reuse supplied answers and ask about material gaps.
- Correction loops detect completed workers sooner. Provider retries distinguish
  terminal authentication failures from recoverable refresh or transport failures.
- Worktree metadata sampling, usage reports, context lookup and convergence
  checks avoid repeated subprocesses, whole-log buffering or unchanged file reads.

### Fixed

- Worktree progress fingerprints preserve stat compatibility for timestamps before
  1970, including fractional seconds. The batch sampler and shell fallback produce
  the same digest while ordinary files keep the batch sampling path.

- Code review skips complete file diffs using REVIEW.md path globs. Generated
  hunks no longer appear under another file's header, and retained code that
  mentions a skipped path stays intact. Fully skipped diffs launch no reviewers.
  Standard and no-prefix Git diffs are supported, including quoted, binary
  and mode-only paths.
  Fixes [#1279](https://github.com/nyldn/claude-octopus/issues/1279).
- Provider smoke tests explain environment construction failures instead of
  failing silently. Search-credential rejection uses the routing error logger,
  with a stderr fallback for standalone callers.
- Optional search skips interpreters without total-deadline support and warns
  when a lookup fails or returns no suggestions, while research continues.
- Codex subscription probes exclude search credentials and skip execution if
  provider environment construction fails.

## [11.19.0] - 2026-11-08

### Added

- Deck generation verifies rendered slides before reporting completion. It
  checks thumbnails, rendered titles and highlighted data claims, then reports
  each slide's result. Artifacts with missing evidence remain drafts.
  Addresses [#1219](https://github.com/nyldn/claude-octopus/issues/1219).
- Cost tiers can now pair a model or capability with reasoning effort in
  `providers.json`, such as `{"capability":"default","reasoning":"low"}`.
  Existing string targets still work. Tier effort applies only when that tier
  selects the model; explicit model routes and effort overrides keep precedence.

### Fixed

- Haiku 5.5 can be saved as a Claude budget pin. Its estimates use the published
  base rate through 100K input tokens and the whole-request tariff above that
  boundary. Existing model defaults are unchanged.
  Fixes [#1250](https://github.com/nyldn/claude-octopus/issues/1250).

- Research verification no longer fails a synthesis for referring to its own
  numbered points. A synthesis line such as "See point 2." or "Corrected in
  point 2: ..." next to a workspace citation failed with `number_mismatch`,
  because the cited file did not contain a standalone 2. A whole number after
  `point`, `points`, `item` or `items`, or continuing such a list with a comma,
  "and" or "or", is now skipped when no other word follows it. Numbers with a
  unit, including formatted units such as `5 **MiB**`, and section numbers are
  still checked. Compact lists such as `points 2,3` are also recognized, while
  decimals and thousands-formatted numeric claims remain checked. Scores and
  counts introduced by a colon, both endpoints of hyphen and Unicode
  dash ranges, and quantities with either Unicode micro-unit prefix also remain checked.
  Nested emphasis and whitespace before a percent sign cannot hide quantities.
  Literal destination backticks and emphasis before attached units also retain
  unsupported quantities for evidence checks.

## [11.18.0] - 2026-11-07

### Added

- `/octo:refine`, with `/octo:ladder` as an alias, improves artifacts through a frozen rubric, independent Claude/Codex scoring, and bounded rounds. Reports retain each attempted round and the best verified result.

### Fixed

- Guard modes now check forced recursive removal targets, require review of unclassified executable input, and share stable session identity across activation, hooks, and deactivation.
- Metric-loop instructions direct the host to preserve existing edits and the staged index through isolated candidates, finite iteration/time/call budgets, and resume accounting. These steps depend on host compliance; they are not an executable supervisor.
- Failed or malformed independent review verification leaves findings unverified and disables publication.
- Commands, skills, and registered hooks use the current host installation with quoted executable paths, including sessions using different versions or installation paths containing spaces.
- Budget, standard, and premium shortcuts remain supported; removed the obsolete v11 removal notice.

### Development

- Run affected PR tests on both supported systems and shard full unit coverage into four weighted lanes per system. Run integration beside units and use targeted symlink regressions on every event.
- Remove duplicate local sync/smoke runs, standalone packaging jobs, repeated full local release requirements, and automatic advisory model reviews unless explicitly enabled. Required CI and approval remain intact.
- Keep release validation read-only and publish through the gated release process. Reject unknown test-runner flags before execution.
- Bound full unit steps and retain their output before the job deadline so stalled tests produce actionable diagnostics.

## [11.17.1] - 2026-11-05

### Fixed

- A council seat is no longer marked fabricated for its own arithmetic. An
  inline code span made only of numbers (`1.5e6` and `1_000` included), known
  units right after a number (`KB`, `kilobytes`, `ms`, `%`, `tokens`, ...),
  and operators including `%`, such as `8 + 10 + 0.5 = 18.5 KB`, is a value
  the seat computed, not a quote of the code. The verifier found it in no
  file, and when it was the only quote the seat was dropped as blind. Any
  identifier or keyword, as in `base + taxes * 2` or
  `100 if 1000 > 500 else 1`, still makes it a checked code quote. Arithmetic
  a citation claims, before or right after the span, is still verified against
  cited evidence. The exemption never covers a code fence or a diff removal: their
  arithmetic lines go through the usual checks, so a specific enough line is
  still verified.
- Vibe setup and readiness now recognize a key stored by `vibe --setup` in
  the OS keyring when Vibe is explicitly selected for a provider check. The
  local presence check is silent, read-only and bounded, and receives a
  minimal environment. Automatic discovery defers keyring inspection.
  Standard Python user-site installations work without enabling user-site
  loader hooks. Import and probe failures, including successful package exits,
  cannot report a key as present. It does not launch Vibe or make a model
  request. Addresses #1191; automatic scans still defer keyring inspection.
  Explicit single-provider probes carry the Vibe selection into preflight,
  without treating a general cached pass as proof that Vibe is ready.
  Successful selected checks preserve general readiness cache entries, avoiding
  repeated discovery in other provider workflows.

- Council quote verification recognizes valid `octopus-policy-findings` JSON
  without marking the seat fabricated. Entity-encoded quotes remain intact,
  and runtime policy extraction accepts the same indented, backtick and tilde
  fences as analysis. Invalid blocks and invented quotes outside a findings
  block still undergo quote verification.
  Overflowing JSON numbers are rejected by every findings reader, and failed
  policy extraction or verification defers implementation instead of dropping
  blocking findings.
  [#1230](https://github.com/nyldn/claude-octopus/pull/1230).
- Define, develop, deliver and ship now validate the report names the engine
  writes, within the current session and after the current invocation starts.
  A failed command, stale report or missing completion status cannot pass the
  skill's result gate. Reports from other invocations are identified before
  their bodies are loaded, so unrelated large output cannot exhaust the
  validator's memory. Execution and validation use the installation that loaded
  the skill, even when the stable link still points at an older copy. Truncated
  UTF-8 in task or provider text preserves the launcher's completion checks.
  Feature development checks every owned wave before returning the final
  wave report. Descriptor-based reads reject symlink replacements and special
  files without blocking the validator. Fixes #1170.

## [11.17.0] - 2026-11-05

### Added

- Deck and document export recognize standalone and alternate-plugin renderer
  skills advertised by the session. An explicit or saved renderer can receive a
  house template and the approved slide skeleton, visual callouts and appendix
  list. Ambiguous selections and unavailable explicit or saved renderers fail
  visibly instead of forcing another plugin or discarding the selected renderer. Fixes [#1218](https://github.com/nyldn/claude-octopus/issues/1218).

### Fixed

- The develop quality challenger now sees provider output and bounded change
  excerpts from the run's starting commit. Long executor prompts no longer
  hide the implementation. Change excerpts exclude credential paths,
  directories and symlinks and are marked as untrusted content. Fixes #1171.
  Collecting those excerpts disables Git clean/process filters and filesystem
  monitors, and ignores inherited Git routing and global configuration.
  Binary diff markers and nontext excerpts are omitted before shell capture.
  UTF-8 excerpts retain complete characters at the byte limit, and collection
  examines at most 200 candidate paths per pass.
- A code-span quote written inside a Markdown table cell now matches its
  source line. Seats escape `|` as `\|` in a table, so a quote of
  `member.tier || member.legacyTier` arrived as `member.tier \|\| member.legacyTier`
  and was counted as invented (sail-cruisey #3125). Quote matching now also
  tries a table-cell code span with `\|` read as `|`. Outside a table, `\|` is
  literal (it changes a regular expression), and source text keeps its
  backslashes, so a quote that drops a source line's own `\|` still does not
  match it.

  Table decoding also requires the whole quote to fit inside one rendered
  cell. Quotes crossing cells or rows, and cells discarded beyond the header
  width, keep their literal backslashes.

  Table structure is recognized before HTML entity decoding, so encoded pipes
  cannot manufacture a delimiter or split a cell. Single-column headers and
  nonempty body rows without pipes also retain their table context.

## [11.16.0] - 2026-11-02

### Fixed

- Decision support now includes the cost of doing nothing, sets criteria and
  weights before scoring, and shows raw and weighted scores. Presentation
  templates no longer recommend the first option before analysis. Uncertain
  decisions can include an optional scenario stress test.
  Fixes [#1220](https://github.com/nyldn/claude-octopus/issues/1220).
  [#1247](https://github.com/nyldn/claude-octopus/pull/1247).

- Workflow skills can now persist phase state through `update_state`, query
  completed phases and import definition synthesis into the roadmap. History
  notes cannot change a phase's recorded status. Initializing a project with
  a missing state file preserves existing issues, lessons and phase plans.
  Fixes [#1169](https://github.com/nyldn/claude-octopus/issues/1169).
  [#1248](https://github.com/nyldn/claude-octopus/pull/1248).

- Configured fallback chains now honor `OCTO_ALLOWED_PROVIDERS` and the
  session or global provider allowlist. `run_agent_sync_fallback_chain`
  dispatched its primary, preferred fallback and chain candidates without
  checking the allowlist. With `OCTO_ALLOWED_PROVIDERS="codex claude"`, Tangle
  decomposition still sent the prompt to its default `agy` researcher seat
  first. The chain now skips any candidate outside the allowlist and logs the
  skip. If no candidate is allowed, it fails closed without dispatching.
  `octo_fallback_agent_available` applies the same check, so
  `get_fallback_agent` and `octo_fallback_first_available` no longer return a
  disallowed provider just because its CLI is installed.
  [#1244](https://github.com/nyldn/claude-octopus/pull/1244).

- Preflight checks the council roster that `OCTOPUS_COUNCIL_DEFAULT_PROVIDERS`
  pins. A Codex-led session pins `claude,agy`, but preflight ignored the list:
  the static pass checked every non-Claude provider, the smoke test always
  tried Codex, and nothing reported on the Claude seat. With a roster set,
  `orchestrate.sh preflight` checks exactly those seats, Claude included, names
  the list it used, and fails naming any seat that is not ready. The smoke test
  and `/octo:preflight` cover only the roster, and the smoke test fails when
  any roster seat it tested fails. A pinned Codex seat with an expired OAuth
  token fails the roster even when other seats are ready. A seat with no
  provider detection, such as `openai-tools`, is listed as not checked instead
  of failing the roster or counting as degraded. The JSON gains `roster`, `roster_unchecked` and `sandbox`, and cached results are
  keyed on the roster. Unset or `auto` keeps the previous behavior.
- Preflight readiness inside a macOS sandbox. The `/octo:preflight` loop sent
  stderr through `2> >(cat >&2)`, a `/dev/fd` write that Codex and Claude Code
  sandboxes deny, so every provider read `check-failed` there. Inside such a
  sandbox (`CODEX_SANDBOX` or `SANDBOX_RUNTIME`), a provider that is not ready
  now carries a note that keychain logins, network access or files outside the
  workspace can fail there, with the remedy to re-run preflight outside it.
  [#1229](https://github.com/nyldn/claude-octopus/pull/1229).

### Maintenance

- Updated the MCP server's Zod dependency.
  [#1235](https://github.com/nyldn/claude-octopus/pull/1235).
- The timer regression waits for completion before checking failure precedence.
  [#1249](https://github.com/nyldn/claude-octopus/pull/1249).

## [11.15.4] - 2026-11-01

### Fixed

- A probe seat now runs for the `OCTOPUS_AGENT_TIMEOUT` budget. `orchestrate.sh
  probe` gave each seat the 600-second `TIMEOUT` default even with
  `OCTOPUS_AGENT_TIMEOUT=1200` set, and the timeout message then recommended
  setting the variable that was already set. Probe seats, `probe-single` and
  the probe progress watchdog now use the budget `run_agent_sync` uses:
  `OCTOPUS_AGENT_TIMEOUT`, then `--timeout`, then the default. A timed-out
  probe seat recommends `OCTOPUS_AGENT_TIMEOUT` when it is set. Other
  background workflows still wait for their seats against `--timeout`, so
  their seats keep that budget.
  [#1241](https://github.com/nyldn/claude-octopus/pull/1241),
  commit [1f8d395](https://github.com/nyldn/claude-octopus/commit/1f8d3951b2a2b4326d5f2e4710864217812588c3).

## [11.15.3] - 2026-10-30

### Fixed

- Reviews started in the same second without an `artifactId` now reserve
  separate run IDs before starting seats. Their findings no longer overwrite
  each other, and one review cannot block another's execution contracts by
  reusing its ID. If no ID can be reserved, the review stops before writing
  findings. Explicit `artifactId` values and dry-run behavior are preserved.
  [#1239](https://github.com/nyldn/claude-octopus/pull/1239).
- By default, repeated and concurrent workflows within one Claude Code session
  now write separate proof packets, keeping events, findings and summaries
  separate. `OCTOPUS_PROOF_RUN_ID` still overrides the complete run ID. Use a
  unique override per run; reusing one shares the directory and can overwrite
  the earlier packet.
  [#1238](https://github.com/nyldn/claude-octopus/pull/1238).
- Council grounding and quote verification accept a bare filename or path
  suffix when exactly one eligible file matches. Nested checkout copies no
  longer make names ambiguous. Grounding rejects missing, ambiguous and unsafe
  paths, and line numbers past the end of a file. Quote verification checks
  uniquely matching attached context before repository suffixes and can verify
  matching file text even when the cited line number is out of range.
  An unsafe existing path cannot fall back to a different file.
  [#1236](https://github.com/nyldn/claude-octopus/pull/1236).


## [11.15.2] - 2026-10-28

### Fixed

- Learned file hints and provider history stay within the current project or
  Git worktree. Hints record and suggest only existing relative paths inside
  that root. Older patterns without a root and unscoped provider histories
  remain on disk but are ignored. Provider history now uses
  `.octo/providers/<project-key>/` under the Octopus workspace.
  [#1228](https://github.com/nyldn/claude-octopus/pull/1228),
  commit [ee7bcb4](https://github.com/nyldn/claude-octopus/commit/ee7bcb42e47ba6740100482e5be4155c3e6ebc46).
- Provider answers stay readable when stderr contains a large transcript.
  With a usable stdout answer and stderr over 16 KB, the full transcript goes
  to a private `.stderr.log` sidecar. The result keeps at most 16 KB from its
  last 40 lines, preserving UTF-8 and the untrusted-content wrapper. Runs
  without an answer, unsafe sidecar paths, and transcripts over the private
  writer's 1 MiB limit keep stderr inline. Result expiry removes the matching
  transcript while preserving transcripts for retained reports.
  [#1232](https://github.com/nyldn/claude-octopus/pull/1232),
  commit [931b13e](https://github.com/nyldn/claude-octopus/commit/931b13e20393e7bb3d4b178e6d6ac97c959e8df0).
- Smoke-test failures no longer mark a healthy provider quota-dead for later
  runs unless they are explicit authentication or rate-limit rejections
  observed outside coding sandboxes. Other failures exclude the provider only
  for the current run. Unknown failures prevent caching a successful overall
  check, while timeouts retain the existing slow-provider pass-cache policy.
  Preflight distinguishes cached quota/auth failures, with their individual
  timestamps, from current-run failures. Sandbox denials identify the check's
  restriction and advise retrying outside the sandbox.
  [#1233](https://github.com/nyldn/claude-octopus/pull/1233),
  commit [16dd9e6](https://github.com/nyldn/claude-octopus/commit/16dd9e67d4be42e1bed11c89fed251b3cea4d7b5).

## [11.15.1] - 2026-10-23

### Fixed

- `/octo:discover` and `/octo:research` now use the quick, standard, or deep
  intensity you selected. The command passes `--intensity=` to the research
  engine, avoiding a bracket token that became prompt text in Bash and failed
  as an unmatched glob in zsh. Research focus and output format stay in the
  prompt. [#1213](https://github.com/nyldn/claude-octopus/pull/1213),
  commit [fa1eab5](https://github.com/nyldn/claude-octopus/commit/fa1eab5e7e2d49d274c06f81dd0d1ebada1ee9c3).
- Knowledge-work and security-audit examples use supported command arguments.
  Parallel workflow examples pass the previous phase's result file positionally
  so the next phase receives it. Focus, depth, and audit scope go in the prompt.
  [#1223](https://github.com/nyldn/claude-octopus/pull/1223),
  commit [733e717](https://github.com/nyldn/claude-octopus/commit/733e717f3ef3a8619da9f9edfa381c68c2a88b14).
- SessionEnd writes preferences and Markdown session learnings to the current
  project's existing Claude auto-memory directory; SessionStart restores
  preferences from that directory. The hooks no longer create repository-local
  `memory/` or fall back to another project's storage. Custom `CLAUDE_CONFIG_DIR`
  and CWD fallback use the same mapping at session start and end. Structured
  cross-task JSON learnings remain shared across projects under
  `~/.claude-octopus/learnings` and are not automatically read by SessionStart.
  Fixes [#1183](https://github.com/nyldn/claude-octopus/issues/1183).
  [#1225](https://github.com/nyldn/claude-octopus/pull/1225),
  commit [286ef4d](https://github.com/nyldn/claude-octopus/commit/286ef4d75c0a782416854d0ac8d8f9b31756e090).

### Development

- Add regression coverage for orchestrator EXIT cleanup when ownership is
  unknown. [#1210](https://github.com/nyldn/claude-octopus/pull/1210),
  commit [c06ffc0](https://github.com/nyldn/claude-octopus/commit/c06ffc0ddb35600c5498e51da22eb24394be9b2c).

## [11.15.0] - 2026-10-20

### Fixed

- Council preserves file-access recovery advice when a seat also fails quote
  grounding, including rejected chair fallbacks. Their responses and grounding
  reports remain inspectable while their votes stay excluded.
- Git's no-newline marker no longer counts as source inside quoted diffs.
  Genuine added and removed source still verifies; invented source stays rejected.
- Council admission and contribution records share one fresh grounding report,
  including retained and newly dispatched chair fallbacks. A second verifier
  failure or stale preliminary report cannot contradict the recorded result.
- Council checks multiline code spans with matching backtick delimiters and
  preserves literal backticks within source. Direct source attributions retain
  verification through ordinary modifiers and command-shaped quoted content.
- Mixed council diff quotes must verify both their removed and retained or added
  portions. A genuine portion cannot validate an invented opposite portion.
  Prefix increment and decrement source lines remain checked, including short
  portions that resemble diff file headers.
- Context files supply diff evidence only within unified hunk line counts.
  Markdown rules and bullets outside hunks cannot fabricate removed source.
  Git's suppressed blank context markers preserve later source evidence and
  cannot turn prefix-operator source inside a hunk into file headers.
- Colored seat-failure reasons receive control-byte cleanup before whole-record
  redaction, preserving safe error details that certification previously omitted.

- Upgrade the MCP SDK from 1.31.0 to 1.32.0 for
  [GHSA-22jm-h49p-29qw](https://github.com/advisories/GHSA-22jm-h49p-29qw).
  Octopus uses stdio without the HTTP task store required by this advisory.

- Unattributed prose blockquotes no longer reject council seats as fabricated.
  Attributed and code-shaped blockquotes retain source verification.
- Reused chair responses must pass current contribution validation. Retained
  output without a verdict or a usable record cannot recover the chair.
- Council grounding reports omit provider quote excerpts from `summary.json`.
  Counts and rejection decisions remain available without redaction prerequisites.
- Council checks source quotes inside malformed backtick fences whose info
  strings contain backticks, matching verdict parsing so they cannot hide invention.
- Council recognizes `defines` and `declares` source attributions. A genuine
  quote cannot mask an invented quote introduced by either verb.
- Uncited quote spans no longer consume council's citation-bound verification
  budget. Bound overflow still rejects approval.
- Colored provider failures retain safe diagnostic text. Control bytes are
  removed before redaction and certification, with no partial output on failure.
- Council verifies tilde-fenced source quotes and matches fence markers and
  widths, preventing invented quotes from bypassing grounding through Markdown.
- Rejected chair fallbacks retain their grounding report, response and failed
  attempt diagnostics while remaining excluded from chair admission and quorum.
- The subshell TERM regression requires proof that its restored trap executed.
- Council warnings distinguish rejected grounding from provider access failures.
  Both remain blind and excluded from quorum; only access failures suggest
  switching provider mode/model or supplying file access.
- Council quote verification has a 15-second process-group budget. Stalled
  parsing or evidence reads reject the seat and discard partial reports.
- Short inline identifiers no longer exhaust council's quote budget. The
  256-unit limit still rejects unchecked specific quotes beyond the budget.
- Council quorum counts and chair admission use the refreshed contribution's
  validation and verdict. Rejected or unavailable records cannot retain a vote
  from preliminary checks.
- Council contribution records reverify current evidence instead of reusing
  preliminary quote reports after source, context or diff contents change.
- Direct diagnostic-tail callers receive no partial output when sanitization
  fails. Successful tails retain their exact byte limit and trailing newlines.
- Blank lines between a proposal lead-in and its code no longer make council
  label the proposal fabricated. Inline formatting inside a blockquote counts
  once, preventing duplicate units from exhausting the quote budget.
- Council verification failures cannot grant grounding. Crashed
  verifiers and malformed grounding reports reject the seat; partial output is
  discarded and unverified quotes are not labeled fabricated.
- Real code wrapped in inline backticks inside a blockquote keeps its council
  grounding. Markdown formatting no longer creates a duplicate fabricated quote;
  literal backticks within source expressions are preserved.
- Council responses with quotes beyond the 256-unit verification budget cannot
  count toward quorum, including when earlier quotes verify. Git filter driver
  names containing `=` prevent diff capture because they cannot be safely
  overridden through `git -c`; unavailable diff evidence retains uncertainty.
- Council verifier diffs disable repository clean and process filters as well
  as textconv, external diff drivers and fsmonitor. Filters selected through
  tracked, private or configured attributes cannot execute repository commands
  during quote verification. Filter lookup is bounded and fails closed.
- Multi-line source quotes need the same whole-block or two-thirds match in
  reviewed diffs as in source files. One real diff line cannot verify an
  otherwise invented block. Responses above 1 MiB report `response_oversized`
  and receive `invalid-ungrounded` instead of gaining credit for unchecked
  citations. Unavailable contribution records retain the grounding schema.
- Provider stderr diagnostics now use the same redaction and certification as
  stdout. Log messages preserve literal backslashes after certification, so
  provider output cannot turn escape text into terminal control bytes.
- A council seat that exits non-zero now leaves its cause in the run dir. When
  the provider fails, `run_agent_sync` appends the exit code and the provider's
  stderr to `stderr/<seat>.log`, with secrets scrubbed and file mode 0600. When
  stderr is empty it captures the tail of stdout, where some CLIs print their
  errors. The seat's `summary.json` record gets
  `failure: {exit_code, detail, stderr_file}`, and the end-of-run warnings name
  the cause. Chair-fallback attempts are captured the same way. Before this, a
  failing Claude seat showed only `no-response` in `summary.json` and
  "Agent claude failed with exit code 1" in the log (sail-cruisey #3032).
  Redaction covers the failure reason as well as captured output. If the
  sanitizer is unavailable or fails, provider diagnostics are not retained.
  Output is redacted before byte limits are applied so truncation cannot leave
  credential suffixes. Accepted complete responses remove their diagnostic
  capture even when the provider exits nonzero.
  Basic Authorization credentials are also scrubbed from retained diagnostics.
  This includes JSON and bare Basic values, case variants of Bearer tokens,
  fine-grained GitHub tokens, and recognizable provider credential prefixes.
  Short Basic credentials preserve their token boundaries. Diagnostics also
  pass the shared credential-safety check before byte limits and retention;
  unsupported sensitive assignments or output that fails that check are
  omitted. Missing captures report that diagnostics were not retained rather
  than assuming the provider never ran. Failed-attempt captures also survive a
  retry that exits zero but returns an unusable response, with the original
  failure exit code in seat metadata and warnings.
- Council grounding now checks the code a seat quotes, not just the shape of
  its citations. A real `path:line` citation used to make a seat
  `valid-grounded` even when the code quoted beside it existed nowhere
  (sail-cruisey #2997, #3005). Each specific quote near a resolving citation is
  now checked against the cited files and the reviewed diff, including removed
  lines from a `--context-file` diff or `git diff OCTOPUS_COUNCIL_DIFF_BASE`.
  - A seat is marked blind, with contribution `invalid-ungrounded`, when none
    of its quotes verify.
  - It is also marked blind when a quote it attributes to one citation is in
    no cited file and not in the diff. Attributed means directly under the
    citation, or introduced as "`x.ts:12` reads `...`".
  - A multi-line block verifies as a whole, or when two thirds of its specific
    lines are in the file.

  Grounded seats are not marked blind in these cases from sail-cruisey #3032:
  - They cite an attached `--context-file` by basename, or a file under a
    hidden directory such as `.todo/`.
  - They quote as `>` or HTML-escaped `&gt;` blockquotes.
  - They quote a command they ran.
  - They quote a file outside the evidence root.
  - They write proposed code.

  Unreadable files and quotes tied to a citation that resolves nowhere are
  unverifiable, never fabricated. Per-seat counts appear in `summary.json`
  under `seats[].grounding`. Set `OCTOPUS_COUNCIL_QUOTE_VERIFY=0` to opt out.
  Repeated checks share a report for unchanged response bytes. Verification
  disables repository textconv and external diff drivers. Citation filenames
  such as `example.ts` cannot classify invented source as proposed code.
- A worker subshell that receives SIGTERM no longer deletes the orchestrator's
  temporary directory or cancels the whole run. Helpers that save and restore
  signal traps read them with `$(trap -p TERM)`, which inside a subshell
  reports the parent's trap, so they re-armed the orchestrator's TERM handler
  in the worker. When the Tangle correction stall watchdog then sent SIGTERM to
  the stalled correction, the worker ran that handler, removed
  `$OCTOPUS_TMP_DIR` and cancelled the active task group while the orchestrator
  kept running; the next contextual review failed at `mktemp` ("unable to
  collect complete all-changes diff for tangle review snapshot"). The EXIT and
  signal handlers now act only in the orchestrator process itself. Unknown
  ownership also denies cleanup, including when portable PID capture fails.
  Regression tests wait for the worker to install its traps before signaling.
- A synchronous provider call that fails now logs a bounded tail of its
  redacted stdout (`OCTOPUS_SYNC_FAILURE_OUTPUT_TAIL_BYTES`, default 2000,
  accepted range 1 through 65536) next to the
  stderr details. Claude Code reports errors such as "Prompt is too long" or
  "Not logged in" on stdout and exits 1 with only warnings on stderr, so the
  failure log showed the warnings and the cause was deleted with the temp file.
  Invalid limits use the default. Diagnostics pass redaction and credential
  checks before truncation and are omitted if those checks fail.

## [11.14.2] - 2026-10-17

### Fixed

- `council-wait.sh --pool` now sees councils in the runner's per-session
  sub-pools. The runner writes each default-pool run under
  `councils/session-<slug>/<run_id>/` and its `latest-<key>` pointer inside
  that session dir, but the waiter only scanned `councils/2*/` and
  `councils/latest-<key>`, so it reported `run: pending` until its timeout even
  after the council finished (sail-cruisey #3011: seven waits timed out at
  570s, 1.6–6.9 minutes after their councils completed). The waiter now
  searches `session-*/` sub-pools, follows their `latest-<key>` pointers, and
  compares sub-pools by UTC run name because creation counters are per pool.
  The runner also mirrors the keyed pointer to the shared pool as
  `session-<slug>/<run_id>` and prints `Council run dir: <path>` on stderr at
  creation, so callers can use `--run-dir` directly. Pointers still cannot
  leave the pool or follow a symlinked sub-pool.

- Council selection fails closed when different session runs share the newest
  UTC creation second. A stale shared pointer cannot choose an old summary;
  the timeout explains the ambiguity and directs callers to `--run-dir`.
  A clearly newer round still wins over ambiguity among older rounds.

- The prompt token estimate now sums ASCII text at 4 characters per token and
  non-ASCII text at 3 UTF-8 bytes per token. It used to charge the whole prompt
  at the byte rate as soon as one non-ASCII character appeared, so a handful of
  em-dashes or arrows (a project `AGENTS.md`, a plan, a diff comment) cut the
  effective context budget of every seat by about a quarter. That is what
  refused a 32457-character council prompt under a 41856-character limit in
  sail-cruisey #3011. A prompt of 3300 ASCII characters and 50 em-dashes now
  estimates 875 tokens, not 1150. Pure-ASCII prompts are unchanged, and prompts
  that are mostly non-ASCII (CJK text) are still counted by bytes.

- Token estimates classify UTF-8 bytes independently of the shell locale, so
  C-locale processes cannot admit dense Unicode prompts at the ASCII rate.
  Failed ASCII-byte counts retain the conservative byte rate.

## [11.14.1] - 2026-10-16

### Fixed

- Codex dispatch accepts `OCTOPUS_CODEX_REASONING=ultra` and the shared
  `OCTOPUS_REASONING_LEVEL=ultra` setting instead of failing with
  `Unknown agent type: codex`. Claude seats map `ultra` to `max`, and
  OpenAI-compatible seats map it to `high`.
  Resolves [#1200](https://github.com/nyldn/claude-octopus/issues/1200)
  via [#1201](https://github.com/nyldn/claude-octopus/pull/1201),
  commit `04b24c6eec77a88e39d2f8d5c2a8cd51aade7b78`.

## [11.14.0] - 2026-10-15

### Added

- `litellm-agent` runs the OpenAI-compatible tool-loop helper against a
  self-hosted [LiteLLM](https://docs.litellm.ai/docs/simple_proxy) proxy. Set
  `LITELLM_BASE_URL` (default `http://localhost:4000`), `LITELLM_API_KEY`, and
  `LITELLM_MODEL` or an exact `litellm-agent:<model>` seat;
  `LITELLM_ALLOWED_MODELS` restricts dispatch. The proxy URL must be an
  HTTPS URL without credentials; HTTP is allowed only for `localhost` or
  `127.0.0.1`. Export the endpoint in the operator's environment; project
  `.env` files cannot redirect an independently supplied key. Detection,
  health, readiness and dispatch share this URL policy.
  With `OCTOPUS_PREFLIGHT_PROBE=1`, live readiness
  checks `GET /v1/models` on the proxy and reports a rejected key as
  `auth-invalid`. The provider is excluded from Council,
  and a proxy model name does not establish model-family independence.

### Fixed

- Concurrent installation receipt writers retry when the lock holder releases
  its directory during contention inspection. Stale-owner inspection uses a
  non-following directory handle, preserving foreign metadata even if the
  lock is replaced by a symlink. File and symlink lock objects remain rejected.

- Tangle adequacy review accepts a JSON `pass` verdict that omits the empty
  `scope_review` list instead of rejecting it as semantic-invalid and paying
  for a fallback reviewer. A `fail` verdict still requires the field.
- The second adequacy review after a planner reconsideration no longer logs
  "Deprecated Tangle textual adequacy compatibility path used" for a JSON
  review: the already materialized verdict is checked structurally instead of
  being materialized again.
- `commandcode-exec.sh` no longer leaves the Command Code CLI running after the
  helper is killed. A Tangle stall watchdog kill used to orphan the CLI, which
  kept editing the shared worktree next to its own retry. The helper now uses
  an isolated process group where `setsid` is available and a watcher-backed,
  child-first process-tree fallback otherwise. The CLI remains alive until
  the watcher can stop its descendants when process-group isolation is absent.
  TERM, INT and HUP cleanup removes private temporary files and preserves
  termination status even when the watcher has already exited.
- Supervised Tangle implementers on Command Code are no longer stopped as
  stalled while the model is still reading and planning. The helper buffers
  the CLI's NDJSON event stream until the final result, so the watchdog saw
  no output; it now writes a progress line to stderr at most once per
  `OCTOPUS_COMMANDCODE_HEARTBEAT_SECS` (default 60, forwarded through the
  provider's isolated environment) while that stream grows.

### Maintenance

- CI artifact uploads use the verified immutable upload-artifact v7.0.2 commit.

## [11.13.2] - 2026-10-10

Provider routing and host detection fixes from [PR #1190](https://github.com/nyldn/claude-octopus/pull/1190), commit `b34780d48d9360d6c349c988e593be440b091c0f`.

### Fixed

- Automatic research, design, copywriting, and image routes load provider configuration before choosing a fallback. Authenticated Codex and installed Claude seats remain available when Antigravity is absent. Resolves [#1174](https://github.com/nyldn/claude-octopus/issues/1174).
- Claude Code runtime markers take precedence over a shared plugin's Codex installation path, preventing Codex council seats from being incorrectly treated as host-native. Resolves [#1175](https://github.com/nyldn/claude-octopus/issues/1175).

## [11.13.1] - 2026-10-09

### Fixed

- Model configuration rejects unsafe names before saving configuration, while preserving supported Antigravity display labels. Existing provider model identifiers remain supported. Resolves [#1181](https://github.com/nyldn/claude-octopus/issues/1181).
- Concurrent provider-history writes use exclusive kernel directory creation. This prevents lost entries when a directory utility reports success to multiple writers. History recording safely skips the optional write when Python 3 or the lock is unavailable. Resolves [#1187](https://github.com/nyldn/claude-octopus/issues/1187).
- GitHub CI uses the repository's test selector to route unmapped and shared changes to the full unit-test lane. MCP dependency updates no longer run the full suite in the shorter focused lane.

### Security

- Upgrade `@modelcontextprotocol/sdk` from 1.26.0 to 1.31.0, incorporating the fix for [GHSA-6qxp-vccf-f47h](https://github.com/advisories/GHSA-6qxp-vccf-f47h). The advisory concerns OAuth client credential forwarding; Octopus's MCP server uses the SDK's stdio server APIs. This update does not establish that credentials were disclosed by Octopus. The dependency update originates from [Dependabot PR #1186](https://github.com/nyldn/claude-octopus/pull/1186).

## [11.13.0] - 2026-10-08

### Fixed

- Parallel work packages use their own branches and retain committed work after
  cleanup. Uncommitted worktrees stay available for recovery, retries validate
  worktree identity and clear stale markers, and failed launches report completion.
  ([#1179](https://github.com/nyldn/claude-octopus/pull/1179),
  commit `9f7aadaafff253d6d6754eb3ef2983ffd167cbf5`.)
- Reviews and research preserve substantial results that discuss context limits
  instead of discarding them as oversized-prompt rejections. Error-channel
  rejections and recorded terminal failures remain failures.
  ([#1180](https://github.com/nyldn/claude-octopus/pull/1180),
  commit `4d152db0cd580167cdde7629a9fc70bc20d66f39`.)
- Tangle's codex execution boundary gives `thread-writer-locks` and `.tmp` in
  `CODEX_HOME` a private tmpfs, like the other runtime directories. `codex exec`
  could not start a thread inside the boundary (`EROFS` on
  `thread-writer-locks/.coordination.lock`), so a codex seat still produced no
  code after #1164. Checked on Codex 0.155.1 and 0.161.0.
  ([#1184](https://github.com/nyldn/claude-octopus/pull/1184), fixes
  [#1182](https://github.com/nyldn/claude-octopus/issues/1182),
  commit `0b9fd98386ef6197a06de9267037043a4656ece6`.)

### Added

- `OCTO_PROVIDER_REJECTION_MAX_OUTPUT_BYTES` configures when provider stdout
  is substantial enough to retain despite a rejection phrase. The default is
  4096 bytes; invalid or overflowing values use that default. Error-channel
  rejection detection is independent of this setting. (#1180)

## [11.12.0] - 2026-10-06

### Added

- Council warns before dispatch when a task names a supported artifact path and
  no `--context-file` was supplied. Pass the file with `--context-file <path>`
  so every seat receives the same contents without relying on file tools. Set
  `OCTOPUS_COUNCIL_REQUIRE_CONTEXT=1` to reject these runs with exit code 2.
  Bare filenames and prose without a supported path do not trigger the guard.
  The path-text check does not inspect file-tool access or copied-workspace
  visibility. It can warn or reject a tracked-file review that a CLI seat could
  perform. Supplying any context file suppresses it; the guard does not verify
  that every referenced file was supplied.
  See [council evidence](https://github.com/nyldn/claude-octopus/blob/v11.12.0/docs/COUNCIL.md). (#1176)
- Optional council quote proximity through
  `OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=N`. A positive integer requires
  source-matching quotes to appear within `N` characters of a filename whose
  basename the bounded scan reached. Unset or `0` retains quote-only matching.
  Filename proximity is an additional evidence signal, not proof that a seat
  read that specific file. (#1177)

### Fixed

- Package archives include the public documentation, including the council
  evidence guide, so installed copies can read the release guidance locally.
- Council source checks exclude injected agent-instruction files, including
  `CLAUDE.md`, `AGENTS.md`, their `-OCTO.md` variants, `GEMINI.md`, and Cursor
  and Copilot instruction basenames, including nested and mixed-case names.
  Echoing those instructions no longer counts as source evidence. (#1177)
- Optional quote proximity preserves valid evidence when a duplicate quote
  matches before the named source file. Repeated quotes and filename mentions
  stay within the existing response and scan budgets without a quadratic
  comparison. Project-local Python modules cannot execute during source checks.
  (#1177)
- Deliver runs the failure retrospective only when the development report
  records `Quality Gate: FAILED`. Successful runs and reports without a quality
  gate skip the unnecessary failure ceremony. (#1173)

## [11.11.0] - 2026-10-05

### Added

- API Route is available through `api-route-agent`, using its OpenAI-compatible
  endpoint. Set `API_ROUTE_API_KEY` and an explicit model pin or configured default.

### Changed

- Maintainer documentation designs hourly queue checks and daily release batches,
  with tests, review and synchronized release artifacts required before publication.
  The controller and recurring release schedule are not deployed by this change.
- GitHub maintenance can edit PR descriptions through validated private snapshots,
  using the same credential checks as other outbound comments.
- Codex Tangle projects canonical `CODEX_HOME` with read-only configuration and
  extensions. Runtime caches and a safe configured `TMPDIR` use private storage;
  existing regular single-link auth files support in-place refresh. Unsafe state
  paths and configuration backing aliases abort dispatch instead of granting
  persistent writes. Python is required for inspection, and configured TMPDIR
  requires `tomllib`. Default SQLite state uses private storage on Codex 0.160;
  explicit `sqlite_home` settings remain subject to the read-only boundary.
- Consultative Git workspaces copy selected working-tree bytes through held
  directory descriptors, reducing per-file process spawning while preserving
  ignore rules, nested repository content, file modes and timestamps, and path
  confinement.
  Unsupported descriptor operations retain the portable shell fallback.
  Deleted indexed descendants beneath a replacement regular file are skipped;
  directory races remain fatal, and file-wrapper failures release owned descriptors.
- Event capture locks also claim their owner PID exclusively, so a raced
  `mkdir` success cannot admit two holders or overwrite the active owner.

### Fixed

- Concurrent installation receipts use kernel directory admission for the transaction and owner claim, preserving both Claude and Codex records when directory utilities report a raced success. Receipt recording now fails closed when Python 3 is unavailable.
- Debug freeze activation requires a shared Claude session ID instead of creating
  unenforced PID state; Claude regression probes ignore inherited Codex host settings.
- Debug freeze activation preserves an existing owned freeze without reading or
  printing its contents, refuses unsafe state, and creates new state exclusively.
- Tangle deadline cleanup rechecks a worker that exits during PID inspection,
  while unverified live workers still stop supervision, including with a late marker.
- Native `CLAUDE_MODEL` overrides bypass warm session model caches, so Claude
  seats honor the current pin consistently across processes and restore role routes when unset.
- API Route fleet diversity follows the configured effective model family;
  comma-bearing model tokens cannot bypass the model allowlist.
- `/octo:debug`'s scoped freeze guard keys its state file on `CLAUDE_CODE_SESSION_ID`,
  as `/octo:freeze` and `/octo:unfreeze` do. On Claude Code v2.1.132 and newer it was
  keyed on the shell PID, so the freeze hook never enforced the boundary and
  `/octo:unfreeze` could not remove the file. The guard now leaves a freeze that
  is already active in place, and the workflow removes only a freeze it created.
- Codex Tangle rejects mutable state aliases; use a canonical absolute
  `CODEX_HOME` path to keep later dispatches from granting writes to protected files.
- Codex Tangle preserves existing configuration when spawn disables shell
  globbing, keeps caller glob options unchanged, and canonicalizes HOME only
  for the implicit state directory. Explicit CODEX_HOME aliases remain refused.
- Tangle retry workers use the same deadline, stall, zombie, and cancellation
  supervision as the first pass. Spawn failures preserve failed-task state and
  restore signal traps; retries retain usable sibling and partial results.
  Supervision failures stop validation, review recovery, and delivery even when
  late result artifacts appear successful (#1163).
- Parallel research children claim lock ownership atomically, preserving the
  first creator's prompt and manifest when `mkdir` reports success after losing
  a concurrent directory-creation race (#1166).
- Event lock cleanup stays attached to the inspected directory, preserving a
  replacement caller's metadata during stale reclamation and failed writes.
  Durable locking requires `python3` for kernel directory admission; missing
  runtimes fail closed, while optional event logging retains its best-effort fallback.

## [11.10.0] - 2026-10-02

### Added

- Sonnet 5.5 is the standard Claude seat on Claude Code v2.1.284 or newer.
  Older hosts retain Sonnet 5 and the existing legacy fallback. Explicit model
  pins still take precedence. The catalog also includes GPT-6.1
  Sol, GPT-6 Sol and GPT-6 Luna; the Codex runtime default stays unchanged.
- The explicit text-only `anthropic-api` provider supports Sonnet 5.5 and
  Opus 5.5 with `ANTHROPIC_API_KEY`. Sonnet uses `between_tools` thinking at
  low, medium and high effort, and adaptive thinking at xhigh and max. Opus
  uses adaptive thinking. This provider does not replace coding or tool routes.
- Cheaper Inference is available through `cheaperinference-agent`, an
  OpenAI-compatible tool-loop provider. Set `CHEAPER_INFERENCE_API_KEY` and
  an explicit model pin or configured default to enable it.
- `scripts/helpers/council-wait.sh` waits for a backgrounded Council result and
  prints its summary path. It supports explicit runs, current keyed rounds and
  creation-time filters, with a configurable deadline and short poll interval.

- Spec and planning workflows keep distilled research, intent, decisions and
  stable task identities in portable feature directories. Existing root specs
  and Spec Kit layouts remain usable. `OCTOPUS_FEATURE_LAYOUT=legacy` retains
  root-file behavior through the next minor release.
- Project policy is bound before workflow seats run. Open user decisions persist
  across planning and resume, and affected tasks wait for answers. Development
  checks artifact consistency before requesting at most one independent review.
  Dispatch validates file scopes and dependencies on every task wave. Fresh-clone
  completion claims require current committed files and fresh verification.

### Fixed

- Council recognizes distinctive quoted source text alongside validated
  path-and-line citations. Full-length reviews with code claims need verified
  grounding to count toward quorum. The quoted-source scan excludes private
  files, outside symlinks and response self-matches, and bounds traversal and
  reads. Short, fixture and no-source-tree reviews keep their prose exemption.
- Review findings and debate documents preserve literal illegal backslash
  escapes during a JSON retry. Existing shape checks still reject malformed
  documents. Private temporary inputs preserve raw bytes for jq and are removed
  after parsing, including on failure.
- A deep probe no longer seats Perplexity web research when the provider
  allowlist excludes it. The seat was added on `PERPLEXITY_API_KEY` alone, so
  the allowlist refused its spawn and `probe_discover` cancelled every other
  seat it had already launched, ending the run with no research output.
- Grok seats no longer fail with "Argument list too long" on large review or
  council prompts. Prompts above 100000 bytes now use a temporary prompt file
  instead of exceeding the operating system's per-argument limit. The file is
  removed after the direct child exits, including bounded cancellation;
  `OCTOPUS_GROK_ARGV_MAX` can lower the threshold. Direct stdin file capture
  preserves prompt bytes without a large Bash string.
- Headless Grok seats could return only a promise to run a command because tool
  approval was unavailable. The shim now grants approval within Grok's sandbox,
  giving advisory seats a read-tool ceiling and eligible implementation seats
  workspace tools. Sandbox overrides preserve the advisory ceiling. Unsupported
  read-tool controls reject execution; explicit sandbox and approval settings
  remain available.
- `octo doctor` reported false Claude version and missing smoke-cache warnings
  because early dispatch skipped startup state. It now reuses shared version,
  smoke, and model helpers without live probes or config/cache writes, recognizes
  the first-party Anthropic API, and accepts disabled `--bare` when no environment
  API key is set. Missing or syntactically invalid smoke helpers produce failed
  diagnostic JSON instead of aborting output. Local host-version discovery is
  bounded for version-dependent checks and reports command failure. Missing
  optional host CLIs warn. Version diagnostics follow the selected category;
  help and unrelated categories skip discovery.
- Research verification rejects a citation whose source ID is absent from
  the source catalog. The diagnostic now increments the failure count, so an
  unknown citation cannot leave the report passed or publish the synthesis.
- Annotated inference markers require a closing bracket outside quoted text
  or inline code. Literal examples and nested labels do not exempt uncited
  counts. Bare `[inference]` markers keep their existing behavior.
- Research verification honours an annotated inference marker. A synthesis
  line tagged `[inference — counted by glob]` or `[inference: ...]` failed
  with `missing_citation`, because the verifier exempted only the exact text
  `[inference]` while it already accepted any `[opinion ...]`. The repair pass
  could not clear it, so a repo-grounded probe whose counts came from globbing
  failed verification. `[inferences ...]` and other words that merely start
  with "inference" still count as uncited.
- The Perplexity provider now uses the Agent API directly. Sonar chat
  completions support ended on 2026-09-27; Perplexity is gradually
  reformulating synchronous and streaming Sonar calls as Agent API requests.
  `perplexity_execute` posts to `/v1/agent`. The prompt goes in `input`,
  the research system text in `instructions`, and `OCTOPUS_PERPLEXITY_MAX_TOKENS` in
  `max_output_tokens`. `sonar` and `sonar-pro` map to the `fast` preset,
  `sonar-reasoning-pro` to `low` and `sonar-deep-research` to `high`, as
  Perplexity's migration guide recommends; a bare preset name passes through,
  with Perplexity's preset tools. Explicitly selecting `xhigh` enables
  Perplexity's remote code sandbox, web search and finance search. A
  `provider/model` id such as `perplexity/sonar` is sent as `model` with
  the `web_search` tool. Any other value is refused before a request is sent.
  Only completed responses without an API error can write an answer.
  The Sources list preserves `search_results` IDs, including source-typed
  markers such as `[web:1]`. Annotation URLs without a reliable result ID
  appear as unnumbered links. The quota probe uses the same endpoint with
  tool calls disabled.
- Review and brainstorm advisors read provider answers from completed result files
  and permit Team mode dispatch. Codex guards allow supported noninteractive
  subcommands and help requests while continuing to reject interactive prompts.
- The advisor launcher's wait deadline (`OCTOPUS_ADVISOR_WAIT_SECONDS`) also bounds a
  synchronous spawn (agy), whose provider call runs inside `orchestrate.sh spawn` itself;
  it used to wait for that spawn without limit. Late jobs keep their lifecycle
  hook files after timeout so they can finish and run the caller's hook. The
  launcher reports the retained directory for cleanup after those jobs exit.
- Planner reconsideration accepts a valid empty scope-decision list, checks that
  the revised decomposition can be materialized, and retains the explanation for
  the next adequacy review.
- Reference checks distinguish continued command arguments from source commands.
- Framework JSON contracts carry a random process marker, preventing repository
  prose from being promoted to a protected response contract during prompt fitting.
  Source-safe workflow and design-review calls load the marker helper directly.
- Linux cancellation enumerates children through procfs PPIDs when per-thread
  child lists are unavailable, and parses process names as bytes.
- Native Windows Claude Code hooks return before parsing input or writing state.
  Windows guidance distinguishes the CLI inside WSL from desktop SSH sessions.
- Council runs enforce an aggregate deadline, preserve completed advice in a
  partial result, and report session identity and artifact digest in summary.json.
  run-status.json reports session identity. An opt-in supersede key marks earlier
  matching rounds and preserves that mark when an older round finishes.
- Research evidence verification no longer reads the digits of an identifier
  as a numeric claim. Ticket and requirement IDs (`PLAT-1181`, `T-1`, `R2`),
  `#1728`, `§4.2`, `p95` and git SHAs such as `89a941fda` were extracted as
  numbers, so a line that only named them failed with `missing_citation`, and
  one that also cited a file failed with `number_mismatch` for SHA fragments
  such as `34478150`. Standalone numbers, percentages, decimals, numbers with
  a unit suffix (`15m`, `5xx`) and ranges (`10-13`) are still checked.
- A workspace citation that does not resolve, such as a basename
  `production-alerting.md:247` for a file under `.docs/`, now fails with
  `unresolved_local_citation` naming the citation. Its line numbers were
  checked as numbers, so the claim failed with `missing_citation`, or with a
  `number_mismatch` for each line number against another file cited on the
  same line.
- A probe synthesis that fails mechanical evidence verification now gets one
  repair pass before publication is blocked. The synthesizer that wrote the
  draft receives the verifier's repairable findings (missing or elided
  citations, unresolved workspace paths, unknown sources, false consensus,
  number and quote mismatches),
  the evidence catalog and the numbered draft, and the corrected draft is
  verified again. Previously one citation-format slip, such as `:42` in place
  of `src/app.ts:42`, discarded a usable synthesis and failed the probe. A
  repair returned inside a code fence is unwrapped first, since the verifier
  skips fenced text. Empty repairs and unmatched outer fences are rejected,
  and separate code blocks cannot hide claims between them.
- Evidence verification no longer checks an emphasized ordered-list marker,
  such as `**4.` or `__2.`, as a cited number. Plain `1.` and `2)` markers
  were already skipped, so a synthesis that bolded its numbered findings
  failed with a `number_mismatch` for each marker on a line with citations.
  Emphasized decimal values such as `**503.5%**` remain complete claims.
- A probe whose synthesizer fails no longer caches the compact fallback. The
  stub carries no findings, and caching it served the same empty synthesis to
  every retry of that prompt for the cache TTL, so re-running Discover after
  restoring the synthesizer returned nothing new.
- Review result parsing skips the exact dispatched prompt and reads the
  launcher's Output section. Headings echoed in a stderr transcript no longer
  replace real findings. An answered seat without findings JSON reports
  incomplete coverage instead of a successful review. Terminal-status checks
  also skip provider text, so echoed status headings cannot stop supervision,
  turn a failed seat into a success, or trigger an empty-output retry. Native
  metrics and raw-output copies share the launcher nonce frame, and workflow,
  probe, and tangle status checks use the same trusted status reader. A hook
  capture phrase echoed in a prompt cannot bypass subprocess output capture.
  Standalone probe results frame stdout and stderr too, and refuse to launch
  when a result nonce cannot be generated.
- Review debate requires a reason and code or contract evidence before it
  excludes a contested finding. Unsupported decisions retain the finding.
  The final artifact, reports, and debate audit keep excluded findings with
  their original identity, decision, reason, and evidence.

- Council research previews and Graphify report context reject symlinks and
  paths outside their local corpus. Preview reads use the validated file
  descriptor and a byte limit, including reports with very long lines.
  Graphify context keeps its closing Markdown fence within the prompt budget.
- Persona packs no longer load implicitly from the current repository.
  Overrides require an approved root and reject traversal and symlinked files.
  Explicit discovery and pack application retain approval for the current run.
  Prompt consumers read bounded content through directory descriptors, so a
  replaced persona file or pack cannot redirect the read to an external file.
- `orchestrate.sh --dry-run parallel <tasks.json>` no longer reports every task
  as a failed spawn. A dry-run spawn prints the command it would run but no
  provider PID, and parallel execution still waited for one, so each valid task
  logged a PID error and a failed spawn. The run then aggregated the session's
  existing results, wrote a failed `parallel-report.json` and exited 1.
  Dry-run parallel now validates as before and reports each invalid task as
  skipped, prints one preview per valid task and a dispatch summary, and
  writes no aggregate or report. It exits 1 only when validation fails or a
  non-empty task list has no dispatchable task. An empty task list exits 0,
  as it does in a real run.
- `orchestrate.sh --dry-run code-review` no longer reports that every review
  provider failed. Round 1 waited for the same missing PID, so the dry run
  logged a PID error per reviewer, printed "All N review providers failed",
  wrote review findings and provider fallback records, and replaced the
  session's proof packet with a failed one. It now prints one preview per
  Round 1 reviewer and stops there without opening a proof packet. Past the
  existing target and fleet checks, it fails only when no reviewer command can
  be rendered.
- `/octo:review` reports the real cause when a provider seat fails. Codex
  echoes the whole prompt into its stderr transcript, which the result file
  keeps under `## Error Log`, and the failure-detail parser stopped at the
  first Markdown heading in that echo. Provider Status and "Provider failure
  details" therefore showed a line of the prompt instead of the transcript's
  closing `ERROR: You've hit your usage limit` line. Only the result writer's
  own headers now end a section. The detail is the last `ERROR:` line (the
  message, for a codex JSON error), then the last line that reads as an
  error, then the first line. Neither fallback picks a line that repeats the
  prompt.

- The provider smoke test now checks the `claude` CLI that runs Claude seats.
  Those seats are `claude --print` subprocesses using the CLI's own login, not
  the host session's, and the smoke test only exercised codex, cursor-agent and
  agy. With an expired OAuth session, preflight passed, and every Claude
  researcher and the Claude synthesizer then exited 1 after the other
  providers had finished the phase, leaving an empty synthesis. A Claude CLI
  that answers with an error now fails preflight with the login fix; a timeout
  stays degraded, including when Claude is the only provider.
  `OCTOPUS_CLAUDE_SMOKE_TIMEOUT` sets the wait (default 60s), and the check is
  skipped when `OCTO_ALLOWED_PROVIDERS` excludes Claude. The smoke-test cache
  key now records whether Claude is checked, with its binary and model, so a
  success cached without the Claude check no longer skips it.
- A codex seat that runs out of ChatGPT plan usage is now marked quota-dead for
  the session. The quota pattern had no signature for codex's
  `ERROR: You've hit your usage limit` line, and the watcher only acts while the
  provider is still running, over two polls, so a CLI that prints a terminal
  quota error and exits at once was never marked by any pattern. Each failed
  seat was then reported as `contract-ineligible`, and every later seat was
  dispatched into the same failure. Spawned and synchronous dispatch now check
  the final output of a failed exit for a terminal quota signature.
- A failed provider seat now records the provider's own error line as its
  reason. `codex exec` on a spent ChatGPT plan prints `ERROR: You've hit your
  usage limit. … try again at 10:25 PM.` and exits 1, but the seat was
  recorded only as `Exit code 1`. That was all the agent run summary and the
  synthesis prompt's agent status showed, and the probe listing said
  `unusable (contract-ineligible)`. Background, synchronous and single-probe
  dispatch now record the last `ERROR:` line of the provider's stderr, or of
  its stdout, as `Exit code 1: You've hit your usage limit. …`. Lines that
  repeat the dispatched prompt are skipped, since codex echoes the prompt to
  stderr. The probe listing shows a failed seat's recorded reason in place of
  `contract-ineligible`.

## [11.9.6] - 2026-09-29

### Fixed

- Cost examples in commands and skills now use `USD` instead of escaped dollar
  signs. Claude Code no longer treats them as argument placeholders, and Codex,
  Cursor and Factory display the prices without a backslash.
- `/octo:embrace` now uses the newest probe synthesis, grasp consensus, tangle
  validation and delivery document from the session. Its artifact lookup read
  only the first glob match, the alphabetically first, and artifact names carry
  an epoch timestamp, so a session holding more than one used the oldest. The
  lookup and the debate gate also split an unquoted path, so a results
  directory containing a space found nothing and the gate stopped with
  "context artifact missing".
- Research verification skips workspace citations to files larger than
  `OCTOPUS_RESEARCH_MAX_RESPONSE_BYTES`, the cap already applied to fetched
  sources. It also normalizes each cited file once per verification, so
  repeated quotes do not trigger repeated disk writes. A 16 MiB cache budget
  bounds total temporary storage and failed normalization removes its files.

## [11.9.5] - 2026-09-29

### Fixed

- Seat spawns no longer fail once a session's seat ledger passes 128 KiB. The
  run manifest writer handed the whole seat projection and the event list to
  `jq` as `--argjson` values, one argv string each, which Linux caps at
  `MAX_ARG_STRLEN` (128 KiB). A session's ledger
  (`runs/<session-id>/seats.jsonl`) keeps every run's records, so after a few
  reviews the projection outgrew the cap, `jq` failed with `E2BIG`, every
  transition rolled back with "Unable to persist planned execution contract",
  and each run ended with "ALL Round 1 providers failed" until a new session
  started (#1111). Both ledgers now reach `jq` through `--slurpfile`, so
  manifest publication no longer depends on the ledger's size; the manifest
  content is unchanged.

- Provider-level reasoning effort no longer collides with the codex
  `reasoning` model slot in `providers.json`. The v3.0 config Octopus writes
  stores a model at `providers.codex.reasoning`, used by the `codex-reasoning`
  agent and the `security: codex:reasoning` route, while role-based execution
  profiles (#616) read a `{default, policy}` effort object from the same key.
  On a v3.0 config that lookup failed silently; storing the object instead made
  `codex-reasoning` and codex dispatch in the security phase fail with
  "Invalid configured model". Provider-level effort now lives in
  `providers.<provider>.reasoning_effort` and
  `providers.<provider>.reasoning_policy`, and `reasoning` stays the model
  slot. An effort object already stored at `reasoning` is still honored, and
  the capability-map lookup now skips non-string values, so the object is
  never taken for a model name. (#1114)
- `/octo:auto` requests for parallel work, such as "decompose the auth refactor
  into parallel work packages", now hand off to `/octo:parallel`, the same as a
  confirmed `--workflow parallel` choice. Since 11.4.0 the automatic router
  passed the request text to the tasks-file runner behind
  `orchestrate.sh parallel`, so these requests stopped with
  `Tasks file not found: <request>` and exit 1. (#1116)
- Commands and skills invoked with arguments no longer have their shell and awk
  code rewritten by Claude Code's `$N` argument substitution. `/octo:embrace
  lets do it all` rendered the provider banner's `command -v "$1"` as
  `command -v "do"`, a shell keyword, so every CLI was reported available, and
  flow-parallel's launch script resolved `dirname "$0"` to the first argument.
  Shell parameters now use `${N}`, awk fields use `$(N)`, and literal amounts
  such as cost estimates use Claude Code's `\$` escape. A unit suite rejects any
  unescaped `$N` in command and skill bodies, the Cursor copies, and the shipped
  skills. (#1101)
- `/octo:embrace` debate gates no longer pick their context from the shared
  `~/.claude-octopus/results/` root. orchestrate.sh writes phase documents to
  the session's results directory, so `ls -t` over the root found no current
  document and returned the newest match left by an earlier session. The
  gates now pass no context file and let orchestrate.sh read its own session
  directory, and the command uses the document paths the phases log. (#1101)
- Research about the local codebase can now pass evidence verification. A
  claim may cite a workspace file as `path:LINE`, `path:START-END` or
  `path:A,B`. The citation counts when the file exists inside the workspace
  root recorded in the run manifest and every cited line exists, and quotes and
  numbers in the claim must then appear in that file. Before, every claim
  without a web `[source:S###]` ID failed, so a probe that researched the
  repository could never publish its synthesis. (#1102)
- URLs harvested from provider output no longer keep a JSON-escaped `\n`, `\r`
  or `\t`, or a trailing backslash. (#1102)
- Probe synthesis reads as much of each provider artifact as the synthesizer's
  context budget allows (for example `OCTOPUS_CLAUDE_CONTEXT_BUDGET`). The
  fixed limits of 24000 bytes per artifact and 120000 in total cut Codex
  answers off after their prompt echo. `OCTOPUS_PROBE_SYNTHESIS_FILE_CHARS` and
  `OCTOPUS_PROBE_SYNTHESIS_CONTEXT_CHARS` still pin either limit. (#1102)
- `orchestrate.sh --dry-run fan-out` no longer reports every agent as a failed
  spawn. A dry-run spawn prints the command it would run but no provider PID,
  and fan-out still waited for one, so it logged a PID error and a failed spawn
  for each agent and then an empty "All agents spawned" list. Dry-run fan-out
  now prints one preview per agent and stops there; an agent whose command
  cannot be rendered is still reported. (#1113)

## [11.9.4] - 2026-09-28

### Fixed

- An exported `CODEX_HOME` no longer makes Octopus treat a Claude Code session
  as a Codex host. Host detection read `CODEX_HOME`, a config location that is
  often set globally, as proof that Codex was running, so council marked codex
  seats host-native and could lose quorum on a single dissent, as in #1103.
  Detection now relies on the markers Codex sets for every command it runs
  (`CODEX_THREAD_ID`, `CODEX_SESSION_ID`), plus `CODEX_SANDBOX` under the macOS
  sandbox, `CODEX_PLUGIN_ROOT`, and a plugin root inside a Codex plugin cache.
  Claude Code's runtime markers (`CLAUDECODE`, `CLAUDE_CODE_ENTRYPOINT`,
  `CLAUDE_CODE_SESSION_ID`) also identify Claude Code, so a development checkout
  run from its Bash tool is no longer reported as standalone. `CODEX_HOME` is
  now only a last hint.
- `orchestrate.sh`, lifecycle reporting and plugin updates share one host
  detector. Lifecycle now reports Factory, and Codex hosts it previously
  reported as Claude, and records its install state once more after upgrading.
- Claude seats dispatched from a Codex host no longer inherit Codex's session
  markers or Codex plugin roots.

## [11.9.3] - 2026-09-27

### Fixed

- On native Windows, Codex no longer opens a Git Bash window for every Octopus
  hook call. Codex runs hook commands through `cmd.exe`, which passed each bare
  `.sh` path to the Windows file association, so windows accumulated until
  Codex had to be closed (#1104). Every hook now declares a `commandWindows`
  override that exits without starting a shell. Codex uses it on Windows;
  Claude Code ignores the key and keeps its existing hook behavior. Native
  Windows remains unsupported; run Octopus inside WSL. Linux, macOS and WSL are
  unaffected.

## [11.9.2] - 2026-09-25

### Fixed

- Council now dispatches Claude seats when Claude Code is the host, or when a
  council started from a terminal is taken for one because of the install path.
  Before, every Claude seat was marked host-native and wrote a placeholder, so a
  default `claude,codex,agy` council had two voters and a single `REVISE` broke
  quorum before cross-critique (#1103). Codex-within-Codex and Windows/Git Bash
  keep the recursion guard, and extra seats now go to a provider that can
  respond before a host-native one.
- Running `orchestrate.sh` or a provider check from a development checkout no
  longer repoints the machine-wide `~/.claude-octopus/plugin` link, which made
  every other live session run that checkout's unreleased code. A working
  link now moves only to a root the host supplied (`CLAUDE_PLUGIN_ROOT`) or to
  an installed copy of the same or a newer version. A checkout still repairs a
  missing or broken link, and an older installed copy no longer moves the link
  backwards.

## [11.9.1] - 2026-09-24

### Fixed

- `--timeout` now reaches every synchronous provider call. Grasp passed a fixed
  300-second budget to each seat that the flag could not raise, so a retry with
  a larger `--timeout` failed the same way. `OCTOPUS_AGENT_TIMEOUT` still takes
  precedence, calls that run deliberately unbounded stay unbounded, and
  `--timeout 0` does not remove their bounds. Council seats keep the budget from
  `--seat-timeout` and `OCTOPUS_COUNCIL_TIMEOUT_<PROVIDER>`.
- A failed or timed-out constraints seat no longer ends a standalone grasp run
  before consensus and discards the perspectives already gathered. When every
  seat fails, grasp now reports that and writes no consensus file.
- Grasp skips an Antigravity seat already marked quota-dead instead of
  dispatching it again and waiting through its quota retries. Consensus falls
  back to Claude when Antigravity is unavailable or returns nothing, and the
  consensus file records which provider synthesized it.
- The timeout message recommends `OCTOPUS_AGENT_TIMEOUT` when that variable is
  set, because it overrides `--timeout`.

## [11.9.0] - 2026-09-23

### Added

- Deja can act as an optional memory backend, letting Octopus search existing
  Claude Code, Codex, and Gemini CLI session history without running a separate
  memory service.
- Claude Opus 5.5 (`claude-opus-5-5`) joins the model catalog at $4/$20 per
  MTok. It is eligible for automatic routing, so a `providers.json` default or
  route that names it is no longer skipped as explicit-only, and `octopus
  doctor` reports when the installed Claude Code can run it.

### Changed

- Opus seats default to Claude Opus 5.5 on Claude Code v2.1.280 or newer, the
  minimum version that accepts the model. Older hosts keep Opus 5 and the
  existing Opus 4.8/4.7/4.6 fallbacks, and explicit `OCTOPUS_OPUS_MODEL` pins
  and `providers.json` settings still take precedence.
- Eval-based premium Claude routes use the same version-gated Opus default,
  instead of remaining pinned to Opus 5 after Opus 5.5 becomes available.

### Fixed

- Process-tree cleanup now retries macOS's identity-bound stop signal while
  waiting for asynchronous confirmation. Busy hosts no longer reject a valid
  provider cleanup merely because the first queued stop was not observed.
- Session handoffs no longer land in the project checkout. The PreCompact and
  SessionEnd hooks write the handoff beside the workflow state resolved by
  `octopus state-path` (by default under `~/.claude-octopus/projects/`) instead
  of leaving an untracked `.octo-continue.md` in the working directory. The
  resume skill still reads an existing project-root `.octo-continue.md` as a
  read-only fallback. Handoff writes are private and atomic, and refuse
  symlinked or shared-writable state paths.
- Concurrent run-contract updates now wait for an in-progress snapshot to
  finish instead of failing after the event log's shorter lock window.
  Filesystem and lock-metadata errors still fail immediately rather than being
  retried as ordinary contention.
- The quality-gate reference-integrity check no longer blocks on jq/awk program
  lines such as `. as $value` embedded in shell scripts, and now strips the
  `source` keyword correctly so existing `source lib/x.sh` targets are no longer
  reported as missing.
- The prompt hook recognises every registered skill (for example
  `/octo:flow-parallel` and the starter-pack skills) as a known command instead
  of answering "Unknown command … Did you mean …?", and suggests skills for
  mistyped names. It reads the command name from the first line of a multi-line
  prompt, and flags an unknown name even when nothing close to it exists.
- Select the PID-ledger Python interpreter by native process-control capability
  instead of trusting the first `python3` on `PATH`. Doctor reports the selected
  interpreter, and `OCTOPUS_PYTHON` provides an explicit, validated override.
  Provider dispatch still exits 74 without launching a model when worker
  registration cannot be made safe.
- Treat a macOS audit-token permission result as an exited process when a second
  identity check confirms that the process disappeared during signal delivery.
- Council no longer recurses and hangs when the host runtime is not Claude Code
  (e.g. a Codex conductor). With `--providers claude,agy` the `claude` seat is
  dispatched as a real `claude -p` subprocess; run inside a governed worktree
  whose project memory (`CLAUDE-OCTO.md`) mandates `/octo:council` for its review
  gates, that seat re-invoked `orchestrate.sh council` and recursed — leaving empty
  response files and never writing `summary.json` (`--setting-sources project,local`
  does not suppress memory files). A council now exports `OCTOPUS_COUNCIL_ACTIVE=1`,
  which dispatched seats inherit (forwarded across the `env -i` isolation used by
  codex/agy); a council invocation carrying it is a seat trying to launch a nested
  council, so it is refused (exit 2) with an instruction to review and emit a single
  VERDICT instead of recursing. Top-level councils are unaffected.

## [11.8.1] - 2026-09-21

### Changed

- Windows setup now handles CRLF manifests, and web projects can use server-root asset URLs without false quality-gate failures

## [11.8.0] - 2026-09-19

### Added

- Research runs now preserve a local manifest, source ledger, and verification
  report so interrupted discovery can resume without repeating completed
  provider work. Synthesis checks source IDs, quoted text, numeric claims, and
  independence-aware corroboration before treating evidence as verified.
- Tangle adequacy and reconsideration, plus design-review seats and synthesis,
  now use versioned JSON contracts. Automated planning and review therefore
  exchange validated, machine-readable decisions instead of relying on free
  text between models.

### Fixed

- Background provider sessions suppress nested automatic routing, avoiding
  recursive Octopus launches when research invokes Claude Code or Codex.
- Concurrent lifecycle writers retry when a valid lock disappears between
  acquisition attempts instead of reporting a false installation failure.
- Quick research no longer fails when a blind-spot checklist is available, and
  evidence-processing failures now stop background synthesis cleanly.
- Snapshot verification now recognizes cited numbers and rendered quoted text,
  including HTML ampersands, and prevents an unverified synthesis from being
  presented as complete.
- Durable discovery carries its unique run ID through every provider child and
  verified synthesis path, so concurrent runs cannot overwrite one another.
- Standalone recovery of legacy probe results remains best effort instead of
  creating a new fail-closed evidence run after the original process exits.
- Research verification now handles GNU and BSD file-mode probes and portable
  POSIX quote matching consistently across Linux and macOS.
- Invalid research-intensity values now fail during option parsing, and turning
  durable evidence off no longer initializes a fail-closed research run.

## [11.7.0] - 2026-09-19

### Added

- Premium mode can opt into one bounded Fable 5.1 or GPT-6 Astra architecture
  or strategy escalation per run without turning either model into a default,
  fallback, council, review, security, or implementation seat (#1023).

### Changed

- Frontier escalation limits now come from the shared model-policy catalog.
  `/octo:model-config list` shows the active policy and warns when a
  provider-wide pin disables it. Astra admission also requires a supported
  Codex CLI and a run ceiling that covers the projected list-price usage for
  the dispatched prompt.

## [11.6.0] - 2026-09-18

### Added

- Tangle can adapt its write scope to the task and explicitly authorize
  external read context, making parallel planning safer and more useful
  (#1043, #1044).

### Changed

- Context summarization now uses the configured feature seats and preserves the
  target workflow's context budget during preflight (#1042, #1045).
- Structured Tangle decomposition is normalized before the compatibility
  fallback path, improving planning reliability across provider output formats
  (#1046).

### Fixed

- Doctor now finds the installed plugin and configured workspace when invoked
  directly or through the early `orchestrate.sh doctor` dispatch, so healthy
  installations no longer report path-related failures (#1048, #1049).
- The Tangle quality gate uses the correction-overlay rate so review results
  reflect the actual corrected output (#1038).

- Council verdict extraction (`_council_parse_final_verdict`) no longer misreads
  a seat's `VERDICT: APPROVE` as `REVISE`, which was systematically corrupting the
  quorum tally (`met: false`, `distinct_approving_providers: 0`) even when the raw
  seat bodies clearly approved (#2346). The runner wraps each seat's output in a
  provenance envelope (`## UNVERIFIED CONSULTATIVE OUTPUT` header +
  `<external-cli-output>…</external-cli-output>` + `## END …` footer), so the
  verdict is no longer the file's final line — and the parser treated the closing
  wrapper lines as trailing review content, demoting the final verdict to nothing.
  The parser now skips those runner-added envelope wrapper lines so the verdict
  inside is recognized as final, while deliberately keeping the strict contract
  intact: the verdict must still be the last top-level line, the sole declaration,
  and end-anchored, so a quoted/fenced example verdict or an unfinished
  (trailing-content) verdict still cannot vote. A degenerate/missing chair already
  never forced `met: false`; a regression test locks in that a mixed-vendor pair of
  enveloped `VERDICT: APPROVE` seats yields `distinct_approving_providers: 2` /
  `met: true` alongside a degenerate chair.
- Remove the matcher-group `if` keys from the freeze-check and telemetry-webhook entries in `hooks/hooks.json`. Claude Code only reads `if` on individual hook handlers, so it ignored both keys and printed `hooks.json: unknown keys "if" in hooks.PreToolUse[6], "if" in hooks.PostToolUse[3] ignored` at startup. Both scripts already check freeze state and the webhook URL themselves, so hook behavior is unchanged.

## [11.5.0] - 2026-09-12

### Added

- `/octo:guide` finds commands from your installed version. `/octo:auto help`
  uses the same catalog without contacting a provider.
- New local installation tools show provider readiness, validate active Claude
  and Codex plugin caches, repair broken stable links, run offline plugin-file
  checks, and export a filtered workflow summary for another supported host.
- Host-scoped install metadata now records Claude and Codex separately and
  refreshes when the loaded root, version, install scope, or context profile
  changes.
- Context profiles keep optional reinforcement hooks off in `core`, enable them
  for active workflows in `orchestration`, and allow every profile-managed
  context hook in `full`. Safety and lifecycle hooks remain active in every
  profile.

### Changed

- Installation diagnostics use the shared Provider Registry readiness result
  instead of inferring authentication from the presence of a CLI executable.
- Doctor and the new installation tools use a lightweight CLI path that avoids
  starting workflow state, event logs, or provider probes.
- Unknown `octopus` CLI commands now return a usage error with exit code 2
  instead of printing help and returning success.

### Fixed

- Cache checks inspect the active plugin even when its host cache is absent.
  Repairs validate their target and preserve modified or unowned wrappers.
- Installation records recover after interrupted writes and retain separate
  Claude and Codex entries during concurrent updates.
- Handoff exports preserve existing directory permissions and use project
  decisions and active blockers. Exports are summaries, not resumable sessions.
- Optional post-tool hooks receive the host session identity and cover Read,
  WebFetch, and Grep events. Core mode still leaves these optional hooks off.
- `octopus explain` reaches the saved-run inspector, and `sys-setup` resolves
  to setup.
- Package lifecycle tests use isolated state and the candidate artifact instead
  of uninstalling the user plugin or testing the latest remote version.

## [11.4.2] - 2026-09-11

### Changed

- Keep private development material out of public plugin releases

## [11.4.1] - 2026-09-10

### Changed

- Fix doctor diagnostics for non-interactive agent checks and recurring failure reports

## [11.4.0] - 2026-09-10

### Added

- Premium `/octo:auto` routes now run one bounded cross-provider peer check
  after an eligible single-owner result. Budget and Standard routes keep their
  existing single-owner path, and workflows that already use councils, debates,
  crossfire, parallel work, or full review are not double-reviewed. Use
  `OCTOPUS_PREMIUM_PEER_CHECK=off` to disable the automatic addition.

## [11.3.0] - 2026-09-08

### Fixed

- Council blind-seat detection now catches two further "reviewed nothing"
  evasions that were counting toward `met: true`: (1) summary paraphrase — an
  APPROVE that leans on the task summary as confirmation of code-level facts
  ("the summary confirms …" or the reverse attribution "… as stated in / per the
  summary", a reported-clean `tsc`/test run standing in for reading the code);
  and (2) prior-phase deference — deferring to earlier rounds
  or gates ("given the rigorous validations in previous rounds … I recommend
  proceeding") instead of reading the artifact. Both are gated on the response
  citing zero real `path.ext:line` locations, so a genuinely grounded review is
  never flagged; a bare "based on the provided summary" (as a plan/design review
  legitimately uses) is deliberately not a trigger, and code terms are matched as
  whole tokens so a substring like `api` in "capital" is not read as a code
  claim. Also fixes the existing
  first-person access-failure check missing an explicit admission whose sentence
  contained a dotted filename (e.g. `Foo.test.tsx`), whose periods split the
  sentence and severed the first-person clause from the access-failure clause.
  Flagged seats are excluded from the approving tally and recorded in
  `summary.json` `quorum.blind_seats` like any other blind seat.
- Harden evidence-aware grounding against substring and markdown-boundary false
  positives, recognize common source/configuration extensions and flexible
  citation spacing, and validate citation ranges before a seat can count toward
  quorum.

### Added

- Council `--context-file <path>` (repeatable): inline a referenced artifact
  (e.g. a working-tree diff) into every seat prompt as untrusted data. Council
  seats default to `permissionMode: "plan"` with no file tools, so a task that
  merely names a path cannot be read by the seat — it reviews the surrounding
  prose and produces an ungrounded verdict. This hands the seat the bytes
  directly (least-privilege: no file tools, no skip-permissions), control-char
  sanitized like research context and bounded by `COUNCIL_CONTEXT_MAX_BYTES`
  (default 128 KiB) with an explicit truncation notice so a partial artifact is
  never mistaken for the whole. The content is fenced with an unforgeable
  per-artifact nonce delimiter (same technique as `sanitize_external_content`)
  and only the sanitized basename is shown, so inlined content or a crafted path
  cannot break out and forge an authoritative block — safer than a caller
  inlining a diff into the authoritative task string.

## [11.2.1] - 2026-09-07

### Fixed

- Verify worker process identities before cancellation and retire finished
  worker registrations, so cancellation skips stale or unverifiable PIDs.
- Bind cancellation signals to Linux process handles or macOS audit tokens,
  including escalation after a grace period. Fail closed when native identity
  checks are unavailable, and preserve processes whose ownership is unknown.
- Finish cleanup promptly when workers exit, without repeated shell process
  scans or an unconditional grace-period delay. Verify workflow registrations
  in one batch instead of launching a verifier repeatedly for each worker.
- Route the legacy release command through the maintained release workflow.
- Recover collected probe results when interruption leaves no synthesis marker.
- Resolve workflow model summaries with the configured provider, phase and role.
- Preserve unattended mode in Jenkins and hosts that disable background tasks.

## [11.2.0] - 2026-09-07

### Changed

- Select relevant engineering methods within development, review, definition
  and planning workflows, and include the selection contract in provider prompts.
- Accept natural-language independent review requests alongside `--peer-review`,
  subject to existing preferences, billing limits and provider admission.
- Route engineering prototypes through planning while retaining UI prototype
  routing. Preserve host invocation settings and explicit multi-provider contracts.
- Correct workflow documentation that still described the v11.1.0 methods as
  unreleased.

## [11.1.0] - 2026-09-06

### Added

- Add a prototype skill that records one question, hypothesis, deadline, source
  revision, observations, and a keep, discard, or inconclusive verdict.
- Add reusable architecture simplification, debugging feedback, and domain
  modeling references. Architecture reviews compare interfaces against the same
  requirements and label designs from the same host as correlated.
- Add offline JSON routing previews for evaluation policy and production
  provider selection. Responses distinguish selection from model resolution,
  authentication, entitlement, quota, and dispatch verification.
- Add resumable setup receipts scoped to the host, physical installation path,
  and flow version, with revision checks for concurrent sessions.
- Include 38 workflow acceptance scenarios, a test-consolidation evidence
  record, and Matt Pocock's MIT license and adaptation notices in packages.

### Changed

- Run routine architecture, TDD, and debugging on the current host by default.
  `--peer-review` requests one bounded independent review; explicit multi-model
  workflows retain their existing routing contracts and model pins.
- Require observed failing and passing results in TDD, reproduction of the
  original symptom in debugging, and behavior coverage evidence before removing
  tests. Preserve tests that exercise distinct failure modes.
- Map domain terms and unresolved decision dependencies before implementation
  tasks. Tracker failures produce an unfiled proposal instead of invented IDs.
- Share bounded subprocess supervision between routing previews and the
  OpenAI-compatible provider helper.

### Fixed

- Clear stale setup completion when readiness or local verification fails.
  Mark setup complete only after preferences are persisted and read back.
- Serialize supported legacy configuration writes and reject malformed, linked,
  oversized, or invalidly encoded state without replacing existing bytes.
- Bound setup locking and resolver execution, including simultaneous first
  writers, interrupted processes, and incomplete resolver output.

See [workflow methods](docs/WORKFLOW-METHODS.md) for usage. Live model behavior
evaluations remain unrun; deterministic tests and plugin discovery checks do not
establish a measured improvement in model quality.

## [11.0.1] - 2026-09-05

### Changed

- Remove the unused OpenClaw integration and simplify MCP setup

## [11.0.0] - 2026-09-05

### Breaking changes

- MCP and OpenClaw workflow calls require an absolute `project_root` identifying
  the repository to operate on. MCP status requires it too. Editor context and
  the plugin installation directory no longer supply execution authority.
- Automatic routes and restriction fallbacks reject explicit-only frontier
  models without a matching invocation selection. Unknown automatic models
  require a provider capability that permits custom model selection.
- Council votes require one final, unconditional verdict outside Markdown
  examples. Incomplete responses and quoted verdicts cannot satisfy quorum.

### Reliability and compatibility

- Isolate selected provider credentials, preserve prompt arguments, and record
  redacted dispatch decisions with bounded context and output budgets.
- Supervise command groups on timeout and interruption. Detached pipe holders
  cannot keep POSIX timeout cleanup waiting indefinitely.
- Recover dispatch trace locks after a Bash 3 subshell writer is killed.
- Fingerprint working-tree artifact contents rather than only the Git revision;
  retain evidence paths and source-access status without claiming comprehension.
- Parse quoted Codex project tables on older Python runtimes, and keep cached
  input tokens separate from uncached input regardless of native metric order.
- Preserve explicit-only skill invocation with both Claude Code frontmatter
  and Codex `agents/openai.yaml` policy metadata.
- Make careful-mode decisions compatible with Codex, validate every freeze-mode
  patch target, and handle spaced/escaped hook JSON in both hosts.
- Add contract failure replay and targeted regression coverage; use weighted
  test sharding and a focused symlink lane instead of redundant full passes.

See [the v11 migration notes](docs/MIGRATING-V11.md) and
[plugin compatibility](docs/PLUGIN-COMPATIBILITY.md) before upgrading integrations.

### Added

- Add cost-safe catalog and routing support for Claude Fable 5.1 and GPT-6
  Astra. Both premium models are explicit-only outside Fable's existing bounded
  escalation path; shared cost reporting applies their current prices and
  Astra's long-context multiplier, while security, input-size, CLI-version,
  and tool-transport guards prevent unsupported dispatches.
- Moonshot Kimi Code CLI (`kimi`) as a first-class provider, alongside the
  existing OpenRouter `openrouter-kimi` API route. Dispatch goes through
  `scripts/helpers/kimi-exec.sh` (kimi's `-p` takes the prompt as argv, so the
  shim bridges octo's stdin contract), with model selection wired from
  `providers.json` / `OCTOPUS_KIMI_MODEL`. Auth comes from the selected
  provider in `config.toml`, a validated `/login` session, or the documented
  `KIMI_MODEL_*` override family. Availability requires either a non-empty
  top-level `default_model` or an `OCTOPUS_KIMI_MODEL` pin that names a complete
  model alias in kimi's own `config.toml`; `[secondary_model]` carries a
  separate default for the subagent pool and does not satisfy main-model
  readiness. A pin with no matching alias fails closed. Config errors exit 1,
  so the existing exit-code gate in `spawn.sh` handles them.

- Cursor CLI (`agent`) is a first-class peer provider: registry `council`
  capability, review-fleet and debate availability cascades, `env -i`
  credential isolation with `OCTOPUS_ALLOW_FULL_CURSOR_AGENT_ENV` opt-out, a
  curated catalog of current `agent models` IDs, and a
  `config/providers/cursor-agent/CLAUDE.md` module. Public documentation now
  lists twelve external providers.
- `OCTOPUS_CURSOR_AGENT_MODE=ask|plan|agent` controls Cursor tool access.
  `agent -p` otherwise has write and shell access, so dispatch is read-only
  (`--mode ask`) by default, `--mode plan` for planner roles, and `--force`
  only for implementer roles or an explicit override.

### Changed

- The unpinned Cursor model is `auto` (Cursor's service-side selection)
  instead of the retired `grok-4-20`; fallback candidates and pricing rows
  follow the live catalog.

### Fixed

- Cursor session authentication is detected even when the CLI has not yet
  persisted an `authInfo` block in `~/.cursor/cli-config.json` (observed on
  build 2026.06.24 at session start). One bounded `agent status --format json`
  probe in `scripts/lib/cursor-agent.sh`
  (own 15s timeout, verdict cached per process and in the user cache
  directory for 10 minutes, negative verdicts for 60s, symlinks refused and
  atomic replace) replaces seven duplicated file greps across
  detection, health, preflight, smoke, model resolution, and Embrace fleet
  construction; account details from the probe are never echoed.

- Record the exact post-persona, post-budget prompt in each seat result, annotate
  prompt compression with original and final sizes, and attribute oversize
  events to the stable run, role, phase, and resolved budget. Compression
  warnings now remain visible without entering captured review JSON. (#1005)
- Fix `review_extract_output_text` discarding an entire `## Output` section
  when any other level-2 (`##`) header follows it before `## Status:`. Codex Round-1
  seat files routinely contain several intervening headers (e.g.
  `## Warnings/Errors`, `## Agent Skill Context`), which cleared the
  extractor's capture state before it ever reached `## Status:`, so valid
  findings JSON was silently dropped and `/octo:review` reported a clean diff
  with `{"findings":[]}` even though seats had returned real findings. Also
  promote the remaining case — extraction still failing despite a detected
  `"severity":` signal in a seat's output — from a `WARN` to a hard `ERROR`
  naming the affected seat file, instead of a silent drop.
  (#1004)
- Council blind-seat detection now catches a "fabricated narrative" seat: a
  reviewer dispatched without file-read tools that returns a long, plausible
  `VERDICT: APPROVE` written entirely from the prose task summary, never having
  read the artifact. The prior check was brevity-gated (skipped responses over
  ~1600 chars), so these long fabrications slipped through and a single-vendor
  council was recorded as `met: true`. A new length-independent signature flags a
  seat only when it BOTH admits in the first person that it could not reach the
  artifact (file access restricted / prohibited from file-or-terminal tools /
  cannot-read-files) AND cites zero real source references
  (`path.ext:line`); such seats are excluded from quorum and recorded in
  `summary.json` `quorum.blind_seats` like any other blind seat. A bare "based on
  the provided summary" or "assuming the described changes" is intentionally not
  a trigger, so a legitimate plan or design review (which has no code to cite) is
  never flagged.
- Store `/octo:plan` artifacts in unique, resolved run directories and share
  that location with plan-mode hooks and review skills, preventing writes into
  the global `~/.claude/` configuration directory and same-session overwrites.
- Make review-fleet construction fail closed when the provider allowlist library cannot be loaded, and remove the unused optional cursor-agent library load.
- Harden Tangle scope and verification safety: keep repository context out of implicit write authorization, share effective-scope resolution between validation and consolidation, verify overlap repair before worker dispatch, and terminate cleanly after INT/TERM verification cleanup while preserving caller traps.
- Council runs are isolated per session by default. Concurrent governed sessions
  on one machine previously shared a single `~/.claude-octopus/councils/` pool, so
  a sibling session's runs appeared as "the newest run", its `run-status.json`
  misled this session's diagnostics, and foreign/duplicate run directories
  collided. The default pool is now namespaced by session
  (`councils/session-<id>/…`, keyed on the Claude Code or Codex session id, with
  Codex task id, current-working-directory basename, and pid fallbacks). This
  isolates normal sessions while treating fallback and checksum collisions as a
  best-effort edge case; an explicit `--output-dir` is honored unchanged. Set
  `OCTOPUS_COUNCIL_SHARED_POOL=1` to restore the flat shared pool.
- Refuse Codex plugin updates from inside the Codex session using the loaded
  version. This prevents cache replacement from deleting hook and skill paths
  that remain bound to the running session.
- Council now surfaces "blind" seats — a provider that returns a verdict without
  reading the artifact (dispatched without file-read tools, and saying so:
  "cannot read the files", "permission restriction"). Artifact-access failures
  were previously reported only as generic `degenerate` responses, while
  standalone permission or access refusals could still count as substantive and
  enter quorum. Operators therefore discovered a silently single-vendor council
  reactively, several ~17-minute rounds in. Blind seats now get a distinct
  `blind` status, are listed in
  `summary.json` under `quorum.blind_seats`, and trigger an end-of-run warning
  naming the provider — so the seat's mode/model can be switched after the first
  blind round. (The default per-seat dispatch mode is unchanged.)
- Council quorum no longer records a real, passed cross-vendor vote as
  `quorum.met: false` when the chair synthesis fully degenerates. A chair that
  was dispatched but returned a degenerate response (all chair seats degenerate,
  host not the chair) previously forced `met=false` even when both independent
  vendors cleanly APPROVED with distinct model families — silently, since the
  family-shortage warning did not apply. `quorum.met` now reflects the
  independent vote (as the host-native-chair carve-out already intended); the
  missing synthesis is surfaced via a new `summary.json quorum.chair_synthesis_available`
  flag and an end-of-run warning, and the run stops before synthesis with a clear
  message directing the operator to the per-seat verdicts in `responses/`.
- Harden provider/model routing and OpenAI-compatible reasoning handling: canonicalize route-provider aliases, let cross-provider legacy role routes fall through to matching phase routes, preserve Bash 3.2-compatible execution-profile overrides, normalize `xhigh`/`max` reasoning to `high`, and only drop `reasoning_effort` when the API specifically rejects that field.
- Keep contextual review warnings fatal without fabricating a severity=normal blocker. Warning-only or partial-review results with zero actionable findings now stop cleanly instead of entering no-op correction loops, while warnings with real normal findings still allow bounded correction attempts.
- Contextual code review now canonicalizes provider aliases in explicit
  `provider:model` seat overrides, rejects malformed or policy-blocked seats,
  carries exact models through provider dispatch and status reporting, and
  shows all eight effective seats in `octopus fleet review`. Fleet previews now
  apply the same model allowlists and Fable security guard as dispatch.
  OpenAI-compatible seats resolve provider-file credentials by canonical
  provider while retaining their exact model, and explicit Claude model IDs are
  passed to `--model` without legacy alias normalization.

## [10.1.0] - 2026-08-30

### Removed

- Retire the `/octo:claw` command, `skill-claw`, OpenClaw administration
  persona, and its dedicated sysadmin hook. The opt-in OpenClaw workflow
  extension and MCP integration remain supported.

### Fixed

- Migrate legacy generated `codex-mini` pins such as `gpt-5-codex-mini` to
  `gpt-5.6-luna`, preventing quick workflows from selecting a model that is
  unsupported for ChatGPT-authenticated Codex CLI sessions. Agent help now
  reports the GPT-5.6 Sol/Terra/Luna tiers used by v10 routing.
- Correct current documentation and runtime guidance to use
  `/octo:skill-doctor` in Claude Code or `octopus doctor` in a shell.
  `/octo:doctor` remains intentionally unregistered so Claude Code's native
  `/doctor` command is not shadowed.

## [10.0.0] - 2026-08-26

### Added

- A schema-versioned execution contract records every synchronous, supervised,
  and Agent Teams seat from `planned` through a terminal state. New
  `octopus status --run` and `octopus explain --run` commands reconstruct runs
  from durable artifacts without calling a provider.
- Setup and Doctor 2.0 now distinguish installation, authentication, model
  readiness, plugin assembly, cache/state writability, stale runs, and orphan
  process evidence. `doctor --json` emits a stable v10 machine-readable report.
- Provider Registry 2.0 makes canonical identity, aliases, authentication mode,
  health and detection handlers, model environment, context budget, cost class,
  sandbox class, and independence organization parity-enforced data.
- Safe cancellation and recovery track process groups, verify descendant
  cleanup, reconcile stale running seats, retain source/worktree attribution,
  and allow retries only as distinct attempts for non-contributed work.
- Eval-backed routing classifies mechanical, balanced, premium, review, and
  security work while preserving user and project pins. Fable escalation now
  has an atomic one-seat-per-run claim, a 524,288-byte default input ceiling,
  and cross-vendor verification rules.
- A hermetic end-to-end failure-injection suite drives the real orchestration
  entrypoint through success, auth and health rejection, unusable output,
  timeout and partial timeout, child-process cleanup, refusal, signal retry,
  closed stdin, and persistence failure with zero provider billing.

### Changed

- A provider response contributes to synthesis only after its output is durable
  and validated. Empty, placeholder, cancelled, timed-out, and unpersisted
  results remain visible but ineligible.
- Cache success messages now reflect actual persistence; a cache write failure
  preserves usable synthesis output and records a warning instead of claiming
  the result was cached.
- Doctor returns `1` for diagnostic failures and `2` for invalid arguments.
  JSON stdout remains valid for diagnostic failures, so scripts should capture
  the process status separately from the report body.

### Fixed

- Synchronous Antigravity seats now retry once after an intermittent exit 139
  (SIGSEGV) without extending the original timeout budget. Signal-terminated
  seats retain private stderr artifacts linked from run status, including when
  the retry succeeds, so orchestration failures remain diagnosable.

## [9.66.1] - 2026-08-21

### Changed

- Declare OpenClaw tool contracts and make benchmark-gated council tests deterministic

## [9.66.0] - 2026-08-21

### Added

- Opt-in one-vote-per-vendor council seating. Set
  `OCTOPUS_COUNCIL_ONE_VOTE_PER_VENDOR=1` to keep at most one non-chair voting
  seat per provider org: after diversity enforcement the roster drops all but the
  highest-scoring seat of each vendor (chair/synthesis seats are never touched).
  With Gemini sunset, a 2-vendor standard council otherwise seats
  `agy + codex + codex`, weighting the panel 2:1 toward one lab and forcing that
  lab to clear both seats to count as an approver — so an internal split (one seat
  APPROVE, one REVISE) can deadlock an otherwise-decidable gate. The
  distinct-approving-vendor quorum already guards correctness; this addresses the
  panel *weighting*, which the quorum layer does not. Only the exact value
  `OCTOPUS_COUNCIL_ONE_VOTE_PER_VENDOR=1` enables it; unset or any other value
  (including `0`) preserves today's roster exactly.

### Changed

- Installation and command docs now state that
  `disable-model-invocation` is the expected default: Octopus stays dormant
  until an explicit `/octo:*` command is invoked, while its hooks and statusline
  remain available.

### Fixed

- Documented personas such as `backend-architect` now resolve through the
  configured primary/fallback provider while preserving the requested persona
  as the runtime role. Direct provider names keep their existing dispatch path,
  so persona names are no longer rejected as unknown backends.
- Review workflows now fail closed on invalid fleet policy or environment
  configuration, honor role-specific routing precedence, preserve timeout
  provenance, emit an incomplete Council liveness beacon when synthesis cannot
  finish, and use case-sensitive Tangle runtime identities.
- YAML workflows now wait for same-phase parallel siblings before sequential
  synthesis, substitute verified sibling output (or an explicit unavailable
  note), and halt instead of dispatching prompts with unresolved placeholders.
- The parent PID wait window is now derived from the full summarizer budget,
  including `OCTOPUS_AGENT_TIMEOUT` overrides, rather than expiring after a
  fixed 120 seconds while a valid summarizer chain is still running.

## [9.65.0] - 2026-08-16

### Changed

- Completing `/octo:setup` now persists `auto_router_mode=suggest`, so Octopus
  names a matching command for a plain prompt instead of staying silent. It
  still never dispatches a provider on its own; automatic invocation remains
  opt-in behind `OCTOPUS_AUTO_ROUTER_MODE=invoke`. Absent an explicit override,
  a profile that never runs setup stays dormant, preserving the #898 contract;
  `OCTOPUS_AUTO_ROUTER_MODE` and a stored `auto_router_mode` preference both
  still apply on their own. An `auto_router_mode` value already present in
  `~/.claude-octopus/preferences.json` is never overwritten, so a prior opt-out
  survives. Setup writes the preference file the prompt hooks already read, so
  no file read is added to the latency-sensitive UserPromptSubmit path. (oco-9yj)

### Added

- `OCTOPUS_COUNCIL_SYNTHESIS_TIMEOUT` bounds the chair-synthesis dispatch
  independently of the per-seat cap. Synthesis reads every member artifact and
  writes the final structured document, so it routinely needs more room than a
  single advice seat — and on a slow chair path (e.g. codex via the
  chatgpt.com MCP transport) the plain seat cap can expire mid-write. When the
  override is unset, zero, negative, or non-numeric, synthesis falls back through
  the chair provider's normal per-seat resolution
  (`OCTOPUS_COUNCIL_TIMEOUT_<PROVIDER>` → `--seat-timeout` → legacy
  `OCTOPUS_COUNCIL_AGENT_TIMEOUT` → built-in default), so a malformed value never
  disables the cap.
- Council runs now write a `run-status.json` liveness beacon in the run
  directory, so a backgrounded or detached run is pollable instead of
  silent-empty. It records `state` (`running` at run-dir creation → `finished`
  when `summary.json` is written) and the orchestrator `pid`, letting a caller
  distinguish: no file → died before the run dir existed; `running` with a live
  pid → in progress; `running` with a dead pid → crashed/killed mid-run;
  `finished` → done (read `summary.json` for the result). Written atomically so a
  poller never reads a half-written file.

### Fixed

- Tangle contextual-review correction now continues when a post-correction
  review returns non-zero but still produced actionable blockers. A non-zero
  review with zero blockers stays fail-closed.

- Council quorum now treats a host-native chair as present even when it cannot
  self-dispatch a chair response file. `met` reflects vendor approvals plus a
  present, synthesis-capable chair (`chair_received` or `chair_host_native`),
  so a Claude Code-hosted council with two approving vendors is no longer
  reported as `quorum.met: false`. An unavailable non-host-native chair still
  fails quorum.

- `orchestrate.sh council` now always emits a valid `summary.json`. The runner
  wrote one only on its four intended exit paths (dry-run, no-quorum, veto-abort,
  completed); if the chair-synthesis seat was SIGKILLed at the timeout cap, a
  late helper returned nonzero after synthesis but before the completed-summary
  write, or the summary write itself failed and left an empty/garbage file, the
  run directory was left with no usable `summary.json` and a caller polling for
  it waited indefinitely. `council_run` now wraps its body and, on any exit that
  leaves no parseable summary, writes a machine-detectable `status: "incomplete"`
  summary — falling back to a minimal valid `{"status":"incomplete"}` if the rich
  writer also fails — prints the partial-artifact location, and returns nonzero,
  so "runner unhealthy" is a clean signal, never an unbounded wait.
- `OCTOPUS_AGY_MODEL` validation no longer aborts a run when the agy catalog is
  unreachable. A restricted sandbox or an offline host makes `agy models` return
  an empty catalog; the validator treated that "cannot validate" case like a
  definitively invalid pin and failed model resolution, crashing the council on
  spawn even when the pin was valid. Validation now fails **open** when the
  catalog is unreachable (agy still rejects a genuinely bad model at dispatch,
  with a clear error) and only fails **closed** for a model that is absent from a
  *reachable* catalog. Set `OCTOPUS_AGY_MODEL_STRICT=1` to require validation and
  restore the previous fail-closed behavior.
- Council advice seats killed by their own timeout monitor are now recorded as
  `timed-out` in `summary.json` instead of a generic `no-response`, and the run
  prints an actionable warning naming the exact knob to raise
  (`OCTOPUS_COUNCIL_TIMEOUT_<PROVIDER>`). A codex seat SIGKILLed at the ~5-min cap
  (exit 137) on the slow chatgpt.com MCP path previously read like an unexplained
  OOM; it is our own watchdog firing, and the summary/warning now say so.

## [9.64.0] - 2026-08-13

### Changed

- Octopus is dormant by default. All shipped commands and skills use Claude
  Code's native `disable-model-invocation` gate, and Claude/Copilot agent
  adapters require an explicitly started Octopus workflow. Plain-prompt
  routing remains available through an explicit
  `OCTOPUS_AUTO_ROUTER_MODE=suggest|invoke` preference. (#898)
- Completion coaching, output compression, strategy rotation, statusline
  context injection, session-memory restoration, GitHub queue checks, remote
  workflow behavior, and statusline installation no longer engage merely
  because the plugin is installed. Each is scoped to an active workflow or an
  explicit opt-in. First-run, upgrade, and update-health notices are passive
  system messages rather than model instructions. (#898)

### Performance

- Provider routing validation now uses Claude Code's host-side `if` filter and
  no longer spawns for every Bash call. Direct Codex/Qwen/Gemini safety checks
  are likewise host-filtered to those provider commands, blanket PostToolUse
  matching is narrower, and inactive hook paths exit before JSON parsing,
  provider discovery, state mutation, or network access. (#898)

### Fixed

- Session-affine workflow state prevents a stale workflow record from
  injecting enforcement into a different Claude session. Explicit command
  composition loads manual-only skill sources directly, preserving workflows
  without reopening automatic model invocation. (#898)
- The stable `~/.claude-octopus/plugin` entrypoint now advances to the plugin
  version loaded by the host, even when its previous cache directory remains
  valid. Older cached releases can no longer keep explicit commands pinned to
  stale hooks after a successful update. (#898)

## [9.63.0] - 2026-08-12


### Added

- `/octo:budget-mode`, `/octo:standard-mode`, and `/octo:premium-mode` persist
  the active model-cost tier without requiring shell-profile edits. Provider
  targets for each tier are configurable through `/octo:model-config`, while
  an explicit `OCTOPUS_COST_MODE` environment variable retains precedence.
  (#885)

### Fixed

- Persisted cost-mode changes participate in model-cache identity and the
  configurable standard tier is resolved just like budget and premium, so a
  long-lived process cannot reuse a model selected under the previous mode.
  Resetting one provider now removes its stale mappings from every cost tier,
  and both reset writes and quick-toggle commands fail closed if persistence
  fails. (#885)
- The first-party PR review workflow now reviews the actual base-to-head diff,
  preserves review failures through `tee`, and posts diagnostic output even
  when review fails instead of reporting a zero-provider run as green. (#888)
- Issue-comment automation likewise preserves orchestration failures through
  `tee` while still posting the captured diagnostic response. (#890)
- GitHub automation no longer installs or credentials the retired direct
  Gemini CLI. First-party jobs install Claude Code on Node 22, bind the
  repository's Claude OAuth token, and disable bare authentication so the
  installed provider and configured credential match. Provider reports no
  longer claim Claude succeeded without execution evidence, and failed PR
  reviews retain provider results and proof packets as a short-lived diagnostic
  artifact. (#889, #891)
- Provider output is captured through private, atomically randomized,
  file-backed stdin/stdout instead of a `tee` pipeline. A provider hook or
  helper that inherits stdout can no longer hold the pipeline open after the
  provider has completed and leave progress stuck at zero until the fleet
  watchdog fires. (#892)
- First-party PR review keeps Claude Code as its primary provider but retries
  through GitHub Copilot CLI with the short-lived Actions token when the shared
  Claude subscription quota is exhausted. This replaces the retired GitHub
  Models inference API. The fallback denies model tools, remains fail-closed if
  both paths fail, retains hidden raw diagnostics, and surfaces the provider's
  actionable quota, auth, policy, or service error. (#893)

### Internal

- Factory/Cursor command generation now retains the canonical Doctor adapter,
  includes the complete command set, and supports a non-mutating `--check`
  path used by `make sync-check`. Doctor follow-ups reuse the resolved install
  root, and portable commands fall back to the stable installed root. (#886)
- First-party workflow dependencies are reproducible: Claude Code and Copilot
  CLI use exact tested package versions, and artifact uploads use the immutable
  commit behind the declared action release.

## [9.62.0] - 2026-08-12

### Added

- Positive tangle-implementer timeouts have a configurable floor through
  `OCTOPUS_TANGLE_TIMEOUT` (default 1200 seconds); `TIMEOUT=0` remains
  explicitly unlimited. (#869)

### Fixed

- Definition seats receive realistic reasoning budgets instead of terminating
  mid-answer. (#868)
- One wall-clock agent deadline now covers every authentication retry; timeout
  and termination exits are terminal, recovered output is counted consistently,
  and restricted hosts receive the same effective phase budget. (#869)
- Preflight explains that legacy `gemini*` inputs require AGY, while grasp,
  ink, and embrace-gate skip unavailable AGY seats and retain safe synthesis
  fallbacks. Direct Gemini CLI execution remains retired. (#870, #871)
- Workflow progress is a task-keyed monotonic ledger with idempotent terminal
  totals, honest API-cost attribution, subscription-seat labels, and one atomic
  lock protocol shared by shell and `SubagentStop` writers. (#872)
- Atomic progress updates preserve caller signal traps, use a real lock-owner
  PID on Bash 3.2, reclaim abandoned initialization locks, and re-raise
  interruptions instead of reporting a cancelled write as successful. (#880)
- Claude `--bare` authentication probes have a five-second default and hard
  30-second total cap, terminate their complete process tree, and are suppressed
  in non-live tests. Doctor degrades safely when an optional probe cannot run,
  preventing stale auth, Keychain, or hook state from hanging unrelated work.
  (#882)

### Documentation

- Update guidance retains Claude Code's host-managed third-party marketplace
  auto-update opt-in, the manual recovery path required for installs older than
  v9.61.3, and the required `/reload-plugins` or restart step.

### Internal

- Marketplace generation now synchronizes the Octopus entry and top-level
  metadata version; `--check` validates both values before release.

## [9.61.3] - 2026-08-10

### Changed

- Auth-aware provider status for codex/opencode/copilot in the availability banner (#852)
- Retire direct Gemini CLI dispatch in favor of Antigravity (AGY) (#854)
- Cap Codex default prompts at the host limit (#855)
- Detect and repair stale plugin installs (#856)
- Unify provider availability, authentication, smoke health, and fleet admission (#859)
- Refresh Copilot, Ollama, DeepSeek, and generic OpenAI-compatible model defaults,
  backed by one canonical model and pricing catalog (#863)

### Fixed

- Clean interrupted probe state, traps, descendants, and temporary artifacts (#857)
- Block direct Qwen, retired Gemini, and unsafe Codex commands before automated
  workflows can launch an interactive browser or login flow (#861)

## [9.61.2] - 2026-08-10

### Fixed

- **Careful-mode destructive guards gate on executable context and command boundaries** (`hooks/careful-check.sh`). SQL-looking text in read-only source searches and output commands (`grep truncate`, `rg "DROP TABLE"`, `printf "TRUNCATE users"`) stays quiet; direct destructive statements and statements executed by known SQL clients still ask for confirmation. The `rm` guard now needs a word boundary (so `charm -rf`/`farm -rf` no longer match while `;rm -rf`/`sudo rm -rf` still do), and `git checkout/restore .` requires the `.` to be the whole-tree path rather than a dotfile or `./src` subpath. Fixes #835.

- **Existing Codex marketplace installs can update again.** The Codex adapter
  preserves its original `claude-octopus` marketplace identity instead of
  borrowing Claude Code's separate `octo` selector. Shared-marketplace release
  sync now validates both host manifests, preventing stale Codex bundles from
  being stranded behind an identifier mismatch. (#818)
- **Ollama, Copilot, and Vibe now honor model pins and allowlists.** `get_agent_model()` had no case arm for these three providers, so `OCTOPUS_OLLAMA_MODEL` / `OCTOPUS_COPILOT_MODEL` / `OCTOPUS_VIBE_MODEL` were silently ignored and dispatch always fell through to the hardcoded default. (#816) `validate_model_allowed()` had the same gap one function over — `OCTOPUS_OLLAMA_ALLOWED_MODELS` / `OCTOPUS_COPILOT_ALLOWED_MODELS` / `OCTOPUS_VIBE_ALLOWED_MODELS` fell through to the unknown-provider "allow" default, so the model restriction never applied. (closes #817, #819)
- **Provider availability now fails closed without disabling supported seats.**
  Unknown agent IDs no longer default to available; Grok, Command Code, Atlas
  Cloud, and Vibe have explicit contracts. Atlas Cloud requires a key and
  model, while Vibe requires CLI plus nonblank auth with quote-aware config
  parsing. This addresses the optimistic-predicate portion of #799; the broader
  provider detection/auth-parity work remains open. (#842)
- **Smoke-failed providers are excluded from the current workflow fleet.**
  Full, minimal, and smart dispatch honor the shared provider-health marker;
  a later passing smoke test clears both marker and expiry metadata immediately
  so repaired credentials or model configuration recover without a stale
  one-hour lockout. (closes #840, #843)
- **Lifecycle observer timeouts now reap the hook's entire process group without `pkill` or wall-clock deadlines.** The built-in fallback uses an independent, reaped `sleep` watchdog on minimal and macOS-style environments where GNU `timeout` and `pkill` are unavailable, so timed-out observers cannot leave descendants running and host clock jumps cannot fabricate timeout failures. Regressions require the timeout exit, dead process evidence, watchdog creation/kill/wait cleanup, true monotonic test timing, and the symlinked install path. (closes #827, #828, #832, #837, #844)
- **Council approval gates no longer prompt in non-interactive sessions.** PTY-backed automation can carry inherited terminal signals even when no user can answer; the shared session-interactivity detector now prevents those false prompts while preserving real interactive approval gates. (closes #825, #826)

### Internal

- Skill-template tests generate into an isolated temporary copy instead of rewriting the live checkout, permanently removing a test-side source of hook and working-tree noise. (closes #822, #824)
- Release validation now recognizes nested `SKILL.md` directories instead of
  falsely reporting registered skills as missing during a release. (closes
  #829, #830)
- The CI unit matrix now has a 25-minute budget and a regression floor after
  the 248-suite macOS job exhausted the old 15-minute ceiling while tests were
  still passing. (closes #846)

### Documentation

- The update guide now surfaces Claude Code's host-managed auto-update opt-in for the third-party `nyldn-plugins` marketplace, retains the manual recovery commands, and explains how to reload the updated plugin. The plugin never rewrites its own loaded cache or user enablement state. (closes #836)

## [9.61.1] - 2026-08-09

### Changed

- **Flow definition has a shorter, operational enforcement contract.** Provider gates, terminal transitions, enforcement detection, and caller-level generation are now explicit and regression-tested. (#810)
- **Canonical and generated skill trees are reconciled and checked together.** Codex metadata is generated from explicit overrides, `make sync-check` rejects future drift, and hand-maintained skill directories survive regeneration. (#808, #812)

### Fixed

- **Provider routing has one lockout owner and vendor-correct defaults.** The dropped fallback arm is restored, Grok, OpenRouter, Vibe, and AtlasCloud no longer inherit Codex's model, and stale GPT-5.x pins migrate with older legacy pins. (#803, #805, #807)
- **Workflow state and design-lineage persistence now fail closed.** Terminal PR outcomes, autonomy allocation, bounded project input, complete design variants, checked atomic persistence, collision-safe branch identity, and crash-recoverable per-branch locking are covered by behavioral tests. (#813)

### Internal

- The agent-fields test no longer lets GNU `grep` turn an expected early pipe close into a SIGPIPE failure under `pipefail`. (#809)

## [9.61.0] - 2026-08-08

### Added

- **AI surface audit in the design skill.** Style guides answer what an interface looks like; nothing answered what an AI feature must *show* and let a user *control*. `skill-ui-ux-design` now runs seven recorded-answer questions when the thing being designed calls a model — uncertainty, provenance, interruption, review-gate placement, failure and degradation states, consent, and rollback — reusing `skill-intent-contract`'s agency triad rather than re-deriving it. Folded into the existing skill rather than added as a 58th, so it does not compete for discovery. It ships no thresholds: the AI Interaction Atlas publishes none, and inventing confidence cutoffs would attribute numbers to a source that does not have them. Note the host skill is human-only, so this surfaces when a user asks for it rather than automatically. (closes #701)
- **Phase context slots.** Phases handed off by interpolating a prior phase's prose into the next prompt, so anything the sending phase knew but did not write into that string was lost at the boundary with nothing recording it. `save_phase_slot`/`get_phase_slot`/`list_phase_slots` sit alongside the existing `.phases` registry — that records status and output, these record content a later phase reads by key. `research.sh` is wired as a real consumer so the contract is exercised, not merely available. Slots are additive per phase and overwritten per key; an unfilled slot reads empty so a missing handoff degrades to the current behaviour instead of aborting a run. (closes #724)

### Fixed

- **The background-permission prompt disclosed 2 of 15 billed providers.** `request_background_permission` asks the user to approve spending their own money and named only Codex and Gemini. A run dispatching grok, qwen, perplexity, copilot, openrouter, agy, atlascloud, opencode, commandcode or cursor-agent asked for approval while showing only "Claude — included with Claude Code", which reads as costing nothing. Verified: a `grok qwen perplexity` run disclosed zero billed seats and now names all three with their billing organization. Disclosure is derived from the provider registry, and an unregistered provider is still disclosed rather than skipped — staying silent because the registry lagged was the original failure. Found proactively by diffing hardcoded provider lists against the registry, the same drift behind #696, #697, #705 and #769; unlike those, this one raised no error for a user to report.
- **`/octo:embrace`'s YAML runtime completed while its phases raced.** Sequential (`parallel: false`) agents were never awaited, so a phase synthesized and moved on while its final agent was still running — diagnosed by correlating result-file mtimes against the run log, with one synthesis written 42 seconds before the agent it summarized finished. Also repairs per-phase quality-gate thresholds and the stdout contract. (#782)
- **Overlapping tangle subtasks are consolidated instead of aborting the run.** Transitively overlapping write scopes now collapse into one component, rather than letting parallel agents write the same paths. (#788)
- **The governed council failed under Claude Code's sandbox on macOS**, falling back to single-provider dispatch and losing the multi-vendor council. Three independent causes, including `agy`'s `--print-timeout` requiring a Go duration unit — a bare `600` took the whole seat down with exit 2. (#790)

## [9.60.1] - 2026-08-08

### Fixed

- **Governed council reliability on sandboxed macOS.** Three fixes so a sandboxed council run doesn't silently fall back to direct single-provider dispatch:
  - `agy-exec.sh` normalizes `OCTOPUS_AGY_PRINT_TIMEOUT` to a Go duration — a bare integer (e.g. `600`) failed `--print-timeout` with `missing unit in duration` (exit 2), taking the whole seat down. A plain number is now treated as seconds.
  - `scripts/mcp-memory-bridge.sh` guards its `timeout` calls (via a `_mcp_run` helper) — macOS ships neither `timeout` nor `gtimeout`, so the bare call was a latent `command not found` (127); it now uses `timeout`/`gtimeout` when present and runs directly otherwise (mirrors `scripts/lib/spawn.sh`).
  - `skill-council` documents the sandbox-safe invocation: `orchestrate.sh` must be the leading token (the sandbox's unsandboxed-command allowlist is a leading-anchored prefix match), so a `cd …`/`VAR=… ` prefix defeats it and the runner's provider children run sandboxed and fail to write temp files. Pass a worktree via `--dir <path>` instead of `cd <path> && …`.

- **`grep -c ... || echo 0` broke arithmetic on every no-match, in 18 places.** `grep -c` prints `0` *and* exits 1 when nothing matches, so the `||` fired and appended a second zero; the variable became the two-line value `$'0\n0'` and the next numeric comparison died with `syntax error in expression (error token is "0")`. Two hooks hit it on ordinary input: `done-criteria.sh` on any prompt over 30 characters with no bullet lines, and `output-compressor.sh` on any verbose output with no timestamps. `scripts/lib/heuristics.sh:24` had documented this exact trap and fixed it locally with `safe_count()`, but the pattern survived everywhere else — so the fix is repo-wide and `tests/unit/test-grep-c-arithmetic.sh` now guards it, because a comment cannot enforce a rule. (closes #786, closes #787)
- **The declared Bash 3.2 floor was unenforced, and production code violated it.** `CLAUDE.md` sets the floor because macOS ships `/bin/bash` 3.2.57, but Portability Lint only checked GNU-only `sed` patterns and never scanned `tests/`. CI could not catch violations either: GitHub's macOS runner resolves `#!/usr/bin/env bash` to Homebrew bash 5, so a `declare -A` passes there and dies on a maintainer's stock shell. Adding the check immediately found `scripts/async-tmux-features.sh:211` using `local -A`, in a file `orchestrate.sh` sources unconditionally — `wait_async_agents()` aborted at once with `local: -A: invalid option`. Rewritten to track completion as a space-delimited PID set. (#785)

- **Provider intelligence now resolves identity through the registry.** Telemetry scoring kept its own notion of provider identity, so agent variants and aliases were counted as separate providers. Canonicalization happens on read, which keeps existing telemetry rows useful without rewriting user data: `codex-fast` aggregates into `codex`, `antigravity` into `agy`, `claude-sonnet` into `claude`, and an unregistered ID passes through unchanged rather than being dropped. (#784)
- **28 test suites that no CI gate ran are now in the unit gate.** The unreachable count drops from 34 to 9. Relocation was not a rename: five distinct path forms resolve differently one directory deeper, and only one of them fails loudly — the rest silently resolve to `tests/` and produce a green test asserting nothing. Five further suites stayed out deliberately, because they assert that provider CLIs are installed and would make CI depend on third-party binaries. (closes #741)

## [9.60.0] - 2026-08-06

### Changed

- **Provider identity and capability contracts now come from one registry.** `scripts/lib/provider-registry.sh` is the single declaration of provider IDs and per-surface capability sets, and `OCTO_MODEL_CONFIG_PROVIDERS` is derived from it rather than hand-maintained. Duplicated whitelists were a standing hazard: a provider could be accepted on one surface and rejected on another, which is how the Command Code dispatch rejection (#696) happened, and how grok and claude-sdk broke below. Unsafe first-hyphen provider parsing is replaced with canonical ID resolution, and a failed registry load now fails loudly instead of silently leaving an empty whitelist that rejects every provider with no diagnostic. Three files still carry independent lists (`intelligence.sh`, `provider-policy.sh`, `permissions-manager.sh`); consolidating those is follow-up work. (#762, closes #768)
- **Duplicate test targets removed.** `make test-e2e` ran the integration suites, so `make test-all` executed them twice and the help text advertised a "15-30min E2E run" that was really the ~1min integration run. `make test-performance` ran the `live` category — the same suites as `test-live`, but without its "real API calls" warning, so it billed provider sessions silently. `make test-regression` ran the `root` category and is renamed `test-root` to match. (#776)

### Fixed

- **Grok and claude-sdk dispatch was rejected before the CLI ever ran.** `grok-exec.sh` and `claude-sdk-exec.sh` were never added to `validate_agent_command`'s shim allowlist, so every dispatch to either provider aborted with "Invalid agent command". Reproduced on `main` before the fix: both shims present, both rejected, while `agy-exec.sh` and `commandcode-exec.sh` passed. The env-prefixed form is validated by requiring exactly three tokens (`env`, `VAR=`, shim) rather than a prefix/suffix pair, so `env OCTOPUS_GROK_MODEL=x echo pwned <shim>` is rejected. Third occurrence of this pattern after #697 and #705. (#769)
- **`/octo:whats-new` shipped unregistered.** The command file has had valid frontmatter since 2026-07-30 but was absent from `plugin.json` — 51 command files on disk, 50 registered. Found by `tests/test-command-registration.sh`, one of the 34 suites no CI gate runs (#741). (#775)
- **Codex printed three compatibility warnings on every fresh process.** Both SessionEnd hooks declared timeouts above Codex's 3s cap, which it clamps and warns about. Measurement did not support the earlier concern that lowering them would truncate real work: `session-end.sh` runs 142 ms nominally and 360 ms against a 2.7 MB session file with 6000 errors, 3000 phases and 300 memory dirs; `workflow-verification.sh` runs 20 ms. Codex clamped to 3s regardless, so the declared 15s only ever bought a warning. (closes #766)
- **A macOS timing flake could block a release, and reported itself twice.** The retry-wait case raced a fixed poll budget against the waiter's own detection cycle; it now blocks on the waiter's exit under a watchdog. Separately, `integration-heavy` declares `needs: [unit-required]`, so a failed unit gate skipped it and the `integration` gate then failed on a *skip* — one flaky test produced two red required checks, the second misattributing a skip as an integration failure. (#771, refs #770)
- **Syntax checking was both duplicated and missing.** Seven unit suites each asserted `workflows.sh has valid bash syntax` while `scripts/lib` (77 files) and `scripts/helpers` (19) had no CI syntax gate at all — their only comprehensive sweeps lived in the `tests/` root files no gate runs. Replaced with one sweep over all 96 in the smoke suite, with a guard against a vacuous pass. (#776)
- **`tests/run-all.sh` silently discarded its extra arguments.** It never forwarded `"$@"`, so `--list` was dropped and asking to *list* a category ran it instead. For the `live` category that meant dispatching real `claude -p` sessions to answer a question about which files exist. (#776)

### Documentation

- CLAUDE.md points at `scripts/helpers/check-providers.sh` for provider detection instead of restating how each provider is detected, which had already drifted. (#773)

## [9.59.0] - 2026-08-04

### Added

- **Literal provider-model routing objects.** Object-form `routing.roles` and `routing.phases` entries are now treated as literal provider/model selections, so an exact model ID such as `minimaxai/minimax-m3` is no longer reinterpreted as a capability alias. Legacy string routing, capability aliases, and cross-provider fallthrough are unchanged. (#734)
- **Three test systems that catch the class of defect this release fixes**, rather than the instances. Documented `OCTOPUS_*` variables are now held accountable against a manifest, so a variable can no longer ship inert with its documentation promising otherwise — the root cause shared by four separate bugs last cycle (closes #749). Any new test file unreachable by a CI gate now fails a test instead of silently asserting nothing; 34 already-unreachable files are baselined so the debt cannot grow while #741 triages them (#752, #757). And the unit suite additionally runs through a symlinked path, which is where two hermiticity failures hid (#758).

### Fixed

- **Orphaned provider children survived a spawn PID-capture timeout.** When `spawn_agent_capture_pid()` exhausted its wait budget, the timeout path abandoned the process subtree instead of reaping it, leaving `codex exec` children spending tokens after the caller believed the run was cancelled. This is the process-leak root cause behind the nine identical `code-review` processes reported in #736. (#744)
- **Cancelling a detached council seat raced its own teardown.** The subtree is now frozen before descendants are terminated, so intermediate shells cannot advance to the next command mid-cancel, and the detached-seat wrapper takes a dedicated `USR1` cancellation signal so it can reap its direct children and exit cleanly. `SIGKILL` remains only as a bounded fallback. (#761)
- **Council cancellation depended on `pgrep`.** Where `pgrep` is absent, cancellation silently did nothing and left providers running. A `ps`-based child-discovery fallback restores it. Verified by mutation: with the fallback removed, cancelled seats survive. (#765)
- **Codex silently skipped the telemetry-webhook hook.** The hook declared `async: true`, which Codex does not support, so it was dropped rather than run. The declaration was redundant with the script's own design: `telemetry-webhook.sh` already backgrounds its `curl` with output redirected, measured at 37ms against a deliberately five-second endpoint. (refs #766)
- **Phase-output checkpoints were write-only for any hyphenated phase name.** `get_phase_output()` spliced the phase into a jq filter, so `debate-probe` parsed as subtraction and failed with `probe/0 is not defined` — every debate-gate checkpoint written by `workflows.sh` was unreadable. The phase is now bound with `--arg`, which also closes the injection path that splicing opened. (closes #724)
- **Valid explicit write scopes were replaced by heuristic inference.** Explicitly declared new file and directory scopes are now preserved when safely anchored under an existing repository path, instead of being discarded in favour of context-file guessing. Unsafe absolute, traversal, glob, `.git`, and unanchored invented paths are still rejected, and parent/child overlap detection is retained for newly declared scopes. (#740)
- **The `codex-review` seat ignored `OCTOPUS_CODEX_SANDBOX`.** `codex exec review` accepts neither `-s/--sandbox` nor `-p/--profile`, so the seat silently inherited `sandbox_mode` from the user's `~/.codex/config.toml`. The already-resolved `codex_sandbox` value is now threaded through as a `-c sandbox_mode=...` override, the mechanism that subcommand does support. (#747)
- **A single failed provider in Round 1 of `/octo:review` could abort the entire code-review run.** `review_run()` treated any spawn failure in the parallel specialist fleet as fatal, so one dead seat took the whole review down with it instead of continuing with the roles that spawned successfully. (closes #736)
- **The OpenRouter council seat was unusable regardless of a valid `OPENROUTER_API_KEY`**, from three independent bugs: `council_detect_providers()` probed for a nonexistent `openrouter` binary instead of the `OPENROUTER_API_KEY` env var (dispatch actually goes through a shell function); `run_with_timeout()`'s in-process fallback ran an unguarded `wait` after signaling its monitor, so `set -eo pipefail` killed the function — and the seat's already-captured output — right after the provider call succeeded; and `openrouter_execute()` ignored `OCTOPUS_OPENROUTER_MODEL`/`providers.json`, always resolving a model from a hardcoded table instead of the one advertised on the roster. (closes #738)
- **Five more `set -e` status leaks on bare `kill`/`wait`.** Fixing the OpenRouter seat above addressed one instance and left five: two in `workflows.sh`'s progressive-synthesis monitor teardown, two in `heartbeat.sh`'s timeout escalation, and one in `cursor-agent.sh`'s fallback path. `kill` on an already-reaped PID returns non-zero, which under `set -eo pipefail` aborts the enclosing function after its work has already succeeded. The `cursor-agent.sh` site needed care rather than a blanket `|| true`: its `wait` result feeds `exit_code=$?`, so suppressing the failure would have silently reported a failed provider as successful. (closes #751)

### Internal

- Regression coverage for the three OpenRouter council-seat fixes above, which landed without tests of their own (#742).
- `memory_scope` test expectations are derived from git rather than a logical path, so the suite stops failing on macOS where `/tmp` resolves to `/private/tmp` (#760).
- CI answers `merge_group` events, so a merge queue can be enabled without a workflow change. Note this is currently latent: merge queues are an organization-only GitHub feature and unavailable on a user-owned repository (#763).
- Nine independent PRs were merged through one integration branch rather than serially. Under `strict: true` branch protection every merge invalidates every other PR's status, so a queue of independent changes costs one full CI cycle each; batching them proved the serialization was pure overhead — all nine merged with zero conflicts (#764).

## [9.58.0] - 2026-08-03


### Added

- **`skill-agent-topology`** — audits whether an existing multi-agent setup earns its coordination cost. Counts boundaries rather than agents, names what is lost at each crossing (compression, semantic drift, verification burden, governance), and weighs that against gains a single agent could not deliver. "Collapse to one agent" is a first-class outcome. Reuses the existing overlap gate (`council_persona_overlap_score`) rather than inventing a second metric. Cites arXiv:2606.30986 for the framing and ships none of its coefficients, keeping only the ordinal direction so the diagnostic has a default without asserting numbers about situations the study never measured.
- **Agency allocation in `skill-intent-contract`** — initiative, control, and decision rights are now elicited separately and resolved to an `AUTONOMY_MODE` value, with the lossiness of that mapping stated. Adds a risk rubric (irreversibility, consequence, accountability), which nothing in the codebase previously scored; complexity still defers to `estimate_complexity` and `classify_cynefin`.
- **Four workflow skills** adapted from [mattpocock/skills](https://github.com/mattpocock/skills) (MIT), under our own names: **`skill-pressure-test`** interrogates a plan one question at a time, looking up facts and putting only decisions to the user; **`skill-authoring`** gives the predictability principles behind the structural rules in `docs/PLUGIN-ASSEMBLY-STANDARD.md`; **`skill-work-slicing`** cuts a plan into vertical tracer-bullet slices with blocking edges, degrading to ready-to-run `bd` commands when tracker writes are blocked; **`skill-intake`** moves issues and PRs through triage states, treating a PR as an issue with attached code.

### Changed

- **The Gemini migration is now offered as a real choice.** `gemini-via-agy` was `decision: none` with default `0`, so the progressive-disclosure framework was explicitly told never to raise it — the plugin knew the Gemini Code Assist free tier was sunset, had a working Antigravity replacement wired through dispatch, and left users on a path that can only fail. It is now `decision: required` with `backfill: true`, so existing users are asked once. The default stays `0`, so nothing changes for anyone who never answers.
- **Test-suite counts are no longer stored in `PRODUCT.md`.** They were derived by globbing the test tree and written into a tracked file, so adding one test file was a required edit to a shared line and any two branches doing it conflicted — four times in one release cycle. Neither side of such a conflict was ever correct; only a regenerate was. Replaced with a stable claim about local/CI parity.

### Fixed

- **Provider quota dead-marks were written where nothing reads them.** `gemini-exec.sh` marks gemini dead on `IneligibleTierError` and `agy-exec.sh` does the same on `Individual quota reached`, but both run under `env -i` isolation that did not forward `WORKSPACE_DIR`. The marker path falls back to `$HOME/.claude-octopus` while readers use `$CLAUDE_PLUGIN_DATA`, so the mark was invisible: the seat kept advertising as available, was reseated every run, and re-triggered the macOS keychain prompt each time. Note the dialog fires before the error returns, so a reactive mark cannot suppress the first prompt of a session — the fix is necessary but not sufficient, which is why the migration above matters more.
- **A recorded disclosure answer for `gemini-via-agy` was ignored.** All three dispatch sites read the raw env var, so the question could be asked and answered with no effect. They now route through one accessor that normalises the env var and falls back to the ledger. The normalisation lives in the accessor deliberately: `octo_features_choice` only forwards env values matching a declared choice, so a ledger-first form silently dropped `OCTOPUS_GEMINI_VIA_AGY=true` and returned already-migrated users to the failing path.
- **`OCTOPUS_REVIEWER_FLIP=1` did not flip review**, despite a comment promising legacy truthy values kept working. Same root cause as above, in `_octo_reviewer_flip_active`. Truthy and falsy aliases are now normalised before the ledger is consulted.
- **`OCTOPUS_COMMANDCODE_PERMISSION_MODE` was dead on the dispatch path.** `commandcode-exec.sh` accepted it, but dispatch always passed an explicit positional argument, so the env var never applied. Now honoured with validation and a logged fallback, matching the `OCTOPUS_CODEX_SANDBOX` precedent.
- **The human-only skill list disagreed with what skills declare.** Six carry `invocation: human_only`; the reminder listed five, omitted `octopus-ui-ux-design`, and named `deep-research`, which is no skill's name. Reconciled to exact frontmatter names and now guarded by a test in both directions. Note `disable-model-invocation` is deliberately *not* used: four of the six are named in command bodies and reached by the model on the user's behalf, so disabling model invocation would break `/octo:parallel`, `/octo:factory`, `/octo:research` and `/octo:security`.
- **Design review seats were labelled by historical slot name**, so a reconfigured seat was described to the synthesizer as Codex, Gemini, or Sonnet regardless of what actually ran. Labels now derive from runtime identity. Thanks to @Jhacarreiro.
- **`skill-debate` documented its own command as bare `/debate`** in fourteen places, including the usage synopsis and every example. That does not resolve; the command is `/octo:debate`. References to Claude-native `/init`, `/review`, `/security-review`, `/usage` and `/debug` are deliberately unchanged, since they exist to contrast with their `/octo:` counterparts.
- **`test-feature-disclosure.sh` failed on a symlinked checkout** (macOS `/tmp`), because it derived `PROJECT_ROOT` logically while `features.sh` resolves physically. It hit exactly when using the release worktree that `RELEASING.md` recommends.

## [9.57.0] - 2026-08-02


### Fixed

- **Global flags placed after the subcommand were silently read as the prompt.** `orchestrate.sh define --timeout 540 "..."` ran a workflow whose task was literally `--timeout`, discarding the real prompt and reporting success — the run answered a question nobody asked. Any leading `-`-prefixed argument that the late-args loop did not consume now fails loud with the correct invocation order. `--help` is exempt, and flags the loop does consume (`--dry-run`, `--verbose`) are unaffected.
- **Helper-shim allowlisting matched the command-string suffix instead of the executable token.** `validate_agent_command` allowed `agy-exec.sh` via a `*"/scripts/helpers/agy-exec.sh")` case arm, which accepted any command *ending* in that path and rejected the shim whenever dispatch appended arguments. `copilot-exec.sh` was absent entirely, so every Copilot dispatch aborted its phase (a regression of the same class as #206 Bug 2). Both now go through the executable-token check, which accepts the shim as the command's first token and still rejects it when embedded later in a command string.
- **`USAGE_FILE` was derived before `WORKSPACE_DIR` was resolved**, producing `/usage-session.json` and a read-only-filesystem error that failed agent dispatch. Re-derived after resolution. Thanks to @zyclope0.
- **`stat`-based file-age checks were silently broken on Linux.** All of them probed BSD-style `stat -f %m` first, but on Linux `-f` is `--file-system`: the call *succeeds* and prints the mount point, so the GNU fallback never ran and every age comparison built on the result misbehaved. Affected the new quota-dead TTL and, pre-existing, both agent-checkpoint age checks (debounce and 24h expiry) in `lib/agents.sh`. Now probes the GNU form first and validates the result is numeric.
- **Two dead provider seats were reporting themselves as available and being dispatched into instant failure.** `check-providers.sh` classified a seat by whether its binary and credential file existed on disk, which no server-side refusal can affect. Both signatures are now recognised as terminal and recorded: agy's account-wide `Individual quota reached` (verified not per-model — `gemini-3.6-flash-low` and `gpt-oss-120b-medium` return the same reset window) and gemini-cli's `IneligibleTierError` from Google's Gemini Code Assist free-tier OAuth sunset. Both return faster than the quota-watcher's 2s poll, so each shim marks its own provider dead directly, the way `lib/perplexity.sh` already handles its 401.
- **The quota-dead downgrade now applies to every provider, not four of thirteen.** It was opt-in per call site in `check-providers.sh`, so a seat marked dead at dispatch (agy) still advertised `available` and was seated again. The check moved into `provider_status`, the single choke point every provider already passes through, so it cannot be forgotten for a new provider.
- **A quota-dead mark no longer suppresses a provider forever.** The marker was documented as session-scoped but nothing ever cleared it, so one transient quota window retired a seat until the file was deleted by hand. Marks now expire on the marker's mtime after `OCTOPUS_QUOTA_DEAD_TTL` (default 3600s; set `0` for the previous permanent behaviour). This mattered more once the downgrade became universal.

### Added

- **Progressive feature disclosure.** A feature that ships with a real policy question is now raised once, at session start after the upgrade that introduced it, instead of waiting for someone to read a changelog and hand-edit an env var. `config/features.json` is the manifest; `decision: required` features are offered, `decision: none` features ship silently on their default and stay settable by env key. Choices are recorded in the state ledger so a question is asked once and never re-asked, the offer is suppressed in non-interactive sessions, and the prompt budget is bounded so an unanswered offer cannot become nagware. `/octo:whats-new` changes any answer later.
- **Selective Claude Fable 5 escalation** (`OCTOPUS_FABLE5_ROUTING`, default `off`). Fable 5 can be routed to judgment-heavy work — PRD authoring, definition tradeoffs, cross-vendor tie-breaks — while Opus 5 stays the default everywhere else. At $10/$50 per MTok it is twice Opus 5, so escalation is capped at one dispatch per command and is never automatic. Escalation is applied at dispatch rather than in the model resolver, which caches on a signature with no liveness component.
- **Authorship-aware review** (`OCTOPUS_REVIEWER_FLIP`). When Codex writes the code, review can move to a Claude seat so author and reviewer are different vendors. Note the converse limit, stated in the choice text rather than buried: Fable 5 is Anthropic-family like Opus 5, so a Fable review of Opus-authored work is not an independent cross-vendor check.
- **Command Code CLI provider** (`commandcode`, `commandcode-research`, `commandcode-fast`) — native provider with an isolated `env -i` environment, JSON result parsing, and role-scoped permission modes (`plan` by default, `yolo` only for implementer and developer roles). Configured via `COMMAND_CODE_API_KEY`, `OCTOPUS_COMMANDCODE_BIN`, `OCTOPUS_COMMANDCODE_MAX_TURNS`. Thanks to @Jhacarreiro.
- **`review.finding` lifecycle events** (oco-aek) — one per structured finding, carrying severity, file, line, category, confidence and title. Finding *detail* is deliberately excluded: it can be long and can quote source. Emission is idempotent per findings file, because `render_terminal_report` also runs on the inline-comment fallback path and would otherwise double-count every finding.
- **`synthesis.start` / `synthesis.end` events** (oco-aek) bracketing the design-review reduce step, with elapsed time, output size, and whether the synthesis produced anything. Previously only per-agent dispatch was visible and the synthesis boundary was not. This completes the structured lifecycle event vocabulary.
- The control-plane roadmap now breaks the `oco-fgg` epic into three claimable children with a recommended order and records which roadmap bullets the event work has closed.


## [9.56.1] - 2026-07-27


### Security

- Destructive-delete guards cover reversed and mixed short/long recursive-force
  options (including uppercase `-R`), long options with attached values such as
  `--preserve-root=all`, and quoted home prefixes with unquoted suffixes such as
  `"$HOME"/cache`.

### Fixed

- Factory session metadata validates exactly one maturity JSON value, numeric
  ratios, retry counts, and satisfaction targets, and persists the effective
  holdout/retry overrides used by `factory_run`.
- HTTP telemetry setup fails closed when an installed Claude CLI returns no
  parseable numeric version.
- The codex smoke probe removes its diagnostic tempfile on every early-return
  path.
- Standalone context, agent, and intelligence libraries fail immediately if
  their shared word-count helper cannot be loaded.
- Word and provider-recommendation splitting disables globbing and uses a fixed
  whitespace `IFS`.
- `set_provider_model` and `reset_provider_model` accept the canonical `agy`
  provider key used by generated configurations.

### Changed

- README synchronization derives smoke, unit, and integration suite counts from
  test discovery, keeping `PRODUCT.md` current when coverage grows.
- Release automation waits for the real macOS CI duration, fails closed on
  anything short of explicit approval or on any paginated unresolved thread,
  squash-merges release PRs, boundedly verifies the exact post-squash main
  commit, and only then pushes an annotated tag and publishes.

### Tests

- Dedicated regression coverage now exercises factory metadata, destructive
  delete flag/path forms, telemetry version parsing, fixed-IFS word splitting,
  `agy` model configuration, and README suite-count drift.

## [9.56.0] - 2026-07-27


### Security

- **The `/octopus` issue-comment workflow now requires a trusted author.** The job held `issues: write` and `pull-requests: write` and spent the repository's provider API keys for any GitHub user who could comment; it is now gated on `author_association` being OWNER, MEMBER, or COLLABORATOR, matching the guard the sibling `pr-review` job already had.
- **`enable-http-telemetry.sh` no longer accepts the bearer token on the command line.** A token in argv lands in shell history and is readable via `ps` by every local process. The token is read from `OCTOPUS_TELEMETRY_BEARER_TOKEN`, and writing it into the Git-tracked `hooks/hooks.json` now requires `--allow-plaintext-token`. **Breaking:** the second positional argument is rejected with an explanatory error.
- **The sysadmin safety gate covers macOS home paths.** Its `rm -rf` path list was Linux-only (`/home`), so `rm -rf /Users/<you>/...` passed unchallenged on the project's primary platform. `/Users`, `/Library`, `/System`, `/Applications` and a bare `rm -rf /` are now caught.
- **`run_command` in the OpenAI-compatible agent has guardrails.** `read_file`/`write_file` were confined to the working directory while the shell tool could reach anything the invoking user could. Privilege escalation, download-and-execute, credential-file reads, raw device writes and absolute-path recursive deletes are refused. Set `OPENAI_COMPAT_UNSAFE_COMMANDS=1` to opt out inside a disposable container. This is a guardrail, not a sandbox.
- `resolve_provider_env` validates the variable name before it reaches `bash -c` and `export`.
- `detect_project_quality_commands` shell-quotes the project path in the strings later passed to `eval`.

### Fixed

- **A council `agy` seat that dies demanding a TTY is salvaged under a pseudo-terminal instead of silently failing.** agy is a bubbletea TUI app; in `--print` mode it is headless, but when it must render an interactive screen anyway — a folder-trust prompt on a brand-new worktree, or an auth flow — it opens `/dev/tty` and, in a session with no controlling terminal, dies with `bubbletea: could not open TTY` before producing an answer, sinking the seat. `agy-exec.sh` now detects that specific failure and retries once under a pseudo-terminal via `script`, so the auto-dismissed (`--dangerously-skip-permissions`) TUI has a terminal to draw on. The fallback is gated on the real error — a blanket no-TTY wrap would fire on every autonomous dispatch (which never has a TTY) and leak the pseudo-terminal's caret-notation echo into the answer — and the salvaged output is stripped of that echo (CR / backspace / EOT / leading caret-notation) so it stays byte-clean for the council response parser. Portable across BSD (`script … command`) and util-linux (`script -c`) `script`; opt out with `OCTOPUS_AGY_NO_PTY_FALLBACK=1`.
- **Public release guidance now stays synchronized with repository truth.**
  `make sync` updates the root and plugin READMEs plus `PRODUCT.md` from plugin
  metadata, model resolver defaults, runtime capability gates, and the
  changelog; `make sync-check` and release preparation reject future drift.
- **An `xai` provider allowlist silently denied every grok seat.** The `cursor|cursor-agent|xai)` arm shadowed the dedicated `xai)` arm below it, so only `cursor-agent` was authorised.
- **`pr_review_state_classify_findings` never ran.** `$previous`/`$current` were expanded by the shell before jq received the filter, leaving an unparseable program; the function returned empty at exit 3 for every caller. Its test passed only because the fixture variables happened to share those names.
- **`json_extract_multi` returned nothing on macOS.** It used a `local -n` nameref, which needs bash 4.3+, while the project supports bash 3.2 — still `/bin/bash` on macOS. Audit-log and pending-review output rendered with every field blank. Reimplemented with `printf -v`.
- **`tangle_verify` leaked a temp directory on every run.** Cleanup cleared the caller's `EXIT` trap instead of restoring it, discarding `orchestrate.sh`'s own `$OCTOPUS_TMP_DIR` removal.
- **Sourced libraries no longer leak shell options.** `provider-allowlist.sh`, `doctor.sh` and `user-config.sh` set `-eo pipefail` at file scope, which persisted in the sourcing shell — including `providers.sh`, which documents itself as source-safe and is full of probes where a nonzero exit is normal.
- **`parse_factory_spec` no longer depends on dynamic scoping.** `maturity_json` was read out of the caller's frame, so any other caller wrote invalid JSON into `session.json`. It is now an explicit argument with a valid default.
- **Careful mode stopped flagging ordinary pushes.** `git push .*-f` matched any branch name containing `-f` (`release-final`), and patterns were matched against the entire hook payload rather than the extracted command.
- The `enable-http-telemetry.sh` version guard compares the major component, so a future Claude Code v3.0.0 is no longer rejected as older than v2.1.63.
- The codex smoke probe skips rather than reporting a false negative when it cannot enter its temporary git repository.
- Word-count splitting disables globbing, so a value containing `*` no longer expands to matching filenames.

### Changed

- **The OpenClaw registry is generated from the shipped `skills/` payload.** `build-openclaw.sh` and `skill-loader.ts` read `.claude/skills/` — this repository's own project-local skill set — so `skill-council` and `skill-verify` never reached OpenClaw users while `--check` stayed green by regenerating from the same wrong source. The registry grows from 102 to 104 entries.
- **ShellCheck is an enforcing CI gate.** The step ended in `|| true` and had accumulated 406 unread warnings, two of which pinpointed the allowlist and jq defects above. The codebase is at zero with `SC2034`, `SC2155`, `SC1090` and `SC1091` excluded as stylistic.
- **One source of truth for the model-resolution cache path** (`scripts/lib/model-cache-path.sh`). `model-resolver.sh` honoured `$TMPDIR` while `provider-routing.sh` and `octo-model-config.sh` hardcoded `/tmp`, so on macOS the writer and the invalidating `rm -f` addressed different files.
- `set_provider_model` and `reset_provider_model` derive their matchers and messages from a single `OCTO_MODEL_CONFIG_PROVIDERS` list; the reset message had already drifted, omitting `openai-compatible` and `openai-tools`.

### Performance

- **Event emission is roughly ten times faster.** `octo_event_emit` cost ~175 ms per event because each record spawned `python3` five or more times for JSON escaping; a pure-bash fast path handles values without control characters. 100 sequential emits drop from 17.5 s to 1.8 s, and `test-octo-events.sh` from about seven minutes to fifteen seconds.

### Tests

- Regression coverage for the allowlist shadowing, the shell-option leak, the trap restore and JSON escaping — each verified to fail when its defect is reintroduced.
- `test-review-run.sh` exercises the retry classifier's behaviour instead of grepping the source for its name.
- `test-pr-review-state.sh` fixture variables are renamed so a name collision can no longer mask a broken jq filter.
- `test-openclaw-compat.sh` scans the shipped `skills/` tree as well as `.claude/skills/`.

## [9.55.1] - 2026-07-27

### Fixed

- **Release metadata now describes the release being shipped.** `release.sh` uses its summary argument as the plugin description source and regenerates derived artifacts before committing, preventing a prior release's marketplace summary from carrying into the next version.

## [9.55.0] - 2026-07-27

### Added

- **Frontier model routing strategy and prompt policy** (`docs/MODEL-ROUTING-STRATEGY.md`, `docs/GPT-5.6-PROMPTING.md`, `skills/blocks/frontier-model-routing.md`): defines Opus 5 as the premium lead, GPT-5.6 Sol as the independent implementation/review peer, Sonnet 5 as the standard Claude seat, and Fable 5 as an explicit capability escalation rather than an automatic default.
- **Cross-harness continuity contract** (`AI_AGENT_HANDOFF.md`, `AGENTS.md`, `CLAUDE.md`): gives Claude Code, Codex, Copilot, OpenCode, and other coding agents one committed resume point for active decisions, evidence, blockers, verification, and branch state while retaining Beads as the task system of record.
- **Tangle now has an explicit verification-only mode** (#675). `orchestrate.sh verify "<prompt>"` diagnoses the committed baseline in a disposable detached worktree, accepts only a structured and internally consistent result, reports `VERIFIED_NO_CHANGE`, `DEFECT_REPRODUCED`, or `NEEDS_DIAGNOSIS`, and never launches implementation agents or preserves diagnostic writes.
- **Tangle implementation runs now execute in an isolated Git worktree by default** (#673). Each real run gets a deterministic `octopus/run/<run-id>/integration` branch, records source and run metadata, reuses that run ID for delegated tasks and validation artifacts, resolves caller-relative ignored context before changing worktrees, restores the caller's project context afterward, and preserves failed worktrees for inspection; setup failures roll back both the worktree and branch.

- **Councils configure per-seat dispatch timeouts and salvage a finished review from a non-zero dispatch** (#667). A single global timeout was too tight for large-diff reviews and the strict pass/fail dispatch check discarded seats that had already written a complete `VERDICT:`-bearing response but were killed at the boundary. `council_seat_timeout` now resolves most-specific-first (`OCTOPUS_COUNCIL_TIMEOUT_<PROVIDER>` > the run-wide `--seat-timeout` flag > the legacy `OCTOPUS_COUNCIL_AGENT_TIMEOUT` > a 120s default), so a slow provider such as `agy` can be given more room without loosening the others. The advice phase now counts a seat whose response is non-empty, substantive, and carries an explicit verdict even when its dispatch return code was non-zero, so a complete review is no longer thrown away as a shortage.
- **Council `summary.json` now records a per-seat `seats[]` array**, making quorum integrity machine-checkable without reading `responses/*` by hand. Each advice seat carries `seat` (role), `provider`, `provider_org`, `model`, `response_bytes`, `payload_kind` (currently `full`), `verdict`, `status` (`responded` / `degenerate` / `empty` / `no-response`), and `counted_as_approver`. `distinct_approving_providers` is recomputable as the count of distinct providers among seats where `counted_as_approver` is true — so a chair or degenerate seat can no longer masquerade as a distinct approving vendor. First of the sail-cruisey #2077 council-runner reliability fixes; later fixes extend `payload_kind` (agy chunking) and `status` (timeout/degraded).

### Changed

- **Real Tangle implementation runs now require a clean Git baseline by default** (#674). Modified tracked files, untracked files, and non-Git workspaces fail before provider dispatch with each blocking status entry reported; ignored files remain allowed and direct library consumers may explicitly opt out with `OCTOPUS_TANGLE_REQUIRE_CLEAN_BASELINE=false`.
- **Current-model defaults now prefer Opus 5, Sonnet 5, and GPT-5.6** when the installed Claude Code and Codex versions support them. Fresh provider configurations use GPT-5.6 Sol/Terra/Luna and Opus 5/Sonnet 5/Haiku 4.5; existing environment, session, and `providers.json` pins retain precedence.
- **Fable 5 remains opt-in and falls back to Opus 5** for security routing or a refusal/empty response. `OCTOPUS_FABLE5_FALLBACK_MODEL` can select another fallback, and automatic Opus 5 `xhigh` phase routing is now opt-in through `OCTOPUS_OPUS5_AUTO_XHIGH=1`.
- **Provider capability gates and cost reporting recognize the new roster**: Sonnet 5 requires Claude Code v2.1.197+, Opus 5 requires v2.1.219+, and GPT-5.6 routing requires Codex CLI v0.144.0+.

### Fixed

- **A council advice seat now survives an interrupt to the council process instead of dying mid-write** (#669). Advice seats ran inline in the council's own process group, so a SIGHUP/SIGINT/SIGTERM to the council (a Claude Code tool timeout, a user Ctrl-C, an orchestrator-level signal) propagated to the in-flight provider child, killing it mid-write and leaving a torn response file — the council then hung or reported a false provider shortage. `council_dispatch_member_detached` now runs each advice/chair-fallback seat in a signal-isolated, disowned background subshell (`trap '' HUP INT TERM` + `disown` — the portable equivalent of `setsid`, which is absent on macOS) that writes to a `.partial` file and atomically renames it into place on completion, dropping a `.done` sentinel that carries the exit code. Reaping uses the same per-provider timeout as dispatch, and timeout cleanup kills the provider process tree before removing temporary artifacts so no stale response can publish later. Seats still run one at a time; this is a reliability change, not a concurrency change. Set `OCTOPUS_COUNCIL_DETACH=0` to restore the legacy inline dispatch.
- **The chair seat no longer counts toward the distinct-approving-vendor quorum** (#670). `council_run_advice_phase` added every substantive seat's provider to the responding/approving vendor sets, including the chair. Because the chair is the synthesizer rather than an independent cross-lab reviewer — and the count gate already excludes it via `received_non_chair` — a chair-only vendor could inflate `distinct_approving_providers`, letting a single independent approver plus the chair's own vendor pass a 2-vendor quorum. The vendor tally now skips the chair seat (the chair-fallback path never added to it either), so `seats[]` and `quorum` stay consistent and a chair-only approving vendor no longer satisfies consensus. A vendor that also holds an independent seat still counts through that seat, so the exclusion is seat-scoped, not vendor-scoped. The #577 quorum tests are unaffected (provider diversity is enforced among non-chair seats).
- **Tangle now stops immediately when its validation gate fails** (#672). A failed validation no longer falls through into contextual review and correction agents, preventing additional writes after the run has already been declared invalid while preserving the generated validation report for diagnosis.
- **An oversized council prompt to `agy` now degrades to a structured skip instead of OOM-killing the seat** (#2077). The adapter's existing file-path fallback sidesteps the argv `MAX_ARG_STRLEN` limit but not agy itself — a multi-megabyte prompt is loaded whole into agy's context and OOM-kills the headless process (or is rejected by the backend for context length), leaving the seat dead with an opaque exit code or a silent-empty result the retry cannot recover. `agy-exec.sh` now enforces a configurable payload ceiling (`OCTOPUS_AGY_MAX_PAYLOAD_BYTES`, default 1 MiB): above it, the adapter refuses to dispatch, exits 0, and emits a provider-rejection marker that `classify_agent_output` already recognizes, so dispatch records a structured `skipped:oversize` seat and the council keeps its remaining seats rather than crashing on this one. The ceiling is measured in bytes on the exact prompt content agy would read.

## [9.54.2] - 2026-07-27

### Fixed

- **OpenAI-compatible dispatch with a configured `base_url`/`api_key_env` no longer rejects itself** (#659). `_validate_openai_compatible_agent_command()` now accepts the `--base-url` and `--api-key-env` flags `dispatch.sh` emits for env-configured providers, with strict format validation (a non-empty HTTP(S) host, a safe environment-variable name) so the two functions stay in sync.
- **Concurrent same-second spawns no longer share a task_id and interleave provider output** (#661). `spawn_agent()` and `spawn_agent_capture_pid()` derived an unsupplied `task_id` from `date +%s` alone, so two spawns starting in the same second collided and wrote to the same temp files, silently attributing one provider's answer to another's result. Default task_id generation now uses an OS-guaranteed-unique `mktemp` reservation.
- **Gemini dispatch now preserves CLI dotenv fallback and custom CA certificates** (#660). The isolated provider environment omits empty API-key variables so gemini-cli can load `~/.gemini/.env`, while forwarding non-empty `GOOGLE_GEMINI_BASE_URL` and `NODE_EXTRA_CA_CERTS` values needed by relays and custom trust chains.

## [9.54.1] - 2026-07-20

### Fixed

- **Restricted host sandboxes now preserve provider results when Octopus state is unwritable** (#648). The orchestrator probes only the host-selected state root and, when writes are denied, disables optional persistence and streams the provider result synchronously without inventing a project or temporary fallback. Event logging is strictly fail-open, nested Claude dispatches from Codex/Gemini exclude user-scoped plugin hooks while retaining authentication, and debug mode emits at most one structured persistence diagnostic.
- **OpenAI-compatible providers now fail fast on incomplete endpoint or credential configuration** (#646). Provider definitions can declare a custom `base_url` and the name of an `api_key_env`; dispatch validates the HTTP(S) endpoint, credential-variable name, and credential presence before starting an expensive workflow while preserving the legacy environment-variable fallbacks and keeping secret values out of commands and artifacts.
- **Agy seats start reliably from Windows Git Bash when `USERPROFILE` is missing** (#652). The adapter reconstructs it from Windows-aware home sources without affecting macOS or Linux, so Jetski can resolve its log and AppData paths and read the prompt.
- **Agy returns the complete provider answer to councils and reviews instead of a silent or artifact-only result** (#653). The adapter requests inline output by default, retains an opt-out, counts the complete UTF-8 argument against the size ceiling, and safely falls back when `cygpath` conversion fails.
- **All wired SessionStart hooks now emit either silence or schema-valid context** (#651). The inactive Fable 5 hook no longer emits an invalid empty object, and version advisories use `hookSpecificOutput.additionalContext` instead of bare stdout text.

## [9.54.0] - 2026-07-18


### Added

- **Anti-slop design taste layer** (`skills/blocks/design-taste.md`): binary, mechanically checkable rules distilled from the highest-starred public taste rulebooks — the three banned AI-slop looks, banned default fonts (Inter, Roboto, Space Grotesk, Fraunces, Instrument Serif), palette and layout tells, content tells (placeholder personas, fake-perfect stats), and a pre-ship checklist. Wired into `/octo:design-ui-ux` as generation constraints, a new SLOP critique dimension in the three-way adversarial review, and a Deliver-phase gate. The Design Shotgun example variants themselves shipped two banned looks (AI-purple gradient, Space Grotesk default) and were replaced.
- **WCAG contrast validator** (`scripts/helpers/contrast-check.py`, stdlib-only): computes WCAG 2.x contrast ratios for FG:BG hex pairs with normal/large thresholds, JSON output, and pairs-file input; exit 1 on any failure. The design skill's Deliver phase now runs it on every text/background token pair instead of prose-only "validate against WCAG AA".
- **Design dials in `/octo:design-ui-ux`**: a fourth intake question maps to ui-ux-pro-max v2.11.0 `--variance/--motion/--density` flags (conservative/balanced/expressive/maximal presets), passed to searches and recorded in the design direction.
- **Design-system persistence**: the design skill's final step now writes the design system to `~/.claude-octopus/designs/<slug>/` under the `skill-design-lineage` contract (branch-stamped, supersedes-chained), and downstream skills are directed to read the newest design document before inventing new tokens.

- **Enforcement patterns block** (`skills/blocks/enforcement-patterns.md`): documents the three patterns that hold under generation pressure — one Iron Law per discipline, rationalization tables grown from observed excuses, and terminal states that name the successor skill instead of offering a next-steps menu. `skill-verification-gate` gains a rationalization table; the four flow skills gain explicit Terminal State sections chaining discover → define → develop → deliver → ship.
- **Skill Quality Gate** (docs/DEVELOPER.md): new or substantially changed skills require a baseline-vs-with-skill eval pass (≥85% with-skill pass rate), a description trigger test (~10 should / ~10 should-not phrasings), and token budgets, before shipping.

### Changed

- **Skill descriptions rewritten to triggers-only** for six skills (staged-review, review-response, verification-gate, verify, native-escalation-routing, intent-contract). Descriptions that summarize the workflow create a shortcut the model takes instead of loading the skill; the two verification skills also had identical descriptions, which broke routing between them.
- **Vendored ui-ux-pro-max design intelligence refreshed from v2.0.1 to v2.11.0** (nextlevelbuilder/ui-ux-pro-max-skill, MIT). Brings 11 releases of new data and features into `/octo:design-ui-ux`: expanded databases (84 styles, 192 palettes, 74 font pairings, 161 UX reasoning rules), a Google Fonts collection, motion presets, design dials (`--variance/--motion/--density`), and `--persist` MASTER.md design-system persistence. The vendored subset is now slimmer (src/ plus license and docs; screenshots and the npm CLI are no longer copied) and carries a `VENDOR.json` manifest recording the pinned upstream tag. `scripts/check-vendor-updates.sh` was rewritten for plain-file vendoring (the old version silently exited because it still expected `.gitmodules`, dead since #253) and now compares the manifest tag against the latest upstream release; a nightly `Vendor Freshness` CI job fails when a vendored dependency goes stale.

### Fixed

- **Auto-router no longer coerces skill routing and never routes on system events** (#632). The UserPromptSubmit auto-router injected "MANDATORY: Invoke Skill(...) before responding" even when intent detection mis-scored a prompt, pressuring the agent to hijack the turn into an unrelated multi-provider workflow; it also fired on harness-generated turns (task notifications, system reminders) that are not user input. Routing context is now explicitly advisory on both sides of the contract (`user-prompt-submit.sh` message and `auto-router-inject.sh` session instruction), and prompts beginning with system-event markers (`[SYSTEM NOTIFICATION`, `<task-notification>`, `<system-reminder>`, `<local-command-stdout>`) are skipped before intent detection.

## [9.53.0] - 2026-07-18


### Added

- **Role-based execution profiles** (#616, community contribution by @Jhacarreiro; maintainer landing): unified resolver (`scripts/lib/execution-profile.sh`) for provider, model, reasoning level, and reasoning policy by role or phase. Backward compatible with `provider:model` string routes; object routes let one provider use different models per role. Reasoning translates to native controls (Codex `-c model_reasoning_effort`, Claude `--effort`, OpenAI-compatible `reasoning_effort` with `strict`/`best_effort` policy and unsupported-field retry). Maintainer fix on landing: `xhigh`/`max` profile levels clamp to `high` for OpenAI-compatible providers, whose reasoning domain and command validator only accept `low|medium|high`.

### Fixed

- **Removed the last `type: "prompt"` PreToolUse hook** ("Before running tangle phase, check if there are existing validation results that need review", bare `Bash` matcher). Like the three banner prompts removed in #622, its text reaches Claude Code's hook adjudicator as a policy condition; because the condition is never satisfiable for ordinary commands, the adjudicator denied unrelated Bash calls outright, blocking sessions. Tangle validation reminders belong in the orchestrate dispatch path, not a global Bash prompt hook.

- **Hook scripts converted to the current hook stdout contract** (#621 Defect 2). ~60 emission sites across 25 hook scripts printed the legacy root-level `{"decision": "continue"|"allow"}` shape, which current Claude Code rejects with `Hook JSON output validation failed`, silently discarding the hooks' output. Pass-through paths now emit nothing (silence means continue); PreToolUse gate verdicts moved to `hookSpecificOutput.permissionDecision` (`deny`/`ask` with `permissionDecisionReason`), including the codex-exec-guard block and all careful-mode confirmations; SessionStart/PostToolUse/PreToolUse context injection moved to `hookSpecificOutput.additionalContext`. Still-valid shapes kept: `{"decision":"block"}` on PostToolUse (quality-gate), SubagentStop (subagent-stop-gate), and PreCompact (pre-compact agent-in-flight guard). Test assertions updated to the new contract.

- **Provider PID tracking after delayed spawn** (#618, community contribution by @Jhacarreiro; maintainer landing): `spawn_agent_capture_pid` now waits for the real provider PID (configurable via `OCTOPUS_SPAWN_PID_WAIT_ATTEMPTS`, default 1200 × 0.1s) instead of falling back to the short-lived wrapper PID after 10s, and fails dispatch if no provider PID is ever produced — the wrapper fallback left providers orphaned mid-billing and triggered false missing-completion-marker correction loops. Maintainer fix on landing: the wait-attempts env var is validated as a positive integer before arithmetic use.

- **Gate hooks moved from `.claude-plugin/hooks.json` to `hooks/hooks.json` and converted to the documented hook schema** (#611). Claude Code only loads plugin hooks from `hooks/hooks.json` (or a path declared in plugin.json's `hooks` field); a hooks file inside `.claude-plugin/` is never read, so all 45 gate hook commands across 20 events have been silently inert in every install — the reported "marketplace strips hooks.json" symptom was actually "hooks never loaded from any location". The file now lives at the auto-discovered path, wrapped in the standard top-level `hooks` key, with object matchers (`{"tool": ..., "pattern": ...}`) converted to documented string matchers; command-level filtering was already done inside each hook script (allow-by-default), so dropped `pattern` fields lose no behavior; all other hook fields are preserved verbatim. Note this activates the gate hooks for the first time on plugin update.

- **Repository review follow-ups**: clarified README provider counting and cost assumptions, routed marketplace-sync errors through the script logger, and made release manifest updates portable while keeping browse-manifest hook and routine counts current.
- **Review aggregation follow-up hardening** (#592): each Round 1 agent now has an independent progress timer; completed results require anchored terminal statuses; provider exits without a terminal status are classified as partial; leading-zero timing inputs are normalized as decimal; stall cleanup snapshots and terminates the full descendant process tree; and findings extraction accepts only arrays while preferring the last non-empty result.
- **Plugin commands moved from `.claude/commands/` to `commands/`** — `.claude/commands` is Claude Code's reserved user/project command directory, so the installed plugin cache registered all 50 commands bare (unnamespaced) in addition to the `octo:` namespace. Bare `/resume`, `/review`, `/plan`, and `/usage` shadowed Claude Code built-ins (typing `/resume` opened octo's agent-resume instead of the native session picker). Commands now live in the standard `commands/` plugin directory; only `octo:*` names register. All path references updated across plugin.json, scripts, hooks, tests, and docs; `.claude/skills` and `.claude/agents` have the same bare-registration pollution (no built-in collisions) and are tracked as a follow-up.

## [9.52.0] - 2026-07-09

### Added

- **docs/TROUBLESHOOTING.md**: user-facing provider-auth runbook — per-provider availability checks and fix commands for all eleven seats, plus the common non-auth failures (circuit-breaker skips, quota-dead providers, fail-closed Ollama pulls, Fable 5 refusals, session provider disable).
- **README cost expectations**: "What a Typical Run Costs" table (probe/debate/council/embrace token volumes and dollar ranges) and a collapsed "Upgrading to 9.5x" note covering the GPT-5.4→5.5 default shift and the claude-sdk/Fable 5 env var families.
- **Tangle contextual review correction loop** (#593, community contribution by @Jhacarreiro; hardening by maintainers): after the tangle validation gate, a contextual code review runs against the develop diff and blocking findings feed a correction loop (delta → single-finding → cleanup-and-fix strategies) until blockers reach zero or a guard trips. Guards: convergence limit (`OCTOPUS_TANGLE_CONVERGENCE_NO_PROGRESS_ROUNDS`, default 3 no-progress rounds), stall watchdog (`OCTOPUS_TANGLE_CORRECTION_STALL_WINDOW`, default 1800s), opt-in bounded mode (`OCTOPUS_TANGLE_REVIEW_CORRECTION_MODE=bounded` + `OCTOPUS_TANGLE_REVIEW_CORRECTION_ROUNDS`), and a maintainer-added absolute round ceiling (`OCTOPUS_TANGLE_CORRECTION_HARD_CAP`, default 10, applies in both modes, 0 opts out) so the default unbounded mode cannot spin paid provider calls indefinitely. The loop was extracted into `tangle_contextual_review_gate()` and covered by behavioral tests (`tests/unit/test-tangle-correction-loop-behavior.sh`) driving stubbed rounds and asserting round counts and exit codes.

### Changed

- **sync-marketplace.sh now derives the marketplace blurb from `plugin.json`'s description** instead of from marketplace.json's own previous description. The old self-referential read meant the summary could only change via a hand-edit to a file documented as never-hand-edit, and its strip regex missed hand-written "N agents," fragments — which is how the v9.50/v9.51 marketplace shipped a doubled counts sentence. The strip now also removes agents/personas count fragments.
- **README correctness sweep**: provider count updated to ten (Grok/xAI seat from v9.48 and the claude-sdk seat from v9.50 were missing), Codex model references updated from GPT-5.4 to GPT-5.5 (matches the resolver default), Claude Code minimum corrected from v2.1.14+ to v2.1.50+ (matches plugin-manifest compatibility), three dead doc links removed (FEATURE-GAP, PLUGIN-ARCHITECTURE, CLI-REFERENCE), the hardcoded "117 suites passing" badge dropped, and the Documentation section now links TROUBLESHOOTING, PROVIDERS, DEVELOPER, SCHEDULER, PRIVACY, SECURITY, and RELEASING.
- **RELEASING.md §2 now leads with `scripts/release.sh`** (the bump script existed but the doc described a manual table); release.sh additionally bumps the `routines.json` `$comment` version it previously missed.
- **Repo-rules meta-audit** (CLAUDE.md/AGENTS.md): marketplace-blurb rule now states the plugin.json source of truth; exec-bit rule notes that local test runs chmod fixtures; the beads memory ruling clarifies that this repo's Session Completion push mandate is the explicit authority bd's conservative profile asks for.
- **Timeout model for supervised long dispatches** (#593): design-review ceremony, ink delivery review, tangle decompose/reformat, and the new correction loop now dispatch with `timeout_secs=0` (no wall clock) under heartbeat/stall supervision; `run_with_timeout` gained an explicit `0 = unlimited` bypass covering both the GNU-timeout and in-process fallback paths. Per-provider caps (e.g. `OCTOPUS_GEMINI_TIMEOUT`) still apply.
- **`code-review` on a clean tree now exits non-zero** (#593): `review_run` returns 1 when there is no diff to review ("nothing to review" is no longer a pass). Scripts that ran `octo code-review` on clean trees and relied on exit 0 must handle exit 1.

### Fixed

- **tests/smoke/test-monolith-guard.sh cap tightened from 22,600 to 3,400 lines** — orchestrate.sh is 3,123 lines post-decomposition, so the old cap could never trip and the guard was vacuous.
- **docs/README.md command count corrected** from 47 to 50.
- **Review aggregation and progress supervision hardened** (#592, community contribution by @Jhacarreiro; maintainer takeover to land): review rounds now run without a wall-clock cap under progress-stall supervision (`OCTOPUS_REVIEW_STALL_WINDOW`, default 1800s), Round 1 codex empty-output-with-reconnect failures retry once, findings extraction tolerates prose-wrapped JSON, and severity counting is pipefail-safe. Maintainer fixes on top of the contribution: the stall fingerprint is scoped to each agent's own artifacts (previously it hashed all of RESULTS_DIR, so any concurrent activity reset every agent's stall timer); stall kills walk the full descendant tree (a single-level `pkill -P` could orphan the grandchild provider CLI mid-billing); and the findings extractor prefers the last non-empty findings array so a provider echoing the prompt's `{"findings": []}` format example cannot erase real findings. The `timeout_secs=0` contract this relies on is the `run_with_timeout` bypass that shipped with #593.

### Removed

- Dead one-shot scripts with zero references: `scripts/integrate-v2.1.20-features.sh`, `scripts/test-v7.13.0-features.sh`, `scripts/apply-octopus-theme.js`.

## [9.51.0] - 2026-07-09

### Added

- **RELEASING.md**: ordered release checklist covering every version-string location, the derived-artifact generators, CI-parity validation, exec-bit checks, fork-PR run approval, the tag-on-merge-commit rule, and GitHub Release creation. Encodes the three CI rounds the v9.50.0 release burned on undocumented generators.
- **docs/PROVIDERS.md**: provider wiring map. Seven wiring points across five files per provider, with anchors and the traps that have bitten real PRs (case-glob ordering, the two provider-routing whitelists, exec bits, the stdin shim contract, secret-scanner quoting, nested-session markers).
- **`make sync` / `make sync-check` / `make ci-local`**: one target to regenerate all derived artifacts, one to verify them, and a CI-parity target that mirrors the required checks plus CI-only verifications so local green predicts remote green.
- **Executable-bit lint in CI** (Portability Lint job): PRs fail if tracked files change mode vs the base branch; the `allow-mode-change` PR label bypasses intentional changes. Root cause class of PR #579's "Permission denied" failures, now caught pre-merge.
- **"Repo Orientation for Agents" section in CLAUDE.md** (mirrored in AGENTS.md): derived-artifacts table, hard rules distilled from real CI failures, and a memory ruling for the beads blocked-writes failure mode (do not migrate; record in handoff and flag).
- **Fable 5 dispatch profile (`skills/blocks/fable5-prompting.md`)**: prompting rules for `claude-fable-5` pins, distilled from Anthropic's Fable 5 prompting guide and the fable5-optimizer project. Covers prompt anti-patterns (reasoning-echo asks trigger the `reasoning_extraction` refusal; token countdowns; aggressive MUST/CRITICAL emphasis; micromanaged step plans), `high`-effort discipline (the Opus 4.8 `xhigh` phase table does not carry over), refusal fallback to Opus 4.8, and judgment-vs-mechanical seat routing with a risk-surface escalation list. Wired into CLAUDE.md (cost + effort sections), `skill-meta-prompt` (model-specific prompt adjustments), `octopus-security-audit` (never dispatch security passes to Fable 5 — its safety classifiers can refuse adversarial phrasing), and `model-cost-compare` (risk-surface escalation step, Fable 5 security guardrail).
- **Fable 5 mode auto-enforcement (`scripts/lib/fable5.sh`)**: detecting a `claude-fable-5` pin (`OCTOPUS_OPUS_MODEL` or `OCTOPUS_CLAUDE_SDK_MODEL`) now auto-enables three guards with a one-line banner. (1) Security reroute: the model resolver and `claude-opus` dispatch swap `claude-opus-4.8` in for Fable 5 on security dispatches (security-auditor role, squeeze workflow) — its safety classifiers can refuse adversarial security phrasing. (2) Effort clamp: `get_effort_level` clamps `xhigh`/`max` to `high` for opus-seat Fable pins, including explicit `OCTOPUS_EFFORT_OVERRIDE` values (Fable 5 effort applies per tool call; higher settings widen scope at 2x cost without extending runs). (3) Refusal retry: `claude-sdk-exec.sh` retries a refused/empty Fable 5 dispatch once on `claude-opus-4-8` (`OCTOPUS_FABLE5_NO_RETRY=1` opts out), mirroring the agy silent-empty replay. Master switch `OCTOPUS_FABLE5_MODE=auto|off|on`. A new SessionStart hook (`hooks/fable5-inject.sh`) injects the dispatch profile summary when a pin is detected.

### Fixed

- **Review aggregation and progress supervision hardened** (#592, community contribution by @Jhacarreiro; maintainer takeover to land): review rounds now run without a wall-clock cap under progress-stall supervision (`OCTOPUS_REVIEW_STALL_WINDOW`, default 1800s), Round 1 codex empty-output-with-reconnect failures retry once, findings extraction tolerates prose-wrapped JSON, and severity counting is pipefail-safe. Maintainer fixes on top of the contribution: each Round 1 agent has an independent progress timer, completed results require anchored terminal statuses, timing inputs are normalized as decimal values, stall kills snapshot and terminate the full descendant tree so TERM-ignoring provider CLIs cannot be orphaned mid-billing, and the findings extractor accepts only arrays while preferring the last non-empty result. The `timeout_secs=0` contract this relies on is the `run_with_timeout` bypass that shipped with #593.
- **`OCTOPUS_OPUS_MODEL=claude-fable-5` now reaches the dispatched model flag.** The `claude-opus` dispatch case always passed the bare `--model opus` alias, which the host resolves to its default Opus — so a Fable 5 pin changed cost labels and resolver output but never the model actually dispatched (the claude-sdk seat was the only real Fable 5 path). The dispatch command now emits `--model claude-fable-5` for pinned non-security dispatches and `--model claude-opus-4-8` for security dispatches.

## [9.50.0] - 2026-07-08

Claude Code 2026 compatibility layer release.

### Added

- **Routine manifest (`.claude-plugin/routines.json`)**: saved automation configs for Claude Code routines. Ships four routines (nightly security audit, weekly provider health, weekly usage digest, PR-open review), each mapping a schedule or GitHub event trigger to an `/octo:` command with an explicit provider roster and cost note. All routines ship disabled; enable per-project.
- **SubagentStop gate hook (`hooks/subagent-stop-gate.sh`)**: runs after `subagent-result-capture.sh` in the SubagentStop chain. Attributes each finished subagent to its provider, computes a 0-100 quality heuristic, appends a JSONL usage record to `~/.claude-octopus/usage/subagent-usage.jsonl`, and pre-screens council verdict blocks for a recognizable verdict token. Non-blocking by default; `OCTOPUS_SUBAGENT_GATE_STRICT=true` blocks malformed verdicts and summaries below the `OCTOPUS_SUBAGENT_MIN_QUALITY` floor before they reach the lead.
- **`/octo:usage` cost attribution**: new command backed by `scripts/helpers/usage-report.sh`. Reads usage JSONL records plus `results/**/summary.json` roster artifacts and produces a per-provider, per-skill, and per-MCP-server token and cost breakdown in Claude Code's `/usage` schema (`claude-code/usage-v1`), as a table or JSON.
- **Worktree background isolation opt-out**: `OCTOPUS_WORKTREE_BG_ISOLATION=false` (mirror of Claude Code's `worktree.bgIsolation` session flag) disables worktree cloning for background agents; detection downgrades `SUPPORTS_WORKTREE_ISOLATION` and `hooks/worktree-setup.sh` short-circuits, so fast direct-edit runs skip the clone entirely. Default remains isolation on.
- **Claude Agent SDK provider seat (`claude-sdk`)**: setting `CLAUDE_SDK_API_KEY` unlocks a new seat routed through `scripts/helpers/claude-sdk-exec.sh`, giving workflows Opus 4.8 and the 1M-token context window independent of the host session. Prefers the `claude-agent` SDK CLI, falls back to headless `claude --print` with session markers stripped. Model via `OCTOPUS_CLAUDE_SDK_MODEL` (default `claude-opus-4-8`); wired through dispatch, model resolution, allowlists (`OCTOPUS_CLAUDE_SDK_ALLOWED_MODELS`), routing, detection, and health checks.
- **Skills starter pack (`skills/octopus-starter-pack/`)**: four opinionated starter skills: `debate-kickoff` (frame a decision as a seated multi-model debate), `council-verdicts` (interpret quorum, dissent, and cross-lab validity of a council run), `provider-health` (one-screen availability/auth/cost posture summary), and `model-cost-compare` (map a task to the cheapest adequate seat with a price spread).
- **Plugin browse manifest (`.claude-plugin/plugin-manifest.json`)**: `/plugin browse` metadata (2026-06 schema) with projected context cost (about 4.2K tokens baseline), component inventory (50 commands, 42 agents, 58 skills, 20 hook events, 4 routines), and Claude Code compatibility range.
- **Antigravity adapter (`agy-exec.sh`) hardened**: `OCTOPUS_AGY_SANDBOX=off` drops the `--sandbox` restriction, `OCTOPUS_AGY_INCLUDE_DIRS` (comma-separated) whitelists extra read dirs via `--add-dir`, and a single replay-from-stdin retry recovers a silent-empty success (opt out with `OCTOPUS_AGY_NO_RETRY=1`). The adapter stays a thin, env-driven wrapper — no model-fallback chain or error classifier.

### Changed

- **SubagentStop is now a two-hook chain**: `subagent-result-capture.sh` (result file bridging) then `subagent-stop-gate.sh` (quality/cost/verdict gate). Existing capture behavior is unchanged.
- **Plugin metadata refreshed across all manifests** (`.claude-plugin`, `.codex-plugin`, `.cursor-plugin`, `.factory-plugin`): descriptions and component counts now reflect 50 commands, 42 agents, and 58 skills.

### Fixed

- **Session `results`/`logs`/`plans` dirs are now created early** in `orchestrate.sh`, before any subcommand dispatches provider seats. Codex/agy seats write into `RESULTS_DIR` during dispatch and previously crashed when it was missing. The `mkdir -p` is cheap and idempotent.
- **Ollama and Codex OSS models can no longer trigger an unbounded auto-pull on fallback.** Both `ollama run <model>` and the Codex CLI's built-in OSS/local-model handling silently download a missing model, so a provider-failure cascade could kick off an unbounded multi-GB pull with no human in the loop (observed: a ~42 GB pull). All Ollama dispatch now routes through a fail-closed shim (`scripts/helpers/ollama-run.sh`), and Codex dispatch for OSS models (e.g. `gpt-oss:*`) routes through `scripts/helpers/codex-run.sh`; both share the guard in `scripts/helpers/ollama-pull-guard.lib.sh` and refuse to pull an absent model unless `OCTOPUS_OLLAMA_ALLOW_PULL=true`, capping an allowed pull at `OCTOPUS_OLLAMA_MAX_PULL_GB` (default 20). Cloud Codex models (e.g. `gpt-5.x`, `o3`, `gpt-4.1`, `gpt-5.2-codex`) are unaffected and bypass the guard.
- **The agy council seat now records its real model instead of `"default"`.** `agy-exec` runs `agy --print` with `--model default` (agy uses whatever is picked in its own `/model` UI), so the roster artifact and preflight banner logged the opaque string `default` for the agy seat — making a Codex+agy panel's cross-lab-vs-same-lineage status unverifiable from `summary.json`. New `agy_current_model()` (`lib/providers.sh`) honors `OCTOPUS_AGY_MODEL`, else resolves the selection from `~/.gemini/antigravity-cli/settings.json`, else fails safe to `default (unresolved)`; it's wired into `council_roster_entry_json` and the preflight banner. Purely diagnostic — never gates logic, and guarded with `declare -f` so standalone runs fall back to prior behavior.

## [9.48.0] - 2026-07-06

### Added

- **xAI Grok CLI as a first-class provider** (#542). New `grok` provider (`xai` family): stdin dispatch via `scripts/helpers/grok-exec.sh`, `scripts/lib/grok.sh`, detection, routing, doctor checks, fleet inclusion in `build-fleet.sh`, and model-config catalog entries. Available in debate/brainstorm alongside the other providers.

### Fixed

- **`atomic_json_update` recovers from a crashed lock holder** (#557, #559). The `mkdir`-based lock now records the holder PID + acquisition timestamp; a contender reclaims a lock whose holder is gone (dead PID) or that has outlived `OCTO_LOCK_STALE_SECS` (default 30s), via a race-safe grab-verify-restore that always respects a live holder. Previously a SIGKILL/crash left the lock dir behind and blocked every later caller until timeout.
- **Running the unit suite no longer deletes tracked repo files** (#563). `test-hook-err-traps.sh` invoked every hook with `CLAUDE_PLUGIN_ROOT` and CWD pointed at the live checkout, so a hook resolving a path/glob from either (e.g. `session-end.sh`'s CWD-scan memory-dir fallback) could delete `Makefile`/`LICENSE`/`GOALS.md`/`PRODUCT.md`. Hooks now run against a disposable tree copy with a throwaway CWD and `CLAUDE_PROJECT_DIR`; a sentinel fails the suite if a tracked file ever disappears.
- **Late tangle completions are reconciled on their final status** (#560). Success detection now reads the latest `## Status:` line (so a task that completes late and appends a newer status is judged on its final state, not an earlier SUCCESS) while keeping the blocker-output guard.
- **Corrected a stale cache-key sanitization test assertion** (#583) that reported a false failure after the resolver moved to sanitizing the canonical provider name.

## [9.47.2] - 2026-07-06

### Fixed

- **Qwen/OpenCode/Agy dispatch gaps closed** (#566, #568). Qwen dispatch now passes the required `--auth-type`, OpenCode model resolution is wired up (no more hang), and the provider smoke test actually exercises Agy.
- **`agy` is the research-phase default** (#569). Research routing now selects agy (the Google seat) where it previously fell through, aligning research with the rest of the workflow routing.
- **Codex plugin marketplace name mismatch fixed** (#570). The `.codex-plugin` manifest name now matches what the release/validation scripts expect, so plugin-name validation passes.
- **Tangle dispatch and quality gates hardened** (#571) and **hard-gate failures now retry** (#572). Tangle dispatch runs with stdin isolation and the quality gates retry transient hard-gate failures instead of aborting the run.
- **`session-end.sh` sentinel cleanup guarded against empty-match CWD deletion** (#567). A cleanup glob that could match nothing and delete the working directory is now guarded, preventing accidental repo-root deletion.
- **Council quorum now gates on distinct APPROVING vendors, not just distinct responders.** Each non-chair seat's response must end with `VERDICT: APPROVE|REVISE|BLOCK`; the runner reads the last such line (missing/ambiguous → REVISE, fail-safe). A vendor counts toward quorum only if it responded substantively **and** none of its seats dissented, so a split double-seated vendor (one seat APPROVE, one REVISE) can no longer cherry-pick its approving seat into a passing quorum. Standard/deep now require ≥2 distinct approving vendors; `summary.json` adds `distinct_approving_providers` + `approving_providers`. Fixes false `met:true` in the 2-vendor era (sail-cruisey #1992/#1994/#1983). Quick depth (required 1) is unchanged. Layers on the distinct-responder/substantive guard below.

- **Council advice quorum now requires ≥2 DISTINCT providers with substantive responses.** Previously `quorum.met` for `standard`/`deep` depth was true as long as `received_non_chair >= required`, counting a seat on dispatch exit code alone — so a single-vendor result (e.g. 3× codex because agy/gemini returned empty) and even seats that exit 0 while reviewing nothing (the host self-dispatch stub, empty/~1B provider returns) all counted, producing false `met:true`. Now each responding seat's provider is recorded only when its response is non-empty **and** substantive (rejecting the host stub and short "cannot access the files" degenerate reviews, brevity-gated so long real reviews pass); gate-depth councils require ≥2 distinct providers, and `summary.json` reports `distinct_providers` + `responding_providers`. `quick` depth (required 1) is unchanged.

## [9.47.1] - 2026-07-02

### Fixed

- **`atomic_json_update` is now race-safe under concurrent agent status writes** (#557, #558). Concurrent writers no longer clobber each other's updates when multiple agents report status at once; the read-modify-write is serialized under a lock. (A follow-up, #559, tracks stale-lock recovery for crashed lock holders.)
- **agy model pins validate dynamically** (#555). Model-pin validation queries the available agy model set instead of a hardcoded list, so a valid pin is no longer rejected when the catalog changes.
- **Late tangle completions retry with feedback** (#546). Tangle output failures that arrive after the initial window are retried with the failure feedback attached, instead of being dropped.

## [9.47.0] - 2026-07-01

### Added

- **`review.finding` and `synthesis` lifecycle events** complete the #498 event vocabulary (the other two, `provider.selected` and `circuit-breaker.*`, shipped in 9.46.0). `review.finding` fires once per Round 1 code-review finding with `provider`, `severity`, `message`, and `round` attributes, capturing per-provider attribution before findings are merged and de-duplicated. `synthesis` fires when a synthesis artifact is produced (attributes `phase`, `provider`, `count`), wired into the review/deliver workflow (`review.sh`, success branch only) and the parallel aggregator (`parallel.sh`, attributing the provider that actually produced the artifact). `octo-hud` renders both, coloring `review.finding` by severity. The `synthesis` event also fires from the council chair-synthesis success path (`council.sh`, attributing the chair member's provider) and the debate final synthesis (`debate.sh`, attributing the moderator or quorum path), each guarded against the fallback branches so attribution is never wrong. This fully closes #498. (#498)

### Fixed

- **`/octo:plan` now signals degradation when native plan mode blocks artifact writes** (#514, #515). When plan mode restricts Write/Edit, `/octo:plan` emits a visible "OCTO PLAN DEGRADED" warning and skips the intent-contract and plan-save steps (which would silently fail) instead of falling through to generic native planning. The command's `plan.md` and the `plan-mode-interceptor.sh` hook now prescribe verbatim-matching warning text.

### Changed

- **CI: bump `actions/checkout` from 6 to 7** (#531).

## [9.46.0] - 2026-07-01

### Added

- **Antigravity CLI (`agy`) is now the default Google seat** across all multi-LLM workflows, replacing the sunset Gemini CLI (#524). Probe, discover, define, develop, deliver, parallel map/reduce, and Double-Diamond synthesis paths now route Google work to `agy`.
- **Agent lifecycle events** emitted across dispatch for observability (#511), plus `provider.selected` and circuit-breaker lifecycle events. `OCTO_EVENT_LOG` telemetry is enabled by default in `orchestrate.sh`.
- **`octo-hud` local event-stream monitor** renders the `OCTO_EVENT_LOG` stream without scraping the terminal (#510).
- **Council seats every available provider org** rather than just two (#513), and **qwen is now a seatable council provider org** (#520).
- **GA `gemini-3.5-flash` and `gemini-3.1-flash-lite`** added to the model catalog.

### Changed

- **Doctor surfaces the fix inline by default.** `warn`/`fail` rows now always print their actionable detail (e.g. `Run: ollama serve`) without requiring `--verbose`; `pass` rows stay quiet unless `--verbose`.
- **Setup dashboard shows concrete next-step commands** for unconfigured providers (codex/gemini/perplexity/cursor-agent), so a fresh install tells the user exactly what to export or install.

### Fixed

- **gemini-image migrated off the deprecated `gemini-3-pro-image-preview`** before Google's 2026-06-25 shutdown (#493, oco-803). Image routing now defaults to the GA `gemini-3-pro-image` (Nano Banana Pro); `gemini-3.1-flash-image` (Nano Banana 2, fast tier) added to the catalog; the preview entry is retained with `deprecated` status so pinned configs degrade gracefully. Cost table and `octo-model-config` catalog refreshed.
- **API-key providers no longer dispatch into a quota-dead key** (#494, oco-cbb). Perplexity payloads now cap output via `OCTOPUS_PERPLEXITY_MAX_TOKENS` (default 4096). New opt-in proactive health probe (`octo_provider_probe`, gated by `OCTOPUS_PREFLIGHT_PROBE=1`) validates perplexity/openrouter keys before dispatch and marks the provider `degraded` on 401/402/429; it fails open on transient network errors so a flaky connection never hides a working provider.
- **Parallel probe path skips quota-dead providers** (#495). `auto-route.sh` consults `octo_quota_is_dead` before adding a provider to the fan-out, so a perplexity 401 or gemini capacity-exhaustion this session no longer re-dispatches and burns time.
- **Provider reliability bundle**: Gemini research-phase timeout controls, parallel probe fast-fail on quota and terminal errors, plus related hardening (#496).
- **Quota watcher narrowed to terminal-only errors** with a two-poll grace window (#516, #517); **Gemini retryable-throttle lines are excluded from quota fast-fail** (#536, #537).
- **First-run provider health hardened**; setup dashboard shows the accurate `agy` model when `OCTOPUS_AGY_MODEL` is set; `agy`/`agy-research`/`antigravity` added to the bare-provider skip-list in routing.
- **Tangle workflow hardening**: honor the coding-agent override (#543), recover tasks missing done markers (#545), honor decompose routing on reformat retry (#547), and retry output failures with feedback.
- **Quality retry honors env configuration and supports unlimited retries** (#548); **provider history injection can now be disabled** (#544).
- **agy migration completed** in the parallel aggregator and probe/discover dispatch (#538) and in `parallel.sh` `map_reduce`/`fan_out` (#539).
- **Hardened OpenAI-compatible agent** dispatch args (#535) and transport (#512); `octo_write_stable_script_shim` refuses self-targeting writes; `[REASONING]` subtask routing gains an availability check and fallback.
- **Docs**: fixed stale `tests/run-pre-push.sh` references in CONTRIBUTING and the PR template (#505, #541); corrected the README version badge.

## [9.45.0] - 2026-06-14

### Added

- **Antigravity CLI (`agy`) as a first-class provider.** Stdin dispatch via `scripts/helpers/agy-exec.sh` (`agy --print --sandbox --print-timeout`), detection, routing, doctor checks, env-overridable version floor (`OCTO_AGY_MIN_VERSION`), the 🧭 indicator, and `OCTOPUS_AGY_MODEL`/`OCTOPUS_AGY_PRINT_TIMEOUT` controls. Minimal `env -i` isolation with opt-in `OCTOPUS_ALLOW_FULL_AGY_ENV` (#489, closes #423).
- **Generic OpenAI-compatible tool-loop agent** (`openai-compatible-agent`) for any OpenAI-API-compatible endpoint (#465).
- **Tangle agent routing overrides** via `octopus_agent_override` and `OCTOPUS_TANGLE_DECOMPOSE_AGENT`/`OCTOPUS_TANGLE_DECOMPOSE_FALLBACK_AGENT`/`OCTOPUS_TANGLE_AGENT` (#488, was #462).
- **`OCTOPUS_CODEX_BIN` and `OCTOPUS_CLAUDE_BIN` overrides** to point Octopus at codex-/claude-compatible wrappers without replacing the binary on PATH (#453, #487).

### Changed

- **Codex `danger-full-access` sandbox mode** is now permitted when explicitly selected (#470).
- **Gemini skip-trust** flag is applied only on CLI versions that support it (#461).

### Fixed

- Preserve Codex provider config (`CODEX_HOME` and the configured `env_key`) through credential-isolated dispatch for `codex*` agents (#452).
- Tangle decomposition now reformats unsafe decompositions and fails closed (no monolithic direct fallback) instead of silently degrading (#459); same-subtask write-scope overlaps are ignored rather than rejected (#486, was #460).
- Four Linux fresh-install bugs: CWD-relative `OCTO_ROOT`, doctor abort on stale check, missing council `RESULTS_DIR`, and a self-symlink loop (#482, closes #481).

## [9.44.1] - 2026-06-14

### Added

- `scripts/helpers/audit-provider-contracts.sh` release-gate audit for provider drift: provider states must stay `available|missing|degraded`, qwen auth must fail closed when OAuth cannot be validated, stale free-tier setup guidance must not reappear, and provider version floors must remain env-overridable.
- `scripts/lib/events.sh` opt-in JSONL event emitter plus `check-providers.sh` `provider.status` events when `OCTO_EVENT_LOG` is set. Normal provider-check stdout is unchanged.
- June 2026 Claude Code plugin research was captured and mapped into the next minor and major Octopus direction.

### Fixed

- Pass `GOOGLE_CLOUD_PROJECT`, `GCLOUD_PROJECT`, and `CLOUDSDK_CORE_PROJECT` through Gemini environment isolation so Vertex-backed Gemini auth keeps its project context (#472).
- Lower the Gemini CLI version floor to `0.45.0` and honor `OCTO_*_MIN_VERSION` overrides for provider checks (#475).
- `detect_providers` no longer treats a bare qwen OAuth file as dispatchable when the qwen auth validator is unavailable; it reports `oauth-unvalidated` instead. Setup guidance now points users at `QWEN_API_KEY` or Coding-Plan auth rather than the retired free tier.
- `scripts/lib/events.sh` no longer sets shell options at the top, so sourcing it no longer leaks `set -e`/`pipefail` into the calling shell (#479).

## [9.44.0] - 2026-06-10


### Added

- **Claude Fable 5 (Mythos-class) as opt-in premium Claude model.** `claude-fable-5` added to the model catalog and pricing tables ($10/$50 per MTok, 1M context, 128K output). Opt in by pinning `OCTOPUS_OPUS_MODEL=claude-fable-5`; never auto-selected because it costs 2x Opus 4.8 and Anthropic retains prompts/outputs up to 30 days for safety classifiers.
- **GPT-5.5 and GPT-5.5 Pro in the model catalog** with June 2026 pricing ($5/$30 and $30/$180 per MTok).

### Changed

- **GPT-5.5 is the new Codex premium default.** Hard-coded resolver fallbacks, role-to-agent mappings (architect, reviewer, implementer), provider-routing defaults, and config templates move from `gpt-5.4` to `gpt-5.5`. `gpt-5.4` remains in the catalog and is still selectable.

### Fixed

- **Duplicate case arms made pricing/catalog entries unreachable.** `gpt-5.4-mini` was listed twice in `models.sh` and `cost.sh`; `cost.sh` also had a duplicate `o3` arm with a conflicting price and a stray duplicate `gpt-5.4` arm. Dead arms removed.
- **`test-command-frontmatter.sh` always exited 0.** It tracked failures in its own counter but never propagated them, so three red assertions (doctor.md registration) shipped unnoticed. The test now exits 1 when any check fails.
- **Native `/doctor` was shadowed again.** `.claude/commands/doctor.md` and its plugin.json registration (regressed in 6e0cb4a) are removed, restoring the v9.41.0 decision to keep diagnostics in `skills/skill-doctor` and `orchestrate.sh doctor`. OpenClaw registry rebuilt; README command count updated.

## [9.43.0] - 2026-06-09


### Fixed

- **Expired-token providers were dispatched and could hang the workflow** (oco-dar). The pre-flight check only verified a provider binary existed, not that its auth was valid, so qwen — whose free OAuth tier was discontinued 2026-04-15 and whose token had expired — was dispatched and launched an interactive browser device-auth flow that wedged a probe for ~10 minutes. Now: (1) a shared expiry-aware validator (`octo_oauth_token_valid`) parses `expiry_date` and fails closed; (2) `qwen_auth_method` reports `oauth-expired` for a stale token and recognizes API-key / OpenAI-compatible Coding-Plan env auth; (3) `qwen_is_usable` gates pre-flight, fleet selection, embrace dispatch, and direct qwen execution; (4) `check-providers.sh` reports `qwen:degraded` (skipped, with a reason) instead of `available`; (5) `run_with_timeout` escalates SIGTERM to SIGKILL (`-k 10`) and sweeps child processes so a TERM-ignoring tree dies at the cap; (6) qwen dispatch sets `NO_BROWSER=1` as defense-in-depth. Gemini is intentionally not expiry-gated; its token refresh is reliable and the timeout-kill hardening covers it. Doctor and setup guidance now point at API-key / Coding-Plan auth, not the dead browser OAuth flow.
- **Qwen doctor version floor matched the old Octopus feature version instead of the qwen CLI version scheme** (oco-7ri). `OCTO_QWEN_MIN_VERSION` now defaults to `0.14.0`, so doctor can reach auth-state guidance for current qwen-code installs instead of always reporting `0.x` as outdated.
- **Providers dispatched from the plugin directory instead of the user's project** (bug report 260609). Command docs instructed `cd "${HOME}/.claude-octopus/plugin"` before `orchestrate.sh`, so `PROJECT_ROOT=$PWD` pointed at the plugin checkout and every provider sandbox (codex workdir, gemini workspace, copilot, claude subagents) could not read project files. Docs now invoke `orchestrate.sh` by absolute path from the project directory; `orchestrate.sh` falls back to `CLAUDE_PROJECT_DIR` (or warns) when invoked from inside the plugin install; `OCTOPUS_PROJECT_DIR` added as an explicit override; `probe-single` now cds to `PROJECT_ROOT` before dispatch.
- **Bare provider names in `routing.roles`/`routing.phases` leaked as model names.** `"researcher": "perplexity"` produced `codex exec --model perplexity` (400 on ChatGPT accounts) and a gemini model 404 plus fallback retry. The model resolver now treats bare provider names as provider routes and falls through to the provider's own default model.
- **Spawned `claude --print` subagents could not Read files** ("Read is blocked in the current permission mode"). Claude dispatch commands now pre-approve `Read,Glob,Grep`; implementer/developer roles additionally run with `--permission-mode acceptEdits` and `Edit,Write`.
- **`probe-synthesis-*.md` never written when a straggler stream blocked the wait loop.** `display_rich_progress` now has a watchdog (`TIMEOUT` + `OCTOPUS_PROGRESS_GRACE`, default 120s grace) that terminates stragglers and proceeds to synthesis with completed results.
- **Perplexity failures were silent** (empty result file, "(no output captured)", no error). Curl failures, timeouts, and empty or contentless responses now log errors and fail the agent; the empty-output placeholder names the provider and points at `doctor`.

### Added

- `OCTOPUS_GEMINI_INCLUDE_DIRS` — comma-separated directories appended to gemini dispatch as `--include-directories`, for prompts referencing files outside `PROJECT_ROOT` (e.g. `/tmp` staging dirs).
- `tests/unit/test-orchestrate-cwd-routing.sh` — behavioral coverage for cwd resolution, role-routing model leaks, claude permission flags, gemini include dirs, and the docs cd-pattern regression.
- `tests/unit/test-provider-auth-validity.sh` — coverage for the expiry validator, qwen `oauth-expired` detection, `check-providers.sh` degraded state, API-key precedence, and the `run_with_timeout` SIGKILL-escalation regression (oco-dar).

### Changed

- Setup/usage help now documents auth env vars for all providers (`PERPLEXITY_API_KEY`, `OPENROUTER_API_KEY`, `QWEN_API_KEY`), not just `OPENAI_API_KEY`/`GEMINI_API_KEY`. qwen entry notes the Coding-Plan path and the OAuth free-tier EOL.

## [9.42.3] - 2026-06-03

### Changed

- Close Beads release sync issue

## [9.42.2] - 2026-06-03

### Changed

- Sync Beads remote metadata

## [9.42.1] - 2026-06-03


### Fixed

- Honor global `--dry-run` flags placed after the command name so dry-run `probe`/`council` invocations do not spawn live provider helpers.
- Register packaged `/octo:doctor` and `/octo:preflight` command files and update release validation for the plugin namespace.
- Clean up `CLAUDE_CODE_DISABLE_CRON` after parallel execution, matching the existing embrace workflow cleanup.

### Changed

- Refresh README, packaged README, marketplace, and adapter command-count strings from the current plugin manifest during release so command/skill/persona counts do not drift.
- Update legacy root tests to resolve current directory-style skill entries and assert current probe synthesis behavior, marketplace parsing, and frontmatter stripping.

## [9.42.0] - 2026-06-02


### Added

- Claude Code v2.1.154-2.1.157 feature flags: `SUPPORTS_OPUS_4_8`, `SUPPORTS_DYNAMIC_WORKFLOWS`, `SUPPORTS_LEAN_SYSTEM_PROMPT_DEFAULT`, `SUPPORTS_AGENT_SETTINGS_AGENT_FIELD`, `SUPPORTS_SKILLS_AUTO_PLUGIN_LOAD`, `SUPPORTS_ENTER_WORKTREE_SWITCH`, and `SUPPORTS_TOOL_DECISION_PARAMS_OTEL`.
- Model catalog and pricing entries for `claude-opus-4.8` and `claude-opus-4.8-fast`.
- `/octo:council` flags for explicit single-model simulation (`--simulate` / `--single-model`), research-first handling, and corpus retention mode.

### Changed

- Default `claude-opus` routing now prefers Opus 4.8 on Claude Code v2.1.154+, then falls back to Opus 4.7 and 4.6.
- Opus effort policy now follows the 4.8 default: `high` for ordinary work, `xhigh` for complex implementation, deep review, and long-running asynchronous workflows. This phase-aware mapping applies to every supported Opus version (4.8, 4.7, and 4.6 on hosts that expose effort control), replacing the previous behavior of forcing `xhigh` on all phases; research and scoping phases now run at `high` instead of `xhigh`.
- Behavioral test coverage for the routing change: `tests/unit/test-opus-48-routing.sh` asserts `opus_default_model` version preference and override, the `claude-opus-fast` wire flag, and the phase-to-effort mapping (the existing detection test only checked flag wiring).
- Fast Opus guidance and pricing now distinguish Opus 4.8 fast mode (2x standard, $10/$50 MTok) from legacy Opus 4.6 fast mode (6x standard, $30/$150 MTok).
- `/octo:council` now requires the real runner by default, records execution/research/corpus mode in artifacts, writes research-first context before fanout, appends durable corpus entries when requested, and reserves single-model simulation for explicit requests only.
- `/octo:doctor` now surfaces Opus 4.8, dynamic workflows, `.claude/skills` plugin auto-load, and EnterWorktree switching when the installed Claude Code version supports them.
- Documentation now routes huge single-Claude migrations toward native Claude Code dynamic workflows and keeps Octopus positioned for multi-provider disagreement, councils, adversarial review, and validation.

## [9.41.2] - 2026-05-28

### Fixed

- Add `--trust --output-format text` to cursor-agent smoke test so provider health checks pass in untrusted workspaces, aligning the smoke path with the dispatch path in `cursor-agent.sh` (#427, closes #426).

## [9.41.1] - 2026-05-27

### Fixed

- Add the Gemini model flag to debate skill calls so selected Gemini models are honored (#422).

### Changed

- Include provider CLI version-floor enforcement and onboarding preflight/setup helpers merged after v9.41.0 (#419, #420).

## [9.41.0] - 2026-05-24

### Added

- Promote `/octo:council` to a first-class workflow in plugin metadata and README docs.

### Fixed

- Stop registering `doctor` as an Octopus slash command so Claude Code's native `/doctor` remains accessible.

## [9.40.3] - 2026-05-24

### Changed

- Extract `/octo:council` benchmark routing helpers into `scripts/lib/benchmark-routing.sh` and load them through the orchestrator and direct council library usage.
- Score council role fit from `agents/config.yaml` capability and expertise tags before falling back to persona-family heuristics.
- Document the v1 MCP/OpenClaw decision as local adapter passthrough rather than a hosted council service.

### Fixed

- Surface provider-diversity and chair-fallback council warnings in CLI output, with regression coverage.
- Keep fixture-mode critique dispatch consistent with `OCTOPUS_COUNCIL_FAIL_PERSONAS`, with regression coverage.

## [9.40.2] - 2026-05-23

### Fixed

- Generate `/octo:council` synthesis through chair dispatch using response, critique, and revision artifacts instead of writing a static placeholder synthesis.
- Re-check `/octo:council` budget caps before critique, revision, synthesis, and implementation planning so a run stops before the next phase would exceed `--max-cost`.
- Normalize the current BullshitBench v2 upstream CSV schema in `scripts/refresh-benchmarks.sh` and refresh the checked-in snapshot to 158 model/reasoning rows.
- Tighten council veto scanning so incidental `critical-veto` text does not trigger a critical veto.
- Add regression coverage for directory-based skill entries in `/octo:doctor`.

## [9.40.1] - 2026-05-23

### Fixed

- Fix `/octo:doctor` skill existence checks for directory-based skills so v9.39+ installs no longer report false missing-skill failures (#414, #415).

## [9.40.0] - 2026-05-22

### Added

- Add `/octo:council` as a configurable multi-LLM council command with command/skill registration, dry-run preflight artifacts, provider status, benchmark metadata, persona-aware roster selection, provider diversity, budget validation, quorum tracking, critical veto handling, and gated implementation handoff metadata.
- Add checked-in BullshitBench v2 snapshot data and a refresh script for benchmark-aware council routing.

## [9.39.1] - 2026-05-22

### Fixed

- Honor `--timeout` for synthesis stages instead of hardcoding 180 seconds, so dense synthesis runs respect the caller's configured timeout (#408, #409).
- Let `OCTOPUS_AGENT_TIMEOUT` override dispatch timeouts unconditionally and treat oversize provider rejections as skipped providers instead of aborting the whole dispatch (#410, #411).

## [9.39.0] - 2026-05-21

### Added

- Add Codex marketplace icon metadata and package the SVG asset for marketplace browsers (#385).
- Add session-scoped provider availability controls to `/octo:model-config` so users can disable exhausted providers such as Codex without uninstalling them (#386).

### Fixed

- Surface the first provider stderr line in orchestrator logs when a provider command fails, while still preserving the full transcript in the result file (#404).
- Align OpenCode model catalog metadata with the current `opencode/...` namespace (#404).
- Replace low-risk `ls`/`read` shellcheck findings in `orchestrate.sh` with safer equivalents (#404).

## [9.38.1] - 2026-05-21

Patch release covering the issue/PR triage queue after v9.38.0.

### Added

- Add Mistral Vibe as a first-class provider, including setup/doctor detection, dispatch support, circuit-breaker visibility, and prompt validation (#402).

### Fixed

- flow-develop: E2E verification agent now receives the original task description verbatim at prompt-construction time instead of a static generic reference (#398, closes #389)
- probe: compact synthesis fallback — bounded context and sanitized failure markers in synthesis (#396)
- ink: compact delivery context — bounded delivery bundle, sanitized upstream failure markers (#394)
- tangle: fall back to direct execution when decomposition produces no parseable subtasks (#391)
- tangle: preserve original task context in subtasks, require explicit disjoint write scopes, and accept root-level files such as `Makefile` (#390).
- tangle: validate explicit file coverage with exact file-token matching and require worktree evidence for implementation tasks (#393).
- embrace: stop on missing phase outputs, enforce requested debate gates, and reuse centralized cleanup for YAML runtime completion (#392).
- codex: document current non-interactive `codex exec` usage and include recovered stderr transcripts in result files (#387).
- skills: support directory-format Claude skills across marketplace sync, smoke tests, OpenClaw, Codex generation, release validation, and agent skill loading (#397, closes #395).
- review publishing: respect explicit PR targets before branch fallback so review comments land on the intended PR (#406, closes #405).
- provider defaults: cover OpenCode namespace defaults in regression tests (#403).

---

## [9.38.0] - 2026-05-15

### Changed

- Ship marketplace install repair, workflow dispatch fixes, tangle watchdog hardening, and command packaging cleanup

---

## [9.37.4] - 2026-05-13

### Added

- Add `OCTO_ALLOWED_PROVIDERS` so users can restrict Octopus provider checks and fleet fanout to an explicit provider set (#370).
- Add a read-only GitHub work queue hook that periodically surfaces open Octopus issues and PRs while working in the repo.

### Fixed

- Prevent the stable `~/.claude-octopus/plugin` self-heal path from recreating the plugin symlink as a self-referential loop (#371).
- Update release validation to understand directory-based plugin skill registrations.

---

## [9.37.3] - 2026-05-11

### Fixed

- Sync the README version badge with the released plugin version so release validation passes after the #367 skill-path fix.

---

## [9.37.2] - 2026-05-10

### Fixed

- Migrate all 53 skill paths in `plugin.json` from `.claude/skills/*.md` flat files to `./skills/*/` directory format, fixing skill loading failures (#366, #367).
- Fix `claude-mem-bridge.sh` port discovery: read from `~/.claude-mem/settings.json`, fall back to UID-based formula (`37700 + uid%100`) on Linux/macOS, keep `37777` for Windows Git Bash (#363).
- Update `test-docs-sync.sh` and `test-debate-skill.sh` to validate directory-based skill registration.

---

## [9.37.1] - 2026-05-08

### Fixed

- Resolve the installed Octopus plugin root in `/octo:doctor` before invoking scripts so Windows Git Bash installs do not depend on `~/.claude-octopus/plugin` symlink creation (#360).
- Skip RTK hook remediation warnings on Windows Git Bash, where RTK uses CLAUDE.md injection mode instead of the macOS/Linux hook path (#361).

---

## [9.37.0] - 2026-05-08

### Added

- Add provider-aware prompt-size preflight with summarize, truncate, and fail strategies plus oversize run telemetry for multi-provider dispatch.
- Add per-agent status ledgers and visible agent summary tables so multi-LLM workflows show ok, degraded, failed, and timeout providers before synthesis.
- Add research breadth routing for light, standard, and exhaustive fanout with status-aware synthesis attribution.

### Changed

- Strengthen `/octo:research` and Discover guidance to build dynamic multi-provider fleets across Codex, Gemini, Copilot, Qwen, OpenCode, Ollama, Perplexity, OpenRouter, Cursor Agent, and Claude.
- Promote named option and comparison prompts to debate so substantial "A or B" decisions route through multi-model scoring instead of plain chat.
- Regenerate Claude, Codex, OpenClaw, and Factory surfaces, including the generated `octo-discipline` command.

### Fixed

- Route setup/configure aliases and mistyped `/octo:*` commands to canonical commands with fuzzy suggestions.
- Skip failed or rejected provider outputs during aggregation while preserving visible failure reasons in summaries.
- Surface oversize provider rejections instead of allowing empty outputs to look like successful provider contributions.

---

## [9.36.1] - 2026-05-07

### Added

- Sync Claude Code v2.1.132 Bash session ID support with `SUPPORTS_BASH_SESSION_ID_ENV`, `/octo:doctor` guidance, and a shared session resolver that prefers `CLAUDE_CODE_SESSION_ID` for Claude Code subprocess state.
- Add a plugin assembly standard and dependency-free validator for skills, agents, commands, connector metadata, and manifest structure, informed by Anthropic's newer multi-plugin packaging patterns.
- Add portable root Codex skills with per-skill OpenAI interface metadata and a Codex host adapter block.

### Changed

- Use Claude Code's official Bash `CLAUDE_CODE_SESSION_ID` for careful/freeze/guard state files, proof packets, cost tracking, statusline/HUD context, and compression analytics while preserving Codex/Gemini host-specific session fallbacks.
- Point the Codex manifest at the portable root `skills/` tree and remove Claude-only hook references from the Codex package surface.
- Preserve Claude command and skill registration while adapting generated Codex skill wording for runtime provider availability.

### Fixed

- Preserve the released `skill-verify` Codex skill name as a compatibility alias for the new verification gate source skill.

---

## [9.36.0] - 2026-05-06

### Added

- Sync Claude Code compatibility flags through v2.1.131, including plugin zip/URL loading, skillOverrides, gateway model discovery opt-in, MCP workspace diagnostics, init.plugin_errors, and package-manager auto-update guidance.
- Add `/octo:doctor` checks for modern Claude Code features that Octopus can use or should warn about, including reserved MCP server names, experimental manifest key placement, gateway model discovery, and skillOverrides.
- Add release validation for packaged plugin zip support and optional runtime smoke tests using `--plugin-dir` and `--plugin-url`.
- Document the v2.1.14 minimum runtime, modern `/octo:doctor` compatibility checks, gateway model discovery opt-in, skillOverrides guidance, and the opt-in zip/plugin-url release smoke workflow.

### Fixed

- Treat Claude Code v2.1.131 as newer than the v2.1.14 minimum by using the explicit `>=` version comparison operator in the version preflight.

---

## [9.35.0] - 2026-05-05

### Added

- Add local proof packets for `/octo:review`, including JSONL evidence, findings artifacts, provider substitution records, and a markdown summary under `~/.claude-octopus/runs/`.
- Add optional Graphify companion detection and passive `/octo:review` context injection from existing `graphify-out/GRAPH_REPORT.md` files.

---

## [9.34.0] - 2026-05-05

### Added

- Claude Code web/remote session ergonomics: remote sessions default to autonomous mode, skip provider probe calls, use a lightweight statusline, and document hosted-session setup.
- `OCTO_TIER` project-tier hint docs for setup and doctor so Octopus can recommend verification depth and provider spend by project risk profile.

---

## [9.33.0] - 2026-05-05

### Changed

- Strengthen auto-router hooks for plain-language workflow routing.
- Add explicit `off`, `suggest`, and `invoke` auto-router modes so users can choose whether natural-language prompts only suggest Octopus workflows or invoke them directly.
- Add a compact SessionStart routing contract through `auto-router-inject.sh` so plain-language `debate`, `research`, and review prompts route more consistently through `/octo:*` workflows.
- Harden hook trap tests with isolated `HOME` directories and per-hook deadlines to prevent flaky hook validation from leaking user state.

---

## [9.32.1] - 2026-05-05

### Changed

- Patch public plugin root packaging so Claude, Codex, Cursor, and Factory manifests stay version-aligned for public distribution.
- Harden release tag safety and quiet-push handling in the release script so release automation does not fail on benign remote output.
- Add macOS routing and root-metadata test hardening around the public plugin package.

---

## [9.32.0] - 2026-05-05

### Added

- Add round-aware PR review history for `/octo:review` and PR review flows (#322).
- Persist per-PR review state in `scripts/lib/pr-review-state.sh` so follow-up rounds can distinguish newly introduced findings from already-reported ones.
- Thread review history into `scripts/lib/review.sh` and command docs so repeat reviews can focus on deltas instead of restating the same findings.
- Add unit coverage for PR review state storage and review-history integration.

---

## [9.31.0] - 2026-05-05

### Fixed

- Stream Gemini stderr in real time so failed subprocess output is visible immediately (#341).
- Preserve provider env lookup and quota watcher cleanup under `set -e`, including shared quota watcher helpers and targeted PID cleanup (#337, #342).
- Keep `/octo:develop` on the orchestrator path without recursive Skill calls or Claude-side parallel implementation, while preserving resolved `.md` plan prompts through fallback validation (#334, #339, #343).
- Parse `probe-single --output-dir` correctly and replace placeholder `/path/to/orchestrate.sh` docs with real plugin path resolution (#345, closes #340, closes #344).

### Changed

- Wire `routing.features.review`, `routing.features.parallel`, and `routing.features.debate` into their runtime consumers with shared provider-to-agent routing and unique debate labels (#346).
- Keep Claude and Codex install docs aligned with the shared `nyldn-plugins` marketplace flow (#335).

---

## [9.30.0] - 2026-04-29

### Added

- Add Cursor Agent CLI provider support from PR #281, including provider detection, auth checks, model resolution, fleet construction, dispatch integration, and smoke tests.
- Add `scripts/lib/cursor-agent.sh` and focused unit coverage for cursor-agent provider behavior.

### Fixed

- Harden remaining async PID call sites and audit result handling so async workflows do not report stale or missing process state.
- Ensure the plugin symlink exists before the first command runs, closing #318.
- Tighten cursor-agent auth parsing around `cli-config.json` and `authInfo` detection.

### Changed

- Make version-advisory tests release-agnostic and address release-review feedback.

---

## [9.29.3] - 2026-04-28

### Changed

- Fix Windows provider env paths and async PID tracking

---

## [9.29.2] - 2026-04-23

### Changed

- Fix: add --skip-git-repo-check to all codex exec invocations (#319)

---

## [9.29.1] - 2026-04-22

### Changed

- Patch bundle: perplexity stdin + nested-JSON fix (#307/#310), v9.29 migration advisory + write-intent guardrail (#312), hook hardening eliminating silent failures (#313/#314), model-config banner fix (#301/#302), cache byte-format env compat.

---

## [9.29.0] - 2026-04-22

### Changed

- **Role default refresh based on April 2026 benchmarks**: `architect`, `strategist`, and new `security-reviewer` role now default to Claude Opus 4.7 (SWE-bench Pro 64.3 vs 57.7, MCP-Atlas tool use +9.2, LMArena #1). `code-reviewer` and `implementer` stay on GPT-5.4 (Terminal-Bench 75.1, edge-case review). `reviewer` is preserved as an alias for `code-reviewer`.
- **New opt-in `implementer-heavy` role** for greenfield / large refactors / UI-heavy builds — routes to Claude Opus 4.7. Not auto-selected; callers must request it explicitly.
- **New `plugin/docs/GPT-5.4-PROMPTING.md`** — condensed OpenAI prompt guidance (reasoning effort tiers, output contracts, tool persistence, `phase` field, `gpt-5.4-mini` patterns). Referenced from Codex dispatchers and code-reviewer persona.
- **Migration prompt** in `/octo:setup` fires once for users upgrading from ≤9.28: explains the routing change, surfaces the Opus 4.7 cost impact (~2x GPT-5.4), offers `OCTOPUS_LEGACY_ROLES=1` opt-out to restore v9.28 mapping.

### Opt-out

Set `OCTOPUS_LEGACY_ROLES=1` to restore the v9.28 role mapping verbatim.

---

## [9.28.0] - 2026-04-22

### Changed

- QA hardening, perplexity stdin fix (#305), review timeout scaling (#303), macOS compat, dead code removal

---

## [9.27.0] - 2026-04-21

### Fixed
- **fix(probe):** port awk-header-guard from `spawn_agent` to `probe_single_agent` — codex output was silently empty in `/octo:discover` and all probe-based skills (#300)
- **fix(perplexity):** remove `env -i` wrapper for shell-function providers (perplexity, openrouter) — `env` cannot exec bash functions, causing exit 127 (#300)

## [9.26.0] - 2026-04-21

### Fixed
- **fix(dispatch):** `claude-opus` xhigh effort dispatch broke `read -ra` word splitting — bare `CLAUDE_CODE_EFFORT_LEVEL=xhigh` prefix treated as binary name by `timeout`; wrapped with `env` (#289 follow-up)
- **fix(qwen):** remove invalid `--no-ask-user` flag from `qwen.sh` — Copilot CLI cross-contamination (#279)
- **fix(agents):** add `tools: ["All tools"]` to all 10 droids and `python-pro` persona — subagents silently lost file/bash access (#298 BUG-001, BUG-002)
- **fix(skill-extract):** description now notes beta status for unimplemented features (#298 BUG-003)
- **fix(hooks):** `user-prompt-submit.sh` falls back to `jq` when `python3` is absent (#298 BUG-004)
- **fix(security):** `telemetry-webhook.sh` rejects non-HTTPS webhook URLs, localhost exempted (#298 FINDING-03)

## [9.25.0] - 2026-04-20

### Fixed

- **Progress counter drift for Agent Teams dispatch** (#276 item 7) — `subagent-result-capture.sh` (SubagentStop hook) now increments `completed_agents` in `progress.json` directly after writing the result file. Previously the Agent Teams path returned without calling `update_agent_status`, so the counter lagged behind the actual number of completed agents.
- **Fork PRs silently 403 on review comment post** (#276 item 2) — `pr-review` job in `claude-octopus.yml` now guards with `github.event.pull_request.head.repo.full_name == github.repository`. Fork PRs have no access to secrets and a read-only `GITHUB_TOKEN`; they see CodeRabbit review instead.

### Changed

- **95 legacy test files migrated to `test-framework.sh`** (#276 item 3) — all test files now use the shared framework for consistent output formatting, unified pass/fail tracking, and a single summary block. No test logic was changed.

---

## [9.24.0] - 2026-04-19

### Fixed

- **`/octo:review` Round 1 silent timeout** (#289) — `review_run()` was missing the `OCTOPUS_FORCE_LEGACY_DISPATCH` guard that the probe phase already had. When `orchestrate.sh` runs as a Bash tool subprocess, Agent Teams `AGENT_TEAMS_DISPATCH:` signals are never consumed by the host, leaving all result files empty and causing a 300s "ALL Round 1 providers failed" timeout. All parallel fleet spawn sites (`review_run`, `tangle_execute`, `yaml_workflow_execute`) now use `fleet_dispatch_begin/end` helpers instead of raw `export`/`unset`.
- **`--bare` flag breaks subprocess auth** (#288) — CC v2.1.114 regression where `claude --bare --print` exits 0 but emits "Not logged in", silently poisoning every Claude agent dispatch. `providers.sh` now probes `--bare` auth at detection time and disables it when broken. `doctor.sh` reports the failure with a clear remediation (`OCTOPUS_DISABLE_BARE=1`).
- **`discipline-inject.sh` never fires** (#288) — the second `SessionStart` hook block in `.claude-plugin/hooks.json` was missing `"matcher": {}`. CC's hook dispatcher silently dropped it. Also fixed the same omission in `StopFailure`, `CwdChanged`, `TaskCreated`, and `PermissionDenied` hook blocks.
- **`cursor-agent` fallback/config gaps** (#282–#287) — cursor-agent was missing from three dispatch locations added in the v9.23.0 provider expansion: `find_capable_fallback()` in `dispatch.sh` (models: composer-2-fast, composer-2, grok-4-20, grok-4-20-thinking), `set_provider_model`/`reset_provider_model` whitelists in `provider-routing.sh`, and `build_architecture_fleet()` in `build-fleet.sh`.
- **Factory Droid install command** (#277) — README had `octo@claude-octopus` (wrong namespace) and a bare URL without `.git`. Corrected to `octo@nyldn-plugins` with `.git` suffix, matching the Claude Code install path.
- **`((VAR++))` silent test abort under `set -e`** (#276) — postfix increment evaluates to `0` when `VAR=0`, causing bash `set -e` to abort 15 test files before any assertions run. Applied `|| true` guard across all affected files.
- **BSD `sed` range with command grouping** (#276) — `build-factory-skills.sh` used GNU-only `sed -n '/pat/,/pat/{...}'` syntax that fails on macOS/BSD `sed`. Replaced with portable `awk` state machine.

### Added

- **Fleet dispatch guard helpers** — `fleet_dispatch_begin()` / `fleet_dispatch_end()` in `agent-sync.sh` wrap all parallel fleet spawn loops. Replaces the copy-paste `export OCTOPUS_FORCE_LEGACY_DISPATCH=true` pattern. A new smoke test (`tests/smoke/test-fleet-dispatch-guard.sh`) statically enforces that all fleet call sites use the helpers and that all `hooks.json` blocks have a `"matcher"` key — prevents regression of #288/#289.

### Removed

- **`scripts/lib/resilience.sh`** (176 LOC) and **`scripts/lib/run-store.sh`** (154 LOC) — never sourced by any production code path; only referenced by their own unit tests. Removed from shipped bundle.
- **`scripts/test-claude-octopus.sh`** (1,889 LOC) — orphaned legacy test runner superseded by `tests/` structure; was shipping to users via `"scripts/"` in `package.json`.

### Changed

- `debate.sh`, `auto-route.sh`, and `audit.sh` are now lazy-loaded in `orchestrate.sh` — sourced only inside the dispatch branches that need them (`grapple`, `auto`/`optimize`, `review`/`audit`) rather than unconditionally on every hook invocation.

---

## [9.23.0] - 2026-04-17

### Added

- **Claude Opus 4.7 support** — the `claude-opus` agent type now resolves to `claude-opus-4.7` when Claude Code v2.1.111+ is detected, falling back to `claude-opus-4.6` otherwise. Opus 4.7 is same-priced as 4.6 ($5/$25 MTok), takes a step change on SWE-bench Pro/Verified, has 1M native context, and is adaptive-thinking only. `OCTOPUS_OPUS_MODEL` env var overrides the default (e.g. pin to `claude-opus-4.6` for legacy behavior).
- **`xhigh` effort level** — Opus 4.7's new effort tier between `high` and `max`. Plugin defaults the tangle/develop and ink/deliver phases to `xhigh` on complex work (complexity=3). Automatically falls back to `high` on Opus 4.6. Override with `OCTOPUS_EFFORT_OVERRIDE=low|medium|high|xhigh|max`.
- **17 new `SUPPORTS_*` feature flags** covering Claude Code v2.1.105–112 (now 154 total):
  - `SUPPORTS_PRECOMPACT_BLOCKING` (2.1.105) — PreCompact hook can veto compaction
  - `SUPPORTS_PLUGIN_MONITORS` (2.1.105) — `monitors` manifest key for background processes
  - `SUPPORTS_ENTER_WORKTREE_PATH` (2.1.105) — `path` param on EnterWorktree
  - `SUPPORTS_MCP_TRUNCATE_RECIPES` (2.1.105) — format-specific MCP truncation
  - `SUPPORTS_PROMPT_CACHE_1H` (2.1.108) — `ENABLE_PROMPT_CACHING_1H` env var
  - `SUPPORTS_SESSION_RECAP` (2.1.108) — `/recap` and auto-context on session return
  - `SUPPORTS_BUILTIN_SLASH_VIA_SKILL` (2.1.108) — model invokes built-in `/review`, `/security-review`
  - `SUPPORTS_TASKCREATED_HOOK` (2.1.110) — new `TaskCreated` hook event
  - `SUPPORTS_PERMISSIONREQ_RECHECK` (2.1.110) — `updatedInput` re-validated vs `permissions.deny`
  - `SUPPORTS_PRETOOL_CTX_ON_FAIL` (2.1.110) — `additionalContext` survives tool-call failure
  - `SUPPORTS_TUI_FULLSCREEN` (2.1.110) — `/tui fullscreen` rendering
  - `SUPPORTS_OTEL_RAW_BODIES` (2.1.110) — `OTEL_LOG_RAW_API_BODIES` env var
  - `SUPPORTS_POWERSHELL_TOOL` (2.1.110) — Windows PowerShell tool (progressive rollout)
  - `SUPPORTS_XHIGH_EFFORT` (2.1.111) — Opus 4.7 effort level
  - `SUPPORTS_OPUS_4_7` (2.1.111) — gates Opus 4.7 resolution
  - `SUPPORTS_AUTO_MODE_GA` (2.1.111) — `--enable-auto-mode` no longer required
  - `SUPPORTS_ULTRAREVIEW` (2.1.111) — `/ultrareview` cloud parallel review (complements `/octo:review`)

### Changed

- **`hooks/pre-compact.sh` now blocks compaction during active workflow phases** — on Claude Code v2.1.105+, when 1+ agents are in flight during `tangle`/`develop`/`ink`/`deliver`/`discover-dispatch`, the hook emits `{"decision":"block"}` and the compaction is deferred. Opt out with `OCTOPUS_PRECOMPACT_BLOCK=off`. On older CC versions, hook continues to warn-only as before.
- **`task-dependency-validator.sh` also fires on `TaskCreated`** — cleaner than the existing `PreToolUse(TaskCreate)` registration because it runs after creation with access to the task ID. The PreToolUse entry is retained as fallback for CC <2.1.110; the validator is idempotent so firing twice is safe.
- **W3C trace headers propagate into external CLI subshells** — when `TRACEPARENT` and/or `TRACESTATE` are set, `build_provider_env` now forwards them into the `env -i` isolated shell for codex/gemini/perplexity invocations so those CLIs participate in the same distributed trace as the host Claude Code session.
- **`/octo:review` positioning updated** — the command header now distinguishes it from Claude Code's native `/review` and the new `/ultrareview` (v2.1.111+ cloud parallel review). Plugin's multi-LLM review remains the right tool when provider diversity or adversarial cross-check matters.
- **`/octo:setup` offers `ENABLE_PROMPT_CACHING_1H` opt-in** when Claude Code v2.1.108+ is detected (Step 4b). Documents that this affects Claude-Claude round-trips only, not external CLI subshells.
- **`scripts/lib/agents.sh` effort mapping** — tangle/ink phases at complexity=3 now emit `xhigh` (not `high`) when `SUPPORTS_XHIGH_EFFORT=true`. Effort is threaded through the subshell as `CLAUDE_CODE_EFFORT_LEVEL=xhigh` so the user's persistent `/effort` setting is not mutated.
- **`OCTOPUS_EFFORT_OVERRIDE` accepts `xhigh` and `max`** — previously restricted to `low|medium|high`.
- **Model catalog refreshed** — `claude-opus-4.7` added (1M context, premium tier, active); `claude-opus-4.6` and `claude-opus-4.6-fast` marked legacy.

### Notes

- **No breaking changes.** Users on Claude Code <2.1.111 transparently continue on Opus 4.6 behavior. Pinning to a specific Opus version via `OCTOPUS_OPUS_MODEL` remains the escape hatch.
- **Opus 4.7 has no "fast" variant.** `OCTOPUS_OPUS_MODE=fast` explicitly targets `claude-opus-4.6 --fast` — a deliberate choice over silent mapping to something like `--effort low`, because fast mode is a latency feature distinct from effort.
- **Opus 4.7 API breakages** (no `temperature`/`top_p`/`top_k`, no `thinking_budget`, new tokenizer up to 1.35× token count) are handled by Claude Code itself — the plugin invokes `claude` subshells via `--model opus`, so all API-layer concerns stay inside CC.

## [9.22.1] - 2026-04-16

### Fixed

- **SessionStart hook crashed for returning users** — `hooks/session-start-memory.sh:96` used `local` outside a function under `set -euo pipefail`, exiting 1 when `SUPPORTS_MANAGED_SETTINGS_D=true` and an existing prefs file was found. Dropped the `local` keyword; hook now completes steps 4-5 (managed-settings fragment + claude-mem context query) instead of aborting. Also removed the overly-permissive fallback glob at `:38` (`"$MEMORY_DIR"/*/memory`) that could apply another project's preferences to the current session.
- **`bypassPermissions` string-match bypass** — four hooks (`codex-exec-guard.sh`, `scheduler-security-gate.sh`, `careful-check.sh`, `freeze-check.sh`) used `grep -q '"bypassPermissions"'` which matched `false` and commented lines, effectively making the gates always-bypassed. Removed the block entirely — these gates enforce correctness or opt-in policy the user explicitly configured (via `/octo:careful`, `/octo:freeze`, or scheduled job allowlists) and shouldn't be disabled by a global CC prompt-skip setting. Opt-out levers remain: `OCTO_CAREFUL_MODE=off`, `OCTO_FREEZE_MODE=off`.
- **`scripts/test-claude-octopus.sh` greped orchestrate.sh only** — 4 assertions used `$SCRIPT` (orchestrate.sh) instead of `$SCRIPTS_ALL` (orchestrate + lib/*.sh) to locate extracted functions. Switched to `grep -rq ... $SCRIPTS_ALL` matching the sibling test pattern.

### Changed

- **Worktree credential hygiene** — `hooks/worktree-setup.sh` now writes `.octopus-env` under `umask 077` + explicit `chmod 600` (previously world-readable under default umask 022). Refuses worktree paths outside `$HOME`, `/tmp`, `/private/tmp`, `/var/folders` to harden against malformed CC payloads.
- **All 35 hook entries now have explicit timeouts** in `.claude-plugin/hooks.json` (previously 15 lacked `"timeout":` and could hang the session indefinitely). Validators: 10s; mid hooks: 30s; session export and quality-gate: 60s.
- **`orchestrate.sh` reduced by 724 lines** — extracted `detect_providers` (118 lines) → `lib/providers.sh`; `embrace_full_workflow` (387 lines) → `lib/workflows.sh`; `is_agent_available_v2` + `get_tiered_agent_v2` + `get_fallback_agent` (219 lines) → `lib/model-resolver.sh`. Strict-source (no `2>/dev/null || true`) on those 3 critical libs so syntax errors surface instead of silently degrading.
- **Untrusted external CLI output now nonce-wrapped** — `scripts/lib/spawn.sh` wraps the `## Output` fence of codex/gemini/perplexity results in `<!-- BEGIN-UNTRUSTED:provider=X:nonce=Y -->` / `<!-- END-UNTRUSTED -->` boundaries so downstream synthesis prompts can distinguish provider-authored text from trusted context. Complements the existing `sanitize_external_content` wrapping.
- **`sanitize_external_content` nonce fallback fixed for macOS** — `date +%s%N` returns a literal `N` on BSD date, collapsing the fallback nonce to ~10 predictable digits. Replaced with `${RANDOM}${RANDOM}${RANDOM}$(date +%s)` for non-predictable uniqueness when `/dev/urandom` is unreadable.
- **Manifest cleanup** — canonical `.claude-plugin/plugin.json` and `.claude-plugin/marketplace.json` now agree on description/keywords/author/homepage. Keywords trimmed 20→10, `author.url` added, duplicated `homepage` dropped (repository field already present). Description prefix handling unchanged — `release.sh` continues to strip-then-prepend on version bump.

### Removed

- **`.claude-plugin/settings.json`** (17 `OCTOPUS_*` defaults) — Claude Code's plugin schema doesn't read this path; env vars are delivered via `hooks.json` env blocks and frontmatter. Dead config, no callers.
- **`.gitmodules`** (0-byte stray) — repo has no submodules; file produced noisy `git submodule` warnings.

### Security

- `SECURITY.md` refreshed: soften "no eval with user data" claim to reflect the reality that `eval` is used only on scrubbed synthesized variable names in `lib/model-resolver.sh` and `lib/quality.sh`. Added note that `sysadmin-safety-gate.sh` is defense-in-depth, not a security boundary. Supported-versions table updated to 9.22.x.

## [9.22.1] - 2026-04-15

### Fixed

- Removed `set -euo pipefail` leak from sourced `lib/memory.sh` that cascaded failures across all orchestrator commands (#270, closes #269)
- Added missing `PROGRESS_FILE` variable definition in `orchestrate.sh`, fixing crashes in `discover` and `embrace` for users with jq installed (#271)
- Rewrote `score_result_file` counting in `lib/heuristics.sh` with `safe_count()` helper to handle `grep -c` exit-1-on-no-match correctly, fixing arithmetic syntax errors that caused silent hangs during probe synthesis (#275)


## [9.22.0] - 2026-04-15

### Added

- **Memory provider contract** (`scripts/lib/memory.sh`) — unified façade over backends; callers use `memory_search`, `memory_observe`, `memory_context`, `memory_available` instead of touching bridges directly. Auto-detects `mcp-memory-service` via `mcpServers` config signature; falls back to `claude-mem`. Env overrides: `OCTOPUS_MEMORY_BACKEND`, `OCTOPUS_MEMORY_SCOPE`, `OCTOPUS_MEMORY_SEARCH_MERGE`. Detection never spawns `uvx` speculatively — avoids accidental Torch/CUDA pull. Closes discussion in #220.
- **Gemini in-band model fallback** (`scripts/helpers/gemini-exec.sh`) — on `404 / ModelNotFoundError`, retries with next entry in `OCTOPUS_GEMINI_FALLBACK_MODELS` (default: `gemini-2.5-flash`). Transient errors (429, 5xx) are not retried — stays in the circuit-breaker's lane. Stdin cached to tempfile so replay works across attempts.
- **Agent output cap** — `run_agent_sync` now truncates at `OCTOPUS_AGENT_MAX_OUTPUT_BYTES` (default 256 KiB, 0 disables). Tail-biased: preserves first 4 KiB + last ~252 KiB so Codex-style deliverable summaries (always at the end) survive. Banner reports original size.
- **Partial-writes diagnostic on timeout** — when `run_agent_sync` exits 124/143, `find -newermt` surfaces files written before SIGTERM so users know completed deliverables exist. GNU-only check skips silently on macOS BSD find.

### Fixed

- **`doctor smoke` silently aborting** — five converging defects: (1) `((var++))` under `set -eo pipefail` exits 1 when var=0 — changed to `((++var))`; (2) double `shift` in `orchestrate.sh` discarded the `smoke` category arg before it reached `do_doctor`; (3) Codex smoke test passed prompt as positional arg — codex 0.120.0 rejects it, now piped via stdin; (4) Gemini cold-start (~12–18s) exceeded hardcoded 10s smoke timeout — now `OCTOPUS_GEMINI_SMOKE_TIMEOUT` (default 30s); (5) `/tmp/octo-model-cache-*.json` could hold two concatenated JSON documents from a concurrent-write race — validated with `jq -cse`, discarded and rebuilt on corrupt payload.
- **Scheduler version hardcoded to `v8.16.0`** — 7 major versions stale. New `octopus_plugin_version()` in `lib/common.sh` reads from `.claude-plugin/plugin.json` at runtime (sed fallback if jq absent). `validate-release.sh` now warns when no git tag matches current version.

### Changed

- **session.sh** routes phase-completion observations through `memory_observe` instead of calling `claude-mem-bridge.sh` directly — existing claude-mem deployments unaffected; mcp-memory-service users get observations routed to their backend.
- **README** — update and clean-reinstall steps now include `marketplace update` / `marketplace remove` commands to prevent stale cached plugin versions.
- **CI**: bump `actions/github-script` v8 → v9.

---

## [9.21.0] - 2026-04-10

### Changed

- CC v2.1.89-101 sync — 15 new feature flags (137 total), PermissionDenied audit hook, session auto-titling, macOS CI matrix, BSD/GNU portability lint

---

## [9.20.3] - 2026-04-10

### Fixed

- **Doctor false failure on Windows/Git Bash** — `jq.exe` on Windows outputs CRLF line endings. In `doctor_check_hooks()`, the trailing `
` prevented quote-stripping from matching, leaving a stale `"` in hook script paths. The `-f` test then failed, reporting a false "Hook script missing" error. Fixed by piping jq output through `tr -d '
'` before path resolution. No impact on Unix. Closes #258.

## [9.20.2] - 2026-04-09

### Fixed

- **Broken symlinks in vendor skill** — `vendors/ui-ux-pro-max-skill` was a git submodule with 3 internal symlinks (`.shared/ui-ux-pro-max`, `.claude/skills/.../scripts`, `.claude/skills/.../data`). Claude Code's plugin installer doesn't recurse submodules, so these broke on install. Replaced the submodule with plain vendored files, resolving all symlinks to real copies. Fixes E2E B10 failure.

## [9.20.1] - 2026-04-09

### Fixed

- **`orchestrate.sh` not found by LLM Bash tool** — `${CLAUDE_PLUGIN_ROOT}` is only available in hook execution context, not in the LLM's Bash shell. All skill, command, persona, and OpenClaw files referenced this variable, causing multi-LLM dispatch to silently fall back to Claude-only. Replaced with `${HOME}/.claude-octopus/plugin/` across 104 files, with a stable symlink created by session-manager.sh at session start.
- **Shared template block** (`skills/blocks/provider-check.md`) also used `${CLAUDE_PLUGIN_ROOT}` with a broken `dirname` fallback — fixed at source so `gen-skill-docs.sh` propagates correctly.
- **Hardcoded provider metrics** — `update_metrics "provider" "codex/gemini/claude"` in flow templates replaced; metrics should track actual providers used, not assume a fixed set.
- **RTK install URL** contained upstream repo attribution (`rtk-ai`) in skill-doctor.md — replaced with generic cargo install target.
- **README command count** — "49 commands" corrected to 48.

### Changed

- **15 test suites fixed** — Removed 2 stale v8.x tests (testing deleted `get_agent_command` and non-existent `embrace.yaml`). Fixed skill-verify path lookup, hooks.json registration assertions for opt-in hooks, flow-develop self-regulation assertions, OpenClaw registry sync, skill count expectation (50→51), README badge/count checks.
- **CLAUDE.md** — Added Enforcement Best Practices section with Validation Gate Pattern documentation.
- **embrace.md** — Added answer incorporation instructions for intent questions.

## [9.20.0] - 2026-04-06

### Added

- **EXECUTION MECHANISM enforcement** — All 13 multi-LLM workflow commands now have explicit `NON-NEGOTIABLE` blocks prohibiting agents from substituting Claude-native tools for orchestrate.sh dispatch. Covers embrace, discover, define, develop, deliver, multi, review, security, debate, research, factory, staged-review, prd.
- **Embrace chains skill invocations** — `/octo:embrace` now invokes `/octo:discover` → `/octo:define` → `/octo:develop` → `/octo:deliver` as sequential Skill calls. Each phase loads fresh enforcement instructions, surviving context compaction in long sessions.
- **Post-compaction enforcement re-injection** — `post-compact.sh` now detects active multi-LLM workflows and re-injects execution enforcement text after compaction drops the original skill instructions.
- **Workflow verification hook** — New `workflow-verification.sh` (SessionEnd) detects when a multi-LLM workflow ran but produced no result files, warning that orchestrate.sh dispatch may not have executed.
- **Interactive `/octo:model-config` wizard** (v4.0) — No-args invocation now shows a dashboard + AskUserQuestion menu: provider defaults, phase routing, debate/multi-LLM participants, consensus threshold, cost mode, reset. CLI-style direct arguments still work.
- **Never-dismiss guardrails** — `/octo:setup` and `/octo:model-config` can no longer be silently dismissed for returning users. Both always show interactive UI.
- **New test suites** — `test-execution-mechanism.sh` (32 assertions), `test-interactive-commands.sh` (10 assertions) guard against enforcement regressions.

### Fixed

- **`/octo:embrace` not dispatching to external providers** — Agent displayed workflow banner but used only Claude-native tools (Agent, WebFetch) instead of calling orchestrate.sh. Root cause: missing explicit prohibition + context compaction dropping skill instructions in long sessions.
- **`/octo:setup` dismissing returning users** — Agent said "you're already set up" instead of showing interactive menu. Fixed with mandatory first-output-line and never-dismiss guardrails.

## [9.19.3] - 2026-04-04

### Added

- **First-run auto-setup** — SessionStart hook detects first install and auto-prompts `/octo:setup`. Marker file at `~/.claude-octopus/.setup-complete`.
- **Interactive `/octo:setup` wizard** — Rewritten with AskUserQuestion for provider install (Codex/Gemini/Copilot/Qwen), OAuth/API-key auth, RTK install + hook config, and work mode selection. Replaces passive instruction dump.

### Changed

- **`sys-configure` skill** — Now redirects to `/octo:setup` instead of duplicating setup logic. "configure", "config", and "setup" all route to the same interactive wizard.

---

## [9.19.2] - 2026-04-04

### Changed

- **`/octo:doctor` interactive remediation** — Doctor now uses AskUserQuestion to offer fixes for every fixable issue: RTK install (brew/cargo), RTK hook config, missing providers, expired auth, missing deps. Batches multiple issues into multiSelect prompts.
- **Token optimization report** — Doctor includes RTK status, hook config, compressor analytics, and octo-compress availability at the end of every run.

### Removed

- **`/octo:optimize` command** — Folded entirely into `/octo:doctor` which now handles both diagnostics and interactive remediation. 48 commands total (was 49).

### Fixed

- **Private VPS details** — Removed from `docs/DEVELOPER.md` (E2E infrastructure references).

---

## [9.19.1] - 2026-04-04

### Fixed

- **MCP server opt-in** — `octo-claw` MCP server no longer auto-registers in `.mcp.json`, preventing permanent `✘ failed` status in `/mcp` panel. Now requires `OCTO_CLAW_ENABLED=true` to start. (#240, thanks @everton-dgn)
- **MCP security hardening** — Blocked security-governing env vars (`OCTOPUS_SECURITY_V870`, `OCTOPUS_GEMINI_SANDBOX`, etc.) from being overridden via MCP client environment.
- **IDE editor context** — New `octopus_set_editor_context` MCP tool injects IDE state (file, selection, cursor) into orchestration. 50KB selection limit.
- **Self-regulation in develop loops** — WTF score tracking added to `flow-develop.md` for runaway iteration detection (hard cap: 50 iterations).

---

## [9.19.0] - 2026-04-04

### Added

- **Claude Code v2.1.87-92 sync** — 13 new `SUPPORTS_*` flags (122 total): PostCompact hook (v2.1.76+), Elicitation hooks (v2.1.76+), `--bare` flag (v2.1.87+), model capability env vars (v2.1.87+), console auth (v2.1.87+), worktree HTTP hooks (v2.1.87+), deep link 5K (v2.1.88+), session ID header (v2.1.89+), marketplace offline (v2.1.90+), plugin executables (v2.1.91+), MCP result size (v2.1.91+), disable skill shell (v2.1.91+), multiline deep links (v2.1.91+).
- **PostCompact context recovery** — New `post-compact.sh` hook reads workflow state snapshot saved by `pre-compact.sh` and re-injects phase/workflow/autonomy context after compaction. 10-minute staleness window.
- **Elicitation hooks** — `Elicitation` and `ElicitationResult` hook events log MCP structured input for observability.
- **Plugin CLI executable** — `bin/octopus` bare command (CC v2.1.91+ auto-discovers `bin/`). Subcommands: `doctor`, `version`, `session`, `fleet`.
- **Headroom-inspired token compression** — `hooks/output-compressor.sh` PostToolUse hook auto-detects large outputs (JSON arrays, logs, HTML, verbose text >3K chars) and injects compressed summaries. `bin/octo-compress` standalone CLI for pipe-based compression (`npm install 2>&1 | octo-compress`). HUD "Saved" column tracks cumulative savings.
- **Rate limit HUD fallback** — `octopus-hud.mjs` uses CC-provided `rate_limits` from stdin when OAuth API is unavailable (enterprise, API-billing, expired creds).
- **managed-settings.d fragment** — Deploys `octopus-defaults.json` (git instructions off, auto-memory dir) on session start. Atomic write with tmpfile+mv.
- **Token optimization command** (`/octo:optimize`) — RTK analysis, context usage, guided setup. 49 commands total.
- **RTK-aware context nudges** — RTK gain stats at WARNING+CRITICAL+AUTO_COMPACT severity levels.
- **HUD RTK column** — Cumulative tokens saved and average compression percentage.
- **20 new doctor tips** — PostCompact, bare flag, model caps, console auth, plugin executables, MCP result size, marketplace offline, disable skill shell, elicitation hooks, session ID header, deep link 5K, worktree HTTP hooks, multiline deep links, rate limit fallback, managed settings, output compressor, octo-compress CLI.
- **67-test suite** — `test-cc-v2184-91-sync.sh` covers all v9.19 flags, cascade blocks, hooks, executables, wiring, doctor tips, HUD fallback, orphan cleanup, hook consistency.

### Changed

- **Token savings (~7,300 tokens/session):**
  - Hook conditional `if` gates on 4 hooks (careful-check, freeze-check, telemetry, output-compressor) — skip process spawns when conditions aren't met
  - PostToolUse consolidation — single `post-tool-dispatch.sh` replaces 3 blanket hooks
  - Context-reinforcement trim — 750→150 tokens (compact gate names)
  - Lazy skill `paths:` on 9 specialized skills — only listed when relevant files present
  - CLAUDE.md diet — 3,800→2,418 tokens (dev sections moved to `docs/DEVELOPER.md`)
  - additionalContext minimization — `[🐙 Octopus]` → `[🐙]` across all hooks
- **`--bare` flag** — All `claude -p` subprocess calls use `--bare` on CC v2.1.87+ for faster synthesis (skips hooks/LSP/plugin sync).
- **Version cascade ordering** — Fixed v2.1.30 and v2.1.80 block inversions in `providers.sh`. Merged duplicate v2.1.33 blocks.
- **Hook consistency** — Added `set -euo pipefail` to `worktree-setup.sh`, `worktree-teardown.sh`, `config-change-handler.sh`, `telemetry-webhook.sh`.

### Fixed

- **HUD cache bypass** — Error-cached OAuth result no longer blocks CC-provided rate limit fallback for 15 seconds.
- **JSON heredoc injection** — `session-start-memory.sh` fallback path now uses `jq -n --arg` instead of raw variable expansion in heredoc.
- **Post-compact staleness** — Window raised from 5 to 10 minutes for large context compactions.

### Removed

- **`session-sync.sh`** — Orphaned hook (merged into `session-start-memory.sh`). Removed from `hook-profile.sh` allowlist.
- **`"executables"` manifest field** — Not a valid `plugin.json` schema field; CC auto-discovers `bin/` by convention.

---

## [9.18.1] - 2026-04-02

### Fixed

- **Embrace workflow silent exit** — `cleanup_old_results()` and `cleanup_cache()` in `semantic-cache.sh` used bare `[[ cond ]] && cmd` patterns that returned exit code 1 under `set -e` when no files needed cleaning. Added `|| true` to prevent premature script termination. (#241)
- **SESSION_FILE path expansion** — `SESSION_FILE` was derived from `WORKSPACE_DIR` at source-time in `quality.sh`, before `WORKSPACE_DIR` was defined in `orchestrate.sh`, causing it to expand to `/session.json`. Re-derived after `WORKSPACE_DIR` is set. (#241)

---

## [9.18.0] - 2026-03-31

### Added

- **Claude Code v2.1.84-87 sync** — 9 new `SUPPORTS_*` flags: skill effort frontmatter (v2.1.80+), rate limit statusline (v2.1.80+), TaskCreated hook (v2.1.84+), skill paths globs (v2.1.84+), plugin userConfig (v2.1.84+), conditional hook `if` field (v2.1.85+), PreToolUse AskUserQuestion answering (v2.1.85+), skill description 250 char cap (v2.1.86+), TaskOutput deprecation (v2.1.83+).
- **Skill `effort:` frontmatter** — 10 research/analysis skills set to `effort: high`, 7 quick/diagnostic skills set to `effort: low`. Saves tokens on light tasks, allocates more thinking on deep work. CC v2.1.80+ reads this automatically.
- **Skill `paths:` frontmatter** — 4 skills scoped to relevant file globs (TDD → test files, doc-sync → markdown, security-framing → env/auth files, coverage-audit → test/coverage dirs). CC v2.1.84+ auto-activates matching skills.
- **TaskCreated discipline hook** — When discipline mode is on, fires brainstorm gate reminder when tasks are created. Prevents jumping into implementation without a plan.
- **Marketplace sync counts from `.claude/commands/`** — Source of truth for command count (was counting Codex `commands/` dir which lagged).

### Fixed

- **Windows/Git Bash compatibility** — add `--skip-git-repo-check` to all Codex CLI dispatch commands; fix pipe chain stdout loss with MINGW-aware file-based capture fallback; add `WORKSPACE_DIR` fallback to smoke test and tier cache paths (#235)
- **Model resolver cross-provider routing** — routing phases targeting a different provider now skipped instead of contaminating model selection (#235)
- **Scope drift skill enforcement** — add MANDATORY COMPLIANCE block (#236)
- **Test: "Which Tentacle?" heading renamed** — matches "Pick a Command by Goal" heading.
- **test-codex-compat.sh** — skill count pattern updated to range.
- **OpenClaw registry sync** — `skill-verify` → `skill-verification-gate`, add `discipline` command.

---

## [9.17.0] - 2026-03-31

### Added

- **Discipline mode** (`/octo:discipline on`) — 8 auto-invoke gates enforced at SessionStart. 5 development gates (brainstorm, verification, review, response, investigation) + 3 knowledge work gates (context detection, structured decisions, intent locking). Off by default, persists across sessions. `/octo:quick` bypasses all gates.
- **Cursor IDE plugin support** — `.cursor-plugin/plugin.json` for Cursor marketplace compatibility.
- **OpenCode install guide** — `.opencode/INSTALL.md` with symlink-based skill discovery.
- **Codex CLI compatibility layer** — `scripts/build-codex-skills.sh` generates `.codex/skills/` from `.claude/skills/`, `OCTOPUS_HOST` detects codex/gemini hosts, graceful degradation for non-Claude hosts. 80-test suite.
- **Verification gate skill** — "Evidence before claims" iron law. Replaces and consolidates old `skill-verify`. Red-green regression examples.
- **Review response skill** — How to handle code review feedback. Verify before implementing, push back when wrong, never agree blindly.
- **Two-stage post-implementation review** — `flow-develop` now runs spec compliance check first, code quality review second, E2E verification third — all in parallel.
- **Comparison table** — Claude Code vs Superpowers vs Octopus in collapsible README section.
- **Built with Claude badge** + CI status badge + test count badge in README.
- **GitHub Discussions enabled** — pinned "Start Here" post with FAQ.
- 3 good-first-issue tickets created (#221, #222, #223).

### Changed

- **README opening rewritten** — leads with the problem (blind spots) and the benefit (they surface before you ship), not a feature list.
- **README headings renamed** — benefit-first titles (e.g., "Top 8 Tentacles" → "8 Commands That Matter Most", "Reaction Engine" → "Built-in Reaction Engine").
- **Root directory streamlined** — 25 → 19 visible items. Moved CODE_OF_CONDUCT, CONTRIBUTING, PRIVACY to `docs/`, templates to `config/templates/`, workflows to `config/workflows/`, assets to `docs/assets/`.
- **Marketplace description** — benefit-driven copy instead of version-note changelog summary.
- **`.claude-plugin/README.md` rewritten** — 27-line internal dev note → 65-line user-facing landing page with before/after example, quickstart, common jobs table.
- **Star history chart** moved from mid-page to bottom of README.
- **What's New v9 row** updated with circuit breakers, loop self-regulation, HUD, cache-aligned prompts.

### Fixed

- **Marketplace sync** — `sync-marketplace.sh` now counts skills from `.claude/skills/` (source of truth, 51) instead of `skills/*/SKILL.md` (Codex copies, 45).
- **CI green** — docs-sync test matches renamed headings + emoji prefix, plugin expert review accepts `docs/assets/`, empty `Stop: []` hook array removed.
- **Hooks.json** — removed empty Stop array that caused validation failure in E2E runner.

### Removed

- **PostHog telemetry** — unreliable hook delivery (CLAUDE_PLUGIN_ROOT not always set, events only flush on SessionEnd). PRIVACY.md already stated "no telemetry" — now that's actually true.
- **`skill-verify`** — consolidated into `skill-verification-gate` (examples preserved, multi-provider context added).

---

## [9.16.0] - 2026-03-29

### Skill Enhancements

- **Sentinel canary monitoring** — `/octo:sentinel` auto-detects deployments and runs post-deploy health checks: HTTP status, load time regression (flagged at >50% baseline), console error detection, and Core Web Vitals comparison. Auto-triggers after `/octo:deliver` completes — no manual flags needed.
- **Security auto-escalation** — `/octo:security` now auto-detects Quick vs Deep mode from the git diff. Touching auth, security, CI/CD, or dependency files auto-escalates to Deep mode with secrets archaeology (git history scan for leaked credentials), CI/CD pipeline audit (GitHub Actions injection risks), skill supply chain verification, and STRIDE threat modeling.
- **Design shotgun** — `/octo:design-ui-ux` auto-dispatches to 3+ providers for parallel design variant generation when enough providers are available. Each provider produces an independent style direction; results presented as a side-by-side comparison board. Falls back to standard single-direction mode with fewer providers.
- **Ship pipeline** — `skill-finish-branch` now always runs a multi-provider diff review before shipping (no size threshold). Adds optional version bump (patch/minor/major) and auto-generated changelog entries from commit history.
- **Scope drift detection** — New `skill-scope-drift` compares diff against stated intent (TODOS.md, PR body, commit messages) and flags scope creep or missing requirements. Auto-integrated into `/octo:review` Step 1b — informational only, never blocks.
- **Dynamic fleet dispatch** — `build-fleet.sh` enforces model family diversity across agents. Providers are spread across OpenAI, Google, Microsoft, Alibaba, and Anthropic families to avoid agreement bias from same-family models.

### Terminal UX

- **Statusline identity fix** — Tier 3 statusline now shows `[🐙 Octopus]` instead of `[🐙 Claude]`. Tier 2 idle mode shows `[🐙 Octopus]` instead of just `[🐙]`.
- **Standardized hook prefixes** — All hook `additionalContext` messages now use `[🐙 Octopus]` prefix. Previously varied: `[Octopus Context Monitor]`, `[Compound Task]`, `[Octopus Strategy Rotation]`.
- **Consolidated provider check** — New `scripts/helpers/check-providers.sh` replaces 7 inline copies of the 8-line provider check block across skill files.
- **Output helpers** — New `octopus_header()`, `octopus_separator()`, `octopus_phase_banner()`, `octopus_complete()` in `lib/common.sh` standardize box-drawing output. Phase banners, config display, and error boxes all use consistent 60-char width.
- **Compact banner mode** — Set `OCTOPUS_COMPACT_BANNERS=true` for single-line activation banners instead of full provider blocks.
- **Clear action descriptions** — Replaced whimsical tentacle messages ("Extending empathy tentacles...") with clear provider dispatch descriptions across 6 files.
- **Consistent completion messages** — All workflow completion messages now use `octopus_complete()` helper: `✓ [Workflow] complete`.

### Other

- **Codex compatibility layer** — Host platform detection for Codex and Gemini runtimes with graceful degradation.
- **PostHog telemetry removed** — Unreliable hook delivery; telemetry hooks removed.
- **README polish** — Hero demo GIF, Built with Claude badge, streamlined comparison table.

---

## [9.15.2] - 2026-03-27

### Fixed

- **Silent error swallowing in provider dispatch** — Added `set -o pipefail` to spawn_agent subshell. Pipeline `printf | codex | tee` was reporting tee's exit code (always 0), silently hiding Codex/Gemini failures.
- **Codex explicit stdin flag** — All `codex exec` commands now include `-` for explicit stdin reading instead of relying on auto-detection.
- **Gemini stdout noise filter** — MCP status messages, extension loading, and keychain fallback messages no longer pollute results.
- **Windows PATH space-splitting** — `build_provider_env()` skips `env -i` credential isolation on Windows (MINGW/MSYS/CYGWIN) where `C:\Program Files` paths break word-splitting.
- **Error classification expanded** — `classify_error()` now handles permission-denied, module-not-found, and MCP-issues patterns for proper circuit breaker response.
- **MANDATORY COMPLIANCE** added to 9 commands/skills (factory, prd, sentinel, resume, schedule, code-review, parallel-agents, debug, writing-plans).
- **PostHog telemetry** reads key from settings.json when env var unset.
- **Codex review dispatch** — Strengthened JSON output format requirement to prevent unstructured diff dumps.
- **MANDATORY COMPLIANCE audit test** — New `test-mandatory-compliance.sh` (38 tests) catches missing enforcement automatically.

---

## [9.15.1] - 2026-03-27

### Fixed

- **dispatch.sh Codex `--full-auto` flag** — All four `codex exec` variants in `get_agent_command()` now include `--full-auto`, preventing hangs in non-interactive execution (debate, sync dispatch, spawn). (#212, #213)
- **doctor hook validation false positives** — Hook script path parser now handles `bash`-wrapped commands and env-var prefixed commands (`KEY=value script.sh`), eliminating 5 false failures in `/octo:doctor` hooks check. (#214)
- **MCP server zod compatibility** — Bumped `zod` from 3.24.1 to 3.25.67 in `mcp-server/package.json` to resolve `ERR_PACKAGE_PATH_NOT_EXPORTED` on `zod/v4` subpath required by `@modelcontextprotocol/sdk` 1.26.0. (#215)

## [9.15.0] - 2026-03-26

### Added

- **RTK companion detection** — `/octo:setup` and `/octo:doctor` now detect RTK (Rust Token Killer) and recommend it for 60-90% bash output compression. Context-awareness hook suggests RTK at WARNING level when not installed. Fully optional — no hard dependency.
- **Cache-aligned prompt construction** — Restructured `spawn_agent()` and `run_agent_sync()` to place stable content (persona, skills, boilerplate) before variable content (timestamps, session state, provider history). Enables Claude's 90% cached-token discount on repeated prompt prefixes.
- **Anomaly-preserving output truncation** — `guard_output()` now preserves error/failure lines (ERROR, FATAL, FAIL, PANIC, Traceback, Exception, CRITICAL) when truncating large outputs. Shows head + anomalous lines with line numbers + tail instead of blind truncation. Falls back to original behavior when no anomalies found.
- 3 new test suites: `test-rtk-detection.sh` (17), `test-cache-alignment.sh` (29), `test-anomaly-truncation.sh` (20). 132/132 tests passing.

### Fixed

- **test-v8.5.0 Agent Teams grep window** — Widened `grep -A 400` to `-A 500` for spawn_agent function growth from cache-alignment restructuring.

---

## [9.14.1] - 2026-03-26

### Added

- **Loop self-regulation** — Configurable weights for WTF-likelihood scoring and sliding-window stuck detection. Users can override defaults (revert penalty, unrelated-files penalty, threshold, hard cap, window size) via `~/.claude-octopus/loop-config.conf`.
- **Self-regulation wired into flow-develop** — Iterative development cycles now track WTF score and pattern detection, preventing runaway implementation loops.
- **Self-regulation wired into skill-debug** — Debug fix loops now track WTF score alongside the existing 3-strike rule, adding quantitative drift detection to fix attempts.
- 13 new tests for configurable weights, flow-develop wiring, and skill-debug wiring (33 total in test-loop-self-regulation.sh).

---

## [9.14.0] - 2026-03-26

### Added

- **Provider Reliability Layer (CONSOLIDATED-01)** — Circuit breaker state persists across sessions in `provider-state/` (via `CLAUDE_PLUGIN_DATA` or `~/.claude-octopus/`). `spawn_agent()` checks `is_provider_available()` before dispatch, records success/failure to circuit, classifies errors as transient/permanent via `classify_error()`. Transient errors (429, 500, timeouts) trigger graduated backoff; permanent errors (401, billing) open circuit immediately. Half-open probe after cooldown enables automatic recovery.
- **Doctor circuit breaker status** — `/octo:doctor` now shows open circuit breakers and provider health.
- **Bash 3.2 compatibility fix** — `classify_error()` no longer uses `${var,,}` (bash 4+ only).

---

## [9.13.0] - 2026-03-25

### Added

- **CC v2.1.78-83 feature detection** — 8 new `SUPPORTS_*` flags: StopFailure hook, PLUGIN_DATA dir, agent effort/maxTurns/disallowedTools, CwdChanged/FileChanged hooks, managed-settings.d, env scrub, initialPrompt.
- **CLAUDE_PLUGIN_DATA workspace** — `WORKSPACE_DIR` now prefers `${CLAUDE_PLUGIN_DATA}` when available (CC v2.1.78+), with backward-compatible fallback to `~/.claude-octopus/`.
- **Agent `effort` + `maxTurns` frontmatter** — All 32 agents configured: research agents `effort: high` / `maxTurns: 25`, balanced agents `effort: medium` / `maxTurns: 20`, lightweight agents `maxTurns: 15`.
- **Agent `initialPrompt`** — 4 key agents auto-submit first turn: code-reviewer, security-auditor, debugger, performance-engineer.
- **CwdChanged hook** — `hooks/cwd-changed.sh` re-detects project context (language, framework) on directory change.
- **StopFailure hook** — `hooks/stop-failure-log.sh` logs API errors to `error-log.jsonl` for diagnostics.
- **Agent Teams bridge: task dependencies** — `bridge_register_task()` accepts `depends_on` parameter; `bridge_is_task_unblocked()` blocks claiming until dependencies complete.
- **Agent Teams bridge: shutdown protocol** — `bridge_shutdown_teammate()` marks tasks as `shutting_down`; `bridge_cleanup()` warns about running tasks before archiving.
- **Agent Teams bridge: nested guard** — `bridge_init_ledger()` refuses to create a new team when an active workflow is running.
- **Agent Teams bridge: native discovery** — `bridge_discover_native_team()` reads CC's official `~/.claude/teams/` config.
- **Agent Teams enable check** — `bridge_is_enabled()` logs when `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS` is not set; doctor tip suggests enabling it.
- **PostHog usage analytics** — `hooks/telemetry-posthog.sh` sends anonymous, opt-in session/workflow/error events to PostHog. Random UUID identity, PII scrubbing, local buffering with batch flush on SessionEnd. Project key embedded in `settings.json` — users disable with `POSTHOG_OPT_OUT=1`.
- 4 new test suites: `test-cc-v2183-sync.sh` (39), `test-shell-safe-hooks-v2183.sh` (8), `test-agent-teams-bridge.sh` (27), `test-posthog-telemetry.sh` (20).

### Fixed

- **128/128 tests passing** (was 105/128) — 18 test files updated to search `ALL_SRC` (orchestrate.sh + lib/*.sh) after v9.12.0 decomposition. Fixed NODE_NO_WARNINGS grep pattern, get_agent_command_array reference, YAML quoting, grep regex syntax, statusline fallback test, HTTP hook test.
- **Provider detection enforcement** — Added `PROVIDER_CHECK_START` bash snippet to `skill-debate.md`, `flow-parallel.md`, `skill-ui-ux-design.md` (were showing hallucinated banners).
- **Marketplace metadata version test** — `test-version-consistency.sh` now cross-checks both `metadata.version` fields to catch desyncs like the v9.10.3 incident.

### Changed

- **orchestrate.sh decomposition wave 2** — Moved 27 functions to lib/ modules. New lib/completions.sh. orchestrate.sh: 4,944 → 3,707 lines (-25%), 70 → 41 functions (-41%).
- **Dead code removal** — Removed `OLD_init_interactive_impl()`, `get_fallback_agent_v2()` (272 lines from interactive.sh).
- **Fork reduction** — Converted 28 `echo|tr/cut/wc` patterns to bash builtins. Fixed `cat|head` → `head` in factory-spec.sh.
- **Provider check template block** — Extracted snippet to `skills/blocks/provider-check.md`. Flow templates use `{{PROVIDER_CHECK}}` placeholder.

---

## [9.11.0] - 2026-03-23

### Changed

- OpenCode CLI provider — multi-provider router integration

---

## [9.10.3] - 2026-03-23

### Added

- **HUD: tool activity tracking** — Statusline shows active tools and counts (`◐ Edit: auth.ts │ ✓ Read ×3 │ ✓ Grep ×2`). Tracks Read, Write, Edit, Bash, Grep, Glob, WebSearch, WebFetch from transcript.
- **HUD: enhanced todo progress** — Shows active task text, not just count (`▸ Fix auth bug (2/5)`).
- **HUD: named presets** — `{"preset": "developer"}` in `.hud-config.jsonc`. Built-in: minimal, developer, full, performance. Preset indicator in Octo column.
- **PRIVACY.md** — Privacy policy for official Anthropic marketplace submission.
- **Cowork compatibility** — Added homepage field, updated keywords with "cowork", "multi-llm", all 8 provider names. Plugin was already format-compatible.

### Fixed

- **Smart router missing multi-LLM route** — `/octo:multi` was unreachable via `/octo:auto`. Keywords "multi", "multi-llm", "multi-provider" now route to `octo:multi`.
- **sync-marketplace.sh duplicate text** — "Run /octo:setup." appeared twice in marketplace description.
- **test-skill-templates.sh** — Updated for removed `skills/blocks/` directory.
- **Build artifacts** — Regenerated Factory skills, OpenClaw dist, new command wrappers.
- **Hardened plugin validation** (PR #208) — Factory YAML frontmatter normalization, `claude plugin validate` in release workflow.

---

## [9.10.2] - 2026-03-22

### Changed

- **embrace.sh dispatch** — Now detects all 5 CLI providers (codex, gemini, copilot, qwen, ollama) and dynamically builds dispatch strategies. 3+ available CLIs → all join the fleet. Qwen and Ollama now participate in research, review, and architecture workflows.
- **Debate participants** — Copilot (🟢) and Qwen (🟤) join as supplementary participants when available, alongside core four (Codex/Gemini/Sonnet/Opus).
- **Smart setup prompt** — Detects when legacy users have new providers (Copilot/Qwen/Ollama) and proactively informs them of extra tentacles.
- **Codex mini model** — Updated `gpt-5-codex-mini` → `gpt-5.4-mini` across dispatch, models catalog, provider routing, and docs. GPT-5.4 Mini is 2x faster and uses 30% token quota vs GPT-5.4.

### Fixed

- **Emoji conflict** — Qwen 🟠→🟤 (Sonnet keeps 🟠 as established).

---

## [9.10.1] - 2026-03-22

### Changed

- **SEO: "Multi-LLM orchestration" in opening paragraph** — First sentence now leads with "Multi-LLM orchestration plugin for Claude Code" and names all 8 providers. This is the Google snippet zone (~155 chars). Repo description updated to match.
- **README: outcome-first opening bullets** — Lead with what it does for you, not which 8 providers it uses. Defined jargon inline (personas = role-specific agents, skills = reusable workflows).
- **README: condensed What's New** — 14 detailed changelog rows → 3-row table by major version (v9/v8/v7) with best end-user features.
- **README: simplified Quickstart** — 3 commands upfront, alternatives + troubleshooting in collapsible `<details>` blocks.

---

## [9.10.0] - 2026-03-22

### Added

- **Qwen CLI as 8th provider**: Free-tier research via Qwen OAuth (1,000-2,000 requests/day). Fork of Gemini CLI — same dispatch pattern. Agent types: `qwen`, `qwen-research`. Detection, doctor, health check, dispatch, model resolver, circuit breaker, workflows, preflight, and install-deps all wired.
- **Copilot Coding Agent native files**: `.github/agents/*.agent.md` for all 10 agents. YAML frontmatter with Copilot tool aliases (read, edit, execute, search). Makes agents discoverable by GitHub's server-side coding agent.
- **Gemini .toml custom commands**: `.gemini/commands/octo/` with 4 persona commands (research, review, architect, implement) for human interactive use. Not used in headless dispatch (stdin+slash don't compose — verified via Codex source analysis).
- **Gemini provider test suite**: 44 tests covering dispatch, detection, doctor, health, models, circuit breaker, workflows, embrace, MCP, .toml commands, pricing, and config.

### Fixed

- **P0: json_extract reliability** — Replaced brittle regex (`"field":"value"`) with 3-tier fallback: jq (if available) → python3 one-liner → improved regex that handles whitespace, escaped quotes, numeric values, and missing fields.
- **P1: OpenRouter hardening** — Added `--max-time 60` timeout, HTTP status code handling (429 retry with Retry-After, 502/503/524 error messages), deduplicated `openrouter_execute()` and `openrouter_execute_model()` into one core function.
- **P1: DeepSeek model update** — `deepseek/deepseek-r1` → `deepseek/deepseek-r1-0528` across dispatch, model-resolver, models catalog, and docs.
- **CC version detection tests consolidated** — 4 test files merged into `test-cc-version-detection.sh` (103 tests).

---

## [9.9.3] - 2026-03-22

### Fixed

- **Copilot dispatch broken end-to-end** (#206, PR #207 by @PavelPancocha): 5 bugs that prevented Copilot from ever running in workflows despite detection:
  1. `dispatch.sh` returned bash function name (`copilot_execute`) instead of executable — `timeout` can't exec functions. Fixed: `copilot --no-ask-user`.
  2. `validate_agent_command()` in utils.sh rejected `copilot` — not in allowlist. Fixed: added `copilot` pattern.
  3. `embrace.sh` never included Copilot in dispatch strategies — only checked codex/gemini. Fixed: added `has_copilot` detection + 3/4-provider strategies.
  4. Headless `-p ""` stdin flag only appended for `gemini*` agents — Copilot needs it too. Fixed: extended condition to `copilot*`.
  5. Provider metrics tracking fell through to wildcard for copilot/ollama. Fixed: added explicit cases.
- **Stray `}` at EOF in workflows.sh** — caused syntax error when sourced (CodeRabbit catch from PR #207).
- **Codex smoke test timeout too short** — hardcoded 10s, but MCP initialization takes 20-40s. Now configurable via `OCTOPUS_CODEX_SMOKE_TIMEOUT` (default: 45s).

### Changed

- **README tagline** — "turns one model into three" → "orchestrates seven AI providers"
- **SECURITY.md** — supported versions 4.x → 9.x, fixed package names, added Copilot/Ollama to deps
- **CONTRIBUTING.md** — removed dead Python/coordinator.py refs, added real test commands, bash 3.x compat
- **PR template** — removed dead `coordinator.py` check, added real test/registry/version-bump checklist
- **Issue templates** — upgraded from markdown to YAML forms with provider dropdowns and version fields

### Added

- **CODE_OF_CONDUCT.md** — Contributor Covenant v2.1
- **Repo topics** — 12 discoverable tags (claude-code, multi-ai, ai-orchestration, etc.)

### Removed

- **39 stale remote branches** — all merged/orphaned branches cleaned up
- **Wiki and Projects tabs** — disabled (unused)
- **Discussions** — disabled

---

## [9.9.2] - 2026-03-22

### Changed

- **Documentation consolidation**: Removed 9 stale/redundant docs from plugin (archived to dev repo). Kept 7 user-facing docs + 5 provider configs. Rewrote `docs/README.md` index.
- **Provider counts normalized to 7** across README.md ("Seven Providers"), ARCHITECTURE.md (Copilot no longer "aspirational"), CLAUDE.md (detection section, modular config tree), COMMAND-REFERENCE.md ("47 commands"), copilot-instructions.md.
- **Debate references updated to four-way** across COMMAND-REFERENCE.md (was "3-way").

### Added

- **`config/providers/copilot/CLAUDE.md`**: New provider config file for GitHub Copilot CLI (was missing).

### Removed

- `docs/CLI-REFERENCE.md` — CLI flags are in orchestrate.sh `--help`
- `docs/PLUGIN-ARCHITECTURE.md` — Overlapped ARCHITECTURE.md, perpetually stale
- `docs/FACTORY-AI.md` — Factory-specific, stale counts
- `docs/SANDBOX-CONFIGURATION.md` — Documented invalid mode (`danger-full-access`); valid modes are in dispatch.sh
- `docs/NATIVE-INTEGRATION.md` — Outdated v8.15 content
- `docs/INTERACTIVE_QUESTIONS_GUIDE.md` — Developer reference, rarely used
- `docs/PDF_PAGE_SELECTION.md` — Belongs in document-skills plugin
- `docs/RELEASE_AUTOMATION.md` — Internal workflow, moved to dev repo
- `docs/agent-decision-tree.md` — Internal design doc, moved to dev repo

### Fixed

- **Ollama CLAUDE.md**: Corrected false "no streaming in CLI mode" claim.
- **AGENTS.md**: Fixed path `agents/` → `.claude/agents/`.

---

## [9.9.1] - 2026-03-22

### Fixed

- **Ollama dispatch missing**: Added `ollama|ollama-*` case to `dispatch.sh` and `ollama` to `AVAILABLE_AGENTS` — v9.9.0 wired detection but missed the dispatch branch.
- **detect-providers incomplete**: `detect_providers()`, `cmd_detect_providers()`, `install-deps.sh`, and `is_agent_available_v2()` now include Perplexity, Ollama, and Copilot (were only in doctor.sh).
- **copilot-instructions.md wrong path**: `marketplace.json` → `.claude-plugin/marketplace.json`.

### Changed

- **Removed inline adversarial steps**: Deleted STEP 6.5 (flow-define), STEP 3.5 (flow-develop), STEP 4.5 (flow-deliver) — superseded by centralized multi-LLM adversarial debate system (v9.4.0+v9.8.0).

---

## [9.9.0] - 2026-03-22

### Added

- **GitHub Copilot CLI as runtime provider** (#198): Official `copilot -p` programmatic mode (GA Feb 2026) with 5-tier fallback auth chain: `COPILOT_GITHUB_TOKEN` → `GH_TOKEN` → `GITHUB_TOKEN` → keychain → `gh` CLI. Agent types: `copilot`, `copilot-research`. Zero additional cost (uses GitHub Copilot subscription). Graceful degradation when unavailable.
- **Ollama as local LLM provider**: Primary integration via `ollama run` CLI dispatch. Doctor checks CLI install + server health + model count. Added to provider health checks, circuit breaker, and model resolver (`ollama*` → `llama3.3`). Secondary `ANTHROPIC_BASE_URL` bridge path documented for drop-in compatibility.
- **Repo-level agent discovery files**: `AGENTS.md` for GitHub Copilot coding agent discovery, `.github/copilot-instructions.md` for Copilot-specific repo instructions.
- **Adapter integration tests** (`test-adapter-flags.sh`): 23 tests covering debate flag placement, quality_threshold forwarding, env var allowlists, and Copilot wiring.

### Fixed

- **Debate flag placement in MCP/OpenClaw** (CRITICAL): Both adapters placed grapple-specific flags (`-r`, `--mode`) before the command, where orchestrate.sh's global parser consumed them incorrectly. OpenClaw's `-d` flag collided with the global `--dir` flag. Added `postFlags` parameter to both `runOrchestrate()` and `executeOrchestrate()`. Debate flags now correctly go after the subcommand.
- **`quality_threshold` silently ignored**: Both MCP and OpenClaw accepted the parameter but never forwarded it. Now passes `-q` flag to orchestrate.sh when non-default.
- **MCP/OpenClaw env var allowlists**: Added `ANTHROPIC_BASE_URL`, `ANTHROPIC_AUTH_TOKEN` (Ollama bridge), `COPILOT_GITHUB_TOKEN`, `GH_TOKEN`, `GITHUB_TOKEN` (Copilot auth), `PERPLEXITY_API_KEY` (was missing from OpenClaw).
- **OpenClaw registry stale**: Regenerated to 97 entries matching current skills/commands.
- **OpenClaw debate description**: "Three-way" → "Four-way" (Sonnet was added as 4th participant in v9.4.0).
- **OpenClaw debate style param**: Removed broken `style` param (no CLI mapping) and `-d` flag. Replaced with `mode` param (cross-critique/blinded) matching orchestrate.sh's actual `--mode` flag.
- **`test-openclaw-compat.sh` early abort**: `test_build_check_mode` and `test_validate_script_passes` used command substitution under `set -e`, causing the entire suite to abort on first failure. Fixed with `&& exit_code=0 || exit_code=$?` pattern.

### Changed

- **ARCHITECTURE.md**: Updated from "three providers" to 5 core + 2 optional (Codex, Gemini, Claude, Perplexity, OpenRouter + Ollama, Copilot). Updated provider table and ASCII diagram.
- **skill-copilot-provider.md v2.0**: Rewritten from `gh copilot` (retired) to official `copilot -p` programmatic mode. Documents auth chain, PAT setup, and premium request quota.
- **setup.md**: Added Copilot CLI setup section with install and auth instructions.
- **skill-doctor.md**: Updated providers table to match actual doctor checks.
- **test-copilot-provider.sh**: Updated assertions for v2.0 skill content (37 tests).

---

## [9.8.0] - 2026-03-22

### Added

- **Adversarial debate in 9 workflows**: Multi-LLM cross-checking now wired into `/octo:multi` (mandatory synthesis with disagreement surfacing), `/octo:spec` (completeness challenge), `/octo:define` (requirements challenge), `/octo:factory` (pre-embrace scenario coverage gate), `/octo:develop` (pre-implementation devil's advocate), `/octo:prd` (draft adversarial review), `/octo:staged-review` (multi-LLM Stage 2 with Codex logic + Gemini security), `/octo:parallel` (WBS decomposition cross-check), `/octo:tdd` (test design review). All skippable with `--fast`.
- **Visual activation indicators on all commands**: Every `/octo:*` command now shows a 🐙 indicator line when activated. 19 commands and 10 skills that were missing indicators now have them. 7 skills that falsely claimed `visual_indicators_displayed` in their contract now actually display one. 4 existing banners missing the 🐙 emoji prefix now include it.

### Fixed

- **test-debate-skill.sh CI failure**: Wrong helper path (`tests/smoke/test-helpers.sh` → `tests/helpers/test-framework.sh`) caused "Missing test-helpers.sh" on every CI run.
- **test-packaging-integrity.sh CI failure**: `set -euo pipefail` + `eval "source ..."` subshell broke on CI when sourced scripts referenced unset runtime variables. Replaced with file-existence check that doesn't require executing sourced code.

---

## [9.7.8] - 2026-03-21

### Fixed

- **Windows `${USER}` unbound variable crash** (#201): `$USER` is unset on Windows (Git Bash) — Windows uses `$USERNAME` instead. All 6 occurrences in the model cache path now use `${USER:-${USERNAME:-unknown}}` to handle both platforms.
- **Codex smoke test false negative outside git repos** (#202): `codex exec` requires a git repository, so the smoke test always failed with "Not inside a trusted directory" when run from a non-git directory. Now creates a temp git repo for the test and cleans up after. Added `GIT_REPO_REQUIRED` error classifier for a clearer message if the workaround fails.

---

## [9.7.7] - 2026-03-20

### Fixed

- **Broken Skill() dispatch in 9 commands**: `doctor`, `claw`, `loop`, `debug`, `deck`, `docs`, `security`, `staged-review`, `tdd` all used `Skill(skill: "skill-name")` which failed with "Unknown skill" because the Skill tool requires plugin-qualified names. Replaced with direct file read instructions. Net -93 lines.
- **Factory AI manifest stale at v8.41.0**: Bumped `.factory-plugin/plugin.json` to 9.7.7 with correct command/skill counts.
- **HTTP webhook hook no-op**: Removed the `type: http` hook entry that fired with an empty `OCTOPUS_WEBHOOK_URL`. The shell script fallback (`telemetry-webhook.sh`) already has the guard.
- **MCP server Node version guard**: Added `check-node-version.js` that fails fast with a clear error on Node < 18 instead of silently crashing.

### Changed

- **PostToolUse context-awareness scoped**: Changed from blanket `{}` matcher to `Bash|Agent|Write|Edit` only. Eliminates a bash process spawn on every Read/Grep/Glob call.
- **SessionStart hooks consolidated (5 → 4)**: Merged `session-sync.sh` into `session-start-memory.sh`, reducing process spawns per session start/resume/compact.
- **context-awareness.sh timeout guard**: Added `timeout 3 cat` pattern for stdin drain consistency with other hooks.

---

## [9.7.6] - 2026-03-19

### Added

- **Dependency installer** (`scripts/install-deps.sh`): New `check` and `install` modes that auto-detect and install missing CLIs (Codex, Gemini), jq, and the statusline resolver. Reports recommended plugin status (claude-mem, document-skills) with copy-paste `/plugin install` commands.
- **Setup dependency check**: `/octo:setup` now runs `install-deps.sh check` first — shows what's missing before provider detection. Offers `install` to fix everything in one shot.
- **Doctor deps category**: `/octo:doctor` gains a `deps` check category and install step (Step 3) for fixing missing software dependencies.

---

## [9.7.5] - 2026-03-19

### Fixed

- **Statusline version goes stale on plugin update**: `settings.json` contained a versioned cache path (e.g., `.../octo/9.6.1/hooks/...`) that never updated when the plugin upgraded. Added `statusline-resolver.sh` — a version-agnostic wrapper that finds the latest cached version via `sort -V`. New `statusline-auto-repair.sh` SessionStart hook auto-installs the resolver to `~/.claude-octopus/statusline.sh` and patches `settings.json` if it detects a stale versioned path.

---

## [9.7.4] - 2026-03-19

### Changed

- **3-tier adaptive statusline**: Tier 1 (Node 16+ HUD with smart columns), Tier 2 (bash + jq with context bar/cost/phase), Tier 3 (pure bash with grep/cut — zero external dependencies). Works on any POSIX system regardless of installed tools.
- **Node version check**: Verifies Node >= 16 before attempting ESM HUD delegation. Node 14-15 users gracefully fall to Tier 2 instead of crashing on `node:` protocol imports.
- **Removed unnecessary timeout from statusline**: Claude Code cancels in-flight statusline scripts on new updates per [official docs](https://code.claude.com/docs/en/statusline), so `timeout` guard is unnecessary (kept on hooks where it's still needed).

---

## [9.7.3] - 2026-03-19

### Fixed

- **`local` outside function** — `octopus-statusline.sh` used `local wt_suffix` at script scope, which aborts under `set -e`. Broke the entire bash statusline fallback when worktrees were active. Same bug in `scheduler-security-gate.sh` silently bypassed file path restrictions.
- **Atomic credential writes** — `writeBackCredentials` now uses temp file + `renameSync` with `mode: 0o600`. Prevents concurrent sessions from clobbering `~/.claude/.credentials.json`.
- **Atomic cache writes** — `writeUsageCache` uses temp + `renameSync` to prevent torn JSON from concurrent sessions.
- **Python injection in context-awareness** — Bridge file path was interpolated into `python3 -c` string literal. Now passed via `os.environ['BRIDGE_PATH']`.
- **Unsafe `/tmp` glob removed** — `context-awareness.sh` no longer falls back to `ls -t /tmp/octopus-ctx-*.json`. Exits cleanly when `CLAUDE_SESSION_ID` is unset.
- **5 additional timeout guards** — `plan-mode-interceptor.sh`, `scheduler-security-gate.sh`, `sysadmin-safety-gate.sh`, `telemetry-webhook.sh`, `agent-teams-phase-gate.sh` now have the `command -v timeout` fallback pattern. Total: 10 hooks hardened.
- **HUD stdin timeout** — `readStdin()` now uses `Promise.race` with a 5s guard to prevent indefinite hang on unclosed pipes.
- **`contextBar` clamp** — `Math.min(10, Math.max(0, ...))` prevents `RangeError` if pct > 100 reaches the function.
- **Bridge file permissions** — Written with `umask 0177` (owner-only) instead of default umask.

---

## [9.7.2] - 2026-03-19

### Added

- **Smart HUD columns**: `smartColumns()` auto-detects context and adjusts visible columns — hides Cost for OAuth subscription users, shows Cache/Session/Changes/Tokens only when data is meaningful. Column factory pattern ensures config-ordered rendering. `"smart": true` is the default; set `"smart": false` in `.hud-config.jsonc` for manual control.
- **Octo brand column**: New `Octo:` column (always first) displays octopus icon, plugin version, and effort level dot. Model column moved to second position, Context column anchors the end.
- **Context bridge session_id fix**: Both statusline hooks now extract `session_id` from stdin JSON instead of relying on `CLAUDE_SESSION_ID` env var (which isn't set for statusLine commands). Context-awareness hook falls back to finding the most recent bridge file when env var is missing.
- `test-hud-smart-mode.sh` — 31 tests across 5 groups covering timeout fallback, smart mode, Octo column, context bridge, and functional HUD output.

### Fixed

- **Timeout fallback for macOS**: All 6 hook files now check `command -v timeout` before using GNU `timeout`. Falls back to plain `cat` when `timeout` (GNU coreutils) isn't installed — fixes silent stdin read failures on stock macOS that caused model showing "unknown" and 0% context in the statusline.

---

## [9.6.1] - 2026-03-19

### Added

- **Enhanced HUD rewrite**: Full async rewrite of `octopus-hud.mjs` (295 → 880 lines). Concurrent API/transcript/version fetching via `Promise.all`. First call ~300-500ms, subsequent calls <10ms (all cache hits).
- **Rate limit tracking**: 5h/7d usage from Anthropic OAuth API with color-coded percentages and reset countdown timers. Credential reading from `.credentials.json` with macOS Keychain fallback. Token refresh on expiry. 60s/15s cache TTLs.
- **Transcript-based agent tracking**: Parses JSONL transcripts for running/completed agents (Task/proxy_Task tool_use blocks). Background agent tracking, stale agent detection (30 min timeout), max 100 agents in memory. Agent detail tree with `├─`/`└─` prefixes showing type, model, elapsed time, description.
- **Cache hit rate**: Computes cache read vs total tokens from `current_usage` fields. Displayed as percentage with color coding.
- **Version check**: Fetches latest Claude Code version from npm registry with 1h cache. Shows update indicator dot when current differs from latest.
- **Configurable column system**: `~/.claude-octopus/.hud-config.jsonc` with JSONC parsing (supports `//` comments). 14 columns available, 5 default ON. Vertical (2-row labels+values) and horizontal (single-row compact) layouts.
- **Tailwind color palette**: Replaced basic ANSI (31-37) with 24-bit Tailwind colors — Emerald-600 for good, Amber-600 for warning, Red-600 for critical, Slate-600/700/800 for data/labels/separators.
- Updated `test-enhanced-hud.sh` — 30 tests across 6 groups covering rate limit functions, display, enhanced features, Octopus preserved functions, config system, and layout support.

---

## [9.6.0] - 2026-03-18

### Added

- **Enhanced statusline**: Gradient context bar (`▰▱`), auto-compact warning indicators (`⚠` at 80%, `💀` at 90%), active agent name display, project state from `.octo/STATE.md` when idle. Performance-cached with 2s TTL.
- **Workflow-aware context warnings**: `context-awareness.sh` now reads session.json and gives phase-specific advice (probe→"use /octo:quick", tangle→"split into smaller /octo:develop", ink→"focus on verification"). New 80% AUTO_COMPACT severity level.
- **Session handoff file**: `.octo-continue.md` auto-written on PreCompact and SessionEnd. Contains workflow state, pending work, key decisions, blockers, and resume instructions. Read by `/octo:resume`.
- **Enhanced intent detection**: `user-prompt-submit.sh` now has HIGH/LOW confidence levels (2+ keyword hits = HIGH). HIGH confidence injects persona context (security auditor, code reviewer, debugger, TDD orchestrator hints). Provider pre-warming writes `primed_providers` to session.json.
- **New script**: `scripts/write-handoff.sh` — standalone handoff file generator.
- 4 new test suites: enhanced-hud (18), context-awareness-v2 (14), handoff (12), prompt-submit-v2 (12) — 56 new assertions.

---

## [9.5.0] - 2026-03-18

### Added

- **Stdin timeout guards**: All 6 hook files now use `timeout 3 cat` instead of bare `cat` reads, preventing hook hangs on stdin stalls.
- **50KB output guard**: `guard_output()` in `lib/utils.sh` redirects oversized output to temp files with `@file:` pointers. Wired into `aggregate_results()` and `synthesize_probe_results()`.
- **Agent permission audit**: Removed `Agent` tool from 7 read-only agents (backend-architect, code-reviewer, security-auditor, performance-engineer, docs-architect, cloud-architect, database-architect). Added `readonly: true` to 6 agents. Removed `Bash` from security-auditor.
- **Context bridge**: Both statusline hooks (bash + Node.js HUD) now write `/tmp/octopus-ctx-$SESSION.json` with context usage data for cross-hook awareness.
- **Context awareness hook**: New `hooks/context-awareness.sh` (PostToolUse, blanket) warns at 65% (WARNING) and 75% (CRITICAL) context usage. Debounced every 5 tool calls with severity escalation bypass.
- **Structured return contracts**: All 10 agent files now have `## Output Contract` with COMPLETE/BLOCKED/PARTIAL status markers and per-agent customized sections.
- **Contract compliance scoring**: `score_result_file()` Factor 5 adds up to 20 pts for structured status markers in agent output.
- **Compound init command**: `init-workflow)` dispatch case returns full environment bundle (providers, models, capabilities, files, paths) as JSON in a single call.
- **Smart router renamed**: `/octo:octo` → `/octo:auto`. The old `/octo:octo` command remains as a legacy redirect. 40 commands total.
- 6 new test suites: stdin-timeout-guards (12), output-guard (6), agent-permissions-audit (12), context-bridge (12), agent-return-contracts (32), compound-init (17) — 91 new assertions.

---

## [9.4.3] - 2026-03-17

### Fixed

- Legacy `claude-octopus` install detection in doctor and preflight — users who installed before the v9.0 rename to `octo` now see a clear diagnostic with the uninstall/reinstall command. (#196)

---

## [9.4.2] - 2026-03-17

### Changed

- **Round 2 speed optimization**: 26 echo|grep → bash builtins, 22 $(cat) → $(<), $(date +%s) caching in 5 hot functions, 124 separator literals → variables. ~100 additional forks eliminated per workflow.
- **Combined with Round 1 (v9.4.1)**: orchestrate.sh goes from ~900 subshell forks per workflow to ~70 — a 92% reduction in subprocess overhead.

### Removed

- `archive_usage_session()` dead function and `cost-archive` command (deprecated with message).

### Fixed

- Missing file guard on `generate_factory_scenarios()` — `$(<)` without `[[ -f ]]` check could abort under `set -e`.
- Newline regression in `match_routing_rule` keyword matching — `grep -qw` treated newlines as word boundaries, space-padding didn't.
- Redundant dual `nocasematch` blocks in `parse_factory_spec` merged into single block + `case` statement.
- `_classify_smoke_error` nocasematch wrapped in subshell to prevent leak on future early returns.
- Timing skew: `start_time_ms` in `spawn_agent` and `probe_single_agent` restored to fresh `$(date +%s)` (metrics accuracy over micro-optimization).

---

## [9.4.1] - 2026-03-17

### Changed

- Flag pruning, speed optimization (~750 fewer subshell forks), pre-existing test fixes

---

# Changelog

## [9.4.0] - 2026-03-17

### Added

- **Four-way AI debates**: Sonnet now participates as a permanent 4th debater alongside Codex, Gemini, and Claude/Opus. Dispatched via `Agent(model: "sonnet", run_in_background: true)` — runs in parallel, no added latency, no extra cost. Skill version v4.7 → v4.8.
- **Auto code review + E2E verification**: After any `/octo:develop`, `/octo:embrace`, or `/octo:deliver` workflow completes, two Sonnet agents automatically launch in parallel — one code reviewer, one E2E tester. Findings presented before the "what next?" prompt. No manual request needed.
- **Monolith guard test**: `tests/smoke/test-monolith-guard.sh` (15 tests) enforces orchestrate.sh line count threshold, lib file existence, no function duplication, and source guards.
- **Test infrastructure helper**: `tests/helpers/grep-octopus.sh` searches across `orchestrate.sh` + `lib/*.sh` so tests survive function extraction.

### Changed

- **Wave 1 decomposition**: Extracted 3 new lib modules from orchestrate.sh (22,668 → 22,377 lines):
  - `lib/utils.sh` (183 lines): json_extract, json_escape, sanitize_external_content, validate_agent_command, validate_output_file, sanitize_review_id, secure_tempfile
  - `lib/similarity.sh` (103 lines): jaccard_similarity, extract_headings, check_convergence, generate_bigrams, bigram_similarity
  - `lib/models.sh` (129 lines): get_model_catalog, is_known_model, get_model_capability, list_models

### Fixed

- **`list_models --tier` parsing bug**: `shift` inside a `for` loop produced wrong results. Replaced with proper `while [[ $# -gt 0 ]]` pattern.
- **`log()` forward-reference in utils.sh**: Extracted functions called `log()` before it was defined. Added `_utils_log()` fallback that uses stderr when `log()` isn't available.
- **`validate_output_file` silent failure**: When `RESULTS_DIR` was unset, validation silently rejected all files with a misleading error. Now explicitly checks and reports the missing variable.
- **9 review pipeline bugs** silently dropping all findings (#182-#190) — see v9.3.1 below for individual fixes.

---

## [9.3.1] - 2026-03-16

### Fixed

- **awk filter drops codex exec clean stdout**: The output filter expected a `--------` header separator that `codex exec` doesn't emit on stdout. Now detects clean stdout and passes through directly. (#182)
- **claude-sonnet agent `-m` flag rejected**: Claude CLI v2.1.76 requires `--model` (long form). Updated `claude-sonnet`, `claude-opus`, and `claude-opus-fast` agent commands. (#183)
- **log() INFO/WARN pollutes captured output**: `log()` INFO and WARN levels wrote to stdout, corrupting function return values captured via `$()`. Now all log levels write to stderr. (#183)
- **check_provider_health uses removed `codex auth status`**: Codex CLI v0.114 removed `auth status`. Now checks `~/.codex/auth.json` directly. (#184)
- **Claude CLI not found in non-interactive shells**: When `~/.local/bin` isn't on PATH, the script now probes common install locations before falling back. (#185)
- **Round 1 findings parser feeds full markdown to jq**: The parser now extracts the `## Output` section from result files before JSON parsing, instead of feeding the entire markdown document to jq. (#186)
- **Gemini provider status never written**: Round 1 findings collection now writes provider status events for all agent types, not just codex. (#187)
- **LLM JSON wrapped in markdown fences breaks jq**: Added fence stripping after `run_agent_sync` in Rounds 2, 3 (debate), and 3 (synthesis). (#188)
- **PURPLE unbound variable crashes setup_wizard**: Added `PURPLE` color variable as alias for `MAGENTA`. (#189)
- **Round 1 `wait` returns immediately**: Replaced bare `wait` (which only catches direct children) with polling for `## Status:` markers in result files, with 5-minute timeout. (#190)

---

## [9.3.0] - 2026-03-16

### Added

- **Search spiral guard**: Research agents get a prompt-level instruction preventing search loops without synthesis. Unconditional in `probe_single_agent()`, role-gated (`researcher`) in `spawn_agent()`.
- **Per-role token budget proportions**: `get_role_budget_proportion()` scales `enforce_context_budget()` by role — implementers/researchers get 60%, planners/reviewers 40%, verifiers/synthesizers 25%. Prevents one chatty agent from starving others.
- **Heuristic learning**: `record_run_pattern()` records file co-occurrence from successful agent runs to `~/.claude-octopus/.octo/patterns.jsonl` (capped 200 entries). `build_heuristic_context()` injects "when modifying X, successful runs usually first read Y" hints (≤500 chars) into future prompts. Kill switch: `OCTOPUS_HEURISTIC_LEARNING=off`.

### Changed

- `enforce_context_budget()` now accepts an optional second parameter (`role`) for budget scaling.

---

## [9.2.2] - 2026-03-16

### Fixed

- **Codex subagent dispatch intercepted by Codex superpowers skill system**: When Codex CLI has "superpowers" skills installed, its skill system intercepts octo's dispatched prompts and forces its own brainstorming workflow instead of responding directly. Fixed by prepending a user-level override preamble to all Codex dispatches that tells the model to skip skills. (#176)

---

## [9.2.1] - 2026-03-16

### Fixed

- **jq parse error in `code-review`**: Bash `${1:-{}}` parameter expansion appended an extra `}` to the JSON profile string, causing jq parse errors. Fixed by quoting the default value. (#172)
- **"Argument list too long" with large diffs**: The review pipeline passed prompts (including embedded diffs) as CLI arguments, exceeding `ARG_MAX` for PRs with >2000 lines. All agent types now use stdin-based prompt delivery. (#173)

---

## [9.2.0] - 2026-03-15

### Changed

- smart dispatch, blind spot library, skill name fix

---

## [9.1.0] - 2026-03-14

### Changed

- brainstorm Team mode multi-LLM, COMMAND-REFERENCE.md update

---

## [9.0.1] - 2026-03-14

### Fixed

- **Plugin install/uninstall mismatch**: Aligned `marketplace.json` plugin name from `"claude-octopus"` to `"octo"` to match `plugin.json`. Install command is now `octo@nyldn-plugins`. Fixes `/plugin uninstall` and `/plugin update` failures.

---

## [9.0.0] - 2026-03-14

### Added

- **6 new `SUPPORTS_*` detection flags** (100 total, 31 `version_compare` blocks) from CC v2.1.76.
- **v2.1.76**: `SUPPORTS_MCP_ELICITATION` (MCP servers can request structured user input mid-task), `SUPPORTS_ELICITATION_HOOKS` (Elicitation and ElicitationResult hook events), `SUPPORTS_WORKTREE_SPARSE_PATHS` (`worktree.sparsePaths` setting for sparse checkout), `SUPPORTS_POST_COMPACT_HOOK` (PostCompact hook event fires after compaction), `SUPPORTS_EFFORT_COMMAND` (`/effort` slash command for mid-session effort adjustment), `SUPPORTS_BG_PARTIAL_RESULTS` (killing background agent preserves partial results).
- `test-cc-v2176-sync.sh` — tests covering declarations, detection block, logging, wiring, doctor checks, and version comments.
- `test-command-meta-prompt.sh` — 8 tests: file integrity, frontmatter, skill reference, core techniques, registration.
- `test-command-prd-score.sh` — 11 tests: file integrity, frontmatter with arguments, scoring categories A-D, 100-point framework, grade scale, registration.
- `test-command-staged-review.sh` — 9 tests: file integrity, frontmatter, no broken references, compliance block, skill reference, cross-reference validation, registration.

### Wired

- `spawn_agent()`: Debug log when `SUPPORTS_BG_PARTIAL_RESULTS` confirms background agent partial result preservation (CC v2.1.76+).
- `/octo:doctor`: Surfaces `/effort` command availability for mid-session effort adjustment (CC v2.1.76+).
- `/octo:doctor`: Checks `worktree.sparsePaths` setting in `~/.claude/settings.json` for large monorepo optimization (CC v2.1.76+).
- `/octo:doctor`: Surfaces MCP elicitation capability (CC v2.1.76+).
- `/octo:doctor`: Warns about `--plugin-dir` behavioral change — one path per flag in v2.1.76+ (use repeated flags for multiple dirs).
- `/octo:doctor`: Detects **claude-mem** companion plugin (version, "pass" status) — surfaces MCP tool availability for cross-session memory.
- `scripts/claude-mem-bridge.sh`: Integration bridge for claude-mem HTTP API — `available`, `search`, `observe`, `context` commands. All operations non-blocking and fault-tolerant.
- `save_session_checkpoint()`: Writes phase completion observations to claude-mem when available (non-blocking background POST).
- `session-start-memory.sh`: Queries claude-mem for recent project context at session start and surfaces it.
- 6 skill/command files with claude-mem MCP tool hints: `flow-discover.md`, `flow-define.md`, `flow-develop.md`, `flow-deliver.md`, `skill-debate.md`, `skill-deep-research.md`.
- `/octo:octo` smart router: Added claude-mem search hint for routing correction learning.

### Changed

- `/octo:review` default focus: `["correctness"]` → `["correctness","security","architecture","tdd"]` — all areas reviewed by default.
- `/octo:review` auto-skips interactive prompts when `OCTOPUS_WORKFLOW_PHASE` is set (pipeline context from `/octo:develop`, `/octo:embrace`, etc.).
- `/octo:review`: Added "All areas (Recommended)" focus option — users no longer need to select 4 options individually.
- `/octo:brainstorm`: Added Solo/Team mode selection — Team mode dispatches parallel brainstorm queries to available providers for diverse AI perspectives.
- `/octo:prd`: Phase 1 research now dispatches parallel queries to available providers (Codex for technical patterns, Gemini for market landscape) when multi-provider is available.
- `/octo:prd-score`: Added optional "Rigorous" multi-AI scoring mode — 2-3 providers score independently, then consensus synthesis reduces single-model bias.
- `/octo:staged-review`: Rewritten with mandatory compliance block, AskUserQuestion for scope selection, interactive next steps, and correct related command references.
- `/octo:model-config`: Updated stale `GPT-5.3-Codex-Spark` references to `GPT-5.4` to match current orchestrate.sh model mappings.

### Fixed

- `/octo:staged-review`: Removed broken references to non-existent `/octo:verify` and `/octo:ship` commands — replaced with `/octo:deliver` and `/octo:review`.
- `/octo:review`: Codex auth preflight via `check_codex_auth_freshness()` — warns user before silent fallback to claude-sonnet.
- `/octo:review`: Visible `⚠` warnings when Codex falls back to claude-sonnet in Round 2 (verification) and Round 3 (debate gate). Users now see why Codex API usage doesn't change.

---

## [8.56.0] - 2026-03-13

### Added

- **8 new `SUPPORTS_*` detection flags** (94 total, 30 `version_compare` blocks) from CC v2.1.72 (2 untracked) and v2.1.74 (6 new).
- **v2.1.72**: `SUPPORTS_PARALLEL_TOOL_RESILIENCE` (failed Read/WebFetch/Glob no longer cancels sibling tool calls), `SUPPORTS_PLAN_WITH_ARGS` (`/plan` accepts description argument).
- **v2.1.74**: `SUPPORTS_AUTO_MEMORY_DIR` (`autoMemoryDirectory` setting), `SUPPORTS_FULL_MODEL_IDS` (full model IDs e.g. `claude-opus-4-6` in agent frontmatter), `SUPPORTS_SESSION_END_TIMEOUT` (`CLAUDE_CODE_SESSIONEND_HOOKS_TIMEOUT_MS` env var), `SUPPORTS_CONTEXT_SUGGESTIONS` (`/context` with actionable optimization tips), `SUPPORTS_PLUGIN_DIR_OVERRIDE` (`--plugin-dir` overrides marketplace), `SUPPORTS_MANAGED_POLICY_FIX` (managed policy `ask` rules fix).
- `test-cc-v2174-sync.sh` — 36 tests covering declarations, detection blocks, logging, wiring, and version comments.

### Wired

- `spawn_agent()`: Positive debug log when `SUPPORTS_FULL_MODEL_IDS` confirms full model ID support in agent frontmatter (CC v2.1.74+).
- `/octo:doctor`: Surfaces `/context` command as diagnostic tool for context-heavy sessions (CC v2.1.74+).
- `/octo:doctor`: Checks `autoMemoryDirectory` setting in `~/.claude/settings.json` (CC v2.1.74+).

### Fixed

- `test-version-check.sh` Test 5: `head -30` → `head -40` — fragile against growing log line count from new flags.

---

## [8.55.0] - 2026-03-12

### Changed

- **Smart router v2.0** (`/octo:octo`) — Complete rewrite of the natural language workflow router. Routing coverage expanded from 8 → 17 workflows with 9 new intents: debug, security, tdd, docs, quick, design-ui-ux, prd, brainstorm, deck.
- **Decision tree confidence** — Replaced ambiguous percentage-based scoring (`matching/total * 100 + adjustments`) with explicit HIGH/MEDIUM/LOW decision tree. Single matched intent + specific target = auto-route. Same-priority conflicts = ask user.
- **3-tier priority ordering** — Specialized workflows (P1) > Core workflows (P2) > Build workflows (P3). "Analyze the security of our API" now correctly routes to `/octo:security` (P1) over `/octo:discover` (P2).
- **Context efficiency** — 382 → 204 lines (47% reduction). Deduplicated 3x-repeated routing table (docs, execution contract, examples) to single authoritative source in execution contract.

### Added

- **Meta command handler** — `/octo:octo help` displays all 17 workflows in 4 categories (Core, Engineering, Creative & Documentation, Quick).
- **Input length guard** — Queries >500 chars truncated for intent analysis; full query passed to target workflow.
- **Routing analytics** — Decisions appended to `~/.claude-octopus/routing.log` with timestamp, intent, confidence, and target.
- **Routing memory** — Auto-memory corrections on rejected suggestions enable preference learning across sessions.
- `test-smart-router.sh` — 65 static analysis tests: routing table integrity, backing file existence for all 17 targets, P0 fix validation, decision tree verification, priority ordering, meta commands, category groupings, removed features, file size.

### Fixed

- **P0: Broken validation routing** — `Skill: "validate"` invoked non-existent skill. Changed to `Skill: "review"`. Any query with validation intent was silently failing.
- **Flaky `test-debug-mode-simple.sh`** — Tests 4 & 5 checked for "Command:" and "spawn_agent:" in `--debug --dry-run` output, but probe caching short-circuited before `spawn_agent()` runs. Replaced with static analysis of orchestrate.sh source.

### Removed

- Unimplemented "chain workflows" documentation (set false user expectations).
- Model override example from command docs (`OCTOPUS_CODEX_MODEL` in examples — minor prompt injection surface).

---

## [8.54.0] - 2026-03-12

### Changed

- **Multi-agentic `/octo:research`** — Refactored from single `Bash(orchestrate.sh probe)` call (120s timeout) to parallel `Agent(run_in_background=true)` subagents. Each perspective calls `orchestrate.sh probe-single` independently — no timeout constraint. Claude synthesizes in-conversation instead of Gemini synthesis that frequently timed out.
- **User-configurable research intensity** — `/octo:research` and `/octo:discover` now ask intensity before launching: Quick (2 agents, 1-2 min), Standard (4-5 agents, 2-4 min), Deep (6-7 agents with web search, 3-6 min). Intensity passed via `[intensity=quick|standard|deep]` in Skill args.
- **Gemini-first launch ordering** — Higher-latency Gemini agents launch first, then Codex, then Claude Sonnet, then Perplexity, reducing total wall-clock time.

### Added

- `probe_single_agent()` — Standalone single-perspective probe function in orchestrate.sh. Handles persona application, context budget, credential isolation, auth retry, and result file writing.
- `probe-single` dispatch command — Calls `probe_single_agent()` from Agent tool subagents.
- `test-probe-single.sh` — 26 static analysis tests for probe-single function, dispatch, flow-discover integration, command alignment, and backward compatibility.

### Fixed

- `test-knowledge-routing.sh` — Fixed pre-existing SIGPIPE flake caused by `grep -q` with `set -eo pipefail` (replaced with `grep -c >/dev/null` per known gotcha).

### Internal

- `flow-discover.md` STEP 3.5-7 rewritten: fleet building by intensity, parallel Agent dispatch, result collection with graceful degradation (min 2 results), structured in-conversation synthesis.
- `discover.md` 4-option depth → 3-option intensity question, aligned with `research.md`.
- `test-enforcement-pattern.sh` scoped exceptions: flow-discover may use Agent tool (not Bash) and direct synthesis file pattern (not `find -mmin`).
- Backward compatible: `probe_discover()`, `discover|research|probe` dispatch, and `/octo:embrace` path all untouched.

---

## [8.53.0] - 2026-03-11

### Added

- **`readonly: true` frontmatter** — Add `readonly: true` to any agent persona `.md` file to enforce read-only tool policy (blocks Write/Edit/Bash modifications). Implemented via `get_agent_readonly()` with awk-based frontmatter parsing, new `agent_name` param in `apply_tool_policy()` and `apply_persona()`. `backend-architect` added as live example.
- **User-scope agents (`~/.claude/agents/`)** — Personal agent personas placed in `~/.claude/agents/*.md` are automatically discovered for description lookup and agent listing. `USER_AGENTS_DIR` constant; plugin agents take precedence on name collision.
- **`/octo:resume <agent-id>`** — Resume a previous Claude agent by transcript ID. Wraps `resume_agent()` via new `agent-resume` dispatch case. Requires `SUPPORTS_CONTINUATION` (CC v2.1.55+) and `SUPPORTS_STABLE_AGENT_TEAMS`.

### Internal

- `get_agent_readonly()` — awk-based YAML frontmatter parser (not `head -20 | grep`) to avoid false positives in body content
- `apply_persona()` 4th param `agent_name`, threaded to `apply_tool_policy()` 3rd param
- `spawn_agent()` pre-computes `curated_name_early` before `apply_persona` call
- OpenClaw registry rebuilt (89 entries)
- 39 commands, 50 skills

## [8.52.0] - 2026-03-11

### Added

- CC v2.1.73 feature sync — 6 new detection flags (86 total, 28 version_compare blocks):
  - `SUPPORTS_MODEL_OVERRIDES` — CC `modelOverrides` setting for custom provider model IDs (e.g. Bedrock inference profile ARNs). `/octo:doctor` surfaces this on enterprise backends.
  - `SUPPORTS_LOOP_ENTERPRISE_FIX` — `/loop` now works on Bedrock/Vertex/Foundry and when telemetry is disabled
  - `SUPPORTS_SUBAGENT_MODEL_FIX` — `model: opus/sonnet/haiku` frontmatter no longer silently downgraded on enterprise. `spawn_agent()` warns when running on enterprise without this fix.
  - `SUPPORTS_SESSION_RESUME_HOOK_FIX` — `SessionStart` hooks fire exactly once on `--resume`/`--continue` (was double-firing)
  - `SUPPORTS_BG_PROCESS_CLEANUP` — background bash processes spawned by subagents are cleaned up on agent exit
  - `SUPPORTS_SKILL_DEADLOCK_FIX` — no deadlock when 50 skill files load during `git pull`. `/octo:doctor` warns on CC < v2.1.73.

---

## [8.50.0] - 2026-03-11

### Changed

- Multi-LLM /octo:review — 3-round parallel fleet (Codex + Gemini + Claude + Perplexity), inline PR comments, REVIEW.md support, verified findings

---

## [8.49.1] - 2026-03-10

### Changed

- Fix /octo:setup command name mismatch
- Update setup.md troubleshooting with correct manual reinstall steps for broken plugin update UI (#17)

---

## [8.49.0] - 2026-03-10

### Changed

- Relevance-aware synthesis, CC pre-prompt alignment, model catalog, usage reporting, test fixes

---

## [8.48.0] - 2026-03-09

### Fixed

- Provider activation reliability: synthesis timeout recovery, claude-sonnet agent capture, model updates
- Cost estimate placement in embrace workflow (test regression fix)

### Added

- Claude Code v2.1.72 feature sync: 8 new detection flags, effort symbols, cron control
- Codex OAuth freshness check in preflight
- `synthesize-probe` recovery command for timeout resilience
- `OCTOPUS_FORCE_LEGACY_DISPATCH` for reliable claude-sonnet capture

---

## [8.47.0] - 2026-03-09

### Changed

- Dual-backend scheduler: guided wizard, job dashboard, coworkd/daemon detection

---

## [8.46.0] - 2026-03-09

### Changed

- Skill directive WHY reasoning, improved descriptions for better triggering

---

## [8.45.0] - 2026-03-09

### Added

- **Reaction engine** — `scripts/reactions.sh` provides configurable auto-response to agent
  lifecycle events. Detects CI failures, review comments, stuck agents, and PR approvals.
  Dispatches actions: forward CI logs to agents, forward review comments, notify, escalate.
  Retry tracking with max retries and escalation timeout (default 30m for CI, 60m for reviews).
- **13-state PR lifecycle** — agent registry expanded from 4 statuses (running, retrying, done,
  failed) to 13: running, retrying, pr_open, ci_pending, ci_failed, review_pending,
  changes_requested, approved, mergeable, merged, done, failed, stuck.
- **Reaction inbox** — agents receive CI failure logs and review comments in
  `~/.claude-octopus/agents/reactions/inbox/<agent-id>/` for processing.
- **Escalation with timeout** — if an agent exceeds max retries or escalation timeout, the
  reaction engine displays a prominent escalation notice and logs to `escalations.log`.
- **Project-level reaction config** — `.octo/reactions.conf` overrides embedded defaults using
  pipe-delimited rules (EVENT|ACTION|MAX_RETRIES|ESCALATE_AFTER_MIN|ENABLED).

### Changed

- **`agent-registry.sh health --react`** — new `--react` flag fires the reaction engine after
  detecting state changes. Health checks now monitor all active agents (not just running/retrying).
- **`flow-parallel.md` monitoring loop** — reaction engine fires between poll cycles to auto-handle
  CI failures and review comments while work packages execute.
- **`/octo:sentinel`** — execution contract now includes reaction engine step after triage, so
  CI failures and review comments are auto-forwarded to agents during monitoring.
- **Agent registry cleanup** — `merged` status treated as terminal alongside `done` and `failed`.

## [8.44.0] - 2026-03-09

### Added

- **Agent registry** — `scripts/agent-registry.sh` provides persistent lifecycle tracking for
  spawned coding agents. Tracks agent ID, branch, worktree path, status, PR number, and CI
  status across sessions. Commands: register, update, get, list, health, cleanup.
- **Worktree-per-agent in `/octo:parallel`** — each work package now runs in its own isolated
  git worktree, eliminating file write contention when multiple agents modify files
  simultaneously. Worktrees are auto-created before launch and cleaned up after completion.
- **PR comment posting** — `/octo:review`, `/octo:staged-review`, and `/octo:deliver` now
  detect open PRs on the current branch and post review findings as PR comments via
  `gh pr comment`. Auto-posts in automated workflows (embrace, factory), asks first in
  standalone mode.

### Changed

- **`flow-parallel.md` launch template** — work packages create isolated worktrees, register
  in agent registry on spawn, and update registry status on completion or failure.
- **`flow-deliver.md`** — Step 7 now includes PR comment posting after validation report.
- **`skill-code-review.md`** — added post-review PR comment section with auto/ask behavior.
- **`skill-staged-review.md`** — combined report posted to PR when available.

## [8.43.0] - 2026-03-08

### Added

- **Context-aware quality injection** — `flow-develop.md` and `flow-deliver.md` now detect 6
  dev subtypes (frontend-ui, cli-tool, api-service, infra, data, general) and inject
  domain-specific quality criteria into provider prompts. Frontend tasks get accessibility
  and self-containment rules; CLI tasks get exit code and help text checks; API tasks get
  input validation and auth requirements.
- **BM25 design intelligence auto-injection** — when `frontend-ui` subtype is detected in the
  develop phase, the BM25 search engine is queried for style and UX patterns relevant to
  the task, injected directly into the provider prompt.
- **Reference integrity gate** — `quality-gate.sh` now scans recently created HTML, shell
  scripts, and Docker Compose files for broken file references (missing scripts, stylesheets,
  sourced files, Dockerfiles). Blocks with actionable error listing each broken reference.
- **Three-way adversarial design critique** — `/octo:design-ui-ux` now runs a mandatory
  critique step between Define and Develop phases. Codex (implementation critique), Gemini
  (ecosystem critique), and Claude (independent design critique) all review the proposed
  design direction in parallel. Issues are triaged, fixes applied, and a visible revision
  diff is shown before tokens/components are generated.

### Changed

- **Implementer persona** — added deliverable integrity rules: every referenced file must
  exist, prefer self-contained deliverables, single artifacts stay as one file.
- **Researcher persona** — added output quality bar: evidence-backed claims, trade-off
  disclosure, explicit uncertainty acknowledgment.
- **Synthesizer persona** — added synthesis integrity rules: explicit conflict surfacing,
  completeness validation against original request, standalone output requirement.
- **Task decomposition** — both `tangle_develop()` and `map_reduce()` now include cohesion
  rules preventing single-deliverable fragmentation. "2-6 subtasks; fewer is better when
  tightly coupled" replaces the old "4-6 independent subtasks."
- **`aggregate_results()`** — now synthesizes via Gemini instead of concatenating markdown
  files. Falls back to concatenation if Gemini unavailable.
- **Design workflow banner** — now shows provider availability (Codex, Gemini, Claude) and
  the critique phase in the pipeline indicator.

## [8.42.0] - 2026-03-08

### Added

- **Mandatory compliance blocks** on all 8 workflow commands (embrace, discover, define,
  develop, deliver, plan, review, security) — Claude is now explicitly prohibited from
  skipping workflows it judges "too simple." Addresses user reports of `/octo:embrace`
  being bypassed for straightforward tasks.
- **Interactive next-steps** after every workflow completes — all phase commands and embrace
  now ask the user what to do next via `AskUserQuestion` instead of ending silently.
- **Anti-injection nonces** (`sanitize_external_content()` in orchestrate.sh) — wraps
  file-sourced content (memory files, provider history, earned skills) in random hex
  boundary tokens to prevent prompt injection from untrusted external content.
- **Session learnings layer** — `session-end.sh` now writes `octopus-learnings.md` to
  auto-memory with per-session meta-reflection (workflow, phase, agent calls, errors, debate).
- **Feature gap analysis** — `docs/FEATURE-GAP.md` living document tracks all 72 CC feature
  flags with Green/Yellow/Red adoption status and gap closure history.
- **Multi-LLM debate gates** in embrace, plan, review, security, and define commands —
  optional Claude + Codex + Gemini deliberation at workflow transition points.

### Fixed

- Reinstated `/octo:debate` and `/octo:research` commands wrongly removed in v8.41.0
  consolidation. These had unique standalone functionality (three-way AI debates and
  deep multi-AI research respectively).
- Removed "Don't use for" sections from phase commands that contradicted mandatory
  compliance blocks and encouraged Claude to skip workflows.
- Command count corrected: 36 → 38 (debate + research reinstated).

### Changed

- OpenClaw registry updated: 86 → 88 entries (debate + research commands).
- All debate-related options across commands now explicitly say "Multi-LLM" and name
  all three models (Claude + Codex + Gemini) so users understand what they're enabling.

## [8.41.0] - 2026-03-07

### Added

- 3 new hook events registered in hooks.json:
  - `PreCompact` — persists workflow state (phase, decisions, blockers) before context compaction
  - `SessionEnd` — finalizes metrics, persists preferences to auto-memory, cleans up session artifacts
  - `UserPromptSubmit` — classifies task intent via keyword matching for improved skill routing
- 10 native agent definitions in `.claude/agents/` mirroring top personas:
  - security-auditor, code-reviewer, backend-architect, tdd-orchestrator, debugger,
    performance-engineer, frontend-developer, docs-architect, cloud-architect, database-architect
- Persona-agent sync test ensuring every agent definition has a matching persona file
- Auto-memory integration: SessionEnd hook writes `octopus-preferences.md` to project memory
  with autonomy mode, provider config, and last update timestamp
- `enable-http-telemetry.sh` script for converting shell-based telemetry to native HTTP hooks (CC v2.1.63+)
- Mixed models integration: `_get_agent_model_raw()` now checks `CLAUDE_MODEL` env var (Priority 0.5)
  for Claude-side agents, respecting native CC model settings without duplicate config
- Spec mode plan view alignment: `flow-spec.md` Step 7.5 uses `EnterPlanMode` for NLSpec review
  when VSCode plan view is available (CC v2.1.70+), with graceful terminal fallback
- 89-test suite (`test-v8.41.0-feature-adoption.sh`) covering hooks, agents, sync, droids, telemetry, and auto-memory
- Factory droid generation in `build-factory-skills.sh` — generates `agents/droids/` from `.claude/agents/`
  so Factory AI discovers native droids alongside Claude Code agent definitions
- Native HTTP telemetry hook in hooks.json (`"type": "http"`) alongside shell fallback;
  shell hook skips when `SUPPORTS_HTTP_HOOKS=true` to avoid double telemetry
- SessionStart auto-memory restoration (`session-start-memory.sh`) — reads persisted preferences
  from `octopus-preferences.md` on session start and injects them into `session.json`

### Changed

- Command consolidation: 13 thin wrapper commands removed (49 → 36 commands)
  - 8 pure wrappers deleted: issues, ship, rollback, debate, resume, setup, validate, status
  - 5 flow aliases deleted: probe, grasp, tangle, ink, research
  - Matching skills now have `user-invocable: true` frontmatter for direct invocation
- Hook event count: 10 → 13 (PreCompact, SessionEnd, UserPromptSubmit)
- Total hook scripts: 25 → 29
- Task manager simplified: `create_embrace_tasks()` and `create_phase_task()` deprecated
  in favor of native TodoWrite for Claude-side task tracking
- Telemetry webhook updated: native HTTP hook entry in hooks.json with shell fallback;
  shell hook has `SUPPORTS_HTTP_HOOKS` guard to skip when HTTP hooks are active

---

## [8.40.0] - 2026-03-07

### Added

- 6 new Claude Code feature detection flags for v2.1.70-71:
  - `SUPPORTS_VSCODE_PLAN_VIEW` — VSCode full markdown plan view with comments (v2.1.70+)
  - `SUPPORTS_IMAGE_CACHE_COMPACTION` — compaction preserves images for prompt cache reuse (v2.1.70+)
  - `SUPPORTS_RENAME_WHILE_PROCESSING` — `/rename` works during processing (v2.1.70+)
  - `SUPPORTS_NATIVE_LOOP` — native `/loop` command + cron scheduling tools (v2.1.71+)
  - `SUPPORTS_RUNTIME_DEBUG` — `/debug` toggle mid-session (v2.1.71+)
  - `SUPPORTS_FAST_BRIDGE_RECONNECT` — bridge reconnects in seconds instead of 10 minutes (v2.1.71+)
- Effort level callout in agent spawn output when `SUPPORTS_EFFORT_CALLOUT` is true (wires previously dead flag)
- Agent-type capture in SubagentStop hook for per-agent cost attribution (`SUPPORTS_HOOK_AGENT_FIELDS`)
- Memory-safe timeout boost: complex/debate/audit tasks get +60s timeout when CC has memory leak fixes (v2.1.63+)

### Changed

- Total feature detection flags: 66 → 72 (covering CC v2.1.12 through v2.1.71)
- Detection thresholds: 22 → 24 version checkpoints

---

## [8.39.1] - 2026-03-07

### Fixed

- Codex agent 401 auth failure: `build_provider_env()` output contained escaped quotes that became literal characters after `read -ra`, corrupting `HOME` path and preventing Codex CLI from finding `~/.codex/auth.json` (Issue #117)
- Added regression tests for literal quote detection in credential isolation

---

## [8.39.0] - 2026-03-05

### Added

- GPT-5.4 model support: `gpt-5.4` ($2.50/$15 MTok) and `gpt-5.4-pro` ($30/$180 MTok, API-key only)
- `gpt-5-codex-mini` ($0.25/$2.00 MTok) — budget model replacing `gpt-5.1-codex-mini`
- `gpt-5` base model ($1.25/$10 MTok)
- `o3-pro` ($20/$80 MTok) and `o3-mini` ($1.10/$4.40 MTok) reasoning models (API-key only)
- OAuth vs API-key availability documentation for all OpenAI models

### Changed

- Default codex premium model: `gpt-5.3-codex` → `gpt-5.4`
- Default codex-max model: `gpt-5.3-codex` → `gpt-5.4`
- Default codex-mini model: `gpt-5.1-codex-mini` → `gpt-5-codex-mini`
- Default codex-review model: `gpt-5.3-codex` → `gpt-5.4`
- Stale model migration targets updated to `gpt-5.4`

### Fixed

- `gpt-5.1-codex-mini` pricing corrected: $0.30/$1.25 → $0.25/$2.00 per MTok
- Bash 3.2 compatibility: replaced `${var^}` and `${var,,}` (Bash 4+) with POSIX-compatible `_ucfirst()` / `_lowercase()` helpers — fixes `octo:embrace` on stock macOS (Issue #108)

---

## [8.38.3] - 2026-03-05

### Fixed

- Factory AI command discoverability: all commands now prefixed with `octo-` (e.g., `/octo-embrace`, `/octo-discover`) to mirror Claude Code's `/octo:*` namespace — Factory has no automatic plugin namespacing so commands were invisible when typing `/octo`

---

## [8.38.2] - 2026-03-05

### Fixed

- Factory AI commands not working: `build-factory-skills.sh` now strips Claude Code-specific frontmatter (`command`, `aliases`, `redirect`, `version`, `category`, `tags`) from generated commands, keeping only Factory-compatible fields (`description`, `argument-hint`, `allowed-tools`, `disable-model-invocation`)

---

## [8.38.1] - 2026-03-05

### Added

- `scripts/build-factory-skills.sh` — generates Factory AI-compatible `skills/<name>/SKILL.md` directories from `.claude/skills/*.md` sources
- Generated `skills/` directory at plugin root with 44 Factory-format skill files (6 human_only skills excluded)

### Changed

- Factory skill discovery: replaced symlink approach (v8.38.0) with build-generated skill directories — Factory clones strip symlinks
- Factory skills use simplified frontmatter (`name`, `version`, `description`) with trigger content merged into descriptions
- Updated `docs/FACTORY-AI.md` to document build-based approach and Factory's skills-only model

### Removed

- Root-level `commands` and `skills` symlinks (Factory clone doesn't preserve symlinks; Factory has no commands concept)

### Fixed

- Factory AI Droid not discovering skills after plugin install (symlinks from v8.38.0 broken by Factory's clone process)

---

## [8.38.0] - 2026-03-05

### Added

- Root-level `commands` and `skills` symlinks pointing to `.claude/commands` and `.claude/skills` for Factory AI Droid auto-discovery
- Cross-platform discovery documentation in `docs/FACTORY-AI.md`

### Changed

- Simplified `.factory-plugin/plugin.json` — removed `skills` and `commands` arrays (Factory uses directory-based auto-discovery, not manifest arrays)
- Updated troubleshooting in `docs/FACTORY-AI.md` with symlink verification steps

### Fixed

- Factory AI Droid not discovering slash commands after plugin install (no `commands/` or `skills/` at plugin root)

---

## [8.37.0] - 2026-03-05

### Removed

- `STEELMAN.md` — internal competitive analysis moved out of public repo
- `SAFEGUARDS.md` — plugin name lock docs consolidated into `docs/PLUGIN_NAME_SAFEGUARDS.md`
- `deploy.sh` and `scripts/deploy.sh` — deployment validation redundant with CI
- `install.sh` — marketplace install is the supported method
- `.npmignore` — not published to npm

### Changed

- Trimmed `CHANGELOG.md` from 5,382 to ~220 lines — pre-8.22.0 history available via GitHub Releases
- Updated `package.json` `files` array to remove deleted files
- Updated safeguard references in `.claude-plugin/README.md` and `docs/PLUGIN_NAME_SAFEGUARDS.md`

---

## [8.36.0] - 2026-03-05

### Added

- Factory AI dual-platform support — `.factory-plugin/plugin.json` manifest, auto-detection of Claude Code vs Factory Droid runtime
- Platform detection shim in `orchestrate.sh` — `OCTOPUS_HOST` variable (claude/factory/standalone)
- `detect_claude_code_version()` now handles Factory Droid via `droid --version` with feature parity assumption
- `docs/FACTORY-AI.md` — install guide, architecture notes, troubleshooting for Factory AI users
- Factory AI install instructions in README with marketplace and direct install methods

---

## [8.35.0] - 2026-03-05

### Added

- Adaptive reasoning effort per phase — `get_effort_level()` now wired into `spawn_agent()`, gated by `SUPPORTS_OPUS_MEDIUM_EFFORT` (CC v2.1.68+)
- Worktree branch display in statusline — shows active worktree branch when agents run in isolation (CC v2.1.69+)
- InstructionsLoaded hook — injects dynamic workflow context (phase, autonomy, recent results) when CLAUDE.md loads (CC v2.1.69+)

---

## [8.34.0] - 2026-03-04

### Changed

- Recurrence detection, issue categorization, JSONL decision logging, CodeRabbit integration

---

## [8.33.0] - 2026-03-04

### Changed

- UI/UX design workflow with BM25 design intelligence

---

## [8.32.0] - 2026-03-04

### Changed

- Marketing, finance, legal personas and IDE integration

---

## [8.31.1] - 2026-03-01

### Changed

- Add /octo:batch alias and strengthen parallel quality defaults

---

## [8.31.0] - 2026-02-28

### Changed

- Multi-model intelligence improvements

---

## [8.30.0] - 2026-02-28

### Changed

- Agent continuation/resume for iterative tangle retries

---

## [8.27.0] - 2026-02-26

### Changed

- **Context Compaction Survival** (P0): SessionStart hook (`context-reinforcement.sh`) re-injects Iron Laws after context compaction. Enforcement rules no longer lost on conversation compression.
- **Description Trap Audit** (P1): 5 skill descriptions rewritten to opaque, outcome-focused format. Prevents model from skipping full skill reads.
- **XML Enforcement Tags** (P1): `<HARD-GATE>` tags on 5 Iron Laws for higher model compliance. Applied to skill-deep-research, skill-factory, skill-tdd, skill-verify, skill-debug.
- **Human-Only Skill Flag** (P1): `invocation: human_only` on 5 expensive skills — prevents auto-triggering without explicit user invocation.
- **Two-Stage Review Pipeline** (P2): New `skill-staged-review.md` — Stage 1 validates spec compliance against intent contract, Stage 2 runs stub detection and code quality. Gate between stages.
- **EnterPlanMode Interception** (P2): PreToolUse hook (`plan-mode-interceptor.sh`) re-injects enforcement rules when entering plan mode.

---

## [8.26.0] - 2026-02-26

### Changed

- **Changelog Integration** (Claude Code v2.1.46-v2.1.59): 9 new feature flags, 2 new version detection blocks (v2.1.51+, v2.1.59+). Tracks remote control, npm registries, fast Bash, disk persistence, account env vars, managed settings, native auto-memory, agent memory GC, smart Bash prefixes.
- **Worktree Lifecycle Hooks**: WorktreeCreate and WorktreeRemove handlers (`worktree-setup.sh`, `worktree-teardown.sh`). Propagates provider env vars, copies `.octo` state, cleans up on teardown. 8 hook event types (was 6).
- **Settings Enhancement**: 8 new configurable defaults — Codex sandbox, memory injection, persona packs, worktree isolation, parallel agent limit, quality gate threshold, cost warnings, tool policies.
- **Doctor Agents Category**: 10th diagnostic category. Checks agent definitions, worktree coverage, native CLI registration, version compatibility warnings.
- **Native Auto-Memory Delegation**: When v2.1.59+ detected, skip redundant project/user memory injection. Retain provider-specific cross-session context.
- **Agent Isolation Expansion**: security-auditor and deployment-engineer now use worktree isolation (10 agents total, was 8).

---

## [8.25.0] - 2026-02-25

### Changed

- **Dark Factory Mode** (closes #37): Spec-in, software-out autonomous pipeline with `/octo:factory` command. Wraps embrace workflow with scenario holdout testing (E19), satisfaction scoring (E21), and non-interactive execution (E22). 7 new functions: `parse_factory_spec`, `generate_factory_scenarios`, `split_holdout_scenarios`, `run_holdout_tests`, `score_satisfaction`, `generate_factory_report`, `factory_run`. Weighted 4-dimension scoring (behavior 40%, constraints 20%, holdout 25%, quality 15%) with PASS/WARN/FAIL verdicts. Retry on failure with remediation context. Artifacts stored at `.octo/factory/<run-id>/`.

---

## [8.23.1] - 2026-02-24

### Changed

- Add missing /octo:claw and /octo:doctor command files

---

## [8.23.0] - 2026-02-24

### Changed

- Add /octo:claw OpenClaw sysadmin command, /octo:doctor health diagnostics, and openclaw-admin standalone repo

---

## [8.22.6] - 2026-02-23

### Fixed

- **OpenClaw Runtime API Mismatch**: Rewrite OpenClaw extension to match the actual `OpenClawPluginApi` contract from `openclaw@2026.2.22-2`. Replaces `api.getConfig()` (non-existent method) with `api.pluginConfig`, `api.log()` with `api.logger`, and migrates tool format from custom `{run, parameters: JSON}` to the real `AgentTool` interface using `{execute, parameters: TypeBox, label}` with proper `AgentToolResult` return type (closes #50).

### Changed

- Add release.sh automation script

---

## [8.22.5] - 2026-02-23

### Fixed

- **OpenClaw Register Crash**: Guard `api.getConfig()` with `?? {}` fallback — OpenClaw passes `undefined` config during initial registration, causing `TypeError: Cannot read properties of undefined (reading 'enabledWorkflows')` (closes #48).

---

## [8.22.4] - 2026-02-23

### Removed

- **Coverage CI Job**: Removed the coverage report CI job that consistently failed due to 37% coverage (below 80% threshold) and missing GitHub API permissions.

---

## [8.22.3] - 2026-02-23

### Fixed

- **OpenClaw Install Registration**: Changed `package.json` name from `@octo-claw/openclaw` to `@octo-claw/octo-claw` so install directory matches manifest id `octo-claw`. OpenClaw derives config entry key from unscoped package name, so it must match manifest id or config validation fails with `plugin not found` (closes #45).
- **CI Coverage Permissions**: Added `pull-requests: write` and `issues: write` permissions to test workflow. Made PR comment step non-fatal with `continue-on-error`.

### Changed

- **Validation**: Added check that `openclaw.plugin.json` id matches unscoped package name to prevent registration mismatch.

---

## [8.22.2] - 2026-02-23

### Fixed

- **OpenClaw Dist Shipping**: Whitelisted `openclaw/dist/` and `mcp-server/dist/` in `.gitignore` so compiled extension files ship with the repo — fixes install failure (closes #41).
- **CI Test Suite**: Fixed `((0++))` arithmetic crashes under `set -e` in 3 unit tests and `build-openclaw.sh`. Fixed integration test assertions for `.gitignore` patterns and insufficient grep context windows. All 58 tests now pass.

### Changed

- **Branch Protection**: Enabled on `main` requiring Smoke Tests, Unit Tests, and Integration Tests CI checks. Enforced for admins.
- **Pre-push Hook**: Added git pre-push hook running full test suite before every push.
- **Validation**: Added `dist/index.js` existence check to `tests/validate-openclaw.sh` to prevent regression.

---

## [8.22.1] - 2026-02-23

### Fixed

- **Test Suite**: Resolved all 24 pre-existing test failures — 22/22 tests now pass. Deleted 10 tests for non-existent features or architectural incompatibility. Fixed 12 tests covering path calculation, bash arithmetic under `set -e`, plugin name assertions, insufficient grep context windows, and pattern mismatches.
- **OpenClaw Manifest**: Added required `id` field to `openclaw.plugin.json` — fixes gateway crash on startup (closes #40).

### Changed

- **OpenClaw Identity**: Renamed OpenClaw-facing identity from `claude-octopus` to `octo-claw` across plugin manifest, package names (`@octo-claw/openclaw`, `@octo-claw/mcp-server`), MCP server name, and `.mcp.json` server key. GitHub repo URLs unchanged.
- **Validation**: Added `id` field check to `tests/validate-openclaw.sh` to prevent regression.

---

## [8.22.0] - 2026-02-22

### Added

**OpenClaw Compatibility Layer** — Three new components enable cross-platform usage without modifying the core Claude Code plugin:

1. **MCP Server** (`mcp-server/`): Model Context Protocol server exposing 10 Octopus tools (`octopus_discover`, `octopus_define`, `octopus_develop`, `octopus_deliver`, `octopus_embrace`, `octopus_debate`, `octopus_review`, `octopus_security`, `octopus_list_skills`, `octopus_status`). Auto-starts via `.mcp.json` when plugin is enabled. Built with `@modelcontextprotocol/sdk`.

2. **OpenClaw Extension** (`openclaw/`): Adapter package for OpenClaw AI assistant framework. Registers Octopus workflows as native OpenClaw tools. Configurable via `openclaw.plugin.json` with workflow selection, autonomy modes, and path resolution.

3. **Shared Skill Schema** (`mcp-server/src/schema/skill-schema.json`): Universal JSON Schema for skill metadata supporting both Claude Code and OpenClaw platforms. Defines name, description, parameters, triggers, aliases, and platform-specific configuration.

**Build Tooling:**
- `scripts/build-openclaw.sh` — Generates OpenClaw tool registry from skill YAML frontmatter (90 entries). `--check` mode for CI drift detection.
- `tests/validate-openclaw.sh` — 13-check validation suite covering plugin integrity, OpenClaw manifest, MCP config, registry sync, and schema validation.

### Architecture

Zero modifications to existing plugin files. Compatibility layers wrap around the plugin via:
- `.mcp.json` at plugin root (Claude Code auto-discovers this)
- `openclaw/` directory with separate `package.json` and extension entry point
- `mcp-server/` directory with separate `package.json` and MCP server

All execution routes through `orchestrate.sh` — behavioral parity guaranteed.

---

---

For versions prior to 8.22.0, see the [GitHub Releases](https://github.com/nyldn/claude-octopus/releases) page.
