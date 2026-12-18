import Foundation
import SwiftData

/// A Project Binding destination that writes harness config instead of links:
/// `destinationIDs` stores `native:<harnessID>` (plan Task 8).
enum NativeProjectDestination {
    static let prefix = "native:"

    static func id(harnessID: String) -> String { prefix + harnessID }

    static func harnessID(from destinationID: String) -> String? {
        guard destinationID.hasPrefix(prefix) else { return nil }
        let harnessID = String(destinationID.dropFirst(prefix.count))
        return NativeCollectionService.supportedHarnessIDs.contains(harnessID) ? harnessID : nil
    }

    static func isNative(_ destinationID: String) -> Bool { destinationID.hasPrefix(prefix) }

    /// Offered only once the harness is switched to native (Task 9). Until then a 2.1 store
    /// sees no change.
    @MainActor
    static func offeredHarnessIDs(modelContext: ModelContext) -> [String] {
        let records = (try? modelContext.fetch(FetchDescriptor<NativeHarnessSettingsRecord>())) ?? []
        return NativeCollectionService.supportedHarnessIDs.filter { harnessID in
            records.contains { $0.harnessID == harnessID && $0.mode == NativeHarnessMode.native.rawValue }
        }
    }

    /// Projects with a native binding for the harness, located by their stored path. Amp needs
    /// them: a global change must update each project's own path value too.
    @MainActor
    static func boundScopes(harnessID: String, modelContext: ModelContext) -> [NativeConfigScope] {
        let destination = id(harnessID: harnessID)
        let bindings = (try? modelContext.fetch(FetchDescriptor<ProjectCollectionBindingRecord>())) ?? []
        let projectIDs = Set(bindings.filter { $0.destinationIDs.contains(destination) }.map(\.projectID))
        let projects = (try? modelContext.fetch(FetchDescriptor<BoundProjectRecord>())) ?? []
        return projects.filter { projectIDs.contains($0.id) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
            .map { .project(id: $0.id, root: URL(fileURLWithPath: $0.path)) }
    }
}

/// Project markers on `BoundProjectRecord.nativeConfigMarkers`.
enum NativeConfigMarker {
    static func createdFile(_ path: String) -> String { "file:" + path }
    static func createdKey(_ path: String) -> String { "key:" + path }

    static func createdFiles(_ markers: [String]) -> [String] {
        markers.filter { $0.hasPrefix("file:") }.map { String($0.dropFirst(5)) }
    }

    static func createdKeys(_ markers: [String]) -> Set<String> {
        Set(markers.filter { $0.hasPrefix("key:") }.map { String($0.dropFirst(4)) })
    }
}

/// What project-scope native config needs from the outside world. Task-local, so tests swap
/// it without threading a parameter through every Project Binding entry point.
struct ProjectNativeEnvironment: Sendable {
    var makeAdapter: @Sendable (_ harnessID: String, _ appCreatedKeyFiles: Set<String>) -> (any NativeHarnessAdapter)?
    var materializer: CollectionMaterializer
    /// Whether Git tracks `file` in the repository at `projectRoot`. `nil`: not a repository,
    /// or Git could not answer.
    var isTracked: @Sendable (_ file: URL, _ projectRoot: URL) -> Bool?

    @TaskLocal static var current: ProjectNativeEnvironment = .live

    static var live: ProjectNativeEnvironment {
        ProjectNativeEnvironment(
            makeAdapter: { harnessID, keys in
                NativeCollectionService.liveAdapter(harnessID: harnessID, appCreatedKeyFiles: keys)
            },
            materializer: CollectionMaterializer(
                root: AgentRegistry.skillsManagerHome(home: FileManager.default.homeDirectoryForCurrentUser)
            ),
            isTracked: gitTracks
        )
    }

