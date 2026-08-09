# Skills Manager 2.1 Project Bindings — Final Implementation Plan

> Status: final implementation plan. Phase 0 evidence and the shared-destination
> unmount fix are release gates, not optional follow-up work.

**Goal:** Complete the product loop as `Library → Collection → Agent Mount / Project Binding`
without claiming that a symlink proves an Agent actually invoked a Skill.

**Version:** `2.1.0` (`CFBundleVersion` `210`).

**Architecture:** A Project Binding targets a physical project Skill Destination, not an
exclusive Agent. SwiftData stores project identity, Collection-to-Destination intent, and
the minimum provenance needed to authorize deletion. The filesystem remains the source of
truth for link state. Reader behavior comes from a versioned compatibility matrix backed by
repeatable Canary evidence.

**Tech stack:** Swift 6, SwiftUI, SwiftData, Foundation/FileManager, macOS 14+, existing
Xcode/XcodeGen project. No new dependencies.

**Existing foundations:**

- `CollectionRecord.memberSkillIDs` already stores stable Skill references.
- `CollectionRecord.mountedAgentIDs` remains global Agent Mount intent.
- `ActivationService` already performs guarded link creation/removal and read-only probes.
- `ProjectScanner` and `ProjectSkillsView` already provide the current-project surface.
- English remains the development/fallback language; Simplified Chinese remains localized.

## 1. Non-negotiable decisions

These rules are the compact decision ledger for the 49 reviewed objections. A task may not
silently reinterpret them.

### 1.1 Destination and Reader are different objects

```text
Collection
    ↓ bind
Project Skill Destination (physical path)
    ↓ may be discovered by
Reader Surface(s) (Claude Code CLI, Codex CLI, ...)
```

- Project Bindings persist `destinationIDs`, never `agentIDs`.
- A Destination is admitted only when an official source identifies it as a project-level
  `SKILL.md` location and a repeatable external-symlink Canary succeeds.
- Reader support is certified per Surface. CLI and IDE are separate Surfaces.
- Stable 2.1 begins with only these candidate edges:

  | Reader Surface | Project Destination | Release condition |
  | --- | --- | --- |
  | Claude Code CLI | `.claude/skills` | Phase 0 three-scenario Canary passes |
  | Codex CLI | `.agents/skills` | `codex exec` three-scenario Canary passes and evidence is committed |

- `.github/skills`, `.gemini/skills`, `.opencode/skills`, `.qwen/skills`, and
  `.cursor/skills` remain candidates. They do not enter Stable UI until their own Reader ×
  Destination edge passes.
- Claude Code does not read `.agents/skills` in the 2.1 matrix.
- Cursor IDE, Cursor CLI, and every other GUI/CLI surface require separate certification.

### 1.2 Compatibility evidence is versioned, sparse, and positive

Each matrix edge records one documentation claim and its concrete validation runs:

```text
readerID
surface
destinationID
purpose                         // stableQualification or migrationImpact
documentation
  sourceURL
  section
  verifiedAt
  verbatimEvidence
  minimumCapabilityVersion? // only when this exact evidence ties the feature to a version
validations[]
  readerVersion
  testedAt
  probeID
  scenarios[]
    scenarioID
    symlinkResult
    discoveryBehavior
    invocationBehavior
    invocation
    verbatimOutput
```

Rules:

- Claude project-skill symlink support has `minimumCapabilityVersion = nil`.
- The Claude `v2.1.203` note belongs to nested-skill qualified-name behavior, not the
  following symlink paragraph.
- Never infer a minimum from a nearby release note, the first observed working version, or a
  Canary run.
- Below an explicit minimum is `Unsupported`. With no minimum, that hard gate does not
  exist.
- `validatedVersions` is derived from successful committed validation runs; it is not a
  second manually maintained list. An exact match is `Validated`.
- Every other installed version is `Allowed · Not revalidated`; an unreadable version is
  `Version unknown`.
- `Allowed · Not revalidated` is an advisory, not a permanent yellow warning and not a
  `needs attention` item.
- Re-run Stable edges before every Skills Manager release, after a relevant upstream change,
  and when a compatibility issue is reported. Do not add a background monitoring service.

### 1.3 Link state and Reader outcome remain separate

Filesystem state:

- `Linked`
- `Partial`
- `Missing link`
- `Stale managed link`
- `Name conflict`
- `Changed externally`
- `Access denied`

Reader outcome uses Reader-specific facts:

- Claude: `Same source at another scope`, `Shadowed by personal/enterprise definition`,
  `No known conflict`, or `Environment not fully verifiable`.
- Codex: `Coexisting duplicate`, `Invocation selection unverified`, `No known conflict`, or
  `Environment not fully verifiable`.
