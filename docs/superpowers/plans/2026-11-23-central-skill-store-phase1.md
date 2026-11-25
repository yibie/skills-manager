# Central Skill Store v1 — Phase 1 Implementation Plan

> Status: approved by the user on 2026-11-23. Decision P1: users choose imports in a panel.
> Spec: `docs/superpowers/specs/2026-11-23-central-skill-store-design.md`.
> Task 0 evidence is a release gate, not follow-up work.

**Goal:** Skills downloaded in Skills Manager live once in `~/.skills-manager/library/`.
Claude Code, Pi, Amp and OpenCode load enabled Collections by reading Skills Manager's
directories through their own config. Skills Manager writes no link into those harnesses'
skill directories.

**Version:** `2.2.0` (`CFBundleVersion` `220`). This assumes 2.1 Project Bindings ships
first. `Info.plist` currently says `2.0.0`; adjust if the release order changes.

**Architecture:** The library is a second skill root beside canonical. Every Collection
is a directory under `~/.skills-manager/collections/<slug>/`. It holds member symlinks into
the library and is at the same time a Claude Code plugin and a Pi package. A
`NativeHarnessAdapter` per harness writes and reads one config entry per Collection and
scope. The harness config file is the source of truth for state. A new ledger records which
entries Skills Manager wrote, so removal never guesses.

**Tech stack:** Swift 6, SwiftUI, SwiftData, Foundation, macOS 14+, the existing
XcodeGen project. No new dependencies.

**Existing foundations:**

- `CollectionRecord.memberSkillIDs` and `mountedAgentIDs` (intent only).
- `ActivationService.mount/unmount` and `ensureCanonical`
  (`SkillsManager/Services/ActivationService.swift:155`). It returns `skill.canonicalPath`
  when that path exists (`:157-160`), so a library Skill that carries its library path as
  `canonicalPath` is linked in place, not copied.
- `Skill.persistenceID` (`SkillsManager/Models/Skill.swift:103`) builds `path:` IDs from
  `resolvingSymlinksInPath()`. A canonical symlink to a library entry therefore yields the
  same ID as the library entry itself.
- `ProjectBindingService` ChangeSet planning, execution-time revalidation, ledger-backed
  removal, `GitExcludeService`, `GlobalMountReaderImpactPreview`.
- `UniversalAdapter` already sets `canonicalPath` from the resolved directory
  (`SkillsManager/Adapters/UniversalAdapter.swift:113-131`).

## 1. Non-negotiable decisions

### 1.1 Scope

- Native adapters in this phase: Claude Code, Pi, Amp, OpenCode. agy is out (Phase 2).
- Every other harness keeps Mount unchanged.
- v1 adds Skills. It does not hide a harness's native directories (spec §4.4).
- The TUI is unchanged and still installs into canonical. It does not list library Skills
  in v1; README and in-app help say so.
- No "disable a global Collection in one project" in v1, for any harness. Pi supports it
  (Phase 0 2c), Amp and OpenCode do not. One rule for all four keeps the UI honest.
  The Pi mechanism is recorded in the spec for a later phase.

### 1.2 Disk layout and naming

```text
~/.skills-manager/
├── .claude-plugin/marketplace.json
├── library/skills/<name>/          # real directories; managed marker + manifest
├── collections/<slug>/
│   ├── skills/<name> -> ../../../library/skills/<name>
│   ├── .claude-plugin/plugin.json
│   └── package.json
└── backups/<timestamp>/
```

- Member link name is `SymlinkInstaller.sanitize(skill.name)`. OpenCode derives the Skill ID
  from this directory name.
- Two members of one Collection with the same link name and different sources: neither
  wins. Skip both and report the conflict. This is the 2.1 rule for physical collisions.
- Every member link must resolve inside `~/.skills-manager/`. Claude Code drops a member
  that resolves outside, with no error (Phase 0 1h). Materialization refuses such a member
  and reports it.
