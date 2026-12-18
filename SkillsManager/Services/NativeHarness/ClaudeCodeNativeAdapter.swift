import Foundation

/// Claude Code reads a Collection as a plugin of the local `skills-manager` marketplace.
/// Enable writes `enabledPlugins."<slug>@skills-manager": true` and nothing else: no
/// `claude plugin install` (plan §1.5, Phase 0). Claude Code may still write an install record.
struct ClaudeCodeNativeAdapter: NativeHarnessAdapter {
    static let harnessID = "claude-code"
    static let marketplaceName = AgentRegistry.skillsManagerMarketplaceName

    /// Drives both the settings path and the child process HOME, so they cannot disagree.
    let home: URL
    /// The marketplace root, `~/.skills-manager`.
    let marketplaceRoot: URL
    let backupRoot: URL
    let runner: NativeCommandRunning
    let locateClaude: @Sendable () -> URL?
    var commandTimeout: TimeInterval = 90

    var harnessID: String { Self.harnessID }

    init(
        home: URL,
        marketplaceRoot: URL,
        backupRoot: URL,
        runner: NativeCommandRunning,
        locateClaude: (@Sendable () -> URL?)? = nil
    ) {
        self.home = home
        self.marketplaceRoot = marketplaceRoot
        self.backupRoot = backupRoot
        self.runner = runner
        self.locateClaude = locateClaude ?? {
            HarnessExecutableLocator(home: home, runner: runner).locate("claude")
        }
    }

    var settingsFile: URL { home.appendingPathComponent(".claude/settings.json") }

    /// Global: `~/.claude/settings.json`. Project: `.claude/settings.local.json`, which Claude
    /// Code reads for `enabledPlugins` (Phase 0 1f) and which is meant to stay out of Git (D2).
    func settingsFile(for scope: NativeConfigScope) -> URL {
        switch scope {
        case .global: settingsFile
        case let .project(_, root): root.appendingPathComponent(".claude/settings.local.json")
        }
    }

    static func pluginKey(slug: String) -> String { "\(slug)@\(marketplaceName)" }

    private var writer: ConfigFileWriter { ConfigFileWriter(backupRoot: backupRoot) }

    // MARK: - Prepare

    func prepare() throws -> NativePreparation {
        guard let claude = locateClaude() else { throw NativeHarnessError.executableNotFound("claude") }
        let version = (try? run(claude, ["--version"]))
            .flatMap { $0.terminationStatus == 0 ? $0.combinedOutput : nil }
            .flatMap { $0.split(whereSeparator: \.isNewline).first.map(String.init) }

        let list = try run(claude, ["plugin", "marketplace", "list", "--json"])
        guard list.terminationStatus == 0 else {
            throw NativeHarnessError.commandFailed(
                command: "claude plugin marketplace list --json",
                status: list.terminationStatus,
                output: list.combinedOutput
            )
        }
        if let existing = Self.marketplacePaths(fromListJSON: list.stdout)[Self.marketplaceName] {
            guard Self.samePath(existing, marketplaceRoot.path) else {
                throw NativeHarnessError.marketplaceConflict(name: Self.marketplaceName, existingPath: existing)
            }
            return NativePreparation(version: version, registeredMarketplace: false)
        }

        // `marketplace add` rewrites settings.json itself, outside ConfigTextEditor, so keep the
        // user's bytes first. Without this the only backup would be of the CLI's output.
        let backup = try writer.backupCurrent(settingsFile)
        let add = try run(claude, ["plugin", "marketplace", "add", marketplaceRoot.path])
        guard add.terminationStatus == 0 else {
            throw NativeHarnessError.commandFailed(
                command: "claude plugin marketplace add \(marketplaceRoot.path)",
                status: add.terminationStatus,
                output: add.combinedOutput
            )
        }
        return NativePreparation(version: version, registeredMarketplace: true, backups: backup.map { [$0] } ?? [])
    }