    /// `git ls-files --error-unmatch`: exit 0 means tracked. Read-only.
    @Sendable static func gitTracks(_ file: URL, projectRoot: URL) -> Bool? {
        var runner = BoundedProcessRunner()
        runner.timeout = 5
        guard let result = try? runner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: ["-C", projectRoot.path, "ls-files", "--error-unmatch", "--", file.path]
        ), !result.timedOut else { return nil }
        if result.terminationStatus == 0 { return true }
        let stderr = String(decoding: result.stderr, as: UTF8.self)
        return stderr.contains("did not match") ? false : nil
    }
}

/// One config file a project operation writes, as the preview shows it.
struct ProjectNativeConfigFile: Equatable, Sendable {
    let path: String
    /// Skills Manager creates the file. Only such a file gets a Git exclusion.
    let created: Bool
    /// `nil` outside a Git repository or when Git could not answer. Filled for previews only.
    let tracked: Bool?
    /// Absolute paths the file will hold. A tracked file would share them with everyone.
    let absolutePaths: [String]
}

/// Enable or disable one Collection on one harness in one project.
struct ProjectNativeConfigOperation: Equatable, Sendable {
    let projectID: UUID
    let bindingIDs: [UUID]
    let harnessID: String
    let collectionID: UUID
    let collectionName: String
    let action: NativeAction
    /// `nil` when the operation is blocked before planning.
    let change: NativeConfigChange?
    /// Why nothing will be written, for a block before planning.
    let blockedReason: String?
    var files: [ProjectNativeConfigFile]
    /// Shown with the operation; not a refusal.
    var notes: [String]

    var isBlocked: Bool { blockedReason != nil || change?.refusal != nil }

    var key: String { "\(projectID) \(harnessID) \(collectionID) \(action)" }
}

/// Something a bound project's row must say about its native config, written or not: an
/// untrusted Pi project, an Amp project value that hides user-level Collections.
struct ProjectNativeConfigNotice: Equatable, Sendable {
    let projectID: UUID
    let collectionID: UUID
    let harnessID: String
    let text: [String]
}

struct ProjectNativeConfigResult: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        case applied(warnings: [String])
        case skipped(String)
        case failed(String)
    }

    let operation: ProjectNativeConfigOperation
    let outcome: Outcome

    var isApplied: Bool {
        if case .applied = outcome { return true }
        return false
    }
}

/// Plans and runs project-scope native config beside the link planner. Intent: every binding
/// with `native:<harness>` in an available project. Ownership: project ledger rows.
enum ProjectNativeConfigPlanner {
    /// The rule for all four harnesses in v1 (plan §1.1).
    static let globalCollectionNote =
        String(localized: "A Collection enabled for this agent in your user settings stays on in this project. Skills Manager cannot turn a user-level Collection off for one project.")

    struct ProjectInput {
        let record: BoundProjectRecord
        /// The validated root, or `nil` when the project cannot be reached now.
        let root: URL?
    }