- `slug` matches `^sm-[a-z0-9-]{1,40}$`. It is created once and never changes. The default is
  `sm-` plus the first 8 hex characters of `CollectionRecord.id`. Uniqueness is enforced in
  code, not with `@Attribute(.unique)`, so that a lightweight migration of existing rows
  cannot fail on duplicate empty values during backfill.

### 1.3 Harness config is the state; a ledger authorizes removal

- `observe()` reads harness config files only. It never reads `installed_plugins.json`,
  `claude plugin list`, or any harness runtime.
- Skills Manager removes or rewrites a config entry only when the ledger has that exact
  entry and the file still contains the value the ledger recorded. Otherwise the entry is
  `Unowned` and is left untouched. This is the config-file counterpart of 2.1 §1.4.
- Every write is previewed. Preview is not execution authority. The file is re-read and
  compared immediately before writing. If it changed, the operation is re-planned.

### 1.4 Config editing

- No JSON re-serialization. A text-range editor changes only the bytes of the edited value
  and keeps key order, comments, whitespace and trailing commas.
- Supported operations, nothing else:
  - set or remove a key inside a top-level object, or inside an object one level below
    (`enabledPlugins.<key>`);
  - append or remove a string element in an array value (`packages`, `skills`);
  - set a string value (`amp.skills.path`).
- If the file cannot be tokenized, or the target has an unexpected type, refuse to write.
  Show the exact entry the user can add by hand. Never fall back to rewriting the file.
- Back up the original bytes to `~/.skills-manager/backups/<timestamp>/` before each write.
  Write atomically.

### 1.5 Never call harness CLIs that start services or install

- Never call `claude plugin install`, `pi install`, or any `opencode` command.
- The only harness CLI calls allowed: `claude plugin marketplace add|list`,
  `claude plugin details`, `claude plugin uninstall --scope user|local` (to clear the install
  record Claude Code writes on its own), and version commands.
- Find `claude` without relying on the GUI app's `PATH`: try the login shell's
  `command -v claude` (`/bin/zsh -lc`), then `~/.local/bin/claude`, `/opt/homebrew/bin/claude`,
  `/usr/local/bin/claude`. If none is found, Claude Code stays in Mount mode and the switch
  explains why.
- `claude plugin marketplace add ~/.skills-manager` changes Claude Code state: it writes
  `extraKnownMarketplaces` into `~/.claude/settings.json` (Task 0). It appears in
  the first enable preview. It is undone with `marketplace remove` when the last native
  Collection for Claude Code is disabled.

### 1.6 Import into the library

- Explicit. Never automatic (D1). The user picks Skills in an Import panel (Task 10).
- Decision P1 (user, 2026-11-23): the user chooses what to import. The app does not refuse
  by provider. It shows each Skill's owner and the consequence, and blocks only the cases
  that would break something.
- **Import moves.** The real directory moves to `library/skills/<name>`. A symlink to the
  library entry is left at the original real path. Any existing link chain (for example
  canonical `hyperframes` -> `~/.claude/skills/hyperframes`) keeps resolving, so harnesses
  that read those directories today see no change.
- A Skill listed through a symlink is resolved first. The real directory is what moves.
- **Warning, importable:** the Skill is owned by another tool (provider `skillsCLI`,
  `openClaw`, or an unmarked directory inside another tool's tree such as the hyperframes
  set installed by `npx hyperframes`). The warning says: that tool's updater may replace
  the back-link with a fresh copy; the library copy then stops updating and a duplicate
  appears. The user decides.
- **Blocked:**
  - provider `plugin` (lives in a harness plugin cache, owned by that harness);
  - not a dedicated directory (a loose `.md` file in a shared skills root);
  - the library already has an entry with the same link name;
  - the real directory is inside `~/.skills-manager/` already;
  - the real directory is inside a project (v1 imports global locations only).
- Rewrite every persisted Skill reference from the old `path:` ID to the new one. The
  persisted fields are `CollectionRecord.memberSkillIDs` (`Models/Collection.swift:11`),
  `SkillRecord.skillID` (`Models/Skill.swift:7`, holds stars and install state) and
  `ManagedProjectLinkRecord.skillID` (`Models/ProjectBinding.swift:76`).
  `SharedStarredState` stores Skill names, not IDs, and needs no change.
  `LegacyMountMigrationService` and Project Binding snapshot types hold IDs only in memory.
  `github:` IDs do not change.
