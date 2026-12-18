import Foundation

/// Amp reads a Collection as one item of the colon-separated `amp.skills.path` string, pointing
/// at `collections/<slug>/skills` (Phase 0 2d). Global: `~/.config/amp/settings.json`.
/// Project: `<project>/.amp/settings.json`, whose value replaces the user value, even when
/// it is empty. Amp reads both files as JSONC. No `amp` command is ever run.
struct AmpNativeAdapter: NativeHarnessAdapter {
    static let harnessID = "amp"
    static let pathKey = "amp.skills.path"
    static let disableGlobalAgentsSkillsKey = "amp.skills.disableGlobalAgentsSkills"
    static let disableClaudeCodeSkillsKey = "amp.skills.disableClaudeCodeSkills"
    /// Ledger scope of a global Collection item copied into a project value. A project value
    /// replaces the user value, so every global Collection must be repeated there.
    static let projectMirrorScope = "project-mirror"
    static let separator: Character = ":"

    /// Expands `~` in items. Amp uses the same home.
    let home: URL
    /// `~/.config/amp`.
    let configDirectory: URL
    /// `~/.skills-manager/collections`.
    let collectionsDirectory: URL
    let backupRoot: URL
    /// Projects whose `.amp/settings.json` a global change must also update. Empty until
    /// Project Binding supplies them (Task 8).
    var boundProjects: [NativeConfigScope] = []
    /// Project files whose path key Skills Manager created (project markers). Only these keys
    /// may be removed by a collapse: a key the user wrote stays, even when it equals the user value.
    var appCreatedKeyFiles: Set<String> = []

    var harnessID: String { Self.harnessID }

    init(
        home: URL,
        configDirectory: URL? = nil,
        collectionsDirectory: URL,
        backupRoot: URL,
        boundProjects: [NativeConfigScope] = []
    ) {
        self.home = home
        self.configDirectory = configDirectory ?? home.appendingPathComponent(".config/amp", isDirectory: true)
        self.collectionsDirectory = collectionsDirectory
        self.backupRoot = backupRoot
        self.boundProjects = boundProjects
    }

    private var writer: ConfigFileWriter { ConfigFileWriter(backupRoot: backupRoot) }

    var globalSettingsFile: URL { configDirectory.appendingPathComponent("settings.json") }

    func settingsFile(for scope: NativeConfigScope) -> URL {
        switch scope {
        case .global: globalSettingsFile
        case let .project(_, root): root.appendingPathComponent(".amp/settings.json")
        }
    }

    /// The item written to the path list: absolute, no trailing slash.
    func pathItem(slug: String) -> String {
        ConfigFileWriter.canonicalURL(collectionsDirectory.appendingPathComponent(slug)).path + "/skills"
    }

    // MARK: - Prepare

    func prepare() throws -> NativePreparation {
        NativePreparation(version: nil, registeredMarketplace: false)
    }

    func preparationPreview() -> [String] { [] }

    // MARK: - Path list (pure)

    /// Splits on `:` and keeps every item, empty ones included, so a join gives the bytes back.
    static func items(of value: String) -> [String] {
        value.isEmpty ? [] : value.split(separator: separator, omittingEmptySubsequences: false).map(String.init)
    }

    static func join(_ items: [String]) -> String {
        items.joined(separator: String(separator))
    }

    /// The path list a file holds. `nil` when the key is missing.
    private struct PathList {
        let snapshot: ConfigFileSnapshot
        let text: String
        let items: [String]?
    }

    private func readList(_ scope: NativeConfigScope) throws -> PathList {
        let snapshot = try writer.read(settingsFile(for: scope))
        let text = try snapshot.text
        let value = try ConfigTextEditor.string(at: [Self.pathKey], in: text)
        return PathList(snapshot: snapshot, text: text, items: value.map(Self.items(of:)))
    }

    // MARK: - Plan

    func plan(
        _ action: NativeAction,
        collection: NativeCollectionRef,
        scope: NativeConfigScope,
        ledger: [ManagedConfigEntry]
    ) throws -> NativeConfigChange {
        switch scope {
        case .global:
            try planGlobal(action, collection: collection, ledger: ledger, projects: boundProjects)
        case .project:
            try planProject(action, collection: collection, scope: scope, ledger: ledger)
        }
    }

