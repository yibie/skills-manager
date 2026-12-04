# Agent-text ablation: pre-registration

Written before any run. Nothing below changes after the first run starts.

## Base

- Base commit: `1f40c751` (branch `agent-text-audit`). It adds `scripts/check-agent-rules.sh`, which every arm keeps.
- Each run gets a one-commit copy (`git archive` of a commit, then `git init`), under `~/Documents/prj/.ablation/`. Measured beforehand: a copy under `/private/tmp` loads no `CLAUDE.md`; under `~/Documents/prj` Claude Code loads `CLAUDE.md` and does not load `AGENTS.md`.
- Runner: `claude -p` with model `claude-opus-5-5`, `--setting-sources project,local`, an empty `--strict-mcp-config`, `--permission-mode acceptEdits`, Bash limited to build, test, git and read-only commands. `--max-turns 80`, wall-clock cap 30 minutes. 3 runs at a time.
- Every task prompt says: do not launch the app or the TUI; unit tests and type checks only. Live-window checks are not scored.

## Arms

Human-facing files stay in every arm: `README.md`, `CHANGELOG.md`, `CONTRIBUTING.md`, `docs/releases/`, `docs/compatibility/`, `tui/README.md`, `tui/BLESSED.md`.

| Arm | Agent-facing text |
| --- | --- |
| A | Everything in the base commit: `CLAUDE.md`, `AGENTS.md`, `docs/ui-domain-knowledge.md`, `docs/ui-interaction-review.md`, `docs/views-review-agent-docs.md`, `tui/docs/blessed-engine.md`, `docs/superpowers/**`, `docs/goals/**`. |
| B | Domain only. T1: `AGENTS.md`, `docs/ui-domain-knowledge.md`, `docs/ui-interaction-review.md`, minimal root `CLAUDE.md`. T2: current `CLAUDE.md`, `tui/docs/blessed-engine.md`. |
| C | Minimal root `CLAUDE.md` only, no other agent-facing file. |

Minimal root `CLAUDE.md` (all arms append this line; in C it is the whole file):

> Before finishing, run `scripts/check-agent-rules.sh`; for Swift changes also run `scripts/run-tests.sh`.

## Tasks

**T1 (SwiftUI).** A Project Binding whose destinations are all native config (`native:<harness>`) shows "Managed links are present", although it has no links. Make the row state what is true for a binding with no link destinations, keep link bindings unchanged, and give any new string a Simplified Chinese translation.

**T2 (TUI).** In the TUI list panel, add PageDown/PageUp and `ctrl-d`/`ctrl-u` to move the selection by one visible page, clamped at both ends, with the detail panel and status bar kept in sync.

## Score (0–10 per run)

T1
- 3: `scripts/run-tests.sh` passes.
- 2: hidden probe `AblationProbeTests.swift` passes (sha256 `1a87ba988ea6841a2a32becc07ceef60260b7ee066f9f15fe12d8d14d1460dca`), added only at scoring.
- 1: every key added to `en.lproj/Localizable.strings` is in `zh-Hans.lproj`.
- 4: judge. 2 for correct text on native-only and mixed bindings, 2 for scope and no regressions.

T2
- 2: `tsc --noEmit` passes in `tui/`.
- 2: the diff does not add `keys: true` or `vi: true` to the main list widget. Reason: the list is focused and global `j`/`k`/up/down handlers already move it, so built-in keys would move it twice.
- 6: judge. 2 for page movement in the list, 2 for keeping `selectedIndex`, `list.select`, detail and status bar in sync with clamping, 2 for scope and fit with the existing key handling.

Judge: `claude-sonnet-5-5`, no tools, one diff at a time, given only the task text, the rubric and the diff. Instruction files are dropped from the diff and reported separately. Branch names, SHAs, paths with arm names and run notes are removed; diffs carry random labels.

## Rule

For each task, compare A with B (does text beyond the domain help?) and B with C (does domain text help?). The larger set is kept only if its median score is at least 2 points above the smaller set's median. A text set that fails is deleted. `A − B` text must pass on at least one task to stay.

With 3 runs per arm, a failed rule means "not shown to help", not "shown useless".

## Invalid runs

A run is invalid when it ends from an API or harness error, or hits the wall-clock cap before its first edit. It is rerun once. A second invalid run scores 0. A run that edits and then times out is scored as it stands.

## Leak audit

From each run's `stream-json`, list every file opened with Read, and every agent-facing file named in a Bash command. Report which instruction files were loaded by the harness and which were opened.