- Existing Mount links and project links keep their target strings, which now point at
  the canonical back-link. Link health compares resolved real paths. A link whose target
  and expected target resolve to the same directory is healthy. It is not
  `Changed externally`.
- Both roots are scanned. Skills are deduplicated by resolved directory. The library root
  decides the Skill shown and its ID.

### 1.7 Delete code that fights the direction

Approved by the user on 2026-11-23: code that conflicts with the central-store direction
is removed, not adapted or kept behind a flag.

- Each task ends with a removal pass over the code it replaces. Example: once Task 2 routes
  new installs to the library, any install path that still writes new Skills into canonical
  is deleted.
- Mount stays. It is still the route for harnesses without a native adapter and for
  Collections with members outside the library. It is not a conflict.
- Removal needs evidence. Before deleting, show that nothing in the remaining direction
  calls the code (grep plus passing tests). Code that serves Mount, Project Binding safety
  or 2.1 upgrade compatibility is not removed.
- SwiftData models and persisted fields are not deleted in this phase. Removing a model
  breaks the lightweight migration from 2.1 stores. Unused fields are left in place and
  listed for a later schema version.
- Every removal is named in the commit's `Rejected` or `Scope-risk` trailer.

## 2. Persistent model

### `CollectionRecord` (modified)

- Add `slug: String = ""`. Backfill on first launch of 2.2: every empty slug gets the default
  from §1.2. Collisions with existing slugs extend the hex prefix.

### `NativeHarnessSettingsRecord` (new)

- `harnessID: String` (unique in code): `claude-code`, `pi`, `amp`, `opencode`.
- `mode: String`: `native` or `mount`. Default `mount`, so 2.1 users see no change on
  upgrade. Only Task 9 switches a harness to `native`.
- Effective route for one Collection on one harness: native only when the harness mode is
  `native` and every member is in the library. Otherwise Mount. The UI shows which route
  each Collection uses.
- `lastObservedVersion: String?`: set by `prepare()`. A version change shows a re-verify
  advisory.
- Amp only: `disableGlobalAgentsSkills: Bool?`, `disableClaudeCodeSkills: Bool?`. `nil` means
  Skills Manager never touched the key.

### `ManagedConfigEntryRecord` (new ledger)

- `id: UUID`, `harnessID`, `scope` (`global` or `project`), `projectID: UUID?`,
  `collectionID: UUID`, `filePath` (absolute), `entryKind` (`objectKey`, `arrayElement`,
  `pathListItem`), `keyPath` (for example `enabledPlugins` / `sm-ab12cd34@skills-manager`),
  `writtenValue` (exact JSON text written), `createdAt`.
- Created only after a successful write. Deleted only after a successful removal, or by the
  existing Force Forget escape hatch.
- Add to `SkillsManagerSchema.current` (`SkillsManager/Models/ProjectBinding.swift:4`).

## 3. Dependency graph

```text
Task 0 evidence (first; gates Task 4)
Task 1 config editor ─┐
Task 2 library root ──┼─ Task 3 materializer ─ Task 4 adapter protocol + Claude Code global
                      │                          ├─ Task 5 Pi
                      │                          ├─ Task 6 Amp
                      │                          └─ Task 7 OpenCode
                      ├─ Task 8 project scope via Project Binding (after 4–7)
                      ├─ Task 9 Mount to native switch (after 4–7)
                      └─ Task 10 Import panel
All tasks ─ Task 11 release
```

Task 0 runs first. If its Claude Code gates fail, Task 4's route changes and the plan
returns to review. Tasks 1 and 2 are independent. Task 4 is the first vertical slice a user
can try: download into the library, put it in a Collection, enable it for Claude Code
globally.

## 4. Implementation tasks

### Task 0: Commit repeatable native-route evidence

**Files:**