    /// The global item, plus the same item in every project that has its own value. One change,
    /// so one preview lists every file.
    func planGlobal(
        _ action: NativeAction,
        collection: NativeCollectionRef,
        ledger: [ManagedConfigEntry],
        projects: [NativeConfigScope]
    ) throws -> NativeConfigChange {
        var change = NativeConfigChange(harnessID: harnessID, collection: collection, scope: .global, action: action)
        let value = pathItem(slug: collection.slug)
        if !FileManager.default.fileExists(atPath: configDirectory.path) {
            change.refusal = .configNotEditable(
                file: globalSettingsFile.path,
                reason: String(localized: "Amp is not set up on this Mac (\(configDirectory.path) does not exist)."),
                manualEntry: manualEntry(value)
            )
            return change
        }
        guard planItem(action, value: value, collection: collection, scope: .global,
                       ledgerScope: NativeConfigScope.global.storageName, ledger: ledger, into: &change)
        else { return change }

        for project in projects {
            guard case .project = project else { continue }
            var mirror = NativeConfigChange(harnessID: harnessID, collection: collection, scope: project, action: action)
            // Only a project with its own value needs the copy; without one the user value applies.
            let list: PathList
            do {
                list = try readList(project)
            } catch {
                change.notes.append(String(localized: "Not updated: \(settingsFile(for: project).path): \(error.localizedDescription)"))
                continue
            }
            guard list.items != nil else { continue }
            _ = planItem(action, value: value, collection: collection, scope: project,
                         ledgerScope: Self.projectMirrorScope, ledger: ledger, into: &mirror)
            if let refusal = mirror.refusal {
                // A project this change cannot update is named, never skipped silently.
                change.notes.append(String(localized: "Not updated: \(describe(refusal))"))
                continue
            }
            change.edits += mirror.edits
            change.ledgerInserts += mirror.ledgerInserts
            change.ledgerDeletes += mirror.ledgerDeletes
            change.ledgerDeleteFiles.merge(mirror.ledgerDeleteFiles) { $1 }
        }
        return change
    }

    /// A project Collection item. Without a project value, the new value starts from the user
    /// value, because a project value replaces it.
    func planProject(
        _ action: NativeAction,
        collection: NativeCollectionRef,
        scope: NativeConfigScope,
        ledger: [ManagedConfigEntry]
    ) throws -> NativeConfigChange {
        var change = NativeConfigChange(harnessID: harnessID, collection: collection, scope: scope, action: action)
        let value = pathItem(slug: collection.slug)
        let list: PathList
        let userItems: [String]
        do {
            list = try readList(scope)
            userItems = try readList(.global).items ?? []
        } catch {
            change.refusal = .configNotEditable(
                file: settingsFile(for: scope).path, reason: error.localizedDescription, manualEntry: manualEntry(value))
            return change
        }

        guard list.items == nil, action == .enable else {
            _ = planItem(action, value: value, collection: collection, scope: scope,
                         ledgerScope: scope.storageName, ledger: ledger, into: &change)
            collapseToUserValue(&change, scope: scope, userItems: userItems, ledger: ledger)
            return change
        }

        // First project Collection: copy the user value, then add the item once. When the
        // Collection is also enabled globally, the copied item already carries it.
        let file = list.snapshot.url.path
        let projectItems = userItems.contains(value) ? userItems : userItems + [value]
        let newText: String
        do {
            newText = try ConfigTextEditor.setString(Self.join(projectItems), at: [Self.pathKey], in: list.text)
        } catch {
            change.refusal = .configNotEditable(file: file, reason: error.localizedDescription, manualEntry: manualEntry(value))
            return change
        }
        change.edits = [.init(snapshot: list.snapshot, operation: .setString(path: [Self.pathKey], value: Self.join(projectItems)), newText: newText)]
        change.createdKeyFiles = [file]
        change.ledgerInserts = [entry(collection.id, scope: scope, ledgerScope: scope.storageName, file: file, value: value)]
        let globalOwned = ledger.filter { $0.harnessID == harnessID && $0.scope == NativeConfigScope.global.storageName }
        for item in userItems {
            if let owner = globalOwned.first(where: { $0.writtenValue == item }) {
                // A global Collection repeated here; its global disable removes it again.
                change.ledgerInserts.append(entry(owner.collectionID, scope: scope, ledgerScope: Self.projectMirrorScope, file: file, value: item))
            } else {
                change.notes.append(String(localized: "Copied from your Amp settings into \(file): \(item)"))
            }
        }
        return change
    }