    func preparationPreview() -> [String] {
        let registered = (try? writer.read(settingsFile))
            .flatMap { try? $0.text }
            .flatMap { try? ConfigTextEditor.string(
                at: ["extraKnownMarketplaces", Self.marketplaceName, "source", "path"],
                in: $0
            ) }
        guard registered == nil else { return [] }
        return [
            String(localized: "Register \(marketplaceRoot.path) as the Claude Code marketplace \"\(Self.marketplaceName)\" (claude plugin marketplace add). Claude Code adds extraKnownMarketplaces.\(Self.marketplaceName) to \(settingsFile.path)."),
        ]
    }

    /// `{name: path}` from `claude plugin marketplace list --json`. Leading noise is skipped.
    static func marketplacePaths(fromListJSON data: Data) -> [String: String] {
        guard let text = String(data: data, encoding: .utf8),
              let start = text.firstIndex(of: "["),
              let end = text.lastIndex(of: "]"),
              start < end,
              let array = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [[String: Any]]
        else { return [:] }
        var result: [String: String] = [:]
        for item in array {
            guard let name = item["name"] as? String else { continue }
            result[name] = (item["path"] as? String) ?? (item["installLocation"] as? String) ?? ""
        }
        return result
    }

    private static func samePath(_ lhs: String, _ rhs: String) -> Bool {
        ConfigFileWriter.canonicalURL(URL(fileURLWithPath: lhs)).path
            == ConfigFileWriter.canonicalURL(URL(fileURLWithPath: rhs)).path
    }

    // MARK: - Plan

    func plan(
        _ action: NativeAction,
        collection: NativeCollectionRef,
        scope: NativeConfigScope,
        ledger: [ManagedConfigEntry]
    ) throws -> NativeConfigChange {
        var change = NativeConfigChange(harnessID: harnessID, collection: collection, scope: scope, action: action)
        let key = Self.pluginKey(slug: collection.slug)
        let keyPath = ["enabledPlugins", key]
        let manualEntry = "\"enabledPlugins\": { \"\(key)\": true }"

        let snapshot = try writer.read(settingsFile(for: scope))
        let file = snapshot.url.path
        let text: String
        let plugins: [String: Bool]
        do {
            text = try StrictJSON.text(of: snapshot, harness: "Claude Code")
            plugins = try ConfigTextEditor.boolMap(at: ["enabledPlugins"], in: text) ?? [:]
        } catch {
            change.refusal = .configNotEditable(file: file, reason: error.localizedDescription, manualEntry: manualEntry)
            return change
        }
        let owned = ledger.first {
            $0.harnessID == harnessID && $0.scope == scope.storageName && $0.projectID == scope.projectID
                && $0.collectionID == collection.id && $0.keyPath == keyPath
        }

        switch action {
        case .enable:
            if let current = plugins[key] {
                if owned == nil {
                    change.refusal = .unownedEntry(file: file, keyPath: keyPath)
                } else if !current {
                    change.refusal = .changedExternally(file: file, keyPath: keyPath, expected: "true")
                }
                return change
            }
            do {
                let newText = try ConfigTextEditor.setBool(true, at: keyPath, in: text)
                guard StrictJSON.isObject(newText) else {
                    throw StrictJSON.Failure.notStrictJSON(harness: "Claude Code")
                }
                change.edits = [.init(snapshot: snapshot, operation: .setBool(path: keyPath, value: true), newText: newText)]
            } catch {
                change.refusal = .configNotEditable(file: file, reason: error.localizedDescription, manualEntry: manualEntry)
                return change
            }
            // A ledger row for a key that has since vanished is reused, not duplicated.
            if owned == nil {
                change.ledgerInserts = [ManagedConfigEntry(
                    id: UUID(),
                    harnessID: harnessID,
                    scope: scope.storageName,
                    projectID: scope.projectID,
                    collectionID: collection.id,
                    filePath: file,
                    entryKind: .objectKey,
                    keyPath: keyPath,
                    writtenValue: "true",
                    createdAt: Date()
                )]
            }

        case .disable:
            guard let owned else {
                if plugins[key] != nil {
                    change.refusal = .unownedEntry(file: file, keyPath: keyPath)
                }
                return change
            }
            switch plugins[key] {
            case .some(true):
                do {
                    let newText = try ConfigTextEditor.removeKey(at: keyPath, in: text)
                    guard StrictJSON.isObject(newText) else {
                        throw StrictJSON.Failure.notStrictJSON(harness: "Claude Code")
                    }
                    change.edits = [.init(snapshot: snapshot, operation: .removeKey(path: keyPath), newText: newText)]
                } catch {
                    change.refusal = .configNotEditable(
                        file: file,
                        reason: error.localizedDescription,
                        manualEntry: "remove \"\(key)\" from \"enabledPlugins\""
                    )
                    return change
                }
            case .some(false):
                change.refusal = .changedExternally(file: file, keyPath: keyPath, expected: owned.writtenValue)
                return change
            case .none:
                break // Already gone; only the ledger row and the install record remain.
            }
            change.ledgerDeletes = [owned.id]
            // The app never runs `plugin install`, so normally there is no record and
            // `uninstall` would exit 1 ("not found in installed plugins"). Run it only to clear
            // a record someone else created, such as a manual `claude plugin install`.
            switch scope {
            case .global where hasInstallRecord(key):
                change.followUps = [.init(
                    arguments: ["plugin", "uninstall", key, "--scope", "user"],
                    summary: String(localized: "Clear Claude Code's install record for \(key)")
                )]
            case let .project(_, root) where hasLocalInstallRecord(key, projectRoot: root):
                // Run from the project: `--scope local` means the working directory's project.
                // Without a record it fails with `not installed in local scope` (Task 0).
                change.followUps = [.init(
                    arguments: ["plugin", "uninstall", key, "--scope", "local"],
                    summary: String(localized: "Clear Claude Code's local install record for \(key)"),
                    workingDirectory: root
                )]
            default:
                break
            }
            let otherOwned = ledger.contains { $0.harnessID == harnessID && $0.id != owned.id }
            var otherKeys = plugins.keys.contains { $0 != key && $0.hasSuffix("@\(Self.marketplaceName)") }
            if scope != .global, !otherKeys {
                // A key in the user's settings needs the marketplace too, owned or not.
                let globalKeys = (try? writer.read(settingsFile))
                    .flatMap { try? StrictJSON.text(of: $0, harness: "Claude Code") }
                    .flatMap { try? ConfigTextEditor.boolMap(at: ["enabledPlugins"], in: $0) } ?? [:]
                otherKeys = globalKeys.keys.contains { $0.hasSuffix("@\(Self.marketplaceName)") }
            }
            if !otherOwned && !otherKeys {
                change.followUps.append(.init(
                    arguments: ["plugin", "marketplace", "remove", Self.marketplaceName],
                    summary: String(localized: "Unregister the \(Self.marketplaceName) marketplace: no Collection uses it")
                ))
            }
        }
        return change
    }

