# Changelog

All notable changes to Skills Manager will be documented in this file.

## [3.0.0] - 2026-12-21

Full notes: `docs/releases/3.0.0.md`.

### Added

- Project Bindings: bind a Collection to a project folder, with a preview of every link, Git exclusion and Reader outcome. Built as 2.1, which was never released.
- Central skill library in `~/.skills-manager/library/skills/`, and **Import Skills** to move existing Skills into it.
- **Agent Loading**: Claude Code, Pi, Amp and OpenCode can load Collections through their own config instead of links, at user level or per project.
- The interface in Traditional Chinese, Japanese, Korean, French, German and Spanish, the same eight languages as Skill descriptions.
- Simplified Chinese for every window, including error messages that were in English.
- Collections in the sidebar; a Skill's detail shows its Collections, agents and projects; batch Add to Collection; ⌘F focuses search.

### Changed

- New installs go to the central library. Existing Skills stay where they are until you import them.
- Discover installs into the library only; Collections decide which agents get the Skill.
- Deleting a mounted Collection, or a Skill in use, takes one preview instead of an alert and a preview.
- Stars and Collection state are ready at launch without waiting for the Discover directory.
- Adding or removing Skills in a Collection that is mounted through links updates their agent links right away, keeping links still needed by another Collection or Project Binding. Before, you had to click Reapply.
- The toolbar buttons share one compact group without menu arrows (with Discover's actions in their own group); Open Project moved into it, and Project Bindings shows only when there is something to apply or clean.
- Each Skill installed through Skills CLI has its own ID. Stars, notes and Collection members saved under the old shared ID still resolve.

### Fixed

- Deleting a Skill from a list now shows its confirmation on macOS 27. Before, nothing happened.
- A Skill removal dialog asks one whole question per action, so it reads correctly in every language.
- The Project Binding preview no longer lists Git exclusions when Git exclusion management is off.
- Discover "Remove from Library…" on a Skill in use opens one preview instead of an alert and a preview.
- Long buttons in the deletion preview stack instead of being cut off in German, Spanish and French.
- Descriptions written as a YAML block (`>` or `|`) show their text instead of `>`.
- Unmounted library Skills no longer add a bogus "Universal" entry to the sidebar Agent count or Skill detail.
- The Control Center summary labels its third counter "Mounted agents" and Simplified Chinese standardizes "Agent" across the sidebar, stats line and Skill detail.
- The maintained TUI dependency lock resolves patched production versions of `js-yaml` and `ws`.

## [2.0.0] - 2026-08-04

### Changed

- Added the Collections Control Center and the `Library → Collection → Mount` lifecycle, including per-agent mount intent and explicit reapply behavior.
- Added agent home pages, conflict diagnosis, full-site Discover search, provider-aware updates and removal, and shared stars across the macOS and Blessed terminal interfaces.
- Made OpenCode a first-class XDG-aware install target and expanded registry-based detection across supported coding agents.
- Formalized the 2.0 release line around stable identity, collection recovery, takeover recovery, and honest prerelease packaging.
- Release automation now validates an existing main-line tag, tests and analyzes the macOS app, builds the TUI, and stages only an unsigned prerelease artifact for an environment-gated publish job.

### Fixed

- Shared roots such as `~/.agents/skills` are no longer attributed to OpenClaw, so Codex and other agents retain their real ownership labels.
- Copy ID, Copy Path, and Show in Finder actions now perform their advertised clipboard and Finder operations from both row and context menus.
- Collection mounting no longer hides missing or partially diverged state.
- Skills CLI takeover recovery now avoids unsafe repair when provenance is ambiguous.
- The maintained TUI dependency lock no longer contains known high-severity production advisories.