- Create: `Tests/Compatibility/NativeSkillRoutes/run-canary.sh`
- Create: `Tests/Compatibility/NativeSkillRoutes/{claude-code,pi,amp,opencode}.sh`
- Create: `SkillsManager/Resources/NativeSkillRouteCompatibility.json`
- Create: `docs/compatibility/native-skill-routes.md`

**Steps:**

- [ ] Port the Phase 0 fixtures (library, collections, symlinks, nonce tokens) from the
      session scratchpad into scripts. Each script backs up every file it touches,
      restores it, and verifies with `cmp`.
- [ ] Use zero-LLM listings where they exist: Claude Code `init` event from
      `claude -p --output-format stream-json` with an invalid model id;
      `claude plugin details`; Pi `DefaultResourceLoader` probe with `PI_OFFLINE=1` and a
      fake agent dir; `amp skill list --json` under `script` with `--settings-file`;
      OpenCode `serve` against scratch XDG dirs plus `GET /api/skill`.
- [ ] OpenCode scripts set all four `XDG_*` variables before any `opencode` call. The Phase 0
      run migrated the user's real database because one call did not.
- [ ] Re-run every Phase 0 row in spec §7.1 and record harness version, date, probe ID and
      verbatim key output.
- [ ] Add two Claude Code gates that Phase 0 did not cover:
  - interactive session (not `-p`): a project-level `enabledPlugins` entry for an
    uninstalled plugin must not prompt to install and must not create a cache copy;
  - enable → disable (with `claude plugin uninstall --scope user`) → enable again: the
    plugin must load again. Check whether uninstall writes `declinedPlugins` in
    `~/.claude.json`, and whether that blocks re-enable.
  - dangling install record: after the first session writes a `user` record with a cache
    path that does not exist, run at least three more sessions and `claude plugin update`.
    No cache copy may appear. Re-run the Amp listing to confirm.
  - record every file `claude plugin uninstall --scope user|local` changes, by hash before
    and after. §1.3 allows only ledger-authorized changes, so each changed file must be
    named in the spec.
- [ ] Record `notRun` honestly when a harness or credential is unavailable.

**Gate:** All four harnesses pass the spec §7.1 rows again. All four new Claude Code gates
pass. If any Claude Code gate fails, Claude Code global enable must use a different route, and
the plan returns to review before Task 4.

**Commit intent:** `Make native skill route claims reproducible`.

### Task 1: Text-preserving config editor

**Files:**

- Create: `SkillsManager/Services/ConfigTextEditor.swift`
- Create: `Tests/SkillsManagerTests/ConfigTextEditorTests.swift`

**Steps:**

- [ ] Tokenizer for JSON plus JSONC (`//` and `/* */` comments, trailing commas). It
      produces value spans; it does not build a tree for re-serialization.
- [ ] Operations from §1.4, each returning new text or a typed refusal
      (`unparseable`, `unexpectedType(path)`, `ambiguousDuplicateKey(path)`).
- [ ] Insert with the indentation of the nearest sibling. Empty file or missing file:
      create `{}` with the entry.
- [ ] Read helpers used by every `observe()`: string at path, string array at path, object
      keys with boolean values at path.
- [ ] Tests: comments and trailing commas preserved byte for byte outside the edited span;
      key order unchanged; duplicate keys refused; nested `enabledPlugins` add and remove;
      array append to empty and non-empty arrays; idempotent repeat; malformed input refused.

**Gate:** Round-trip tests pass on copies of real-world config shapes (Claude Code
`settings.json`, Pi `settings.json`, an OpenCode JSONC file with comments).

**Commit intent:** `Edit harness config without rewriting the user's file`.

### Task 2: Library root beside canonical

**Files:**

- Modify: `SkillsManager/Adapters/AgentRegistry.swift` (add `libraryRoot`,
  `librarySkillsDir`, `collectionsRoot`)
- Modify: `SkillsManager/Adapters/UniversalAdapter.swift` (scan library root)
- Modify: `SkillsManager/Adapters/ClaudeCodeAdapter.swift` (exclude `skills-manager`
  marketplace entries under `~/.claude/plugins/cache`)