    @MainActor
    static func plan(
        projects: [ProjectInput],
        bindings: [ProjectBindingIntentSnapshot],
        collections: [CollectionRecord],
        skills: [Skill],
        ledger: [ManagedConfigEntry],
        includeTracked: Bool,
        notices: inout [ProjectNativeConfigNotice],
        environment: ProjectNativeEnvironment = .current
    ) -> [ProjectNativeConfigOperation] {
        struct Target: Hashable {
            let projectID: UUID
            let harnessID: String
            let collectionID: UUID
        }

        let projectsByID = Dictionary(projects.map { ($0.record.id, $0) }, uniquingKeysWith: { first, _ in first })
        let collectionsByID = Dictionary(collections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var expected: [Target: [UUID]] = [:]
        for binding in bindings {
            for destinationID in binding.destinationIDs {
                guard let harnessID = NativeProjectDestination.harnessID(from: destinationID) else { continue }
                expected[Target(projectID: binding.projectID, harnessID: harnessID, collectionID: binding.collectionID), default: []]
                    .append(binding.id)
            }
        }
        let projectRows = ledger.filter { $0.scope == "project" && $0.projectID != nil }
        var owned = Set<Target>()
        for row in projectRows {
            guard let projectID = row.projectID else { continue }
            owned.insert(Target(projectID: projectID, harnessID: row.harnessID, collectionID: row.collectionID))
        }
        guard !expected.isEmpty || !owned.isEmpty else { return [] }

        // Planning needs a stable slug. It is saved with the next write.
        if collections.contains(where: { $0.slug.isEmpty }) {
            CollectionSlug.assignMissing(collections)
        }

        var operations: [ProjectNativeConfigOperation] = []
        let targets = Set(expected.keys).union(owned).sorted {
            ($0.projectID.uuidString, $0.harnessID, $0.collectionID.uuidString)
                < ($1.projectID.uuidString, $1.harnessID, $1.collectionID.uuidString)
        }
        for target in targets {
            let bindingIDs = (expected[target] ?? []).sorted { $0.uuidString < $1.uuidString }
            let action: NativeAction = expected[target] == nil ? .disable : .enable
            let collection = collectionsByID[target.collectionID]
            func blocked(_ reason: String) -> ProjectNativeConfigOperation {
                ProjectNativeConfigOperation(
                    projectID: target.projectID, bindingIDs: bindingIDs, harnessID: target.harnessID,
                    collectionID: target.collectionID, collectionName: collection?.name ?? target.collectionID.uuidString,
                    action: action, change: nil, blockedReason: reason, files: [], notes: []
                )
            }
            guard let project = projectsByID[target.projectID], let root = project.root else {
                // An enable in an unavailable project is already reported by the link graph.
                if action == .disable {
                    operations.append(blocked(String(localized: "The project cannot be reached, so its config entry stays until it can.")))
                }
                continue
            }
            guard let collection, CollectionSlug.isValid(collection.slug) else {
                if action == .disable {
                    let files = Set(projectRows.filter {
                        $0.projectID == target.projectID && $0.harnessID == target.harnessID && $0.collectionID == target.collectionID
                    }.map(\.filePath)).sorted()
                    operations.append(blocked(
                        String(localized: "The Collection no longer exists. Remove its entry from \(files.joined(separator: ", ")) by hand, then use Forget.")
                    ))
                }
                continue
            }
            let scope = NativeConfigScope.project(id: target.projectID, root: root)
            guard let adapter = environment.makeAdapter(
                target.harnessID,
                NativeConfigMarker.createdKeys(project.record.nativeConfigMarkers)
            ) else {
                operations.append(blocked(String(localized: "\(target.harnessID) has no native route.")))
                continue
            }

            if action == .enable {
                let resolution = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: skills)
                let refusals = environment.materializer.refusals(for: resolution.members)
                if !resolution.missingIDs.isEmpty || !refusals.isEmpty {
                    let names = resolution.missingIDs + refusals.map(\.linkName)
                    operations.append(blocked(
                        String(localized: "Members outside the Skills Manager library cannot load natively: \(names.joined(separator: ", ")). Import them first, or bind this Collection with links.")
                    ))
                    continue
                }
            }

            let change: NativeConfigChange
            do {
                change = try adapter.plan(
                    action,
                    collection: NativeCollectionRef(id: collection.id, slug: collection.slug, name: collection.name),
                    scope: scope,
                    ledger: ledger
                )
            } catch {
                operations.append(blocked(error.localizedDescription))
                continue
            }

            // Status the binding row shows even when nothing needs writing.
            var status: [String] = []
            if action == .enable {
                // Pi ignores project entries in an untrusted project: configured, not active.
                if let pi = adapter as? PiNativeAdapter {
                    switch pi.projectTrust(root) {
                    case .trusted: break
                    case .notTrusted:
                        status.append(String(localized: "Configured, not active: Pi loads project settings only after you trust this project in Pi."))
                    case let .unknown(reason):
                        status.append(String(localized: "Configured, trust unknown: \(reason)"))
                    }
                }
                if target.harnessID == AmpNativeAdapter.harnessID {
                    status += hiddenUserCollections(adapter: adapter, scope: scope, ledger: ledger)
                }
                if !status.isEmpty {
                    notices.append(.init(projectID: target.projectID, collectionID: collection.id, harnessID: target.harnessID, text: status))
                }
            }
            // A project config file that is a link leading outside the project would be edited
            // at its target, for example a dotfiles copy shared by every project.
            let rootPath = ConfigFileWriter.canonicalURL(root).path + "/"
            let outside = change.edits.map { ConfigFileWriter.canonicalURL($0.snapshot.url).path }
                .filter { !$0.hasPrefix(rootPath) }
            if !outside.isEmpty {
                operations.append(blocked(
                    String(localized: "\(outside.joined(separator: ", ")) is outside the project: the project's config file is a link. Skills Manager does not edit a file outside the project through a Project Binding.")
                ))
                continue
            }
            guard !change.isNoOp else { continue }

            var notes: [String] = []
            if action == .enable {
                notes.append(globalCollectionNote)
                notes += adapter.preparationPreview()
                notes += status
            }
            operations.append(ProjectNativeConfigOperation(
                projectID: target.projectID, bindingIDs: bindingIDs, harnessID: target.harnessID,
                collectionID: collection.id, collectionName: collection.name, action: action,
                change: change, blockedReason: nil,
                files: files(of: change, root: root, includeTracked: includeTracked, environment: environment),
                notes: notes
            ))
        }
        return operations
    }