- Do not implement a universal priority engine or a generic `Ambiguous` state.
- Only filesystem state may say `Up to date`. Reader outcome must not say that an Agent is
  definitely using the project Skill.

Same-name scope matrix:

| Reader | Same canonical source | Different canonical source |
| --- | --- | --- |
| Claude Code | Allowed; Claude documents same-target deduplication | Link may be created; report project definition shadowed |
| Codex | `Coexisting duplicate · invocation selection unverified` advisory | Link may be created; actionable coexisting conflict |

Project-to-project collisions are different: if two Collections expect the same physical
link name in the same Destination but point at different canonical sources, neither wins and
that link is not written.

### 1.4 Safe deletion requires provenance, not path-prefix guessing

- Project link ownership is recorded only after a successful create.
- Automatic and ledger-managed deletion is authorized only when the ledger contains the
  exact link, `lstat` still says symlink, `readlink` still equals `lastWrittenTargetPath`, the
  link is inside the verified Binding Root/Destination, and the current expected graph has
  no remaining reference.
- Dangling symlinks remain inspectable through raw `readlink`; target existence is not
  required.
- A canonical-looking link without a ledger entry is `Unowned canonical link`. Automatic
  cleanup must not delete it.
- An unowned same-target link may satisfy the expected filesystem state, but Bind does not
  adopt it and Unbind leaves it untouched.
- Removing an unowned canonical link is a separate `Remove selected unowned link` action,
  never part of automatic Clean Stale. Its preview names the exact path and raw target; at
  execution, `lstat`/`readlink`, verified-Destination containment, and current-Library target
  containment must all still match or the item is skipped.
- Preview is not execution authority. Every removal and every Git exclude edit is rechecked
  immediately before execution.

### 1.5 Explicit operations only

- Probe never repairs links or Git exclude state.
- Bind, Reapply, Unbind, batch cleanup, Collection deletion, and Library Skill deletion all
  produce one previewable `ProjectBindingChangeSet` before writing.
- A physical conflict skips the affected Skill; safe members may still succeed.
- Reader conflicts do not block safe link creation. They remain visible outcomes.
- No automatic Relink. Use Unbind → cleanup → new Bind, or Forget Missing Binding → new Bind.
- No automatic Git initialization, `.gitignore` edit, `core.excludesFile` edit,
  `extensions.worktreeConfig` edit, or per-member global-Mount override.

## 2. Persistent model and lifecycle

Add three SwiftData records. Use UUID foreign keys and explicit lifecycle operations; do not
use SwiftData cascade deletion to imply filesystem cleanup.

### `BoundProjectRecord`

```text
id: UUID
path: String                       // locator and display value, not global identity
volumeIdentifier: String?
fileResourceIdentifier: String?
manageGitExclude: Bool             // one Project-level policy
createdAt: Date
```

Keep it while any Binding or managed-link ledger remains. On every mutating operation,
re-open the path and compare volume/file identity. Do not Unicode-normalize or case-fold a
missing path in an attempt to find a replacement.

### `ProjectCollectionBindingRecord`

```text
id: UUID
projectID: UUID
collectionID: UUID
destinationIDs: [String]
createdAt: Date
```

This is user intent. Delete it only after cleanup succeeds, or after an explicit Force
Forget. Missing Collection/Project references become diagnostics, not silent cascades.

### `ManagedProjectLinkRecord`

```text
id: UUID
projectID: UUID
destinationID: String
skillID: String
linkPath: String
lastWrittenTargetPath: String
cleanupState: String               // active or unresolved
createdAt: Date
```

The ledger belongs to the Project and physical link, not one Collection, because multiple
Bindings may share it. Do not persist a reference count; derive references from all current
Bindings every time.

### Existing `CollectionRecord`

- Remove the unused `projectPaths` field in 2.1.
- Do not convert legacy `projectPaths` into Bindings: it never contained Destination data.
- Keep `memberSkillIDs` and `mountedAgentIDs` semantics unchanged.
- Treat the released v2.0 on-disk store as the migration authority. Try the smallest
  lightweight migration against that fixture first; introduce frozen `VersionedSchema` and
  `SchemaMigrationPlan` types only if the real upgrade proves they are required. This is the
  final evidence-driven ruling for issue 27.

### Force Forget escape hatch

If accessible cleanup fails, the default remains abort-and-retry. A secondary destructive
action may remove intent while leaving `ManagedProjectLinkRecord.cleanupState = unresolved`.
The user can later Retry or Dismiss the debt. Dismiss removes only the ledger after a second
confirmation; it never touches disk.

## 3. Identity, roots, and conflict keys

