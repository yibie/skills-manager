# Project Binding compatibility evidence

Skills Manager qualifies a Reader Surface and physical Destination together. A symlink on
disk is not a pass: the real Reader must explicitly invoke the Canary and return its nonce.

The runtime matrix is
`SkillsManager/Resources/ProjectBindingCompatibility.json`. It is the only bundled runtime
compatibility source; the per-run JSON files are immutable raw evidence. This document
records the procedure, not a second copy of results.

Validate its required fields, evidence paths, purpose separation, and Stable scenario gate:

```sh
Tests/Compatibility/ProjectSkillReaders/run-canary.sh --validate-matrix
```

## Evidence rules

- Official documentation supplies the Destination and symlink claim.
- `minimumCapabilityVersion` is present only when that exact capability has an explicit
  official version statement. Claude project-skill symlinks therefore keep it `null`;
  `v2.1.203` belongs to nested-skill qualified-name behavior.
- A Reader version is validated only by committed successful Canary records for that exact
  version. Other versions are `Allowed · Not revalidated` unless an explicit minimum proves
  them unsupported.
- `stableQualification` evidence may admit a Destination to Stable UI.
- `migrationImpact` evidence informs migration previews only and can never admit a Stable
  Destination.
- A missing credential, executable, or network connection is `notRun`, never a pass.

## Running the Canary

The runner creates an external temporary Skill source, temporary Git project, and random
Skill name. Codex uses an isolated temporary home and references authentication through a
temporary symlink. Claude's login is tied to the existing home/keychain, so personal-scope
scenarios briefly add a collision-checked random symlink to `~/.claude/skills`; cleanup
removes it only while its raw target still matches. Credentials are never copied into
evidence.

```sh
Tests/Compatibility/ProjectSkillReaders/run-canary.sh \
  claude-code-cli project-only \
  --output Tests/Compatibility/ProjectSkillReaders/evidence/claude-project-only.json

Tests/Compatibility/ProjectSkillReaders/run-canary.sh \
  codex-cli project-only \
  --output Tests/Compatibility/ProjectSkillReaders/evidence/codex-project-only.json
```

Stable qualification runs three scenarios for each Reader:

- `project-only`
- `user-project-same`
- `user-project-different`

Codex migration impact runs three more:

- `legacy-only`
- `canonical-legacy-same`
- `canonical-legacy-different`

The last two record observed invocation selection but do not claim that headless output can
enumerate every selector entry. Unknown duplicate discovery remains explicit.

## Official sources checked on 2026-08-09

- [Claude Code: Extend Claude with skills](https://code.claude.com/docs/en/skills.md),
  sections “Where skills live” and “Control who invokes a skill”.
- [Codex: Build skills](https://developers.openai.com/codex/skills/), section “Where Codex
  loads local skills”.
