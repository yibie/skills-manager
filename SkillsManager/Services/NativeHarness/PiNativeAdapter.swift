import Foundation

/// Pi reads a Collection as a local package: an absolute path string in `packages`.
/// Global: `~/.pi/agent/settings.json`. Project: `<project>/.pi/settings.json`, which Pi
/// reads only for a trusted project (Phase 0 2a, 2c). No `pi` command is ever run.
struct PiNativeAdapter: NativeHarnessAdapter {
    static let harnessID = "pi"
    static let packagesKey = "packages"

    /// Expands `~` in entries. Pi uses the same home.
    let home: URL
    /// Pi's agent directory, `~/.pi/agent` unless the caller knows better.
    let agentDirectory: URL
    /// `~/.skills-manager/collections`.
    let collectionsDirectory: URL
    let backupRoot: URL

    var harnessID: String { Self.harnessID }

    init(home: URL, agentDirectory: URL? = nil, collectionsDirectory: URL, backupRoot: URL) {
        self.home = home
        self.agentDirectory = agentDirectory ?? home.appendingPathComponent(".pi/agent", isDirectory: true)
        self.collectionsDirectory = collectionsDirectory
        self.backupRoot = backupRoot
    }

    private var writer: ConfigFileWriter { ConfigFileWriter(backupRoot: backupRoot) }

    var globalSettingsFile: URL { agentDirectory.appendingPathComponent("settings.json") }
    var trustFile: URL { agentDirectory.appendingPathComponent("trust.json") }

    func settingsFile(for scope: NativeConfigScope) -> URL {
        switch scope {
        case .global: globalSettingsFile
        case let .project(_, root): root.appendingPathComponent(".pi/settings.json")
        }
    }

    /// Relative entries resolve against these, as in Pi's `getBaseDirForScope`.
    private func baseDirectory(for scope: NativeConfigScope) -> URL {
        switch scope {
        case .global: agentDirectory
        case let .project(_, root): root.appendingPathComponent(".pi", isDirectory: true)
        }
    }

    /// The string written to `packages`: absolute, no trailing slash.
    func packagePath(slug: String) -> String {
        ConfigFileWriter.canonicalURL(collectionsDirectory.appendingPathComponent(slug)).path
    }

    // MARK: - Prepare

    /// Pi needs no registration. Spawning `pi` is avoided: nothing proves it side-effect free.
    func prepare() throws -> NativePreparation {
        NativePreparation(version: nil, registeredMarketplace: false)
    }

    func preparationPreview() -> [String] { [] }

    // MARK: - Plan