- Git Project Root must equal the current worktree Git top level.
- A selected repository subdirectory redirects the user to choose the repository root; do
  not silently rewrite their selection.
- A Git submodule with its own Git root is a separate Project.
- Non-Git Binding Roots may not be ancestors/descendants of another Bound Project.
- Revalidate root identity and Git scope before Probe, Reapply, Unbind, cleanup, and exclude
  changes.
- Non-Git → `git init` at the same root remains a valid Binding and changes Git exclude state
  to `Needs apply`; it performs no automatic write.
- Becoming a child of another Git root is `Binding root scope changed` and blocks writes.
- A replaced directory is `Project replaced` and blocks writes.
- Git → non-Git keeps link management available and makes Git exclude unavailable.
- Distinguish filesystem failures: `ENOENT`/`ENOTDIR` = not found;
  `EACCES`/`EPERM` = access denied; missing remembered volume = volume unavailable; other
  failures = project unavailable.
- The app remains non-sandboxed in 2.1; do not introduce security-scoped bookmarks.

Expected-link graph key:

```text
(BoundProjectRecord.id, physical Destination identity, SymlinkInstaller.sanitize(skill.name))
```

Value:

```text
canonical skillID/source + all referencing Binding IDs
```

Use the exact sanitizer output. Do not add NFC/NFD normalization or unconditional case
folding. Preview and execution both ask the actual filesystem whether the exact target exists.

## 4. Dependency graph

```text
Phase 0 compatibility evidence ───────────────┐
                                              ├─> Stable Project Binding UI
Task 1 shared-destination Mount fix (#45) ────┤
                                              └─> Codex global Mount migration

Real v2.0 store fixture -> 2.1 persistence -> expected graph -> ChangeSet executor
                                                        -> Git exclude/worktree
                                                        -> lifecycle/batch operations
                                                        -> UI + real-window gate
```

Phase 0 and Task 1 may proceed in parallel. Codex global migration requires both. Persistence
work starts only after the real v2.0 fixture exists.

## 5. Implementation tasks

### Task 0: Commit repeatable Compatibility Canary evidence

**Files:**

- Create: `Tests/Compatibility/ProjectSkillReaders/run-canary.sh`
- Create: `Tests/Compatibility/ProjectSkillReaders/claude-code-cli.sh`
- Create: `Tests/Compatibility/ProjectSkillReaders/codex-cli.sh`
- Create: `SkillsManager/Resources/ProjectBindingCompatibility.json`
- Create: `docs/compatibility/project-bindings.md`

**Steps:**

- [ ] Create an external temporary Library Skill with a random name and nonce.
- [ ] Create a directory symlink in the exact project Destination.
- [ ] Fully quit Skills Manager; launch the real Reader Surface.
- [ ] Invoke the Skill explicitly and assert that the returned nonce existed only in
      `SKILL.md`.
- [ ] Run three sparse scenarios per Stable edge: unique name; USER/project same canonical
      source; USER/project same name with different source.
- [ ] Keep Claude and Codex runner semantics separate (`/name` vs `$name`, version commands,
      headless invocation, output parsing, timeout).
- [ ] Re-run and commit Claude Code CLI results. The prior review did not execute the full
      three-scenario Claude matrix.
- [ ] Re-run or exactly reproduce Codex CLI `0.147.0`; archive the prior nonce result with
      source URL, section, checked date, tested date, probe ID, and verbatim result. The
      conversation itself is not evidence storage.
- [ ] Run a separate migration-impact Canary for Codex CLI at legacy
      `~/.codex/skills`: legacy-only, canonical-user + legacy same source, and
      canonical-user + legacy different source. Record whether the legacy root is read and
      whether using both roots creates duplicate discovery or unverified invocation
      selection.
- [ ] Mark legacy-root results as `migrationImpact`, never as a Stable project Destination.
      If the Reader/version cannot be exercised, record `not run`; Task 9 must then preserve
      legacy links and report unknown impact.
- [ ] Record `minimumCapabilityVersion: null` for Claude symlink support.
- [ ] Make the app resource the single runtime matrix. The Markdown page explains how to
      rerun it; it must not duplicate machine-readable results.
- [ ] Keep credential-dependent qualification outside ordinary unit tests and record
      `not run`, never a fabricated pass, when a Reader is unavailable.

**Gate:** Both Stable unique-name edges pass. Same/different-source outcomes and the Codex
legacy-root migration scenarios are recorded, not guessed. Candidate and migration-only
Destinations remain absent from Stable UI.

**Commit intent:** `Make Project Binding compatibility claims reproducible`.

### Task 1: Fix global Mount reference protection by physical Destination

**Files:**