    /// Amp: a project value replaces the user value. Name user-level Collections it leaves out.
    static func hiddenUserCollections(
        adapter: any NativeHarnessAdapter,
        scope: NativeConfigScope,
        ledger: [ManagedConfigEntry]
    ) -> [String] {
        guard hasOwnValue(adapter, scope) else { return [] }
        let project = adapter.observe(scope: scope, ledger: ledger)
        guard project.unreadableReason == nil else { return [] }
        let user = adapter.observe(scope: .global, ledger: ledger)
        let hidden = user.entries.filter { $0.enabled && !project.isEnabled(slug: $0.slug) }.map(\.slug)
        guard !hidden.isEmpty else { return [] }
        return [String(localized: "This project's own Amp skill path hides user-level Collections: \(hidden.joined(separator: ", ")).")]
    }

    private static func hasOwnValue(_ adapter: any NativeHarnessAdapter, _ scope: NativeConfigScope) -> Bool {
        guard let amp = adapter as? AmpNativeAdapter,
              let snapshot = try? ConfigFileWriter(backupRoot: amp.backupRoot).read(amp.settingsFile(for: scope)),
              let text = try? snapshot.text
        else { return false }
        return (try? ConfigTextEditor.string(at: [AmpNativeAdapter.pathKey], in: text)) != nil
    }

    private static func files(
        of change: NativeConfigChange,
        root: URL,
        includeTracked: Bool,
        environment: ProjectNativeEnvironment
    ) -> [ProjectNativeConfigFile] {
        var seen = Set<String>()
        return change.edits.compactMap { edit in
            let path = edit.snapshot.url.path
            guard seen.insert(path).inserted else { return nil }
            let values: [String] = change.edits.filter { $0.snapshot.url.path == path }.flatMap { edit -> [String] in
                switch edit.operation {
                case let .appendString(_, value), let .setString(_, value): [value]
                case .setBool, .removeKey, .removeString: []
                }
            }
            let absolute = values.flatMap { $0.split(separator: AmpNativeAdapter.separator).map(String.init) }
                .filter { $0.hasPrefix("/") || $0.hasPrefix("~") }
            let inProject = ConfigFileWriter.canonicalURL(edit.snapshot.url).path
                .hasPrefix(ConfigFileWriter.canonicalURL(root).path + "/")
            return ProjectNativeConfigFile(
                path: path,
                created: edit.snapshot.data == nil,
                tracked: includeTracked && inProject && edit.snapshot.data != nil
                    ? environment.isTracked(edit.snapshot.url, root) : nil,
                absolutePaths: Array(Set(absolute)).sorted()
            )
        }
    }

