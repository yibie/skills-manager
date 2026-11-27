import Foundation
import SwiftData
import Testing
@testable import SkillsManager

/// Task 8: Project Bindings with `native:<harness>` destinations write project harness config
/// through the adapters, with the same preview, re-check and ledger rules as links.
@MainActor
struct ProjectBindingNativeConfigTests {
    nonisolated static let harnesses = ["claude-code", "pi", "amp", "opencode"]

    @Test(arguments: harnesses)
    func bindAndUnbindRoundTrip(harnessID: String) throws {
        let fixture = try NativeBindingFixture()
        defer { fixture.remove() }
        let skill = try fixture.librarySkill("writer")
        let collection = try fixture.makeCollection([skill])

        let (bindingID, preview, report) = try fixture.bind(collection, harnessID: harnessID, skills: [skill])

        let operation = try #require(preview.changeSet.configOperations.first)
        #expect(preview.changeSet.configOperations.count == 1)
        #expect(operation.action == .enable)
        #expect(!operation.isBlocked)
        #expect(operation.notes.contains(ProjectNativeConfigPlanner.globalCollectionNote))
        #expect(operation.files.map(\.path) == [fixture.projectFile(harnessID).path])
        #expect(operation.files.first?.created == true)
        // Only Claude Code's entry is a key; the others write an absolute path into the project.
        #expect(operation.files.first?.absolutePaths.isEmpty == (harnessID == "claude-code"))
        #expect(preview.changeSet.conflicts.isEmpty)
        #expect(preview.changeSet.linksToCreate.isEmpty)
        #expect(report.configResults.map(\.outcome) == [.applied(warnings: [])])
        #expect(!ProjectBindingService.lifecycleExecutionNeedsAttention(report))

        let rows = try fixture.configRows()
        #expect(rows.contains { $0.scope == "project" && $0.projectID == fixture.project.id && $0.collectionID == collection.id })
        #expect(fixture.observe(harnessID).isEnabled(slug: collection.slug))
        #expect(FileManager.default.fileExists(atPath: fixture.collectionDirectory(collection).path))
        // A project binding is not a global enable.
        #expect(collection.mountedAgentIDs.isEmpty)
        #expect(fixture.project.nativeConfigMarkers.contains(NativeConfigMarker.createdFile(fixture.projectFile(harnessID).path)))

        let result = try fixture.unbind(bindingID, skills: [skill])

        #expect(result.finalization == .finalized)
        #expect(result.executionReport?.configResults.map(\.operation.action) == [.disable])
        #expect(try fixture.configRows().isEmpty)
        #expect(!fixture.observe(harnessID).isEnabled(slug: collection.slug))
        #expect(!FileManager.default.fileExists(atPath: fixture.collectionDirectory(collection).path))
    }