- Modify: `SkillsManager/Services/CollectionSupport.swift`
- Modify: `SkillsManager/Views/ContentView.swift`
- Modify: `SkillsManager/Services/ActivationService.swift` (shared-reference wording only)
- Modify: `Tests/SkillsManagerTests/CollectionSupportTests.swift`
- Modify: `Tests/SkillsManagerTests/ActivationServiceTests.swift`

**Steps:**

- [ ] Replace same-`agentID` protection with a scan of every remaining global Mount intent
      edge `(collectionID, mountedAgentID)` whose resolved physical directory equals the
      directory being changed.
- [ ] Exclude only the one intent edge being removed, not the entire Collection.
- [ ] Reuse `resolvingSymlinksInPath().standardizedFileURL.path`; do not persist a
      Destination refcount.
- [ ] Preserve global UI/status keys by Agent ID; only deletion authorization changes.
- [ ] Keep the low-level `ActivationService.unmount` behavior unchanged.
- [ ] Update the reason string from “same Agent” to “same target directory”.

**Regression cases:**

- [ ] Same Collection mounted to Cline + Warp: unmounting one preserves the shared link.
- [ ] Different Collections mounted to Amp + Kimi/Replit: removing one preserves references.
- [ ] The last reference removes the link.
- [ ] Different physical directories remain independent.
- [ ] Imported aliases resolving to one directory share protection.
- [ ] Collection delete-with-unmount uses the same protection.
- [ ] Real directories and unowned links are never removed.

**Gate:** This task passes before any Codex global Destination change.

**Commit intent:** `Prevent one Agent intent from deleting another Agent's shared mount`.

### Task 2: Freeze the real v2.0 persistence contract

**Files:**

- Create: `Tests/Fixtures/Upgrade/v2.0.0/SkillsManager.sqlite`
- Create: `Tests/Fixtures/Upgrade/v2.0.0/manifest.json`
- Create: `scripts/create-v2-upgrade-fixture.sh`
- Modify: `Tests/SkillsManagerTests/UpgradeCompatibilityTests.swift`

**Steps:**

- [ ] Generate the fixture from the released `v2.0.0` tag/commit, not from hand-written 2.1
      model classes.
- [ ] Persist Skills, Collections, member IDs, global Mount intents, and a deliberately
      non-empty legacy `projectPaths` value.
- [ ] Checkpoint WAL; store tag, commit SHA, app version, generation environment, expected
      rows, and SHA-256 in the manifest.
- [ ] Verify fixture hash, copy it to a temporary directory, open the copy with 2.1, then
      close/reopen and round-trip new records.
- [ ] First try the smallest real migration. Introduce `VersionedSchema` and
      `SchemaMigrationPlan` only if the real fixture proves lightweight migration fails.
- [ ] If frozen V2 types become necessary, place them under
      `SkillsManager/Persistence/Schemas/V2_0/` and guard them with the fixture hash test.

**Gate:** v2.0 UUIDs, members, stars, install state, and global Mount intent survive; legacy
`projectPaths` does not create guessed Bindings; all three new record tables are empty and
writable.

**Commit intent:** `Make the released 2.0 store the upgrade contract`.

### Task 3: Add Project Binding persistence and project identity checks

**Files:**

- Create: `SkillsManager/Models/ProjectBinding.swift`
- Create: `SkillsManager/Services/BoundProjectSupport.swift`
- Modify: `SkillsManager/Models/Collection.swift`
- Modify: `SkillsManager/SkillsManagerApp.swift`
- Create: `Tests/SkillsManagerTests/ProjectBindingPersistenceTests.swift`
- Create: `Tests/SkillsManagerTests/BoundProjectSupportTests.swift`

**Steps:**

- [ ] Add the three records from section 2 and register them in the schema.
- [ ] Remove `CollectionRecord.projectPaths` without conversion.
- [ ] Resolve Git top level and `git worktree list --porcelain` using `Process` with bounded
      output/timeout; preserve command errors as state.
- [ ] Capture volume and file resource identifiers at Bind time.
- [ ] Implement read-only root validation with explicit not-found/access-denied/volume-
      unavailable/replaced/scope-changed states.
- [ ] Reject overlapping non-Git roots and non-top-level Git roots.
- [ ] Do not persist derived status, Reader results, current Git root, member lists, or
      refcounts.

**Gate:** persistence round-trips; root transition tests cover `git init`, parent Git root,
replacement, Git removal, submodule, multiple registered worktrees, and permission errors.

**Commit intent:** `Preserve Project Binding intent without confusing paths for identity`.

### Task 4: Define Destinations, Reader rules, and runtime evidence lookup

**Files:**