    /// After a project disable: when the project value now equals the user value, remove the
    /// key, so the user value applies again and later user edits reach the project.
    private func collapseToUserValue(
        _ change: inout NativeConfigChange,
        scope: NativeConfigScope,
        userItems: [String],
        ledger: [ManagedConfigEntry]
    ) {
        guard change.action == .disable, change.refusal == nil else { return }
        let edit: NativeConfigEdit
        if let first = change.edits.first {
            guard case let .setString(_, remaining) = first.operation, Self.items(of: remaining) == userItems else { return }
            edit = first
        } else {
            // No edit: the item stays because the same Collection is also enabled for the user
            // (a mirror row). The project value may still equal the user value now.
            guard let list = try? readList(scope), let items = list.items, items == userItems else { return }
            let joined = Self.join(items)
            edit = .init(snapshot: list.snapshot, operation: .setString(path: [Self.pathKey], value: joined), newText: list.text)
        }
        let path = [Self.pathKey]
        let file = edit.snapshot.url.path
        guard appCreatedKeyFiles.contains(file) else {
            change.notes.append(String(localized: "\(file) keeps its \(Self.pathKey) value: you wrote that key, so Skills Manager leaves it in place."))
            return
        }
        let deleting = Set(change.ledgerDeletes)
        let others = ledger.filter {
            $0.harnessID == harnessID && $0.filePath == file && $0.projectID == scope.projectID
                && $0.scope == scope.storageName && !deleting.contains($0.id)
        }
        guard others.isEmpty,
              let text = try? ConfigTextEditor.removeKey(at: path, in: (try? edit.snapshot.text) ?? "")
        else { return }
        change.edits = [.init(snapshot: edit.snapshot, operation: .removeKey(path: path), newText: text)]
        change.releasedKeyFiles = [file]
        let mirrors = ledger.filter {
            $0.harnessID == harnessID && $0.filePath == file && $0.scope == Self.projectMirrorScope
                && $0.projectID == scope.projectID
        }
        for mirror in mirrors {
            change.ledgerDeletes.append(mirror.id)
            change.ledgerDeleteFiles[mirror.id] = file
        }
    }