    var installRecordsFile: URL { home.appendingPathComponent(".claude/plugins/installed_plugins.json") }

    /// Only decides whether cleanup is needed; never used as state (plan §1.3).
    /// An unreadable file counts as a record, so cleanup is attempted and any failure reported.
    func hasInstallRecord(_ key: String) -> Bool {
        guard let data = try? Data(contentsOf: installRecordsFile) else { return false }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let plugins = root["plugins"] as? [String: Any] else { return true }
        return plugins[key] != nil
    }

    /// A `local` record for this project. Task 0 never saw one; Phase 0 saw one once.
    /// An unreadable file counts as a record, as above.
    func hasLocalInstallRecord(_ key: String, projectRoot: URL) -> Bool {
        guard let data = try? Data(contentsOf: installRecordsFile) else { return false }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let plugins = root["plugins"] as? [String: Any] else { return true }
        guard let records = plugins[key] as? [[String: Any]] else { return false }
        let project = ConfigFileWriter.canonicalURL(projectRoot).path
        return records.contains { record in
            guard record["scope"] as? String == "local", let path = record["projectPath"] as? String else { return false }
            return ConfigFileWriter.canonicalURL(URL(fileURLWithPath: path)).path == project
        }
    }

    // MARK: - Execute

    func execute(_ change: NativeConfigChange) throws -> NativeExecutionResult {
        var result = NativeExecutionResult()
        guard change.refusal == nil else { return result }
        for edit in change.edits {
            if let backup = try writer.write(edit.newText, replacing: edit.snapshot) {
                result.backups.append(backup)
            }
        }
        result.insertedEntries = change.ledgerInserts
        result.deletedEntryIDs = change.ledgerDeletes

        guard !change.followUps.isEmpty else { return result }
        guard let claude = locateClaude() else {
            result.warnings = change.followUps.map { String(localized: "\($0.summary): claude was not found") }
            return result
        }
        for command in change.followUps {
            do {
                let output = try run(claude, command.arguments, directory: command.workingDirectory)
                if output.terminationStatus != 0 {
                    result.warnings.append("\(command.summary): \(output.combinedOutput)")
                }
            } catch {
                result.warnings.append("\(command.summary): \(error.localizedDescription)")
            }
        }
        return result
    }