    func plan(
        _ action: NativeAction,
        collection: NativeCollectionRef,
        scope: NativeConfigScope,
        ledger: [ManagedConfigEntry]
    ) throws -> NativeConfigChange {
        var change = NativeConfigChange(harnessID: harnessID, collection: collection, scope: scope, action: action)
        let value = packagePath(slug: collection.slug)
        let manualEntry = "\"packages\": [\"\(value)\"]"
        let url = settingsFile(for: scope)

        if scope == .global, !FileManager.default.fileExists(atPath: agentDirectory.path) {
            change.refusal = .configNotEditable(
                file: url.path,
                reason: String(localized: "Pi is not set up on this Mac (\(agentDirectory.path) does not exist)."),
                manualEntry: manualEntry
            )
            return change
        }

        let snapshot = try writer.read(url)
        let file = snapshot.url.path
        let text: String
        let elements: [ConfigTextEditor.ArrayElement]
        do {
            text = try StrictJSON.text(of: snapshot, harness: "Pi")
            elements = try ConfigTextEditor.arrayElements(at: [Self.packagesKey], in: text) ?? []
        } catch {
            change.refusal = .configNotEditable(file: file, reason: error.localizedDescription, manualEntry: manualEntry)
            return change
        }
        let target = canonicalPath(value, scope: scope)
        let samePath = elements.filter { element in
            switch element {
            case let .string(entry): canonicalPath(entry, scope: scope) == target
            case let .object(source?, _): canonicalPath(source, scope: scope) == target
            default: false
            }
        }
        let exact = elements.contains(.string(value))
        let owned = ledger.first { entry in
            entry.harnessID == harnessID && entry.collectionID == collection.id
                && entry.projectID == scope.projectID && entry.scope == scope.storageName
                && entry.filePath == file && entry.writtenValue == value
        }

        switch action {
        case .enable:
            if !samePath.isEmpty {
                // Already listed. Ours and intact: nothing to do. Anything else is not ours.
                if owned == nil || !exact {
                    change.refusal = .unownedEntry(file: file, keyPath: [Self.packagesKey])
                }
                return change
            }
            let newText: String
            do {
                newText = try ConfigTextEditor.appendString(value, toArrayAt: [Self.packagesKey], in: text)
            } catch {
                change.refusal = .configNotEditable(file: file, reason: error.localizedDescription, manualEntry: manualEntry)
                return change
            }
            guard StrictJSON.isObject(newText) else {
                change.refusal = .configNotEditable(file: file, reason: StrictJSON.Failure.notStrictJSON(harness: "Pi").localizedDescription, manualEntry: manualEntry)
                return change
            }
            change.edits = [.init(snapshot: snapshot, operation: .appendString(path: [Self.packagesKey], value: value), newText: newText)]
            // A ledger row for an entry that has since vanished is reused, not duplicated.
            guard owned == nil else { return change }
            change.ledgerInserts = [ManagedConfigEntry(
                id: UUID(),
                harnessID: harnessID,
                scope: scope.storageName,
                projectID: scope.projectID,
                collectionID: collection.id,
                filePath: file,
                entryKind: .arrayElement,
                keyPath: [Self.packagesKey],
                writtenValue: value,
                createdAt: Date()
            )]

        case .disable:
            guard let owned else {
                if !samePath.isEmpty {
                    change.refusal = .unownedEntry(file: file, keyPath: [Self.packagesKey])
                }
                return change
            }
            if exact {
                let newText: String
                do {
                    newText = try ConfigTextEditor.removeString(value, fromArrayAt: [Self.packagesKey], in: text)
                } catch {
                    change.refusal = .configNotEditable(file: file, reason: error.localizedDescription, manualEntry: manualEntry)
                    return change
                }
                guard StrictJSON.isObject(newText) else {
                    change.refusal = .configNotEditable(file: file, reason: StrictJSON.Failure.notStrictJSON(harness: "Pi").localizedDescription, manualEntry: manualEntry)
                    return change
                }
                change.edits = [.init(snapshot: snapshot, operation: .removeString(path: [Self.packagesKey], value: value), newText: newText)]
            } else if !samePath.isEmpty {
                // Rewritten to another form (for example by `pi install`). Not the string we own.
                change.refusal = .changedExternally(file: file, keyPath: [Self.packagesKey], expected: value)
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

    func observe(scope: NativeConfigScope, ledger: [ManagedConfigEntry]) -> NativeObservation {
        var observation = NativeObservation()
        do {
            let snapshot = try writer.read(settingsFile(for: scope))
            let file = snapshot.url.path
            let elements = try ConfigTextEditor.arrayElements(at: [Self.packagesKey], in: try StrictJSON.text(of: snapshot, harness: "Pi")) ?? []
            for element in elements {
                let source: String
                let enabled: Bool
                let isString: Bool
                switch element {
                case let .string(entry): (source, enabled, isString) = (entry, true, true)
                case let .object(entry?, emptySkills): (source, enabled, isString) = (entry, !emptySkills, false)
                default: continue
                }
                guard let slug = collectionSlug(source, scope: scope) else { continue }
                let owned = isString ? ledger.first { entry in
                    entry.harnessID == harnessID && entry.projectID == scope.projectID
                        && entry.scope == scope.storageName && entry.filePath == file && entry.writtenValue == source
                } : nil
                observation.entries.append(.init(slug: slug, enabled: enabled, ledgerEntryID: owned?.id))
            }
        } catch {
            observation.unreadableReason = error.localizedDescription
        }
        if case let .project(_, root) = scope, !observation.entries.isEmpty {
            switch projectTrust(root) {
            case .trusted: break
            case .notTrusted: observation.inactiveReason = String(localized: "Configured, not active: project not trusted in Pi")
            case let .unknown(reason): observation.inactiveReason = String(localized: "Configured, trust unknown: \(reason)")
            }
        }
        return observation
    }

    // MARK: - Trust (read-only)

    enum ProjectTrust: Equatable {
        case trusted
        case notTrusted
        case unknown(String)
    }

    /// Mirrors Pi's `findNearestTrustEntry`: realpath the project, walk up, first true/false
    /// wins, `null` is skipped. No decision means untrusted, because a project with
    /// `.pi/settings.json` requires trust. Never writes `trust.json`.
    func projectTrust(_ root: URL) -> ProjectTrust {
        guard let data = try? Data(contentsOf: trustFile) else { return .notTrusted }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .unknown(String(localized: "\(trustFile.path) is not a JSON object"))
        }
        var current = ConfigFileWriter.canonicalURL(root).path
        while true {
            // Only JSON true/false decide; `null` and anything else is skipped, as in Pi.
            if let value = object[current] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() {
                return value.boolValue ? .trusted : .notTrusted
            }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current || parent.isEmpty { return .notTrusted }
            current = parent
        }
    }

    // MARK: - Paths

    /// Pi's resolution: `~` against home, relative against the scope's base directory, then
    /// realpath. Non-local sources (`npm:`, `git:`, URLs) never match.
    private func canonicalPath(_ entry: String, scope: NativeConfigScope) -> String? {
        let trimmed = entry.trimmingCharacters(in: .whitespaces)
        let nonLocal = ["npm:", "git:", "github:", "http:", "https:", "ssh:", "builtin:"]
        guard !trimmed.isEmpty, !nonLocal.contains(where: trimmed.hasPrefix) else { return nil }
        let url: URL
        if trimmed == "~" {
            url = home
        } else if trimmed.hasPrefix("~/") {
            url = home.appendingPathComponent(String(trimmed.dropFirst(2)))
        } else if trimmed.hasPrefix("/") {
            url = URL(fileURLWithPath: trimmed)
        } else {
            url = baseDirectory(for: scope).appendingPathComponent(trimmed)
        }
        return ConfigFileWriter.canonicalURL(url).path
    }

    /// The slug when `entry` names a directory directly under `collections/`.
    private func collectionSlug(_ entry: String, scope: NativeConfigScope) -> String? {
        guard let path = canonicalPath(entry, scope: scope) else { return nil }
        let url = URL(fileURLWithPath: path)
        guard url.deletingLastPathComponent().path == ConfigFileWriter.canonicalURL(collectionsDirectory).path else {
            return nil
        }
        let slug = url.lastPathComponent
        return CollectionSlug.isValid(slug) ? slug : nil
    }
}