    /// Adds or removes `value` in one file's list. Returns false when the change is refused.
    private func planItem(
        _ action: NativeAction,
        value: String,
        collection: NativeCollectionRef,
        scope: NativeConfigScope,
        ledgerScope: String,
        ledger: [ManagedConfigEntry],
        into change: inout NativeConfigChange
    ) -> Bool {
        let url = settingsFile(for: scope)
        guard !value.contains(Self.separator) else {
            change.refusal = .configNotEditable(
                file: url.path, reason: String(localized: "The Skills Manager folder path contains `:`, which Amp uses as a separator."),
                manualEntry: manualEntry(value))
            return false
        }
        let list: PathList
        do {
            list = try readList(scope)
        } catch {
            change.refusal = .configNotEditable(file: url.path, reason: error.localizedDescription, manualEntry: manualEntry(value))
            return false
        }
        let file = list.snapshot.url.path
        let items = list.items ?? []
        let target = canonicalPath(value, scope: scope)
        let samePath = items.filter { canonicalPath($0, scope: scope) == target }
        let exactIndex = items.firstIndex(of: value)
        let owned = ledger.first {
            $0.harnessID == harnessID && $0.collectionID == collection.id && $0.projectID == scope.projectID
                && $0.scope == ledgerScope && $0.filePath == file && $0.writtenValue == value
        }
        // One item per path per file. In a project file it can be owned twice: by the project
        // Collection row and by the mirror of the same Collection enabled globally.
        let coOwners = ledger.filter {
            $0.harnessID == harnessID && $0.collectionID == collection.id && $0.projectID == scope.projectID
                && $0.filePath == file && $0.writtenValue == value && $0.id != owned?.id
        }

        var newItems = items
        switch action {
        case .enable:
            if !samePath.isEmpty {
                guard exactIndex != nil, owned != nil || !coOwners.isEmpty else {
                    change.refusal = .unownedEntry(file: file, keyPath: [Self.pathKey])
                    return false
                }
                if owned == nil {
                    change.ledgerInserts.append(entry(collection.id, scope: scope, ledgerScope: ledgerScope, file: file, value: value))
                }
                return true
            }
            newItems.append(value)
        case .disable:
            guard let owned else {
                if !samePath.isEmpty {
                    change.refusal = .unownedEntry(file: file, keyPath: [Self.pathKey])
                    return false
                }
                return true
            }
            if let exactIndex, coOwners.isEmpty {
                newItems.remove(at: exactIndex)
            } else if exactIndex != nil {
                // Still owned by the other row: forget this row only.
                change.ledgerDeletes.append(owned.id)
                change.ledgerDeleteFiles[owned.id] = file
                return true
            } else if !samePath.isEmpty {
                change.refusal = .changedExternally(file: file, keyPath: [Self.pathKey], expected: value)
                return false
            }
            change.ledgerDeletes.append(owned.id)
            change.ledgerDeleteFiles[owned.id] = file
            if exactIndex == nil { return true }
        }

        let operation: NativeConfigEdit.Operation
        let newText: String
        do {
            if newItems.isEmpty, scope == .global {
                // An empty user value and a missing one load the same skills; drop the key.
                operation = .removeKey(path: [Self.pathKey])
                newText = try ConfigTextEditor.removeKey(at: [Self.pathKey], in: list.text)
            } else {
                // A project value stays even when empty: removing it would let the user value in.
                let joined = Self.join(newItems)
                operation = .setString(path: [Self.pathKey], value: joined)
                newText = try ConfigTextEditor.setString(joined, at: [Self.pathKey], in: list.text)
            }
        } catch {
            change.refusal = .configNotEditable(file: file, reason: error.localizedDescription, manualEntry: manualEntry(value))
            return false
        }
        change.edits.append(.init(snapshot: list.snapshot, operation: operation, newText: newText))
        if action == .enable, owned == nil {
            change.ledgerInserts.append(entry(collection.id, scope: scope, ledgerScope: ledgerScope, file: file, value: value))
        }
        return true
    }

    private func entry(_ collectionID: UUID, scope: NativeConfigScope, ledgerScope: String, file: String, value: String) -> ManagedConfigEntry {
        ManagedConfigEntry(
            id: UUID(),
            harnessID: harnessID,
            scope: ledgerScope,
            projectID: scope.projectID,
            collectionID: collectionID,
            filePath: file,
            entryKind: .pathListItem,
            keyPath: [Self.pathKey],
            writtenValue: value,
            createdAt: Date()
        )
    }

    private func manualEntry(_ value: String) -> String {
        "\"\(Self.pathKey)\": \"<existing paths>:\(value)\""
    }

    private func describe(_ refusal: NativePlanRefusal) -> String {
        switch refusal {
        case let .unownedEntry(file, _): String(localized: "\(file) already lists this folder in an entry Skills Manager did not write")
        case let .changedExternally(file, _, expected): String(localized: "\(file) no longer holds \(expected) as written")
        case let .configNotEditable(file, reason, _): "\(file): \(reason)"
        }
    }

    // MARK: - Execute