    // MARK: - Execute

    /// Runs each previewed operation that still matches a fresh plan. A stale or refused one is
    /// skipped and reported; the others go on. Ledger rows and markers are saved per operation.
    @MainActor
    static func execute(
        _ previewed: [ProjectNativeConfigOperation],
        freshPlan: () throws -> [ProjectNativeConfigOperation],
        modelContext: ModelContext,
        skills: [Skill],
        environment: ProjectNativeEnvironment = .current
    ) -> [ProjectNativeConfigResult] {
        var results: [ProjectNativeConfigResult] = []
        // Files written by earlier operations of this run. Amp writes a whole list, so a second
        // operation on the same file re-plans to a different value; that drift is our own.
        var writtenFiles = Set<String>()
        for operation in previewed {
            var materializedSlug: String?
            defer {
                // A failed enable must not leave a directory no ledger row will clean up.
                if let slug = materializedSlug, results.last?.isApplied != true,
                   (try? modelContext.fetch(FetchDescriptor<ManagedConfigEntryRecord>()))?
                    .contains(where: { $0.collectionID == operation.collectionID }) == false {
                    _ = try? environment.materializer.removeCollection(slug: slug)
                }
            }
            guard !operation.isBlocked, let previewedChange = operation.change else {
                results.append(.init(operation: operation, outcome: .skipped(
                    operation.blockedReason ?? operation.change?.refusal.map(describe) ?? "Blocked."
                )))
                continue
            }
            do {
                guard let fresh = try freshPlan().first(where: { $0.key == operation.key }),
                      let change = fresh.change, !fresh.isBlocked,
                      change.comparableEffect == previewedChange.comparableEffect
                        || driftIsOurOwn(fresh: change, previewed: previewedChange, writtenFiles: writtenFiles)
                else {
                    results.append(.init(operation: operation, outcome: .skipped(
                        String(localized: "The config changed after the preview. Review a fresh preview.")
                    )))
                    continue
                }
                let projects = try modelContext.fetch(FetchDescriptor<BoundProjectRecord>())
                guard let project = projects.first(where: { $0.id == operation.projectID }),
                      let adapter = environment.makeAdapter(
                          operation.harnessID, NativeConfigMarker.createdKeys(project.nativeConfigMarkers))
                else {
                    results.append(.init(operation: operation, outcome: .skipped(String(localized: "The project is no longer bound."))))
                    continue
                }
                let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
                let collection = collections.first { $0.id == operation.collectionID }

                if operation.action == .enable {
                    guard let collection else {
                        results.append(.init(operation: operation, outcome: .skipped(String(localized: "The Collection no longer exists."))))
                        continue
                    }
                    let members = CollectionSupport.resolveMemberIDs(collection.memberSkillIDs, skills: skills).members
                    materializedSlug = collection.slug
                    let report = try environment.materializer.materialize(slug: collection.slug, name: collection.name, members: members)
                    let problems = report.refused.map(\.linkName) + report.failed
                    guard problems.isEmpty else {
                        throw NativeCollectionService.ServiceError.materializeIncomplete(problems)
                    }
                    // Only the first use registers anything (Claude Code's marketplace). This
                    // may run the harness CLI; a preview never does.
                    if !adapter.preparationPreview().isEmpty {
                        _ = try adapter.prepare()
                    }
                }

                let result: NativeExecutionResult
                do {
                    result = try adapter.execute(change)
                } catch ConfigFileWriteError.changedSinceRead {
                    results.append(.init(operation: operation, outcome: .skipped(
                        String(localized: "The config changed while Skills Manager was writing it. Nothing was written.")
                    )))
                    continue
                }
                writtenFiles.formUnion(change.edits.map(\.snapshot.url.path))
                try commit(result, change: change, project: project, collection: collection, modelContext: modelContext, environment: environment)
                results.append(.init(operation: operation, outcome: .applied(warnings: result.warnings)))
            } catch {
                results.append(.init(operation: operation, outcome: .failed(error.localizedDescription)))
            }
        }
        return results
    }