- Create: `SkillsManager/Services/ProjectBindingCompatibility.swift`
- Create: `SkillsManager/Services/ReaderAssessmentService.swift`
- Modify: `SkillsManager/Adapters/AgentRegistry.swift`
- Create: `Tests/SkillsManagerTests/ProjectBindingCompatibilityTests.swift`
- Create: `Tests/SkillsManagerTests/ReaderAssessmentTests.swift`

**Steps:**

- [ ] Parse the bundled compatibility resource with a strict schema and fail closed for
      unknown/malformed edges.
- [ ] Expose only Destination IDs from Stable, Canary-passed edges.
- [ ] Resolve project paths from Destination definitions; never use an Agent display name as
      a filesystem identity.
- [ ] Detect installed Reader versions without changing their configuration.
- [ ] Implement exact validated-version matching and optional explicit-minimum handling.
- [ ] Implement only Claude and Codex Reader-specific duplicate rules proven in Phase 0.
- [ ] Inspect readable Claude personal/enterprise and Codex user/admin scopes named by the
      compatibility evidence. If a scope cannot be verified, report that limitation rather
      than treating the scan as complete.
- [ ] If a project `.claude/commands` entry shares the Skill invocation name, show a neutral
      compatibility note that the Skill wins; do not block the link or count it as
      `needs attention`.
- [ ] Do not add bundled-name snapshots, HTML scraping, binary extraction, or a general
      precedence engine.

**Gate:** tests prove Claude ignores `.agents/skills`, Codex uses `.agents/skills`, unsupported
candidates and migration-only roots remain hidden, a same-name `.claude/commands` entry
produces the compatibility note, and an unvalidated installed version produces a neutral
advisory.

**Commit intent:** `Separate physical Destinations from versioned Reader evidence`.

### Task 5: Build the complete expected graph and pure ChangeSet planner

**Files:**

- Create: `SkillsManager/Services/ProjectBindingService.swift`
- Create: `Tests/SkillsManagerTests/ProjectBindingGraphTests.swift`
- Create: `Tests/SkillsManagerTests/ProjectBindingChangeSetTests.swift`

**ChangeSet shape:**

```text
linksToCreate
linksToRemove
linksToRetarget
excludeEntriesToAdd
excludeEntriesToRemove
conflicts
unavailableProjects
unresolvedOwnedLinks
readerOutcomes
```

**Steps:**

- [ ] Expand every Project Binding through current Collection members and current Library
      Skills; missing records remain diagnostics.
- [ ] Key links by Project UUID + verified physical Destination + exact sanitized name.
- [ ] Coalesce same-source references into one physical link with all Binding IDs.
- [ ] Report different-source Project-link collisions for every involved Binding; choose no
      winner and write no conflicting link.
- [ ] Probe actual objects using `lstat`/`readlink`; distinguish missing, stale owned,
      externally changed, real object, wrong-source symlink, and unowned canonical link.
- [ ] Compute Reader outcomes separately from link operations.
- [ ] Do not add Unicode normalization/case folding beyond the existing sanitizer.
- [ ] Re-check the actual directory for collisions even after in-memory planning.

**Required tests:** same/different source across Collections, removal of one shared reference,
last-reference removal, sanitized-name collision, `Foo`/`foo`, NFC/NFD names, non-Latin names,
case-sensitive volume behavior, missing Collection/Skill/Project, and nested-root rejection.

**Gate:** planning is pure and deterministic for a fixed snapshot; it performs no writes.

**Commit intent:** `Derive every Project link from one complete expected graph`.

### Task 6: Execute ChangeSets with ledger-backed deletion safety

**Files:**

- Modify: `SkillsManager/Services/ProjectBindingService.swift`
- Modify: `SkillsManager/Services/ActivationService.swift` only where a shared guarded helper
  is genuinely reusable
- Create: `Tests/SkillsManagerTests/ProjectBindingExecutionTests.swift`

**Steps:**

- [ ] Bind persists intent only when the user confirms the preview, then executes the
      selected ChangeSet.
- [ ] Create a ledger row only after link creation succeeds.
- [ ] Before every create/remove/retarget, re-resolve Project identity, Collection members,
      Library canonical source, Destination, actual filesystem object, and expected
      references.
- [ ] Skip and report any item whose preview assumptions changed.
- [ ] Remove a ledger row only after confirming the owned link was deleted.
- [ ] Reapply retargets a managed link after a Library move only when current `readlink`
      equals `lastWrittenTargetPath`; then update the ledger.
- [ ] Execute safe members when one member has a physical conflict; preserve intent for retry.
- [ ] Probe again after execution and report actual results rather than replaying preview.

**Gate:** stale-preview race tests prove that changed files, membership, canonical paths,
Destination paths, and references cannot cause an overwrite or wrong deletion. Separate
unowned-link tests prove that after preview a replacement by a real file, a changed raw
target, a target outside the current Library, or a changed Destination/Project identity all
skip deletion; Clean Stale and Unbind never use the unowned-link exception.