    /// Writes each file in turn. When a later file fails, the files already written keep their
    /// ledger rows and the failure is reported, so no written entry is left without a row.
    func execute(_ change: NativeConfigChange) throws -> NativeExecutionResult {
        var result = NativeExecutionResult()
        guard change.refusal == nil else { return result }
        var written: Set<String> = []
        for (index, edit) in change.edits.enumerated() {
            do {
                try FileManager.default.createDirectory(
                    at: edit.snapshot.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let backup = try writer.write(edit.newText, replacing: edit.snapshot) {
                    result.backups.append(backup)
                }
                written.insert(edit.snapshot.url.path)
            } catch {
                // Nothing written yet: let the caller re-plan or report.
                if index == 0 { throw error }
                result.warnings.append(String(localized: "\(edit.snapshot.url.path) was not updated: \(error.localizedDescription)"))
            }
        }
        let editedFiles = Set(change.edits.map(\.snapshot.url.path))
        // A row whose file needed no edit (it shares an item already there) is kept too.
        result.insertedEntries = change.ledgerInserts.filter {
            written.contains($0.filePath) || !editedFiles.contains($0.filePath)
        }
        result.deletedEntryIDs = change.ledgerDeletes.filter { id in
            // A row with no edit (its item was already gone) is safe to drop.
            guard let file = change.ledgerDeleteFiles[id] else { return true }
            return written.contains(file) || !editedFiles.contains(file)
        }
        return result
    }

    // MARK: - Observe

    func observe(scope: NativeConfigScope, ledger: [ManagedConfigEntry]) -> NativeObservation {
        var observation = NativeObservation()
        do {
            let list = try readList(scope)
            let file = list.snapshot.url.path
            for item in list.items ?? [] {
                guard let slug = collectionSlug(item, scope: scope) else { continue }
                let owned = ledger.first {
                    $0.harnessID == harnessID && $0.projectID == scope.projectID && $0.filePath == file
                        && $0.writtenValue == item
                }
                observation.entries.append(.init(slug: slug, enabled: true, ledgerEntryID: owned?.id))
            }
        } catch {
            observation.unreadableReason = error.localizedDescription
        }
        return observation
    }

    // MARK: - Toggles (D3)

    /// Sets or clears one of Amp's skill-directory toggles. The `Bool?` the caller keeps in
    /// `NativeHarnessSettingsRecord` is the ownership marker: a key is removed only when Skills
    /// Manager set it and the file still holds `true`.
    enum ToggleOutcome: Equatable {
        case edit(NativeConfigEdit)
        case unchanged
        case refused(NativePlanRefusal)
    }

    func planToggle(key: String, enabled: Bool, setByApp: Bool) -> ToggleOutcome {
        let url = globalSettingsFile
        let manual = "\"\(key)\": true"
        guard key == Self.disableGlobalAgentsSkillsKey || key == Self.disableClaudeCodeSkillsKey else {
            return .refused(.configNotEditable(file: url.path, reason: String(localized: "Unknown Amp setting \(key)."), manualEntry: manual))
        }
        do {
            let snapshot = try writer.read(url)
            let text = try snapshot.text
            let current = try ConfigTextEditor.bool(at: [key], in: text)
            if enabled {
                if current == true { return .unchanged }
                if current == false { return .refused(.unownedEntry(file: snapshot.url.path, keyPath: [key])) }
                let newText = try ConfigTextEditor.setBool(true, at: [key], in: text)
                return .edit(.init(snapshot: snapshot, operation: .setBool(path: [key], value: true), newText: newText))
            }
            guard let current else { return .unchanged }
            guard setByApp else { return .refused(.unownedEntry(file: snapshot.url.path, keyPath: [key])) }
            guard current else {
                return .refused(.changedExternally(file: snapshot.url.path, keyPath: [key], expected: "true"))
            }
            let newText = try ConfigTextEditor.removeKey(at: [key], in: text)
            return .edit(.init(snapshot: snapshot, operation: .removeKey(path: [key]), newText: newText))
        } catch {
            return .refused(.configNotEditable(file: url.path, reason: error.localizedDescription, manualEntry: manual))
        }
    }

    // MARK: - Paths

    /// Amp's resolution: `~` against home, relative against the workspace root (the project
    /// root; for the user file, unknowable here, so never ours), then realpath.
    private func canonicalPath(_ item: String, scope: NativeConfigScope) -> String? {
        let trimmed = item.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let url: URL
        if trimmed == "~" {
            url = home
        } else if trimmed.hasPrefix("~/") {
            url = home.appendingPathComponent(String(trimmed.dropFirst(2)))
        } else if trimmed.hasPrefix("/") {
            url = URL(fileURLWithPath: trimmed)
        } else if case let .project(_, root) = scope {
            url = root.appendingPathComponent(trimmed)
        } else {
            return nil
        }
        var path = ConfigFileWriter.canonicalURL(url).path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    /// The slug when `item` names `collections/<slug>/skills`.
    private func collectionSlug(_ item: String, scope: NativeConfigScope) -> String? {
        guard let path = canonicalPath(item, scope: scope) else { return nil }
        let url = URL(fileURLWithPath: path)
        guard url.lastPathComponent == "skills" else { return nil }
        let collection = url.deletingLastPathComponent()
        guard collection.deletingLastPathComponent().path == ConfigFileWriter.canonicalURL(collectionsDirectory).path else {
            return nil
        }
        return CollectionSlug.isValid(collection.lastPathComponent) ? collection.lastPathComponent : nil
    }
}