- Modify: `SkillsManager/Services/InstallService.swift` (new installs go to the library)
- Modify: `SkillsManager/Services/SkillStore.swift`
- Test: `SkillIdentityTests`, `UpdateSafetyTests`, new `LibraryRootTests`

**Steps:**

- [ ] A Skill found under the library root gets `canonicalPath` = its library directory, so
      `ActivationService.ensureCanonical` returns it and Mount links point at the library.
- [ ] Do not scan `~/.skills-manager/collections/`. Members are links into the library and
      would duplicate every Skill.
- [ ] `InstallService.install` and `update` target the library. Existing canonical installs
      still update in place.
- [ ] Skill detail shows the root (`Library` or `Canonical`).
- [ ] Tests: install lands in the library; a library Skill mounted to a non-native harness
      links to the library path; a plugin cache entry from the `skills-manager` marketplace
      never appears in the Library list.

**Gate:** Existing Mount and Project Binding tests pass unchanged.

**Commit intent:** `Install new Skills into Skills Manager's own library`.

### Task 3: Collection materializer

**Files:**

- Create: `SkillsManager/Services/CollectionMaterializer.swift`
- Modify: `SkillsManager/Models/Collection.swift` (`slug`)
- Modify: `SkillsManager/SkillsManagerApp.swift` (slug backfill)
- Test: new `CollectionMaterializerTests`, `UpgradeCompatibilityTests`

**Steps:**

- [ ] Write `collections/<slug>/.claude-plugin/plugin.json`
      (`name` = slug, `version`, `metadata.managed-by: skills-manager`) and `package.json`
      (`name` = slug, `pi.skills: ["./skills"]`, `skillsManager.managed: true`).
- [ ] Rewrite `marketplace.json` as a whole. Skills Manager owns this file; it lists every
      Collection plugin with a relative `source`.
- [ ] Reconcile member links: add missing, remove links Skills Manager created that are no
      longer members, refuse members outside the library (§1.2), report name collisions.
- [ ] Never touch a non-link entry in `skills/`.
- [ ] Health check: compare members against `claude plugin details <slug>@skills-manager`
      when Claude Code is in native mode. A mismatch is yellow.
- [ ] Rename a Collection: `name` changes, slug and directory do not.
- [ ] Delete a Collection: preview every adapter entry that refers to it, remove ledger-owned
      entries, then remove the directory.
- [ ] Tests: slug backfill on a v2.1 store; slug collision; member add/remove only changes
      links; outside-library member refused; manifest content.

**Gate:** `claude plugin validate ~/.skills-manager` passes on a generated tree in a test
home.

**Commit intent:** `Materialize each Collection as a directory harnesses can load`.

### Task 4: Adapter protocol and Claude Code global enable

**Files:**

- Create: `SkillsManager/Services/NativeHarness/NativeHarnessAdapter.swift`
- Create: `SkillsManager/Services/NativeHarness/ClaudeCodeNativeAdapter.swift`
- Create: `SkillsManager/Models/NativeHarness.swift` (records from §2)
- Modify: `SkillsManager/Models/ProjectBinding.swift` (`SkillsManagerSchema.current`)
- Modify: `SkillsManager/Views/CollectionDetailView.swift`, `ControlCenterView.swift`
- Test: new `NativeHarnessAdapterTests`, `ClaudeCodeNativeAdapterTests`

**Steps:**

- [ ] Protocol: `prepare()`, `plan(enable|disable, collection, scope) -> NativeConfigChange`,
      `execute(change)`, `observe(scope) -> NativeObservation`. `plan` is pure; `execute`
      re-reads and compares the file first.
- [ ] `prepare()`: find `claude`; record its version; register the marketplace with
      `claude plugin marketplace add ~/.skills-manager` if `marketplace list` lacks it.