**Commit intent:** `Treat every Project Binding preview as stale until execution revalidates it`.

### Task 7: Add explicit Git exclude management and worktree policy

**Files:**

- Create: `SkillsManager/Services/GitExcludeService.swift`
- Modify: `SkillsManager/Services/ProjectBindingService.swift`
- Create: `Tests/SkillsManagerTests/GitExcludeServiceTests.swift`

**Steps:**

- [ ] Keep `manageGitExclude` on `BoundProjectRecord`. Collections bound to one Project
      cannot hold contradictory exclude policies.
- [ ] The first Bind shows the visible Project-level option. Later Binds inherit that policy;
      changing it is an explicit Project-level operation whose preview lists the impact on
      every Binding. It may default on, but it is never a hidden side effect.
- [ ] Manage only a precisely marked Skills Manager block in `.git/info/exclude`; preserve
      all surrounding bytes and replace atomically through a sibling temporary file.
- [ ] When the Project policy is on, recompute the marker from links actually
      owned/generated for all of that Project's Bindings. Do not persist a second aggregate
      or reference count.
- [ ] Support independent states: Off, Not a Git repository, In sync, Needs apply, Marker
      modified externally, Shared worktree policy blocked, Access denied, Git unavailable.
- [ ] Reapply may legitimately contain exclude-only changes.
- [ ] Probe never edits the marker.
- [ ] If `git worktree list --porcelain` reports more than one registered worktree, do not add
      or update the shared marker from either main or linked worktree.
- [ ] Reapply may still update project links and reports the skipped exclude operation.
- [ ] In an ordinary repository, Unbinding one Collection recomputes the Project marker from
      the remaining Bindings without changing the single Project policy.
- [ ] In a multi-worktree repository, turning the Project policy off uses a separate
      repository-wide `Remove Skills Manager exclusions` operation. Its preview lists every
      affected Binding/worktree, removes only the exact marker after execution-time
      revalidation, and turns the Project policy off only after removal succeeds.
- [ ] If worktrees are added after Bind, offer `Keep shared exclusions` or `Remove Skills
      Manager exclusions`; do not decide automatically.

**Gate:** temporary real-Git-repository tests cover normal repo, non-Git → git-init, main and
linked worktrees, multiple Collections sharing one Project policy, Unbinding each Collection
in turn, repository-wide marker removal, modified/missing marker, Git unavailable, access
denied, and atomic failure. No test fixture can construct contradictory per-Binding policies.

**Commit intent:** `Keep Git exclusions explicit and safe across every worktree`.

### Task 8: Complete lifecycle, batch, and cleanup behavior

**Files:**

- Modify: `SkillsManager/Services/ProjectBindingService.swift`
- Modify: `SkillsManager/Services/SkillStore.swift`
- Modify: `SkillsManager/Views/ContentView.swift`
- Create: `Tests/SkillsManagerTests/ProjectBindingLifecycleTests.swift`

**Steps:**

- [ ] Collection member save with project impact offers `Apply to N projects` or `Later`.
      Later changes neither links nor exclude and marks Bindings for Reapply.
- [ ] Collection deletion previews Unbind All; any accessible cleanup failure aborts by
      default. Missing projects offer Forget Missing Binding.
- [ ] Library Skill deletion lists affected Collections/Projects and cleans accessible links
      before deleting canonical content; failure aborts by default.
- [ ] Add secondary `Delete Anyway and Leave N Unresolved Links` with unresolved ledger debt.
- [ ] Implement Reapply All and Clean Stale Links using the same ChangeSet planner, expandable
      per-Project preview, per-item revalidation, and post-execution probe.
- [ ] Clean Stale removes only ledger-owned links. Unowned canonical links remain reported;
      the separate `Remove selected unowned link` action follows section 1.4's preview and
      execution-time checks.
- [ ] Never silently repair, auto-Relink, auto-delete orphan rows, or auto-unmount on Project
      close/switch.

**Gate:** lifecycle tests cover partial failure, retry, Force Forget, Dismiss debt, missing
volume, Collection deletion, Library deletion, member changes, and shared links.

**Commit intent:** `Make every Project Binding lifecycle exit explicit and recoverable`.

### Task 9: Integrate global/project Reader impact and Codex migration

**Files:**

- Modify: `SkillsManager/Adapters/AgentRegistry.swift`
- Modify: `SkillsManager/Services/CollectionSupport.swift`
- Modify: `SkillsManager/Services/ProjectBindingService.swift`
- Create: `SkillsManager/Services/LegacyMountMigrationService.swift`
- Create: `Tests/SkillsManagerTests/LegacyMountMigrationTests.swift`

