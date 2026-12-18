import Foundation

/// OpenCode reads a Collection as an extra skills directory: an absolute path string in the
/// `skills` array of `opencode.json` or `opencode.jsonc` (Phase 0 item 5, Task 7 probes).
///
/// - Both files of one directory load and merge, and both accept comments (JSONC).
/// - The deprecated `{"paths": [...], "urls": [...]}` form still loads.
/// - Legacy `config.json` is not read.
/// - `~/` is expanded; a relative entry resolves against OpenCode's working directory,
///   which the app cannot know, so relative entries are ignored.
/// - The scan is recursive: `<collections>/<slug>` loads the same Skills as its `skills/`.
///
/// No `opencode` command is ever run: without `--standalone` it starts a background service
/// and migrates the user's database, and even `--version` writes to its log.
struct OpenCodeNativeAdapter: NativeHarnessAdapter {
    static let harnessID = "opencode"
    static let skillsKey = "skills"
    static let fileNames = ["opencode.json", "opencode.jsonc"]

    /// Expands `~` in entries.
    let home: URL
    /// OpenCode's global config directory, `$XDG_CONFIG_HOME/opencode`.
    let configDirectory: URL
    /// `~/.skills-manager/collections`.
    let collectionsDirectory: URL
    let backupRoot: URL
    /// The file `OPENCODE_CONFIG` names, when the app can see that variable. Read, never written.
    let environmentConfigFile: URL?

    var harnessID: String { Self.harnessID }

    init(
        home: URL,
        configDirectory: URL,
        collectionsDirectory: URL,
        backupRoot: URL,
        environmentConfigFile: URL? = nil
    ) {
        self.home = home
        self.configDirectory = configDirectory
        self.collectionsDirectory = collectionsDirectory
        self.backupRoot = backupRoot
        self.environmentConfigFile = environmentConfigFile
    }

    private var writer: ConfigFileWriter { ConfigFileWriter(backupRoot: backupRoot) }

    /// The string written to `skills`: absolute, no trailing slash.
    func skillsPath(slug: String) -> String {
        ConfigFileWriter.canonicalURL(collectionsDirectory.appendingPathComponent(slug).appendingPathComponent("skills")).path
    }

    /// The directory whose `opencode.json(c)` this scope writes.
    func writeDirectory(for scope: NativeConfigScope) -> URL {
        switch scope {
        case .global: configDirectory
        case let .project(_, root): root
        }
    }

    /// Files OpenCode merges for the scope that this adapter checks before writing, so a
    /// Collection is never listed twice in one scope.
    func scopeFiles(_ scope: NativeConfigScope) -> [URL] {
        switch scope {
        case .global:
            return Self.fileNames.map { configDirectory.appendingPathComponent($0) }
        case let .project(_, root):
            return Self.fileNames.map { root.appendingPathComponent($0) }
                + Self.fileNames.map { root.appendingPathComponent(".opencode/\($0)") }
        }
    }

    /// Every file OpenCode reads for the scope: the global files, `OPENCODE_CONFIG`, and for a
    /// project every `opencode.json(c)` and `.opencode/opencode.json(c)` up to `/`.
    func observedFiles(_ scope: NativeConfigScope) -> [URL] {
        var files = Self.fileNames.map { configDirectory.appendingPathComponent($0) }
        if let environmentConfigFile { files.append(environmentConfigFile) }
        if case let .project(_, root) = scope {
            var current = ConfigFileWriter.canonicalURL(root)
            while true {
                files += Self.fileNames.map { current.appendingPathComponent($0) }
                files += Self.fileNames.map { current.appendingPathComponent(".opencode/\($0)") }
                let parent = current.deletingLastPathComponent()
                if parent.path == current.path { break }
                current = parent
            }
        }
        var seen = Set<String>()
        return files.filter { seen.insert(ConfigFileWriter.canonicalURL($0).path).inserted }
    }

    // MARK: - Prepare

    /// OpenCode needs no registration, and running `opencode` is never safe (see above).
    func prepare() throws -> NativePreparation {
        NativePreparation(version: nil, registeredMarketplace: false)
    }

    func preparationPreview() -> [String] { [] }

    // MARK: - Reading one file

    /// Where a file keeps its skill paths.
    struct SkillsList: Equatable {
        let snapshot: ConfigFileSnapshot
        let text: String
        /// `["skills"]`, or `["skills", "paths"]` for the deprecated object form.
        let keyPath: [String]
        let entries: [String]
    }