    /// The fresh plan differs from the preview only because this run already wrote the same
    /// files: it edits no file the preview did not name, every file it edits was written by us
    /// just now, and it runs the same commands.
    static func driftIsOurOwn(
        fresh: NativeConfigChange,
        previewed: NativeConfigChange,
        writtenFiles: Set<String>
    ) -> Bool {
        let freshFiles = Set(fresh.edits.map(\.snapshot.url.path))
        let previewedFiles = Set(previewed.edits.map(\.snapshot.url.path))
        return !freshFiles.isEmpty
            && freshFiles.isSubset(of: previewedFiles)
            && freshFiles.isSubset(of: writtenFiles)
            && fresh.followUps == previewed.followUps
            && fresh.action == previewed.action
    }

    @MainActor
    private static func commit(
        _ result: NativeExecutionResult,
        change: NativeConfigChange,
        project: BoundProjectRecord,
        collection: CollectionRecord?,
        modelContext: ModelContext,
        environment: ProjectNativeEnvironment
    ) throws {
        for entry in result.insertedEntries {
            modelContext.insert(ManagedConfigEntryRecord(entry))
        }
        let deleted = Set(result.deletedEntryIDs)
        if !deleted.isEmpty {
            for record in try modelContext.fetch(FetchDescriptor<ManagedConfigEntryRecord>()) where deleted.contains(record.id) {
                modelContext.delete(record)
            }
        }
        var markers = project.nativeConfigMarkers
        let fileManager = FileManager.default
        for path in change.createdFiles where fileManager.fileExists(atPath: path) {
            let marker = NativeConfigMarker.createdFile(path)
            if !markers.contains(marker) { markers.append(marker) }
        }
        for path in change.createdKeyFiles {
            let marker = NativeConfigMarker.createdKey(path)
            if !markers.contains(marker) { markers.append(marker) }
        }
        let released = Set(change.releasedKeyFiles.map(NativeConfigMarker.createdKey))
        // A created file the user has since deleted is no longer ours to exclude.
        markers.removeAll {
            released.contains($0)
                || ($0.hasPrefix("file:") && !fileManager.fileExists(atPath: String($0.dropFirst(5))))
        }
        if markers != project.nativeConfigMarkers { project.nativeConfigMarkers = markers }
        try modelContext.save()

        if let collection, CollectionSlug.isValid(collection.slug),
           !(try modelContext.fetch(FetchDescriptor<ManagedConfigEntryRecord>()).contains { $0.collectionID == collection.id }) {
            // No harness reads it any more. Removal refuses anything it did not write.
            _ = try? environment.materializer.removeCollection(slug: collection.slug)
        }
    }

    static func describe(_ refusal: NativePlanRefusal) -> String {
        switch refusal {
        case let .unownedEntry(file, keyPath):
            String(localized: "\(file) already has \(keyPath.joined(separator: ".")) for this Collection, and Skills Manager did not write it. It is left alone.")
        case let .changedExternally(file, keyPath, expected):
            String(localized: "\(file) no longer holds \(expected) at \(keyPath.joined(separator: ".")) as Skills Manager wrote it. It is left alone.")
        case let .configNotEditable(file, reason, manualEntry):
            String(localized: "\(file) cannot be edited safely: \(reason) Add this by hand: \(manualEntry)")
        }
    }
}