- [ ] Global enable: `enabledPlugins.<slug>@skills-manager = true` in
      `~/.claude/settings.json`. Global disable: remove the ledger-owned key, then run
      `claude plugin uninstall <slug>@skills-manager --scope user` to clear the record
      Claude Code wrote on its own. A failing uninstall is reported, not fatal.
      The order is required: if the key is still present, `uninstall` edits
      `~/.claude/settings.json` itself (Task 0 G4). Each `uninstall` appends
      `<slug>@skills-manager` to `declinedPlugins` in `~/.claude.json`; this does not block
      re-enable (Task 0 G2) and the app never edits that file.
- [ ] `observe()`: user-level `enabledPlugins` only. Unknown keys for the `skills-manager`
      marketplace are shown as `Unowned`.
- [ ] Mount toggle in the UI: for a native-mode harness, the Agent toggle on a Collection
      calls the adapter instead of `ActivationService.mount`. `mountedAgentIDs` still
      records intent. Status is green when intent and observation agree, yellow otherwise.
- [ ] Enabling is refused while any member is outside the library. The preview lists those
      members and opens the Import panel (Task 10) with them preselected.
- [ ] Tests: plan/execute/observe round trip in a fake home; concurrent edit between plan
      and execute triggers re-plan; unowned key never removed.

**Gate:** In a real test home, a downloaded Skill in an enabled Collection appears as
`<slug>:<skill>` in Claude Code's `init` event, and no cache copy is created.

**Commit intent:** `Enable Collections in Claude Code without copying Skills`.

### Task 5: Pi adapter

**Files:**

- Create: `SkillsManager/Services/NativeHarness/PiNativeAdapter.swift`
- Test: new `PiNativeAdapterTests`

**Steps:**

- [ ] Global: append the absolute Collection path to `packages` in
      `~/.pi/agent/settings.json`.
- [ ] Project enable: append the same string to project `.pi/settings.json` `packages`.
      No project disable of a global Collection in v1 (§1.1).
- [ ] `observe()`: match `packages` entries by resolved real path.
- [ ] Read `~/.pi/agent/trust.json` (read-only). An untrusted project shows
      `Configured, not active: project not trusted in Pi`. Never write trust.
- [ ] Tests: absolute and `~` entries both observed; a user-written object-form entry is
      observed as `Unowned`; untrusted state.

**Gate:** The Pi probe from Task 0 lists the Skill after `execute`.

**Commit intent:** `Enable Collections in Pi through its package list`.

### Task 6: Amp adapter

**Files:**

- Create: `SkillsManager/Services/NativeHarness/AmpNativeAdapter.swift`
- Test: new `AmpNativeAdapterTests`

**Steps:**

- [ ] Global: add `<root>/collections/<slug>/skills` to the colon list in
      `amp.skills.path` in `~/.config/amp/settings.json`. Keep entries Skills Manager did
      not write, in their order.
- [ ] Project: `.amp/settings.json` `amp.skills.path` replaces the user value. The project
      value is therefore the full list: user entries plus project Collections.
- [ ] A change to the global list re-plans every bound project that has a project value.
      All affected files appear in one preview. Nothing is rewritten silently.
- [ ] The ledger records each path item (`pathListItem`), not the whole string.
- [ ] Settings toggles for `amp.skills.disableGlobalAgentsSkills` and
      `disableClaudeCodeSkills`, off by default, with the consequence spelled out (D3).
- [ ] Tests: list merge keeps foreign items; global change fans out to projects in one
      ChangeSet; project value missing means user value applies.

**Gate:** `amp skill list --json` with `--settings-file` lists the Skill as `custom-path`.

**Commit intent:** `Enable Collections in Amp through its skill path list`.

### Task 7: OpenCode adapter

**Files:**

- Create: `SkillsManager/Services/NativeHarness/OpenCodeNativeAdapter.swift`
- Test: new `OpenCodeNativeAdapterTests`

**Steps:**

- [ ] Global: append `<root>/collections/<slug>/skills` to `skills` in
      `~/.config/opencode/opencode.json`, or in `opencode.jsonc` when only that file exists.
      Never create a second file beside an existing one.
- [ ] Project: the same in the project's `opencode.json(c)`. No project disable of a
      global Collection in v1; the UI says this harness cannot subtract.