    /// Reads `skills` from one file. A missing file or key reads as an empty array.
    func readList(_ url: URL) throws -> SkillsList {
        let snapshot = try writer.read(url)
        let text = try snapshot.text
        do {
            let entries = try ConfigTextEditor.stringElements(at: [Self.skillsKey], in: text) ?? []
            return SkillsList(snapshot: snapshot, text: text, keyPath: [Self.skillsKey], entries: entries)
        } catch ConfigEditRefusal.unexpectedType {
            // Not an array: only the deprecated `{"paths": [...]}` object is accepted.
            let path = [Self.skillsKey, "paths"]
            do {
                let entries = try ConfigTextEditor.stringElements(at: path, in: text) ?? []
                return SkillsList(snapshot: snapshot, text: text, keyPath: path, entries: entries)
            } catch ConfigEditRefusal.unexpectedType {
                throw ConfigEditRefusal.unexpectedType(path: [Self.skillsKey])
            }
        }
    }

    // MARK: - Plan

    func plan(
        _ action: NativeAction,
        collection: NativeCollectionRef,
        scope: NativeConfigScope,
        ledger: [ManagedConfigEntry]
    ) throws -> NativeConfigChange {
        var change = NativeConfigChange(harnessID: harnessID, collection: collection, scope: scope, action: action)
        let value = skillsPath(slug: collection.slug)
        let manualEntry = "\"skills\": [\"\(value)\"]"
        let directory = writeDirectory(for: scope)

        if scope == .global, !FileManager.default.fileExists(atPath: configDirectory.path) {
            change.refusal = .configNotEditable(
                file: configDirectory.appendingPathComponent("opencode.json").path,
                reason: String(localized: "OpenCode is not set up on this Mac (\(configDirectory.path) does not exist)."),
                manualEntry: manualEntry
            )
            return change
        }

        // Read every file of the scope. One that cannot be read blocks the change: it might
        // already list the Collection.
        var lists: [SkillsList] = []
        for url in scopeFiles(scope) where FileManager.default.fileExists(atPath: url.path) {
            do {
                lists.append(try readList(url))
            } catch {
                change.refusal = .configNotEditable(
                    file: ConfigFileWriter.canonicalURL(url).path,
                    reason: error.localizedDescription,
                    manualEntry: manualEntry
                )
                return change
            }
        }

        let collectionDirectory = ConfigFileWriter.canonicalURL(collectionsDirectory.appendingPathComponent(collection.slug)).path
        let matches: [(list: SkillsList, entry: String)] = lists.flatMap { list in
            list.entries.filter { entry in
                guard let path = canonicalPath(entry) else { return false }
                return path == value || path == collectionDirectory
            }.map { (list, $0) }
        }
        // One row per Collection and scope. Its file is whichever file enable chose.
        let owned = ledger.first { entry in
            entry.harnessID == harnessID && entry.collectionID == collection.id
                && entry.projectID == scope.projectID && entry.scope == scope.storageName
                && entry.writtenValue == value
        }
        let ownedIntact = owned.map { owned in
            matches.contains { $0.list.snapshot.url.path == owned.filePath && $0.entry == value }
        } ?? false

        switch action {
        case .enable:
            if let first = matches.first {
                // Listed already. Ours and intact: nothing to do. Anything else is not ours.
                if !ownedIntact {
                    change.refusal = .unownedEntry(file: first.list.snapshot.url.path, keyPath: first.list.keyPath)
                }
                return change
            }
            // A row whose entry has vanished keeps its file, so the row stays valid.
            // Otherwise `opencode.json`, else `opencode.jsonc`, else a new `opencode.json`.
            // Never a second file beside an existing one.
            let target: URL
            if let owned {
                target = URL(fileURLWithPath: owned.filePath)
            } else if let existing = Self.fileNames.lazy
                .map({ directory.appendingPathComponent($0) })
                .first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                target = existing
            } else {
                target = directory.appendingPathComponent("opencode.json")
            }
            let list: SkillsList
            do {
                list = try lists.first { $0.snapshot.url.path == ConfigFileWriter.canonicalURL(target).path } ?? readList(target)
            } catch {
                change.refusal = .configNotEditable(file: target.path, reason: error.localizedDescription, manualEntry: manualEntry)
                return change
            }
            let file = list.snapshot.url.path
            let newText: String
            do {
                newText = try ConfigTextEditor.appendString(value, toArrayAt: list.keyPath, in: list.text)
                // The edit must leave a file OpenCode still reads, with the entry in place.
                guard try ConfigTextEditor.stringElements(at: list.keyPath, in: newText)?.contains(value) == true else {
                    throw ConfigEditRefusal.unexpectedType(path: list.keyPath)
                }
            } catch {
                change.refusal = .configNotEditable(file: file, reason: error.localizedDescription, manualEntry: manualEntry)
                return change
            }
            change.edits = [.init(snapshot: list.snapshot, operation: .appendString(path: list.keyPath, value: value), newText: newText)]
            if list.keyPath.count > 1 {
                change.notes.append(String(localized: "\(file) uses the deprecated \"skills\": {\"paths\": [...]} form. The entry is added to \"paths\"."))
            }
            guard owned == nil else { return change }
            change.ledgerInserts = [ManagedConfigEntry(
                id: UUID(),
                harnessID: harnessID,
                scope: scope.storageName,
                projectID: scope.projectID,
                collectionID: collection.id,
                filePath: file,
                entryKind: .arrayElement,
                keyPath: list.keyPath,
                writtenValue: value,
                createdAt: Date()
            )]

        case .disable:
            guard let owned else {
                if let first = matches.first {
                    change.refusal = .unownedEntry(file: first.list.snapshot.url.path, keyPath: first.list.keyPath)
                }
                return change
            }
            // Always the file the ledger names: a second file added later must not move it.
            let list: SkillsList
            do {
                list = try lists.first { $0.snapshot.url.path == owned.filePath } ?? readList(URL(fileURLWithPath: owned.filePath))
            } catch {
                change.refusal = .configNotEditable(file: owned.filePath, reason: error.localizedDescription, manualEntry: manualEntry)
                return change
            }
            if list.entries.contains(value) {
                let newText: String
                do {
                    newText = try ConfigTextEditor.removeString(value, fromArrayAt: list.keyPath, in: list.text)
                    _ = try ConfigTextEditor.stringElements(at: list.keyPath, in: newText)
                } catch {
                    change.refusal = .configNotEditable(file: owned.filePath, reason: error.localizedDescription, manualEntry: manualEntry)
                    return change
                }
                change.edits = [.init(snapshot: list.snapshot, operation: .removeString(path: list.keyPath, value: value), newText: newText)]
            } else if let first = matches.first {
                // Our string is gone but another form of the path is listed: not ours to remove.
                change.refusal = .changedExternally(file: first.list.snapshot.url.path, keyPath: first.list.keyPath, expected: value)
                return change
            }
            change.ledgerDeletes = [owned.id]
        }
        return change
    }

    // MARK: - Execute

    func execute(_ change: NativeConfigChange) throws -> NativeExecutionResult {
        var result = NativeExecutionResult()
        guard change.refusal == nil else { return result }
        for edit in change.edits {
            try FileManager.default.createDirectory(
                at: edit.snapshot.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let backup = try writer.write(edit.newText, replacing: edit.snapshot) {
                result.backups.append(backup)
            }
        }
        result.insertedEntries = change.ledgerInserts
        result.deletedEntryIDs = change.ledgerDeletes
        return result
    }

    // MARK: - Observe

    /// The union OpenCode loads for the scope. A project sees the global files too, so a
    /// ledger row matches by file and value, whatever scope wrote it.
    func observe(scope: NativeConfigScope, ledger: [ManagedConfigEntry]) -> NativeObservation {
        var observation = NativeObservation()
        var unreadable: [String] = []
        for url in observedFiles(scope) where FileManager.default.fileExists(atPath: url.path) {
            let list: SkillsList
            do {
                list = try readList(url)
            } catch {
                unreadable.append("\(url.path): \(error.localizedDescription)")
                continue
            }
            let file = list.snapshot.url.path
            for entry in list.entries {
                guard let slug = collectionSlug(entry) else { continue }
                let owned = ledger.first { row in
                    row.harnessID == harnessID && row.filePath == file && row.writtenValue == entry
                }
                observation.entries.append(.init(slug: slug, enabled: true, ledgerEntryID: owned?.id))
            }
        }
        if !unreadable.isEmpty {
            // OpenCode drops a malformed file with only a log warning.
            observation.unreadableReason = unreadable.joined(separator: "\n")
        }
        return observation
    }

    // MARK: - Paths

    /// OpenCode's resolution, as far as the app can follow it: `~` against home, absolute
    /// paths as is, then realpath. URLs, `{env:…}`/`{file:…}` substitutions and relative
    /// entries (resolved against OpenCode's cwd) never match.
    func canonicalPath(_ entry: String) -> String? {
        let trimmed = entry.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains("://"), !trimmed.contains("{env:"), !trimmed.contains("{file:") else {
            return nil
        }
        let url: URL
        if trimmed == "~" {
            url = home
        } else if trimmed.hasPrefix("~/") {
            url = home.appendingPathComponent(String(trimmed.dropFirst(2)))
        } else if trimmed.hasPrefix("/") {
            url = URL(fileURLWithPath: trimmed)
        } else {
            return nil
        }
        var path = ConfigFileWriter.canonicalURL(url).path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// The slug when `entry` names `<collections>/<slug>/skills` or `<collections>/<slug>`.
    func collectionSlug(_ entry: String) -> String? {
        guard let path = canonicalPath(entry) else { return nil }
        var url = URL(fileURLWithPath: path)
        if url.lastPathComponent == "skills" { url = url.deletingLastPathComponent() }
        guard url.deletingLastPathComponent().path == ConfigFileWriter.canonicalURL(collectionsDirectory).path else {
            return nil
        }
        let slug = url.lastPathComponent
        return CollectionSlug.isValid(slug) ? slug : nil
    }
}