    @Test
    func aFileChangedAfterThePreviewIsSkippedAndLeftAlone() throws {
        let fixture = try NativeBindingFixture()
        defer { fixture.remove() }
        let skill = try fixture.librarySkill("writer")
        let collection = try fixture.makeCollection([skill])
        let intent = fixture.intent(collection, harnessID: "claude-code")
        let preview = try fixture.withEnvironment {
            try ProjectBindingService.bindingConfirmationPreview(
                intent: intent, modelContext: fixture.context, skills: [skill],
                compatibility: fixture.compatibility, canonicalLibraryURL: fixture.canonical, homeURL: fixture.home
            )
        }
        #expect(preview.changeSet.configOperations.count == 1)

        // The user adds the same key by hand between preview and confirm.
        let file = fixture.projectFile("claude-code")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let userText = "{\"enabledPlugins\": {\"\(collection.slug)@skills-manager\": true}}"
        try userText.write(to: file, atomically: true, encoding: .utf8)

        let report = try fixture.withEnvironment {
            try ProjectBindingService.confirmBindingAndExecute(
                preview, modelContext: fixture.context, skills: { [skill] },
                compatibility: fixture.compatibility, canonicalLibraryURL: fixture.canonical, homeURL: fixture.home
            )
        }

        guard case .skipped = try #require(report.configResults.first).outcome else {
            Issue.record("expected a skipped config operation")
            return
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == userText)
        #expect(try fixture.configRows().isEmpty)
        #expect(ProjectBindingService.lifecycleExecutionNeedsAttention(report))
    }

    @Test
    func anUnownedEntrySurvivesBindAndUnbind() throws {
        let fixture = try NativeBindingFixture()
        defer { fixture.remove() }
        let skill = try fixture.librarySkill("writer")
        let collection = try fixture.makeCollection([skill])
        CollectionSlug.assignMissing([collection])
        let file = fixture.projectFile("claude-code")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let userText = "{\"enabledPlugins\": {\"\(collection.slug)@skills-manager\": true}}"
        try userText.write(to: file, atomically: true, encoding: .utf8)

        let (bindingID, preview, report) = try fixture.bind(collection, harnessID: "claude-code", skills: [skill], expectClean: false)
        #expect(preview.changeSet.configOperations.first?.change?.refusal == .unownedEntry(file: file.path, keyPath: ["enabledPlugins", "\(collection.slug)@skills-manager"]))
        #expect(report.configResults.count == 1)
        #expect(try fixture.configRows().isEmpty)

        let removal = try fixture.removalPreview(bindingID, skills: [skill])
        #expect(removal.changeSet.configOperations.isEmpty)
        _ = try fixture.unbind(bindingID, skills: [skill])
        #expect(try String(contentsOf: file, encoding: .utf8) == userText)
    }

    @Test
    func aProjectConfigLinkThatLeavesTheProjectIsNeverEdited() throws {
        let fixture = try NativeBindingFixture()
        defer { fixture.remove() }
        let skill = try fixture.librarySkill("writer")
        let collection = try fixture.makeCollection([skill])
        let shared = fixture.root.appendingPathComponent("dotfiles/pi-settings.json")
        try FileManager.default.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{}".write(to: shared, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: fixture.projectFile("pi").deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fixture.projectFile("pi"), withDestinationURL: shared)

        let (_, preview, _) = try fixture.bind(collection, harnessID: "pi", skills: [skill], expectClean: false)

        #expect(preview.changeSet.configOperations.first?.blockedReason?.contains("outside the project") == true)
        #expect(try String(contentsOf: shared, encoding: .utf8) == "{}")
    }

    @Test
    func membersOutsideTheLibraryBlockTheNativeDestination() throws {
        let fixture = try NativeBindingFixture()
        defer { fixture.remove() }
        let outside = try fixture.canonicalSkill("legacy")
        let collection = try fixture.makeCollection([outside])

        let (_, preview, report) = try fixture.bind(collection, harnessID: "pi", skills: [outside], expectClean: false)

        let operation = try #require(preview.changeSet.configOperations.first)
        #expect(operation.change == nil)
        #expect(operation.blockedReason?.contains("legacy") == true)
        #expect(!FileManager.default.fileExists(atPath: fixture.projectFile("pi").path))
        #expect(report.configResults.count == 1)
    }

    @Test
    func ampProjectFileStartsFromTheUserListAndGlobalChangesReachIt() throws {
        let fixture = try NativeBindingFixture()
        defer { fixture.remove() }
        try "{\"amp.skills.path\": \"/mine\"}\n".write(
            to: fixture.home.appendingPathComponent(".config/amp/settings.json"), atomically: true, encoding: .utf8)
        let skill = try fixture.librarySkill("writer")
        let collection = try fixture.makeCollection([skill])
        let other = try fixture.makeCollection([skill], name: "Other")

        _ = try fixture.bind(collection, harnessID: "amp", skills: [skill])

        let adapter = fixture.ampAdapter(boundProjects: [])
        let item = adapter.pathItem(slug: collection.slug)
        let projectText = try String(contentsOf: fixture.projectFile("amp"), encoding: .utf8)
        #expect(try ConfigTextEditor.string(at: ["amp.skills.path"], in: projectText) == "/mine:\(item)")
        #expect(fixture.project.nativeConfigMarkers.contains(NativeConfigMarker.createdKey(fixture.projectFile("amp").path)))

        // A global enable of another Collection is planned into the bound project too.
        let scopes = NativeProjectDestination.boundScopes(harnessID: "amp", modelContext: fixture.context)
        #expect(scopes.map(\.projectID) == [fixture.project.id])
        CollectionSlug.assignMissing([other])
        let global = try fixture.ampAdapter(boundProjects: scopes).plan(
            .enable, collection: NativeCollectionRef(id: other.id, slug: other.slug, name: other.name),
            scope: .global, ledger: fixture.configRows())
        #expect(Set(global.edits.map(\.snapshot.url.lastPathComponent)) == ["settings.json"])
        #expect(global.edits.count == 2)
    }

    /// Amp writes the whole path list. Two operations on one project file in one run must both
    /// apply: the second one's drift comes from the first one's write.
    @Test
    func twoAmpCollectionsInOneProjectApplyAndRemoveTogether() throws {
        let fixture = try NativeBindingFixture()
        defer { fixture.remove() }
        try "{\"amp.skills.path\": \"/mine\"}\n".write(
            to: fixture.home.appendingPathComponent(".config/amp/settings.json"), atomically: true, encoding: .utf8)
        let skill = try fixture.librarySkill("writer")
        let first = try fixture.makeCollection([skill], name: "First")
        let second = try fixture.makeCollection([skill], name: "Second")
        let bindings = [first, second].map { fixture.intent($0, harnessID: "amp") }
        for binding in bindings { fixture.context.insert(binding.makeRecord()) }
        try fixture.context.save()

        let reapply = try fixture.withEnvironment {
            let preview = try ProjectBindingService.reapplyAllPreview(
                modelContext: fixture.context, skills: [skill], compatibility: fixture.compatibility,
                canonicalLibraryURL: fixture.canonical, homeURL: fixture.home)
            #expect(preview.changeSet.configOperations.count == 2)
            return try ProjectBindingService.executeBatchLifecycle(
                preview, modelContext: fixture.context, skills: { [skill] }, compatibility: fixture.compatibility,
                canonicalLibraryURL: fixture.canonical, homeURL: fixture.home)
        }
        #expect(reapply.executionReport?.configResults.map(\.outcome) == [.applied(warnings: []), .applied(warnings: [])])
        #expect(fixture.observe("amp").isEnabled(slug: first.slug))
        #expect(fixture.observe("amp").isEnabled(slug: second.slug))

        let removal = try fixture.withEnvironment {
            let preview = try ProjectBindingService.bindingRemovalPreview(
                bindingIDs: bindings.map(\.id), modelContext: fixture.context, skills: [skill],
                compatibility: fixture.compatibility, canonicalLibraryURL: fixture.canonical, homeURL: fixture.home)
            return try ProjectBindingService.confirmBindingRemoval(
                preview, modelContext: fixture.context, skills: { [skill] },
                compatibility: fixture.compatibility, canonicalLibraryURL: fixture.canonical, homeURL: fixture.home)
        }
        #expect(removal.finalization == .finalized)
        #expect(try fixture.configRows().isEmpty)
        // The key Skills Manager created is gone again: the user value applies.
        #expect(try ConfigTextEditor.string(
            at: ["amp.skills.path"], in: String(contentsOf: fixture.projectFile("amp"), encoding: .utf8)) == nil)
    }

    @Test
    func deletingACollectionRemovesItsProjectEntries() throws {
        let fixture = try NativeBindingFixture()
        defer { fixture.remove() }
        let skill = try fixture.librarySkill("writer")
        let collection = try fixture.makeCollection([skill])
        _ = try fixture.bind(collection, harnessID: "opencode", skills: [skill])
        let service = NativeCollectionService(
            materializer: fixture.materializer, adapter: fixture.adapter("opencode")!, modelContext: fixture.context)
        #expect(try service.hasLedgerEntries(collectionID: collection.id))
        #expect(try !service.hasGlobalLedgerEntries(collectionID: collection.id))

        let result = try fixture.withEnvironment {
            let preview = try ProjectBindingService.collectionDeletionPreview(
                collectionID: collection.id, modelContext: fixture.context, skills: [skill],
                compatibility: fixture.compatibility, canonicalLibraryURL: fixture.canonical, homeURL: fixture.home)
            #expect(preview.removal.changeSet.configOperations.map(\.action) == [.disable])
            return try ProjectBindingService.confirmCollectionDeletion(
                preview, modelContext: fixture.context, skills: { [skill] },
                compatibility: fixture.compatibility, canonicalLibraryURL: fixture.canonical, homeURL: fixture.home)
        }

        #expect(result.finalization == .finalized)
        #expect(try fixture.configRows().isEmpty)
        #expect(try fixture.context.fetch(FetchDescriptor<CollectionRecord>()).isEmpty)
        #expect(fixture.observe("opencode").entries.isEmpty)
    }

    /// A natively enabled agent has no global links, so deletion shows no link impact for it.
    @Test
    func collectionDeletionSkipsLinkImpactForANativeEdge() throws {
        let fixture = try NativeBindingFixture()
        defer { fixture.remove() }
        let skill = try fixture.librarySkill("writer")
        let collection = try fixture.makeCollection([skill])
        collection.mountedAgentIDs = ["claude-code", "cursor"]
        fixture.context.insert(ManagedConfigEntryRecord(ManagedConfigEntry(
            id: UUID(), harnessID: "claude-code", scope: "global", projectID: nil, collectionID: collection.id,
            filePath: "/settings.json", entryKind: .objectKey, keyPath: ["enabledPlugins", "x"],
            writtenValue: "true", createdAt: Date())))
        try fixture.context.save()

        let preview = try fixture.withEnvironment {
            try ProjectBindingService.collectionDeletionPreview(
                collectionID: collection.id, modelContext: fixture.context, skills: [skill],
                compatibility: fixture.compatibility, canonicalLibraryURL: fixture.canonical, homeURL: fixture.home)
        }
        #expect(preview.globalMountReaderImpacts.map(\.agentID) == ["cursor"])
    }

    @Test
    func forceForgetDropsProjectRowsAndTouchesNoFile() throws {
        let fixture = try NativeBindingFixture()
        defer { fixture.remove() }
        let skill = try fixture.librarySkill("writer")
        let collection = try fixture.makeCollection([skill])
        let (bindingID, _, _) = try fixture.bind(collection, harnessID: "pi", skills: [skill])
        let before = try String(contentsOf: fixture.projectFile("pi"), encoding: .utf8)

        try fixture.withEnvironment {
            let preview = try fixture.removalPreview(bindingID, skills: [skill])
            try ProjectBindingService.forceForgetBindings(
                preview, modelContext: fixture.context, skills: [skill],
                compatibility: fixture.compatibility, canonicalLibraryURL: fixture.canonical, homeURL: fixture.home)
        }

        #expect(try fixture.configRows().isEmpty)
        #expect(try String(contentsOf: fixture.projectFile("pi"), encoding: .utf8) == before)
        #expect(fixture.observe("pi").unowned.count == 1)
    }

    @Test
    func gitExclusionOnlyForAConfigFileSkillsManagerCreates() throws {
        let fixture = try NativeBindingFixture(gitRepository: true, manageGitExclude: true)
        defer { fixture.remove() }
        let skill = try fixture.librarySkill("writer")
        let collection = try fixture.makeCollection([skill])

        let created = try fixture.withEnvironment {
            try ProjectBindingService.bindingConfirmationPreview(
                intent: fixture.intent(collection, harnessID: "claude-code"), modelContext: fixture.context,
                skills: [skill], compatibility: fixture.compatibility,
                canonicalLibraryURL: fixture.canonical, homeURL: fixture.home)
        }
        #expect(created.changeSet.excludeEntriesToAdd == ["/.claude/settings.local.json"])

        // A file that already exists is the user's: no exclusion, and the preview says Git tracks it.
        try FileManager.default.createDirectory(at: fixture.projectFile("pi").deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{}".write(to: fixture.projectFile("pi"), atomically: true, encoding: .utf8)
        fixture.trackedAnswer.value = true
        let existing = try fixture.withEnvironment {
            try ProjectBindingService.bindingConfirmationPreview(
                intent: fixture.intent(collection, harnessID: "pi"), modelContext: fixture.context,
                skills: [skill], compatibility: fixture.compatibility,
                canonicalLibraryURL: fixture.canonical, homeURL: fixture.home)
        }
        #expect(existing.changeSet.excludeEntriesToAdd.isEmpty)
        let file = try #require(existing.changeSet.configOperations.first?.files.first)
        #expect(file.created == false)
        #expect(file.tracked == true)
    }

    @Test
    func gitTracksAsksTheRealGit() throws {
        let fixture = try NativeBindingFixture(gitRepository: true)
        defer { fixture.remove() }
        let root = fixture.resolvedProjectRoot
        let tracked = root.appendingPathComponent("opencode.json")
        let untracked = root.appendingPathComponent(".pi/settings.json")
        try "{}".write(to: tracked, atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: untracked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{}".write(to: untracked, atomically: true, encoding: .utf8)
        let add = try BoundedProcessRunner().run(
            executableURL: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", root.path, "add", "opencode.json"])
        #expect(add.terminationStatus == 0)

        #expect(ProjectNativeEnvironment.gitTracks(tracked, projectRoot: root) == true)
        #expect(ProjectNativeEnvironment.gitTracks(untracked, projectRoot: root) == false)
        #expect(ProjectNativeEnvironment.gitTracks(fixture.home.appendingPathComponent("x.json"), projectRoot: fixture.home) == nil)
    }

    @Test
    func aNativeDestinationIsNotAnUnsupportedLinkDestination() throws {
        let fixture = try NativeBindingFixture()
        defer { fixture.remove() }
        let skill = try fixture.librarySkill("writer")
        let collection = try fixture.makeCollection([skill])
        let intent = ProjectBindingIntentSnapshot(
            id: UUID(), projectID: fixture.project.id, collectionID: collection.id,
            destinationIDs: [NativeProjectDestination.id(harnessID: "pi"), "agents-project-skills"]
        )
        let preview = try fixture.withEnvironment {
            try ProjectBindingService.bindingConfirmationPreview(
                intent: intent, modelContext: fixture.context, skills: [skill],
                compatibility: fixture.compatibility, canonicalLibraryURL: fixture.canonical, homeURL: fixture.home)
        }
        #expect(preview.changeSet.conflicts.isEmpty)
        #expect(preview.changeSet.linksToCreate.count == 1)
        #expect(preview.changeSet.configOperations.count == 1)
    }

    @Test
    func anUntrustedPiProjectIsConfiguredButNotActive() throws {
        let fixture = try NativeBindingFixture()
        defer { fixture.remove() }
        let skill = try fixture.librarySkill("writer")
        let collection = try fixture.makeCollection([skill])

        let (_, preview, _) = try fixture.bind(collection, harnessID: "pi", skills: [skill])
        #expect(preview.changeSet.configOperations.first?.notes.contains { $0.hasPrefix("Configured, not active") } == true)

        let notes = try fixture.presentationNotes([skill])
        #expect(notes.count == 1)
        #expect(notes.first?.contains("Configured, not active") == true)

        try "{\"\(fixture.resolvedProjectRoot.path)\": true}".write(
            to: fixture.home.appendingPathComponent(".pi/agent/trust.json"), atomically: true, encoding: .utf8)
        #expect(try fixture.presentationNotes([skill]).isEmpty)
    }

    @Test
    func anAmpProjectValueThatHidesUserCollectionsIsShown() throws {
        let fixture = try NativeBindingFixture()
        defer { fixture.remove() }
        let skill = try fixture.librarySkill("writer")
        let collection = try fixture.makeCollection([skill])
        let global = try fixture.makeCollection([skill], name: "Global")
        CollectionSlug.assignMissing([collection, global])
        let globalItem = fixture.ampAdapter(boundProjects: []).pathItem(slug: global.slug)
        try "{\"amp.skills.path\": \"\(globalItem)\"}\n".write(
            to: fixture.home.appendingPathComponent(".config/amp/settings.json"), atomically: true, encoding: .utf8)
        // The user's own project value, without the user-level Collection.
        try FileManager.default.createDirectory(at: fixture.projectFile("amp").deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{\"amp.skills.path\": \"/project-only\"}\n".write(to: fixture.projectFile("amp"), atomically: true, encoding: .utf8)

        _ = try fixture.bind(collection, harnessID: "amp", skills: [skill])

        let notes = try fixture.presentationNotes([skill])
        #expect(notes.contains { $0.contains("hides user-level Collections: \(global.slug)") })
    }

    @Test
    func nativeDestinationsAreOfferedOnlyForHarnessesSwitchedToNative() throws {
        let fixture = try NativeBindingFixture()
        defer { fixture.remove() }
        #expect(NativeProjectDestination.offeredHarnessIDs(modelContext: fixture.context).isEmpty)
        fixture.context.insert(NativeHarnessSettingsRecord(harnessID: "pi", mode: .native))
        fixture.context.insert(NativeHarnessSettingsRecord(harnessID: "amp", mode: .mount))
        try fixture.context.save()
        #expect(NativeProjectDestination.offeredHarnessIDs(modelContext: fixture.context) == ["pi"])
        #expect(NativeProjectDestination.harnessID(from: "native:pi") == "pi")
        #expect(NativeProjectDestination.harnessID(from: "native:cursor") == nil)
    }
}

// MARK: - Fixture

final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

@MainActor
private final class NativeBindingFixture {
    let root: URL
    let home: URL
    let projectRoot: URL
    let canonical: URL
    let context: ModelContext
    let project: BoundProjectRecord
    /// The project record may be pruned by an unbind; never touch it afterwards.
    let projectID: UUID
    let compatibility: ProjectBindingCompatibility
    let runner = RecordingCommandRunner()
    let trackedAnswer = Box<Bool?>(nil)

    var materializer: CollectionMaterializer { CollectionMaterializer(root: home.appendingPathComponent(".skills-manager")) }

    init(gitRepository: Bool = false, manageGitExclude: Bool = false) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("native-binding-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = ConfigFileWriter.canonicalURL(base)
        home = root.appendingPathComponent("home")
        projectRoot = root.appendingPathComponent("project")
        canonical = home.appendingPathComponent(".agents/skills")
        for directory in [projectRoot, canonical, home.appendingPathComponent(".config/amp"),
                          home.appendingPathComponent(".config/opencode"), home.appendingPathComponent(".pi/agent"),
                          home.appendingPathComponent(".claude")] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        // The marketplace is registered already, so enable runs no `claude` command.
        let marketplace = home.appendingPathComponent(".skills-manager").path
        try """
        {"extraKnownMarketplaces": {"skills-manager": {"source": {"source": "directory", "path": "\(marketplace)"}}}}
        """.write(to: home.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)
        if gitRepository {
            let git = try BoundedProcessRunner().run(
                executableURL: URL(fileURLWithPath: "/usr/bin/git"), arguments: ["-C", projectRoot.path, "init", "-q"])
            #expect(git.terminationStatus == 0)
        }

        let schema = SkillsManagerSchema.current
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        context = ModelContext(container)
        let snapshot = try BoundProjectSupport.inspectNewRoot(at: projectRoot).get()
        project = snapshot.makeRecord(manageGitExclude: manageGitExclude)
        projectID = project.id
        context.insert(project)
        try context.save()
        compatibility = try ProjectBindingCompatibility.loadBundled()
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    // MARK: Environment

    var environment: ProjectNativeEnvironment {
        let home = home
        let runner = runner
        let tracked = trackedAnswer
        return ProjectNativeEnvironment(
            makeAdapter: { harnessID, keys in Self.makeAdapter(harnessID, home: home, runner: runner, keys: keys) },
            materializer: materializer,
            isTracked: { _, _ in tracked.value }
        )
    }

    func withEnvironment<T>(_ body: () throws -> T) throws -> T {
        try ProjectNativeEnvironment.$current.withValue(environment) { try body() }
    }

    nonisolated static func makeAdapter(
        _ harnessID: String, home: URL, runner: RecordingCommandRunner, keys: Set<String>, boundProjects: [NativeConfigScope] = []
    ) -> (any NativeHarnessAdapter)? {
        let skillsManager = home.appendingPathComponent(".skills-manager")
        let collections = CollectionMaterializer(root: skillsManager).collectionsDirectory
        let backups = skillsManager.appendingPathComponent("backups")
        switch harnessID {
        case "claude-code":
            return ClaudeCodeNativeAdapter(
                home: home, marketplaceRoot: skillsManager, backupRoot: backups, runner: runner,
                locateClaude: { URL(fileURLWithPath: "/fake/claude") })
        case "pi":
            return PiNativeAdapter(home: home, collectionsDirectory: collections, backupRoot: backups)
        case "amp":
            var adapter = AmpNativeAdapter(home: home, collectionsDirectory: collections, backupRoot: backups, boundProjects: boundProjects)
            adapter.appCreatedKeyFiles = keys
            return adapter
        case "opencode":
            return OpenCodeNativeAdapter(
                home: home, configDirectory: home.appendingPathComponent(".config/opencode"),
                collectionsDirectory: collections, backupRoot: backups)
        default:
            return nil
        }
    }

    func adapter(_ harnessID: String) -> (any NativeHarnessAdapter)? {
        let projectID = projectID
        let markers = (try? context.fetch(FetchDescriptor<BoundProjectRecord>(predicate: #Predicate { $0.id == projectID })))?
            .first?.nativeConfigMarkers ?? []
        return Self.makeAdapter(harnessID, home: home, runner: runner, keys: NativeConfigMarker.createdKeys(markers))
    }

    func ampAdapter(boundProjects: [NativeConfigScope]) -> AmpNativeAdapter {
        Self.makeAdapter("amp", home: home, runner: runner, keys: [], boundProjects: boundProjects) as! AmpNativeAdapter
    }

    // MARK: Data

    var resolvedProjectRoot: URL { ConfigFileWriter.canonicalURL(projectRoot) }

    func projectFile(_ harnessID: String) -> URL {
        let root = resolvedProjectRoot
        switch harnessID {
        case "claude-code": return root.appendingPathComponent(".claude/settings.local.json")
        case "pi": return root.appendingPathComponent(".pi/settings.json")
        case "amp": return root.appendingPathComponent(".amp/settings.json")
        default: return root.appendingPathComponent("opencode.json")
        }
    }

    func observe(_ harnessID: String) -> NativeObservation {
        adapter(harnessID)!.observe(
            scope: .project(id: projectID, root: resolvedProjectRoot),
            ledger: (try? configRows()) ?? []
        )
    }

    func collectionDirectory(_ collection: CollectionRecord) -> URL {
        materializer.collectionsDirectory.appendingPathComponent(collection.slug)
    }

    func configRows() throws -> [ManagedConfigEntry] {
        try context.fetch(FetchDescriptor<ManagedConfigEntryRecord>()).compactMap(\.entry)
    }

    func librarySkill(_ name: String) throws -> Skill {
        let directory = materializer.librarySkillsDirectory.appendingPathComponent(name)
        return try skill(name, at: directory, storeRoot: .library)
    }

    func canonicalSkill(_ name: String) throws -> Skill {
        try skill(name, at: canonical.appendingPathComponent(name), storeRoot: .canonical)
    }

    private func skill(_ name: String, at directory: URL, storeRoot: SkillStoreRoot) throws -> Skill {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "---\nname: \(name)\n---\n".write(to: directory.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        var skill = Skill(
            id: "universal:\(directory.path)", name: name, displayName: name, baseDescription: "",
            baseDescriptionLocale: "en", localizedDescription: nil, source: .local, version: nil,
            filePath: directory.appendingPathComponent("SKILL.md"), directoryPath: directory,
            compatibleAgents: ["Universal"], tags: [], markdownContent: "", frontmatter: [:]
        )
        skill.canonicalPath = directory
        skill.storeRoot = storeRoot
        return skill
    }

    func makeCollection(_ skills: [Skill], name: String = "Writing") throws -> CollectionRecord {
        let collection = CollectionRecord(name: name, memberSkillIDs: skills.map(\.persistenceID))
        context.insert(collection)
        try context.save()
        return collection
    }

    func intent(_ collection: CollectionRecord, harnessID: String) -> ProjectBindingIntentSnapshot {
        ProjectBindingIntentSnapshot(
            id: UUID(), projectID: project.id, collectionID: collection.id,
            destinationIDs: [NativeProjectDestination.id(harnessID: harnessID)]
        )
    }

    func bind(
        _ collection: CollectionRecord, harnessID: String, skills: [Skill], expectClean: Bool = true
    ) throws -> (UUID, ProjectBindingConfirmationPreview, ProjectBindingExecutionReport) {
        let intent = intent(collection, harnessID: harnessID)
        return try withEnvironment {
            let preview = try ProjectBindingService.bindingConfirmationPreview(
                intent: intent, modelContext: context, skills: skills,
                compatibility: compatibility, canonicalLibraryURL: canonical, homeURL: home)
            let report = try ProjectBindingService.confirmBindingAndExecute(
                preview, modelContext: context, skills: { skills },
                compatibility: compatibility, canonicalLibraryURL: canonical, homeURL: home)
            if expectClean {
                #expect(report.failed.isEmpty)
                #expect(report.skipped.isEmpty)
            }
            return (intent.id, preview, report)
        }
    }

    func presentationNotes(_ skills: [Skill]) throws -> [String] {
        let changeSet = try withEnvironment {
            try ProjectBindingService.currentBindingChangeSet(
                modelContext: context, skills: skills, compatibility: compatibility,
                canonicalLibraryURL: canonical, homeURL: home)
        }
        return ProjectBindingPresentationSupport.presentations(
            bindings: try context.fetch(FetchDescriptor<ProjectCollectionBindingRecord>()),
            projects: try context.fetch(FetchDescriptor<BoundProjectRecord>()),
            collections: try context.fetch(FetchDescriptor<CollectionRecord>()),
            changeSet: changeSet
        ).flatMap(\.nativeConfigNotes)
    }

    func removalPreview(_ bindingID: UUID, skills: [Skill]) throws -> ProjectBindingRemovalPreview {
        try withEnvironment {
            try ProjectBindingService.bindingRemovalPreview(
                bindingIDs: [bindingID], modelContext: context, skills: skills,
                compatibility: compatibility, canonicalLibraryURL: canonical, homeURL: home)
        }
    }

    func unbind(_ bindingID: UUID, skills: [Skill]) throws -> ProjectBindingLifecycleResult {
        let preview = try removalPreview(bindingID, skills: skills)
        return try withEnvironment {
            try ProjectBindingService.confirmBindingRemoval(
                preview, modelContext: context, skills: { skills },
                compatibility: compatibility, canonicalLibraryURL: canonical, homeURL: home)
        }
    }
}