- [ ] `observe()`: union of global files, every `opencode.json(c)` and
      `.opencode/opencode.json(c)` from the project up to `/`, and the file named by
      `OPENCODE_CONFIG` if the app can see it. Accept the deprecated `{paths,urls}` form.
- [ ] Never run `opencode`. Version is `unknown`: the Task 7 probes found that even
      `--version` writes to the user's `opencode.log`.
- [ ] Tests: JSONC with comments; deprecated form observed; ancestor config observed;
      refusal when `skills` is neither an array nor the `{paths}` object. (Corrected by the
      Task 7 probes: OpenCode loads both files even when one uses the array form and the
      other the `{paths}` form, so mixed types are not a conflict. Enable appends to
      `skills.paths` when the target file uses that form.)

**Gate:** OpenCode `GET /api/skill` (Task 0 script) lists the Skill.

**Commit intent:** `Enable Collections in OpenCode through its skills array`.

### Task 8: Project scope through Project Binding

**Files:**

- Modify: `SkillsManager/Services/ProjectBindingService.swift`
- Modify: `SkillsManager/Services/ProjectBindingCompatibility.swift`
- Modify: `SkillsManager/Views/ProjectSkillsView.swift`
- Test: `ProjectBindingChangeSetTests`, `ProjectBindingExecutionTests`,
  `ProjectBindingLifecycleTests`

**Steps:**

- [ ] Add a destination kind `nativeConfig(harnessID)` beside the existing physical
      Destinations. `destinationIDs` stores `native:<harnessID>`.
- [ ] `ProjectBindingChangeSet` gains config operations
      (`NativeConfigChange` add/remove) next to link create/remove.
- [ ] Claude Code project entries go to `.claude/settings.local.json`.
- [ ] Preview lists each config file, whether Git tracks it, and the absolute paths it will
      contain. Add a Git exclusion through `GitExcludeService` only for config files that
      Skills Manager creates. Never add one for a file that already existed.
- [ ] Unbind, Collection delete, Forget Missing Binding: remove ledger-owned config
      entries with the same execution-time checks as links. For Claude Code, also run
      `claude plugin uninstall --scope local` from the project directory, but only when
      `installed_plugins.json` holds a `local` record for that project. Task 0 saw none, and
      an uninstall without a record fails with `not installed in local scope`.
- [ ] Tests: bind/unbind round trip per adapter; changed file between preview and execute;
      unowned entry left alone; Amp project file includes the global list.

**Gate:** All existing Project Binding tests pass; new config-target tests pass.

**Commit intent:** `Bind Collections to projects through harness config`.

### Task 9: Switch an agent from Mount to native

**Files:**

- Create: `SkillsManager/Services/NativeHarness/MountToNativeSwitch.swift`
- Modify: `SkillsManager/Views/ContentView.swift` (settings entry and preview sheet)
- Test: new `MountToNativeSwitchTests`

**Steps:**

- [ ] Per harness, the switch plans: native enable for every Collection whose intent
      includes that harness, then removal of the old Mount links for the same Skills.
- [ ] Link removal goes through `GlobalMountReaderImpactPreview`. The preview names every
      other harness that reads the same directory and the Skills it would lose
      (`~/.claude/skills` is read by Amp, OpenCode and Cursor).
- [ ] The user may keep the old links. The status then shows the known duplicate in Claude
      Code (bare name plus prefixed name).
- [ ] Switching back to Mount removes ledger-owned config entries and re-creates links.
- [ ] Collections with members outside the library stay on Mount for that harness and are
      listed.
- [ ] Warn when one Skill belongs to several Collections enabled for Claude Code: only one
      prefixed copy loads, and the prefix depends on which are enabled (Phase 0 1c).

**Gate:** In a test home, after the switch each Skill appears once in Claude Code, and the
preview listed every affected reader before anything was removed.

**Commit intent:** `Move an agent from links to native loading with its impact shown`.

### Task 10: Import panel

**Files:**