**Steps:**

- [ ] Project Bind preview assesses same-name global definitions without blocking physically
      safe links.
- [ ] Global Mount preview lists project Bindings whose Reader outcome would change; require
      confirmation but do not delete project links.
- [ ] Keep same-source Claude as deduplicated; keep same-source Codex as neutral coexisting
      duplicate; different-source outcomes remain actionable.
- [ ] After Task 1 and Phase 0 pass, change new Codex global Mount destination from
      `~/.codex/skills` to official shared `~/.agents/skills`.
- [ ] Detect 2.0-managed links in `~/.codex/skills` as Legacy Destination state.
- [ ] Load the Phase 0 legacy-root Canary result as migration input. Do not infer current
      Codex legacy-root behavior from the normative `~/.agents/skills` documentation.
- [ ] Do not move/delete them automatically. An explicit migration creates official links
      first and compares the compatibility matrix's complete known Reader sets for both the
      old and new physical Destinations.
- [ ] Preview separate `Will become discoverable by`, `May stop being discoverable by`, and
      `May create duplicate discovery in` groups. Include Cursor's known legacy-root impact
      and every known cross-reader of `~/.agents/skills`, even when that Reader is not a
      Stable Project Binding surface.
- [ ] Cleanup of the old root is a separate explicit ChangeSet. If Reader impact cannot be
      established, preserve the old link.
- [ ] Do not claim that Stable Project Binding support extends to Cursor.

**Gate:** migration tests cover shared-directory reference protection, no automatic old-root
deletion, old/new Reader-set comparison, all three impact groups, duplicate discovery,
Codex legacy-root Canary outcomes, unknown Reader impact preserving the old link, idempotent
re-run, Cursor-impact wording, partial conflicts, and rollback/reporting.

**Commit intent:** `Move future Codex mounts without erasing legacy Cursor discovery`.

### Task 10: Add Project Bindings UI without a new top-level dashboard

Before editing, re-read `docs/ui-domain-knowledge.md` and
`docs/ui-interaction-review.md`.

**Files:**

- Create: `SkillsManager/Views/ProjectBindingsSection.swift`
- Create: `SkillsManager/Views/ProjectBindingPreview.swift`
- Modify: `SkillsManager/Views/CollectionDetailView.swift`
- Modify: `SkillsManager/Views/ControlCenterView.swift`
- Modify: `SkillsManager/Views/ProjectSkillsView.swift`
- Modify: `SkillsManager/Views/ContentView.swift`
- Modify: `SkillsManager/Resources/en.lproj/Localizable.strings`
- Modify: `SkillsManager/Resources/zh-Hans.lproj/Localizable.strings`
- Modify: UI fixture/snapshot/alignment tests as needed

**Surfaces:**

- Collection Detail is the primary management surface. Add `Project Bindings` below existing
  Agent Mounts.
- Control Center card shows only `N projects · M needs attention · K compatibility notes`.
- The existing Project page shows the reverse list for the currently opened Project.
- Do not add a sidebar item, health dashboard, permanent inspector, or Settings permission
  dashboard.

**Flow:**

- [ ] `Bind to Project…` selects/validates a root, then offers only Stable Destinations.
- [ ] Destination copy lists verified Reader Surfaces/version and neutral not-revalidated
      notes. It never promises exclusive discovery.
- [ ] Every write shows a compact or expanded preview with links to add/remove/retarget,
      exclude changes, conflicts, unavailable projects, unresolved debt, and Reader outcomes.
- [ ] TCC/access-denied state offers Choose Project Again, Try Again, and Open Privacy &
      Security. Forget is not the primary suggestion.
- [ ] Link state and Reader outcome render on separate labeled lines and do not rely on color.
- [ ] `needs attention` counts distinct Projects with at least one actionable diagnostic:
      link drift/conflict, access denial, different-source Reader collision, explicit-version
      unsupported, or opted-in exclude drift.
- [ ] Not-revalidated version, incomplete environment verification, and same-source Codex
      duplicate appear only as neutral `compatibility notes`.
- [ ] Do not label a card globally `Healthy` or `Up to date` based on Reader inference.
- [ ] Reapply All and Clean Stale always show per-Project preview before execution.
- [ ] Empty/no-Collection/no-Project states have one nearby primary action.

**Gate:** English and Simplified Chinese localization tests pass; status labels have accessible
names/values; keyboard-only Bind/preview/cancel/confirm/Unbind/Forget flows work.

**Commit intent:** `Put Project Binding decisions beside the Collections they affect`.

### Task 11: Full verification, documentation, version, and release

**Files:**

