import Foundation
import SwiftData

/// Owns the order of a native enable or disable. Adapters only plan, write and observe.
///
/// Enable: slug → refuse members outside the library → materialize → prepare (may write the
/// harness config itself) → re-plan → compare with the preview → execute → ledger insert.
/// Disable: plan → execute (remove owned key, then follow-up CLI calls) → ledger delete →
/// remove the Collection directory once no harness uses it.
@MainActor
struct NativeCollectionService {
    let materializer: CollectionMaterializer
    let adapter: any NativeHarnessAdapter
    let modelContext: ModelContext
    /// Re-plan attempts when the config file changes between plan and write.
    var maximumAttempts = 3

    /// Harnesses with a native route. A new adapter is added here and nowhere else.
    nonisolated static let supportedHarnessIDs = [
        ClaudeCodeNativeAdapter.harnessID, PiNativeAdapter.harnessID, AmpNativeAdapter.harnessID,
        OpenCodeNativeAdapter.harnessID,
    ]

    /// The real `~/.skills-manager` and the real harness config. Only the app calls this;
    /// tests inject. `nil` for a harness without a native route.
    static func live(harnessID: String, modelContext: ModelContext) -> NativeCollectionService? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let materializer = CollectionMaterializer(root: AgentRegistry.skillsManagerHome(home: home))
        // A project value replaces Amp's user value, so a global change also updates every
        // project bound to Amp natively.
        let projects = harnessID == AmpNativeAdapter.harnessID
            ? NativeProjectDestination.boundScopes(harnessID: harnessID, modelContext: modelContext)
            : []
        guard let adapter = liveAdapter(harnessID: harnessID, boundProjects: projects) else { return nil }
        return NativeCollectionService(materializer: materializer, adapter: adapter, modelContext: modelContext)
    }

    /// The adapter for the real home. `appCreatedKeyFiles` comes from project markers (Amp).
    nonisolated static func liveAdapter(
        harnessID: String,
        boundProjects: [NativeConfigScope] = [],
        appCreatedKeyFiles: Set<String> = []
    ) -> (any NativeHarnessAdapter)? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let root = AgentRegistry.skillsManagerHome(home: home)
        let collections = CollectionMaterializer(root: root).collectionsDirectory
        switch harnessID {
        case ClaudeCodeNativeAdapter.harnessID:
            return ClaudeCodeNativeAdapter(
                home: home,
                marketplaceRoot: root,
                backupRoot: ConfigFileWriter.defaultBackupRoot,
                runner: NativeProcessRunner()
            )
        case PiNativeAdapter.harnessID:
            // A Finder-launched app cannot see PI_CODING_AGENT_DIR from the user's shell.
            return PiNativeAdapter(
                home: home,
                collectionsDirectory: collections,
                backupRoot: ConfigFileWriter.defaultBackupRoot
            )
        case AmpNativeAdapter.harnessID:
            var adapter = AmpNativeAdapter(
                home: home,
                collectionsDirectory: collections,
                backupRoot: ConfigFileWriter.defaultBackupRoot,
                boundProjects: boundProjects
            )
            adapter.appCreatedKeyFiles = appCreatedKeyFiles
            return adapter
        case OpenCodeNativeAdapter.harnessID:
            // Same directory Mount uses. A Finder-launched app usually cannot see
            // OPENCODE_CONFIG or XDG_CONFIG_HOME from the user's shell.
            let environment = ProcessInfo.processInfo.environment
            return OpenCodeNativeAdapter(
                home: home,
                configDirectory: AgentRegistry.xdgConfig.appendingPathComponent("opencode", isDirectory: true),
                collectionsDirectory: collections,
                backupRoot: ConfigFileWriter.defaultBackupRoot,
                environmentConfigFile: environment["OPENCODE_CONFIG"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            )
        default:
            return nil
        }
    }

    struct Preview: Identifiable, Equatable {
        let id = UUID()
        let collectionID: UUID
        let collectionName: String
        let harnessID: String
        let action: NativeAction
        /// Harness state changes `prepare` will make first (enable only).
        let preparationSteps: [String]
        /// `nil` when the request is blocked before planning.
        let change: NativeConfigChange?
        /// Members that keep the Collection off the native route.
        let blockedMembers: [MaterializeReport.Refusal]
        let missingMemberIDs: [String]

        var isBlocked: Bool {
            !blockedMembers.isEmpty || !missingMemberIDs.isEmpty || change?.refusal != nil
        }
    }

    enum ServiceError: Error, Equatable, LocalizedError {
        case blocked
        case previewStale
        case configKeptChanging(String)
        case materializeIncomplete([String])

        var errorDescription: String? {
            switch self {
            case .blocked:
                String(localized: "This change is blocked. Review the preview.")
            case .previewStale:
                String(localized: "The harness config changed after the preview. Review a fresh preview.")
            case let .configKeptChanging(path):
                String(localized: "\(path) kept changing while Skills Manager tried to edit it. Nothing was written. Try again.")
            case let .materializeIncomplete(names):
                String(localized: "Some Collection members could not be linked: \(names.joined(separator: ", ")). Nothing was enabled.")
            }
        }
    }

    // MARK: - Route

    /// (Collection, harness) pairs enabled through user-level harness config: a global ledger
    /// row. The one definition of "native edge"; mode and `mountedAgentIDs` do not decide it.
    @MainActor
    static func nativeEdges(modelContext: ModelContext) -> Set<CollectionMountIntentEdge> {
        let rows = (try? modelContext.fetch(FetchDescriptor<ManagedConfigEntryRecord>())) ?? []
        return Set(rows.filter { $0.scope == NativeConfigScope.global.storageName }.map {
            CollectionMountIntentEdge(collectionID: $0.collectionID, agentID: $0.harnessID)
        })
    }

    /// Native when the edge exists (it stays native, and turns yellow, if a member later falls
    /// outside the library). Mount when the Collection is on for the agent without an edge: its
    /// links are there until the switch moves it. Otherwise (a new enable) native when the
    /// harness is switched to native and every member is in the library; else Mount.
    static func usesNativeRoute(
        collectionID: UUID,
        harnessID: String,
        mode: NativeHarnessMode,
        nativeEdges: Set<CollectionMountIntentEdge>,
        hasMountIntent: Bool,
        members: [Skill],
        missingMemberIDs: [String],
        materializer: CollectionMaterializer
    ) -> Bool {
        guard supportedHarnessIDs.contains(harnessID) else { return false }
        if nativeEdges.contains(CollectionMountIntentEdge(collectionID: collectionID, agentID: harnessID)) { return true }
        if hasMountIntent { return false }
        return mode == .native && missingMemberIDs.isEmpty && materializer.refusals(for: members).isEmpty
    }

    // MARK: - Shadowing

    /// Native folders each harness also reads, where a Skill with a member's name changes what
    /// loads (spec §4.4). Amp: measured (spec §5). OpenCode: its own folder (Task 7). Claude
    /// Code: ~/.claude/skills. Pi: its own folder.
    static func nativeFolders(harnessID: String, home: URL) -> [URL] {
        switch harnessID {
        case AmpNativeAdapter.harnessID:
            [home.appendingPathComponent(".config/agents/skills"), home.appendingPathComponent(".agents/skills"),
             home.appendingPathComponent(".claude/skills")]
        case OpenCodeNativeAdapter.harnessID:
            [AgentRegistry.xdgConfig.appendingPathComponent("opencode/skills")]
        case ClaudeCodeNativeAdapter.harnessID:
            [home.appendingPathComponent(".claude/skills")]
        case PiNativeAdapter.harnessID:
            [home.appendingPathComponent(".pi/agent/skills")]
        default:
            []
        }
    }

    /// What a same-named Skill in a native folder does, read from disk. One function for the
    /// Claude Code duplicate, the Amp notice and the OpenCode notice. An entry that resolves
    /// to the member itself is harmless: Claude Code deduplicates by real path (2.1.332), and
    /// the others load the same files.
    static func shadowing(harnessID: String, members: [Skill], folders: [URL]) -> [MountReport.Skipped] {
        members.flatMap { member -> [MountReport.Skipped] in
            let name = SymlinkInstaller.sanitize(member.name)
            let own = (member.canonicalPath ?? member.directoryPath).resolvingSymlinksInPath().standardizedFileURL.path
            return folders.compactMap { folder -> MountReport.Skipped? in
                let entry = folder.appendingPathComponent(name)
                guard (try? FileManager.default.attributesOfItem(atPath: entry.path)) != nil else { return nil }
                let same = entry.resolvingSymlinksInPath().standardizedFileURL.path == own
                switch harnessID {
                case ClaudeCodeNativeAdapter.harnessID where !same:
                    return .init(skillID: member.persistenceID, reason: String(localized: "Claude Code also loads \(entry.path), so it lists two different \(name) Skills: \(name) and <collection>:\(name)."))
                case AmpNativeAdapter.harnessID where !same:
                    return .init(skillID: member.persistenceID, reason: String(localized: "Amp loads \(entry.path) instead of the library copy of \(name)."))
                case OpenCodeNativeAdapter.harnessID where !same:
                    return .init(skillID: member.persistenceID, reason: String(localized: "OpenCode loads the library copy of \(name) and hides \(entry.path)."))
                case PiNativeAdapter.harnessID where !same:
                    return .init(skillID: member.persistenceID, reason: String(localized: "Pi finds two \(name) Skills; the first one found wins (\(entry.path))."))
                default:
                    return nil
                }
            }
        }
    }

    // MARK: - Ledger

    func ledger() throws -> [ManagedConfigEntry] {
        try modelContext.fetch(FetchDescriptor<ManagedConfigEntryRecord>()).compactMap(\.entry)
    }

    func hasLedgerEntries(collectionID: UUID) throws -> Bool {
        try ledger().contains { $0.collectionID == collectionID }
    }

    /// Global rows, which a Collection delete cannot remove yet (Task 9). Project rows are
    /// removed by the delete's Project Binding removal.
    func hasGlobalLedgerEntries(collectionID: UUID) throws -> Bool {
        try ledger().contains {
            $0.collectionID == collectionID && $0.scope != "project" && $0.scope != AmpNativeAdapter.projectMirrorScope
        }
    }

    // MARK: - Preview

    func preview(
        _ action: NativeAction,
        collection: CollectionRecord,
        members: [Skill],
        missingMemberIDs: [String],
        allCollections: [CollectionRecord]
    ) throws -> Preview {
        if CollectionSlug.assignMissing(allCollections) > 0 {
            try modelContext.save()
        }
        let blocked = action == .enable ? materializer.refusals(for: members) : []
        let missing = action == .enable ? missingMemberIDs : []
        let change: NativeConfigChange? = blocked.isEmpty && missing.isEmpty
            ? try adapter.plan(action, collection: reference(collection), scope: .global, ledger: ledger())
            : nil
        return Preview(
            collectionID: collection.id,
            collectionName: collection.name,
            harnessID: adapter.harnessID,
            action: action,
            preparationSteps: action == .enable && change?.refusal == nil ? adapter.preparationPreview() : [],
            change: change,
            blockedMembers: blocked,
            missingMemberIDs: missing
        )
    }

    // MARK: - Apply

    /// Re-checks the preview and runs it. Updates `mountedAgentIDs` and the ledger on success.
    func apply(_ preview: Preview, collection: CollectionRecord, members: [Skill]) async throws -> NativeExecutionResult {
        guard !preview.isBlocked, let previewed = preview.change else { throw ServiceError.blocked }
        let ref = reference(collection)
        let adapter = self.adapter

        var preparationBackups: [URL] = []
        if preview.action == .enable {
            do {
                let report = try materializer.materialize(slug: ref.slug, name: ref.name, members: members)
                let problems = report.refused.map(\.linkName) + report.failed
                guard problems.isEmpty else { throw ServiceError.materializeIncomplete(problems) }
                let preparation = try await Task.detached { try adapter.prepare() }.value
                preparationBackups = preparation.backups
                try recordVersion(preparation.version)
            } catch {
                rollBackUnusedDirectory(collection)
                throw error
            }
        }

        do {
            var result = try await execute(preview.action, previewed: previewed, ref: ref, collection: collection)
            result.backups = preparationBackups + result.backups
            if preview.action == .enable {
                let names = members.map { SymlinkInstaller.sanitize($0.name) }
                let slug = ref.slug
                let health = await Task.detached { adapter.verify(slug: slug, expectedSkillNames: names) }.value
                result.health = health
                switch health {
                case .healthy, .notChecked: break
                case let .broken(reason): result.warnings.append(reason)
                case let .unverified(reason): result.warnings.append(String(localized: "Could not check the result: \(reason)"))
                }
            }
            return result
        } catch {
            if preview.action == .enable { rollBackUnusedDirectory(collection) }
            throw error
        }
    }

    /// A failed enable must not leave a directory no ledger row will ever clean up. The
    /// marketplace registration stays: it is harmless with no enabledPlugins key, and the next
    /// enable reuses it.
    private func rollBackUnusedDirectory(_ collection: CollectionRecord) {
        guard (try? hasLedgerEntries(collectionID: collection.id)) == false,
              CollectionSlug.isValid(collection.slug) else { return }
        _ = try? materializer.removeCollection(slug: collection.slug)
    }

    private func execute(
        _ action: NativeAction,
        previewed: NativeConfigChange,
        ref: NativeCollectionRef,
        collection: CollectionRecord
    ) async throws -> NativeExecutionResult {
        let adapter = self.adapter
        for _ in 0..<maximumAttempts {
            let change = try adapter.plan(action, collection: ref, scope: .global, ledger: ledger())
            guard change.comparableEffect == previewed.comparableEffect else { throw ServiceError.previewStale }
            let result: NativeExecutionResult
            do {
                result = try await Task.detached { try adapter.execute(change) }.value
            } catch ConfigFileWriteError.changedSinceRead {
                continue
            }
            try commit(result, collection: collection)
            return result
        }
        throw ServiceError.configKeptChanging(previewed.edits.first?.snapshot.url.path ?? "")
    }

    private func commit(_ result: NativeExecutionResult, collection: CollectionRecord) throws {
        for entry in result.insertedEntries {
            modelContext.insert(ManagedConfigEntryRecord(entry))
        }
        if !result.deletedEntryIDs.isEmpty {
            let deleted = Set(result.deletedEntryIDs)
            for record in try modelContext.fetch(FetchDescriptor<ManagedConfigEntryRecord>())
            where deleted.contains(record.id) {
                modelContext.delete(record)
            }
        }
        let harnessID = adapter.harnessID
        // Global rows only: a project row is a Project Binding, not a global enable.
        let enabled = try modelContext.fetch(FetchDescriptor<ManagedConfigEntryRecord>()).contains {
            $0.collectionID == collection.id && $0.harnessID == harnessID
                && $0.scope == NativeConfigScope.global.storageName
        }
        if enabled {
            if !collection.mountedAgentIDs.contains(harnessID) { collection.mountedAgentIDs.append(harnessID) }
        } else {
            collection.mountedAgentIDs.removeAll { $0 == harnessID }
        }
        try modelContext.save()
        if try !hasLedgerEntries(collectionID: collection.id), CollectionSlug.isValid(collection.slug) {
            // No harness reads it any more. Removal refuses anything it did not write.
            _ = try? materializer.removeCollection(slug: collection.slug)
        }
    }

    private func recordVersion(_ version: String?) throws {
        let harnessID = adapter.harnessID
        let records = try modelContext.fetch(FetchDescriptor<NativeHarnessSettingsRecord>())
        let record = records.first { $0.harnessID == harnessID } ?? {
            let created = NativeHarnessSettingsRecord(harnessID: harnessID)
            modelContext.insert(created)
            return created
        }()
        record.lastObservedVersion = version
        try modelContext.save()
    }

    // MARK: - Status and sync

    /// Green when intent and observation agree and every member is linked; yellow otherwise.
    func status(
        collection: CollectionRecord,
        members: [Skill],
        missingMemberIDs: [String],
        observation: NativeObservation,
        shadowing: [MountReport.Skipped] = []
    ) -> (MountStatus, MountReport?) {
        let intent = collection.mountedAgentIDs.contains(adapter.harnessID)
        let enabled = observation.isEnabled(slug: collection.slug)
        var report = MountReport()
        report.skipped = missingMemberIDs.map { .init(skillID: $0, reason: ActivationService.missingLibraryMemberReason) }
            + materializer.refusals(for: members).map { .init(skillID: $0.skillID, reason: "\($0.reason)") }
        if let reason = observation.unreadableReason ?? observation.inactiveReason {
            report.skipped.append(.init(skillID: collection.slug, reason: reason))
        }
        if enabled { report.skipped += shadowing }
        let status: MountStatus
        if intent && enabled && report.skipped.isEmpty {
            status = .mounted
        } else if !intent && !enabled {
            status = .unmounted
        } else {
            status = .diverged
        }
        if status == .mounted { report.changed = members.map(\.persistenceID) }
        return (status, report.skipped.isEmpty ? nil : report)
    }

    /// Re-materializes Collections a harness reads, so member changes and renames reach it.
    /// Only Collections with ledger entries are touched. Nothing is removed here: an empty or
    /// reset store must never look like "every directory is orphaned". Errors surface in status.
    func syncMaterialized(collections: [CollectionRecord], skills: [Skill]) {
        guard let ledger = try? ledger() else { return }
        let used = Set(ledger.map(\.collectionID))
        for collection in collections where used.contains(collection.id) && CollectionSlug.isValid(collection.slug) {
            let members = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: skills).members
            _ = try? materializer.materialize(slug: collection.slug, name: collection.name, members: members)
        }
    }

    private func reference(_ collection: CollectionRecord) -> NativeCollectionRef {
        NativeCollectionRef(id: collection.id, slug: collection.slug, name: collection.name)
    }
}