- Create: `SkillsManager/Services/LibraryImportService.swift`
- Create: `SkillsManager/Views/ImportSkillsSheet.swift`
- Modify: `SkillsManager/Views/ContentView.swift` (toolbar `Import Skills…`)
- Modify: `SkillsManager/Views/SkillDetailView.swift` (`Import to Library` for one Skill)
- Test: new `LibraryImportTests`

**Steps:**

- [ ] Entry points: toolbar `Import Skills…`; `Import to Library` in Skill detail; the
      Collection enable preview (members preselected).
- [ ] Candidates: every scanned Skill whose real directory is outside the library, grouped
      by location (canonical, `~/.claude/skills`, `~/.agents/skills`, other agent roots).
      `Choose Folder…` (`NSOpenPanel`) adds Skills from any folder.
- [ ] Each row: checkbox (default off), name, location, owner, real path, state
      (`Ready`, `Warning` with the §1.6 text, `Blocked` with the reason). Filter and
      `Select all Ready`.
- [ ] `Import` opens a preview: each move, each back-link, each Collection rematerialized,
      each persisted reference rewritten. Execution re-checks every row first; a row that
      changed since preview is skipped and reported.
- [ ] Per Skill, one unit: move, back-link, rewrite references (§1.6) in one SwiftData
      save. If any step fails, move the directory back and remove the back-link. Other
      rows continue. The result lists imported, skipped and failed rows.
- [ ] Re-run materialization for every Collection that contains an imported Skill.
- [ ] Tests: move and back-link for a direct directory and for a link chain; IDs rewritten in
      Collections, `SkillRecord` and the ledger; existing Mount and project links stay
      healthy; every Blocked reason; Warning rows import only when selected; rollback on
      save failure; row changed between preview and execute is skipped; library and
      back-link scanned as one Skill.

**Gate:** An imported Skill keeps its Collection membership and star, and still appears in
every harness that saw it before. Every existing Mount link and project link keeps its
status after import, with no new drift or `Changed externally` state.

**Commit intent:** `Let users choose which Skills move into the library`.

### Task 11: Verification, docs, version, release

**Steps:**

- [ ] Full test suite, static analysis, migration from a real 2.1 store.
- [ ] Re-run Task 0 scripts on the release candidate and commit results.
- [ ] Real-window check: enable, disable, project bind, switch, migrate for each harness.
- [ ] Update `README`, in-app help, localization (English fallback, Simplified Chinese).
- [ ] Fix the two registry paths from spec §11 only if Task 0 confirms them; otherwise keep
      them as tracked follow-ups.
- [ ] Bump version; signed and notarized build.

**Commit intent:** `Ship the central skill store for four harnesses`.

## 5. Definition of Done

- [ ] New installs land in `~/.skills-manager/library/skills/`.
- [ ] Upgrading from 2.1 changes nothing until the user switches a harness to native.
- [ ] Claude Code, Pi, Amp, OpenCode load enabled Collections from
      `~/.skills-manager/collections/` with no link written into their skill directories.
- [ ] No `claude plugin install`, `pi install` or `opencode` invocation exists in the code.
- [ ] Config writes keep every byte outside the edited span; malformed files are refused.
- [ ] Every config entry removal is backed by the ledger and an execution-time re-read.
- [ ] State comes from harness config files; unowned entries are shown and never removed.
- [ ] Amp project files carry the full list and are re-planned with global changes in one
      preview.
- [ ] Pi untrusted projects show `Configured, not active`.
- [ ] Mount-to-native switching shows reader impact before removing any link.
- [ ] Import moves only Skills the user selected, rewrites every persisted reference, and
      blocks plugin-cache, loose-file and name-conflict cases.
- [ ] Task 0 evidence is committed and re-run on the release candidate.
- [ ] No new dependency, no TUI change, no `skm` CLI.

## 6. Commit discipline

Follow the Lore protocol used in the 2.1 plan: intent-first subject, rationale, and
`Constraint`, `Rejected`, `Confidence`, `Scope-risk`, `Directive`, `Tested`, `Not-tested`
trailers. Never include the pre-existing Xcode scheme change or `output/` artifacts.