- Modify: `README.md`
- Create: `docs/releases/2.1.0.md`
- Update: current screenshots under `docs/screenshots/`
- Modify: `SkillsManager/Info.plist`
- Modify: release/check workflows only if required for `2.1.0`

**Automated gates:**

- [ ] Focused tests after each task.
- [ ] Full Xcode test suite.
- [ ] `xcodebuild analyze`.
- [ ] Release Universal build with version `2.1.0` / build `210`.
- [ ] Real v2.0 fixture migration on the minimum supported macOS and current release
      environment.
- [ ] Stable Reader Canary rerun with evidence dates/versions updated.
- [ ] No Stable UI edge lacks a passing evidence record.
- [ ] No managed deletion path lacks execution-time revalidation.

**Real-window interaction gate:**

- [ ] Empty/one/typical/extreme Collections and Bindings.
- [ ] Minimum, normal, and wide windows; light and dark appearance.
- [ ] Bind success, partial conflict, same-source sharing, different-source Reader outcome,
      missing link, stale link, unowned link, access denied, unavailable volume, replaced
      Project, Git-init transition, and multi-worktree policy.
- [ ] Member edit Apply/Later, Unbind, Reapply, Reapply All, Clean Stale, default-aborted
      deletion, Force Forget, Retry, and Dismiss.
- [ ] Full Keyboard Access, visible focus, readable accessibility labels, scrolling, cancel,
      and destructive confirmations.
- [ ] Save real-window screenshots and a completed review record using
      `docs/ui-interaction-review.md`; previews/offscreen snapshots are supporting evidence
      only.

**Docs:**

- [ ] Explain `Library → Collection → Agent Mount / Project Binding`.
- [ ] Publish the actual Stable Reader × Destination matrix with tested versions/dates.
- [ ] State that symlink correctness does not prove runtime invocation.
- [ ] Document Git exclude opt-in, multi-worktree limitation, TCC recovery, legacy Codex
      migration, Forget debt, and no-Relink workflow.
- [ ] Do not publish bundled-name claims or unverified candidate Agents.

**Release:**

- [ ] Set `CFBundleShortVersionString` to `2.1.0` and `CFBundleVersion` to `210`.
- [ ] Create/push tag only after all gates pass.
- [ ] Sign, notarize, staple, verify with `codesign`, `spctl`, and `stapler`, upload the formal
      ZIP, verify the public download, and publish as non-prerelease Latest.

**Commit intent:** `Publish only the Project Binding behavior we can reproduce`.

## 6. Definition of Done

- [ ] Claude Code CLI and Codex CLI Stable edges have committed, repeatable, versioned
      three-scenario Canary evidence.
- [ ] Claude symlink `minimumCapabilityVersion` remains empty unless a future official source
      explicitly assigns one.
- [ ] Global Mount unmount protection is keyed by physical Destination and excludes only the
      requested intent edge.
- [ ] A real v2.0.0 store upgrades without losing Skill/Collection/global Mount data; legacy
      `projectPaths` is removed without guessed Bindings.
- [ ] The three Project Binding records obey their explicit cleanup/orphan lifecycles.
- [ ] One Project can bind multiple Collections; same-source links share; different-source
      physical collisions choose no winner.
- [ ] Link removal requires ledger provenance plus execution-time filesystem/reference checks.
- [ ] Project identity, TCC, Git-root transitions, and registered worktrees are distinguished.
- [ ] Git exclude is one explicit Project-level policy; every Collection Binding shares it,
      the marker is recomputed from all Project Bindings, and it remains marker-scoped,
      atomic, and never silently updated in a multi-worktree repository.
- [ ] Collection/Library deletion and batch cleanup preview every affected Project and have an
      honest Force Forget escape hatch.
- [ ] Reader outcomes are Reader-specific; `needs attention` excludes compatibility-only
      advisories.
- [ ] New Codex Mounts target `~/.agents/skills`; legacy `~/.codex/skills` links are never
      silently removed, Codex legacy-root behavior has Canary evidence, and Cursor impact is
      disclosed.
- [ ] No new top-level Binding dashboard, Relink flow, bundled-name tracker, background
      compatibility daemon, persistent refcount, per-member global override, or new dependency
      was introduced.
- [ ] Full tests, analysis, migration, release build, localization, accessibility, real-window
      matrix, signed/notarized package, and public-download verification pass.

## 7. Commit discipline

Implement as the task-sized commits above. Every commit follows the repository Lore protocol:
an intent-first subject, concise rationale, and useful `Constraint`, `Rejected`, `Confidence`,
`Scope-risk`, `Directive`, `Tested`, and `Not-tested` trailers. Never mix the pre-existing
Xcode scheme change or `output/` artifacts into these commits.
