# Native skill route compatibility evidence

The central skill store (spec `docs/superpowers/specs/2026-11-23-central-skill-store-design.md`, removed from the tree in the agent-text audit; read it with `git show 16ed6344:docs/superpowers/specs/2026-11-23-central-skill-store-design.md`)
enables a Collection by writing a harness's own config so the harness reads skills from
`~/.skills-manager/`. No skill is copied into a harness skills directory. Each harness route is
qualified by repeatable canaries before its adapter may ship.

The runtime matrix is `SkillsManager/Resources/NativeSkillRouteCompatibility.json`. It is
derived from the per-run evidence files in `Tests/Compatibility/NativeSkillRoutes/evidence/`,
which are immutable raw records. This document records the procedure, not a second copy of
results.

```sh
Tests/Compatibility/NativeSkillRoutes/run-canary.sh <claude-code|pi|amp|opencode> --version
Tests/Compatibility/NativeSkillRoutes/run-canary.sh claude-code all [--model-calls 0-6]
Tests/Compatibility/NativeSkillRoutes/run-canary.sh pi all
Tests/Compatibility/NativeSkillRoutes/run-canary.sh --build-matrix
Tests/Compatibility/NativeSkillRoutes/run-canary.sh --validate-matrix
```

Exit codes: 64 usage, 69 missing tool, 70 cleanup or safety check failed, 75 lock held.

## Evidence rules

- A route is `validated` for a reader version only when every required scenario for that
  harness has a passing evidence file for that exact version. Other versions are not
  revalidated.
- A missing credential, executable or network connection is `notRun`, never a pass.
- Evidence files contain no personal paths: the fixture root is written as `<fixture>` and the
  home directory as `~`. `--validate-matrix` rejects files that break this rule.
- `--validate-matrix` also fails when the matrix is stale relative to the evidence.

## Observation methods

Listings avoid model calls wherever the harness offers a deterministic surface.

| Harness | Method |
| --- | --- |
| Claude Code | `init` event of `claude -p --output-format stream-json --verbose` with an invalid model id; `claude plugin details`. Nonce checks use real model calls, capped by `--model-calls` (default 0). |
| Pi | Pi's own `DefaultResourceLoader` / `SettingsManager` with `PI_OFFLINE=1`, a fake agent dir and a fake HOME. |
| Amp | `script -q /dev/null amp --settings-file <fixture file> skill list --json`. Amp needs the real HOME for login; only fixture settings files are used. |
| OpenCode | `opencode serve` with HOME and all four `XDG_*` variables inside the fixture, then `GET /api/skill`, polled past the first empty result. |

## Safety rules

- **Claude Code** changes real user state. The script backs up `~/.claude/settings.json` and
  every `~/.claude/plugins/*.json`, uses a unique `smcanary-<hex>` marketplace per run, cleans
  up after every scenario and in an EXIT trap, restores with `cp -p` and verifies with `cmp`.
  It never edits `~/.claude.json`. Claude Code itself adds `declinedPlugins`, `pluginUsage` and
  `projects` entries there during runs; these are harmless and can be pruned by hand when no
  Claude session is running.
- **Pi, Amp and OpenCode** never touch real config. Each script hashes
  `~/.pi/agent/settings.json`, `~/.pi/agent/trust.json`, `~/.config/amp/settings.json`,
  `~/.config/opencode/` and `~/.local/share/opencode/opencode.db*` at start and end, and exits
  70 on any change.
- **OpenCode** is started only through a wrapper that refuses to run unless HOME and all four
  `XDG_*` variables point into the fixture. A Phase 0 call without them migrated the user's
  real database.

## Findings that shape the adapters

- Claude Code disable order is fixed: remove the `enabledPlugins` key first, then run
  `claude plugin uninstall --scope user`. With the key still present, uninstall rewrites
  `~/.claude/settings.json` itself.
- Each Claude Code uninstall appends the plugin to `declinedPlugins` in `~/.claude.json`. This
  does not block re-enable.
- No `local` install record was observed for project-level enable, including an interactive
  session. `uninstall --scope local` runs only when such a record exists.
- `claude plugin marketplace add` writes `extraKnownMarketplaces` into user settings.
- Claude Code deduplicates Skills by real path. A Mount link in `~/.claude/skills` that
  resolves to the same library directory as an enabled Collection member hides the prefixed
  copy: only the bare name loads. A different directory with the same name loads beside the
  prefixed copy (Phase 0 1d). Claude Code 2.1.332, isolated HOME, Task 9 gate.
- `claude plugin details <key>` exits 1 with `Plugin "<key>" not found` when the key has no
  effect, and exits 0 listing `Skills (N)  <directory names>` when it loads. 2.1.332.
- A link chain that finally resolves outside the marketplace root is dropped silently by
  Claude Code. `claude plugin validate` does not follow links; use `claude plugin details`.
- Claude Code reads `settings.json` as plain JSON. With a `//` or `/* */` comment or a
  trailing comma, `enabledPlugins` has no effect and `claude plugin details` reports the plugin
  as not found, while the marketplace from `known_marketplaces.json` is still listed. Skills
  Manager refuses to edit such a file and shows the entry to add by hand. Claude Code 2.1.331,
  isolated HOME, each variant checked against a plain-JSON control.
- Pi project entries are ignored silently in untrusted projects.
- Pi reads `settings.json` with `JSON.parse` (a leading BOM is stripped). A comment or a
  trailing comma makes Pi drop the whole file, silently. Skills Manager refuses to edit such a
  file and shows the entry to add by hand. Relative `packages` entries resolve against
  `~/.pi/agent` (user) and `<project>/.pi` (project). Found by the Task 5 gate, Pi 1.5.2.
- Amp project `amp.skills.path` replaces the user value; it does not merge. An empty project
  value (`""`) also replaces it and hides every user path, so Skills Manager keeps an empty
  project value as the user left it and removes the key only when the project value equals the
  user value. Amp reads both the user and the project file as JSONC (comments and trailing
  commas load). The default user file is `~/.config/amp/settings.json` (`amp --help`).
  `amp.skills.disableGlobalAgentsSkills: true` hides `~/.config/agents/skills`, which is the
  canonical directory and Amp's Mount target (114 to 94 skills on the test machine). Found by
  the Task 6 probes, Amp 0.0.1795420841-gc84765.
- OpenCode config `skills` entries beat native directories on the same ID, silently. A
  malformed config file is dropped as a whole with only a log warning.
  OpenCode reads `opencode.json` and `opencode.jsonc` as JSONC, and loads and merges both
  when both exist. Legacy `config.json` is not read. The deprecated
  `"skills": {"paths": [...], "urls": [...]}` form still loads, also when the other file uses
  the array form. `~/` entries are expanded, and a directory entry is scanned recursively, so
  `<collections>/<slug>` loads the same Skills as `<collections>/<slug>/skills`. Even
  `opencode --version` appends to the user's `opencode.log`, so the app runs no `opencode`
  command at all. For a project, OpenCode reads `opencode.json(c)` and
  `.opencode/opencode.json(c)` in every ancestor up to `/`; the walk does not stop at the git
  root. `~/.opencode/opencode.json` loads only for projects under HOME, as one of those
  ancestors. Found by the Task 7 probes, OpenCode 2.4.0.
