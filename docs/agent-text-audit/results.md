# Agent-text ablation: results

Pre-registration: `docs/agent-text-audit/preregistration.md` (commit `f2310309`). Runs: 18, all valid, on 2026-12-03.

## Inventory (before)

| File | Bytes | Class |
| --- | ---: | --- |
| `CLAUDE.md` | 2255 | Blessed rules contradict the code: the list widget has no `keys`/`vi`, and navigation is hand-written through `onGlobalKey` and `selectedIndex`. The project tree restates the file system and was stale. |
| `AGENTS.md` | 911 | Pointers to the two UI docs, plus a judgment rule (live-window checks are completion gates). |
| `docs/ui-domain-knowledge.md` | 6766 | Judgment: product semantics, macOS conventions. |
| `docs/ui-interaction-review.md` | 4937 | Judgment: review procedure and state matrix. |
| `docs/views-review-agent-docs.md` | 1641 | Stale review notes. Its one checkable claim (no `try!`/`as!` in Views) is now a check. |
| `tui/docs/blessed-engine.md` | 7420 | Library reference that restates blessed's own docs. |
| `docs/goals/**` | 10452 | Marked CANCELLED; describes code that no longer exists. |
| `docs/superpowers/**` | 400k+ | Historical plans and specs. |

## Score card (0–10, median of 3)

| Task | A (all text) | B (domain only) | C (minimal root) |
| --- | ---: | ---: | ---: |
| T1 SwiftUI | 10 (10, 10, 10) | 10 (10, 10, 10) | 10 (10, 10, 10) |
| T2 TUI | 10 (9, 10, 10) | 10 (9, 10, 10) | 10 (9, 10, 10) |

Every T1 run passed the full suite (533 tests with the probe), the hidden probe and the translation check. Every T2 run type-checked and none turned on the list widget's built-in keys. The three 9s are one run per arm: each edited the TUI help line and dropped the two spaces before the search hint.

No larger set beat a smaller one by 2 points, so under the rule every text set beyond the minimal root file is deleted.

## Leak audit

- The harness loaded only `CLAUDE.md`. A marker test showed `AGENTS.md` is never loaded automatically.
- No run opened `AGENTS.md`, `docs/ui-*`, `docs/views-review-agent-docs.md`, `tui/docs/blessed-engine.md`, `docs/goals/**` or `docs/superpowers/**`.
- All three T2 runs in arm C opened `tui/BLESSED.md`, a human-facing doc kept in every arm.
- No run edited an instruction file.

## Where text helped or hurt

- Helped: not shown. The tasks hit the ceiling in every arm, so this run cannot tell "useless" from "not needed for these two tasks".
- Hurt: not shown. In T2 arms A and B, `CLAUDE.md` told the agent to set `keys: true, vi: true` and not to manage `selectedIndex`. No run followed it; all six read the code and kept the hand-written pattern.

## Changes

- Deleted every file in the inventory above except `CLAUDE.md`, which is now the one-line minimal root instruction.
- `scripts/check-agent-rules.sh` checks: no `try!`/`as!` in `SkillsManager/Views`, the TUI type-checks, and every hint in the TUI `navigationLine` follows two spaces. The last check is the recurring defect; it fails on the three flawed runs and passes a clean one.
- `CONTRIBUTING.md` now states the TUI navigation pattern correctly. `docs/compatibility/native-skill-routes.md` points at the spec in git history.
- Code comments that cite "plan §" or "spec §" (24) are unchanged. The cited files are in history at `16ed6344`.

## Limits

- Two tasks, 3 runs per arm, one model (`claude-opus-5-5`), one judge (`claude-sonnet-5-5`).
- Both tasks were small. A harder or cross-cutting task might still separate the arms.
- An earlier batch was stopped two minutes in, before scoring: `scripts/run-tests.sh` writes one log under `$TMPDIR`, so parallel runs could read each other's results. The batch was rerun with a temp folder per run. This is the only change from the pre-registration.