    // MARK: - Observe

    /// Reads `enabledPlugins` only. Never reads installed_plugins.json or the CLI (plan §1.3).
    func observe(scope: NativeConfigScope, ledger: [ManagedConfigEntry]) -> NativeObservation {
        var observation = NativeObservation()
        do {
            let snapshot = try writer.read(settingsFile(for: scope))
            let plugins = try ConfigTextEditor.boolMap(at: ["enabledPlugins"], in: try StrictJSON.text(of: snapshot, harness: "Claude Code")) ?? [:]
            let suffix = "@\(Self.marketplaceName)"
            for (key, enabled) in plugins.sorted(by: { $0.key < $1.key }) where key.hasSuffix(suffix) {
                let owned = ledger.first {
                    $0.harnessID == harnessID && $0.scope == scope.storageName && $0.projectID == scope.projectID
                        && $0.keyPath == ["enabledPlugins", key]
                }
                observation.entries.append(.init(
                    slug: String(key.dropLast(suffix.count)),
                    enabled: enabled,
                    ledgerEntryID: owned?.id
                ))
            }
        } catch {
            observation.unreadableReason = error.localizedDescription
        }
        return observation
    }

    // MARK: - Verify

    /// `claude plugin details <key>` (plan §1.5). Exit 1 with "not found" when Claude Code does
    /// not load it (2.1.332, probed); exit 0 lists `Skills (N)  a, b, c`.
    func verify(slug: String, expectedSkillNames: [String]) -> NativeHealth {
        let key = Self.pluginKey(slug: slug)
        guard let claude = locateClaude() else { return .unverified(String(localized: "claude was not found")) }
        let result: BoundedProcessResult
        do {
            result = try run(claude, ["plugin", "details", key])
        } catch {
            return .unverified(error.localizedDescription)
        }
        let output = result.combinedOutput
        if result.timedOut { return .unverified(String(localized: "`claude plugin details \(key)` timed out")) }
        if result.terminationStatus != 0 {
            return output.localizedCaseInsensitiveContains("not found")
                ? .broken(String(localized: "Claude Code does not load \(key). Check that \(settingsFile.path) is plain JSON and the marketplace is registered."))
                : .unverified(String(localized: "`claude plugin details \(key)` failed (exit \(result.terminationStatus)): \(output)"))
        }
        guard let loaded = Self.skillNames(fromDetails: output) else {
            return .unverified(String(localized: "Could not read the Skills list from `claude plugin details \(key)`."))
        }
        let missing = expectedSkillNames.filter { !loaded.contains($0) }
        return missing.isEmpty
            ? .healthy
            : .broken(String(localized: "Claude Code loads \(key) without: \(missing.joined(separator: ", "))."))
    }

    /// The names after `Skills (N)`. `nil` when the line is missing or the count disagrees.
    static func skillNames(fromDetails output: String) -> Set<String>? {
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("Skills ("), let close = trimmed.firstIndex(of: ")"),
                  let count = Int(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 8)..<close])
            else { continue }
            let rest = trimmed[trimmed.index(after: close)...].trimmingCharacters(in: .whitespaces)
            let names = rest.isEmpty ? [] : rest.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            return names.count == count ? Set(names) : nil
        }
        return nil
    }

    // MARK: - Private

    private func run(_ claude: URL, _ arguments: [String], directory: URL? = nil) throws -> BoundedProcessResult {
        try runner.run(executable: claude, arguments: arguments, home: home, directory: directory, timeout: commandTimeout)
    }
}
