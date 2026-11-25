import Foundation
import SwiftData
import Testing
@testable import SkillsManager

@MainActor
struct NativeHarnessAdapterTests {
    // MARK: - Locator and environment

    @Test
    func locatorTakesTheLastShellLineWhenItIsAnExecutablePath() {
        let runner = RecordingCommandRunner()
        runner.output = "welcome to zsh\n/opt/tools/bin/claude\n"
        let locator = HarnessExecutableLocator(
            home: URL(fileURLWithPath: "/h"),
            runner: runner,
            isExecutable: { $0 == "/opt/tools/bin/claude" }
        )

        #expect(locator.locate("claude")?.path == "/opt/tools/bin/claude")
        #expect(runner.calls.first?.arguments == ["-lc", "command -v claude"])
    }

    @Test
    func locatorFallsBackWhenTheShellPrintsNoise() {
        let runner = RecordingCommandRunner()
        runner.output = "claude: aliased to something"
        let locator = HarnessExecutableLocator(
            home: URL(fileURLWithPath: "/h"),
            runner: runner,
            isExecutable: { $0 == "/h/.local/bin/claude" }
        )

        #expect(locator.locate("claude")?.path == "/h/.local/bin/claude")
    }

    @Test
    func locatorReturnsNilWhenNothingIsFound() {
        let runner = RecordingCommandRunner()
        runner.status = 1
        let locator = HarnessExecutableLocator(home: URL(fileURLWithPath: "/h"), runner: runner, isExecutable: { _ in false })

        #expect(locator.locate("claude") == nil)
    }

    @Test
    func childEnvironmentDropsTestHostInjection() {
        let environment = NativeProcessRunner.environment(
            home: URL(fileURLWithPath: "/fake/home"),
            executable: URL(fileURLWithPath: "/x/bin/claude"),
            base: [
                "DYLD_INSERT_LIBRARIES": "/inject.dylib",
                "XCTestBundlePath": "/t.xctest",
                "CLAUDECODE": "1",
                "CLAUDE_CODE_SESSION_ID": "s",
                "CLAUDE_CONFIG_DIR": "/keep",
                "PATH": "/usr/bin",
                "LANG": "en_US.UTF-8",
            ]
        )

        #expect(environment["DYLD_INSERT_LIBRARIES"] == nil)
        #expect(environment["XCTestBundlePath"] == nil)
        #expect(environment["CLAUDECODE"] == nil)
        #expect(environment["CLAUDE_CODE_SESSION_ID"] == nil)
        // A user setting, not a session variable: keep it.
        #expect(environment["CLAUDE_CONFIG_DIR"] == "/keep")
        #expect(environment["HOME"] == "/fake/home")
        #expect(environment["PATH"]?.hasPrefix("/x/bin:") == true)
    }

    // MARK: - Service ordering

    @Test
    func enableIsRefusedWhileAMemberIsOutsideTheLibrary() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let context = try Self.context()
        let collection = CollectionRecord(name: "C", slug: "sm-c1")
        context.insert(collection)
        let inside = try fixture.librarySkill("alpha")
        let outside = try fixture.canonicalSkill("beta")
        let service = fixture.service(context)

        let preview = try service.preview(.enable, collection: collection, members: [inside, outside], missingMemberIDs: [], allCollections: [collection])

        #expect(preview.isBlocked)
        #expect(preview.change == nil)
        #expect(preview.blockedMembers.map(\.skillID) == [outside.persistenceID])
        #expect(!FileManager.default.fileExists(atPath: fixture.materializer.collectionsDirectory.path))
        #expect(!FileManager.default.fileExists(atPath: fixture.settingsURL.path))
    }

    @Test
    func enableMaterializesPreparesWritesAndRecords() async throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let context = try Self.context()
        let collection = CollectionRecord(name: "Writing")
        context.insert(collection)
        let alpha = try fixture.librarySkill("alpha")
        fixture.runner.respond = Self.cliWithoutMarketplace
        let service = fixture.service(context)

        let preview = try service.preview(.enable, collection: collection, members: [alpha], missingMemberIDs: [], allCollections: [collection])
        #expect(!collection.slug.isEmpty)
        #expect(preview.preparationSteps.count == 1)
        #expect(fixture.runner.calls.isEmpty)
        let result = try await service.apply(preview, collection: collection, members: [alpha])

        let key = "\(collection.slug)@skills-manager"
        #expect(try ConfigTextEditor.boolMap(at: ["enabledPlugins"], in: fixture.settings())?[key] == true)
        #expect(result.insertedEntries.count == 1)
        #expect(try service.ledger().map(\.keyPath) == [["enabledPlugins", key]])
        #expect(collection.mountedAgentIDs == ["claude-code"])
        let link = fixture.materializer.collectionsDirectory.appendingPathComponent("\(collection.slug)/skills/alpha")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "../../../library/skills/alpha")
        #expect(fixture.runner.calls.map(\.arguments).contains(["plugin", "marketplace", "add", fixture.marketplaceRoot.path]))
        #expect(!fixture.runner.calls.contains { $0.arguments.contains("install") })
        let settings = try context.fetch(FetchDescriptor<NativeHarnessSettingsRecord>())
        #expect(settings.first?.lastObservedVersion == "2.1.331 (Claude Code)")
        #expect(settings.first?.harnessMode == .mount)

        let (status, _) = service.status(
            collection: collection,
            members: [alpha],
            missingMemberIDs: [],
            observation: service.adapter.observe(scope: .global, ledger: try service.ledger())
        )
        #expect(status == .mounted)
    }

    @Test
    func concurrentEditBetweenPlanAndWriteIsReplanned() async throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        try fixture.writeSettings("{\n  \"theme\": \"light\"\n}\n")
        let context = try Self.context()
        let collection = CollectionRecord(name: "C", slug: "sm-c1")
        context.insert(collection)
        let alpha = try fixture.librarySkill("alpha")
        fixture.runner.respond = Self.cliWithMarketplace(fixture.marketplaceRoot.path)
        let interference = Interference(settings: fixture.settingsURL)
        var service = fixture.service(context)
        service = NativeCollectionService(
            materializer: service.materializer,
            adapter: InterferingAdapter(base: fixture.adapter, interference: interference),
            modelContext: context
        )

        let preview = try service.preview(.enable, collection: collection, members: [alpha], missingMemberIDs: [], allCollections: [collection])
        _ = try await service.apply(preview, collection: collection, members: [alpha])

        #expect(interference.count == 1)
        let text = try fixture.settings()
        #expect(text.contains("\"theme\": \"dark\""))
        #expect(try ConfigTextEditor.boolMap(at: ["enabledPlugins"], in: text)?["sm-c1@skills-manager"] == true)
        #expect(try service.ledger().count == 1)
    }

    @Test
    func previewIsStaleWhenTheEffectChanged() async throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let context = try Self.context()
        let collection = CollectionRecord(name: "C", slug: "sm-c1")
        context.insert(collection)
        let alpha = try fixture.librarySkill("alpha")
        fixture.runner.respond = Self.cliWithMarketplace(fixture.marketplaceRoot.path)
        let service = fixture.service(context)

        let preview = try service.preview(.enable, collection: collection, members: [alpha], missingMemberIDs: [], allCollections: [collection])
        // Someone else enables the plugin after the preview: the key is now unowned.
        try fixture.writeSettings("{\"enabledPlugins\": {\"sm-c1@skills-manager\": true}}")

        await #expect(throws: NativeCollectionService.ServiceError.previewStale) {
            try await service.apply(preview, collection: collection, members: [alpha])
        }
        #expect(try service.ledger().isEmpty)
        #expect(collection.mountedAgentIDs.isEmpty)
    }

    @Test
    func enableReportsWhenClaudeCodeDoesNotLoadTheCollection() async throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let context = try Self.context()
        let collection = CollectionRecord(name: "C", slug: "sm-c1")
        context.insert(collection)
        let alpha = try fixture.librarySkill("alpha")
        let marketplace = Self.cliWithMarketplace(fixture.marketplaceRoot.path)
        fixture.runner.respond = { arguments in
            arguments.prefix(2) == ["plugin", "details"] ? (1, "Plugin \"sm-c1@skills-manager\" not found.") : marketplace(arguments)
        }
        let service = fixture.service(context)

        let preview = try service.preview(.enable, collection: collection, members: [alpha], missingMemberIDs: [], allCollections: [collection])
        let result = try await service.apply(preview, collection: collection, members: [alpha])

        #expect(result.warnings.count == 1)
        #expect(result.warnings.first?.contains("does not load sm-c1@skills-manager") == true)
        // The entry stays written and owned: the warning is for the user, not a rollback.
        #expect(try service.ledger().count == 1)
    }

    @Test
    func shadowingIsReadFromTheNativeFolders() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let alpha = try fixture.librarySkill("alpha")
        let beta = try fixture.librarySkill("beta")
        let folder = fixture.root.appendingPathComponent("native-folder")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("beta"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("alpha"), withDestinationURL: alpha.canonicalPath!)

        // Claude Code deduplicates by real path: only a different Skill of that name shows twice.
        let claude = NativeCollectionService.shadowing(harnessID: "claude-code", members: [alpha, beta], folders: [folder])
        #expect(claude.map(\.skillID) == [beta.persistenceID])
        #expect(claude.first?.reason.contains("two different") == true)
        // Amp and OpenCode only care about a different Skill of that name.
        let amp = NativeCollectionService.shadowing(harnessID: "amp", members: [alpha, beta], folders: [folder])
        #expect(amp.map(\.skillID) == [beta.persistenceID])
        #expect(amp.first?.reason.contains("instead of the library copy") == true)
        let openCode = NativeCollectionService.shadowing(harnessID: "opencode", members: [alpha, beta], folders: [folder])
        #expect(openCode.first?.reason.contains("hides") == true)
        #expect(NativeCollectionService.shadowing(harnessID: "amp", members: [alpha], folders: [folder]).isEmpty)
    }

    @Test
    func shadowingMakesAnEnabledCollectionYellow() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let context = try Self.context()
        let collection = CollectionRecord(name: "C", mountedAgentIDs: ["claude-code"], slug: "sm-c1")
        let service = fixture.service(context)
        let observation = NativeObservation(entries: [.init(slug: "sm-c1", enabled: true, ledgerEntryID: UUID())])
        let alpha = try fixture.librarySkill("alpha")

        #expect(service.status(collection: collection, members: [alpha], missingMemberIDs: [], observation: observation).0 == .mounted)
        let (status, report) = service.status(
            collection: collection, members: [alpha], missingMemberIDs: [], observation: observation,
            shadowing: [.init(skillID: alpha.persistenceID, reason: "twice")])
        #expect(status == .diverged)
        #expect(report?.skipped.map(\.reason) == ["twice"])
    }

    @Test
    func routeIsNativeForAnEdgeOrForALibraryCollectionOnANativeHarness() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let library = try fixture.librarySkill("alpha")
        var outside = library
        outside.canonicalPath = fixture.root.appendingPathComponent(".agents/skills/alpha")
        let id = UUID()
        let edge = CollectionMountIntentEdge(collectionID: id, agentID: "claude-code")
        func route(_ mode: NativeHarnessMode, _ edges: Set<CollectionMountIntentEdge>, _ members: [Skill], missing: [String] = [], harness: String = "claude-code", intent: Bool = false) -> Bool {
            NativeCollectionService.usesNativeRoute(
                collectionID: id, harnessID: harness, mode: mode, nativeEdges: edges, hasMountIntent: intent,
                members: members, missingMemberIDs: missing, materializer: fixture.materializer)
        }

        #expect(!route(.mount, [], [library]))
        #expect(route(.native, [], [library]))
        #expect(!route(.native, [], [outside]))
        #expect(!route(.native, [], [library], missing: ["gone"]))
        // An enabled Collection stays native, and turns yellow, when a member leaves the library.
        #expect(route(.mount, [edge], [outside]))
        #expect(!route(.native, [], [library], harness: "cursor"))
        // On for the agent without an edge: still on links until the switch moves it.
        #expect(!route(.native, [], [library], intent: true))
        #expect(route(.native, [edge], [library], intent: true))
    }

    @Test
    func nativeEdgesAreGlobalLedgerRowsOnly() throws {
        let context = try Self.context()
        let collectionID = UUID()
        for scope in ["global", "project", "project-mirror"] {
            context.insert(ManagedConfigEntryRecord(ManagedConfigEntry(
                id: UUID(), harnessID: scope == "global" ? "pi" : "amp", scope: scope,
                projectID: scope == "global" ? nil : UUID(), collectionID: collectionID, filePath: "/x",
                entryKind: .arrayElement, keyPath: ["packages"], writtenValue: "/y", createdAt: Date())))
        }
        try context.save()
        #expect(NativeCollectionService.nativeEdges(modelContext: context)
            == [CollectionMountIntentEdge(collectionID: collectionID, agentID: "pi")])
    }

    /// A project row is a Project Binding, not a global enable: after the global disable the
    /// agent leaves `mountedAgentIDs`, while the directory and the marketplace stay for the project.
    @Test
    func globalDisableIgnoresProjectRowsForMountedAgentsButKeepsTheirDirectory() async throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let context = try Self.context()
        let collection = CollectionRecord(name: "C", slug: "sm-c1")
        context.insert(collection)
        let alpha = try fixture.librarySkill("alpha")
        fixture.runner.respond = Self.cliWithMarketplace(fixture.marketplaceRoot.path)
        let service = fixture.service(context)
        let enable = try service.preview(.enable, collection: collection, members: [alpha], missingMemberIDs: [], allCollections: [collection])
        _ = try await service.apply(enable, collection: collection, members: [alpha])
        context.insert(ManagedConfigEntryRecord(ManagedConfigEntry(
            id: UUID(), harnessID: "claude-code", scope: "project", projectID: UUID(), collectionID: collection.id,
            filePath: fixture.root.appendingPathComponent("repo/.claude/settings.local.json").path,
            entryKind: .objectKey, keyPath: ["enabledPlugins", "sm-c1@skills-manager"], writtenValue: "true", createdAt: Date()
        )))
        try context.save()

        let disable = try service.preview(.disable, collection: collection, members: [alpha], missingMemberIDs: [], allCollections: [collection])
        _ = try await service.apply(disable, collection: collection, members: [alpha])

        #expect(collection.mountedAgentIDs.isEmpty)
        #expect(try service.ledger().map(\.scope) == ["project"])
        #expect(try !service.hasGlobalLedgerEntries(collectionID: collection.id))
        #expect(FileManager.default.fileExists(atPath: fixture.materializer.collectionsDirectory.appendingPathComponent("sm-c1").path))
        #expect(!fixture.runner.calls.map(\.arguments).contains(["plugin", "marketplace", "remove", "skills-manager"]))
    }

    @Test
    func disableRemovesEntryLedgerAndDirectory() async throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let context = try Self.context()
        let collection = CollectionRecord(name: "C", slug: "sm-c1")
        context.insert(collection)
        let alpha = try fixture.librarySkill("alpha")
        fixture.runner.respond = Self.cliWithMarketplace(fixture.marketplaceRoot.path)
        let service = fixture.service(context)
        let enable = try service.preview(.enable, collection: collection, members: [alpha], missingMemberIDs: [], allCollections: [collection])
        _ = try await service.apply(enable, collection: collection, members: [alpha])

        let disable = try service.preview(.disable, collection: collection, members: [alpha], missingMemberIDs: [], allCollections: [collection])
        let result = try await service.apply(disable, collection: collection, members: [alpha])

        #expect(result.warnings.isEmpty)
        #expect(try ConfigTextEditor.boolMap(at: ["enabledPlugins"], in: fixture.settings())?["sm-c1@skills-manager"] == nil)
        #expect(try service.ledger().isEmpty)
        #expect(collection.mountedAgentIDs.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.materializer.collectionsDirectory.appendingPathComponent("sm-c1").path))
        #expect(FileManager.default.fileExists(atPath: alpha.directoryPath.appendingPathComponent("SKILL.md").path))
        let arguments = fixture.runner.calls.map(\.arguments)
        // No install record exists (the app never installs), so no uninstall runs.
        #expect(!arguments.contains { $0.starts(with: ["plugin", "uninstall"]) })
        #expect(arguments.last == ["plugin", "marketplace", "remove", "skills-manager"])
    }

    @Test
    func syncRematerializesOnlyCollectionsAHarnessReads() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let context = try Self.context()
        let used = CollectionRecord(name: "Used", slug: "sm-used")
        let unused = CollectionRecord(name: "Unused", slug: "sm-unused")
        context.insert(used)
        context.insert(unused)
        let alpha = try fixture.librarySkill("alpha")
        used.memberSkillIDs = [alpha.persistenceID]
        unused.memberSkillIDs = [alpha.persistenceID]
        context.insert(ManagedConfigEntryRecord(fixture.entry("sm-used@skills-manager", collectionID: used.id)))
        let service = fixture.service(context)

        service.syncMaterialized(collections: [used, unused], skills: [alpha])

        let collections = fixture.materializer.collectionsDirectory
        #expect(FileManager.default.fileExists(atPath: collections.appendingPathComponent("sm-used/skills/alpha").path))
        #expect(!FileManager.default.fileExists(atPath: collections.appendingPathComponent("sm-unused").path))
    }

    @Test
    func harnessModeDefaultsToMount() {
        #expect(NativeHarnessSettingsRecord.mode(of: "claude-code", in: []) == .mount)
        #expect(NativeHarnessSettingsRecord.mode(of: "claude-code", in: [.init(harnessID: "pi", mode: .native)]) == .mount)
        #expect(NativeHarnessSettingsRecord.mode(of: "claude-code", in: [.init(harnessID: "claude-code", mode: .native)]) == .native)
    }

    // MARK: - Helpers

    static func context() throws -> ModelContext {
        let schema = SkillsManagerSchema.current
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        return ModelContext(container)
    }

    /// `marketplace add` rewrites settings.json outside ConfigTextEditor. The user's bytes
    /// from before that call must be in a backup.
    @Test
    func enableBacksUpSettingsBeforeTheCLIRewritesThem() async throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let original = "{\n    \"model\":   \"opus\"\n}\n"
        try fixture.writeSettings(original)
        let context = try Self.context()
        let collection = CollectionRecord(name: "C", slug: "sm-c1")
        context.insert(collection)
        let alpha = try fixture.librarySkill("alpha")
        fixture.runner.respond = Self.cliWithoutMarketplace
        fixture.runner.onRun = { arguments in
            if arguments.starts(with: ["plugin", "marketplace", "add"]) {
                try fixture.writeSettings("{\"model\": \"opus\", \"extraKnownMarketplaces\": {}}\n")
            }
        }
        let service = fixture.service(context)

        let preview = try service.preview(.enable, collection: collection, members: [alpha], missingMemberIDs: [], allCollections: [collection])
        let result = try await service.apply(preview, collection: collection, members: [alpha])

        let contents = try result.backups.map { try String(contentsOf: $0, encoding: .utf8) }
        #expect(contents.first == original)
    }

    /// An enable that fails after materializing must not leave a directory that nothing
    /// will clean up: no ledger row points at it.
    @Test
    func failedEnableRemovesTheDirectoryItCreated() async throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        try fixture.writeSettings("{}")
        let context = try Self.context()
        let collection = CollectionRecord(name: "C", slug: "sm-c1")
        context.insert(collection)
        let alpha = try fixture.librarySkill("alpha")
        fixture.runner.respond = Self.cliWithoutMarketplace
        // Someone else enables the same key during prepare: the re-plan becomes a refusal.
        fixture.runner.onRun = { arguments in
            if arguments.starts(with: ["plugin", "marketplace", "add"]) {
                try fixture.writeSettings("{\"enabledPlugins\": {\"sm-c1@skills-manager\": true}}")
            }
        }
        let service = fixture.service(context)
        let preview = try service.preview(.enable, collection: collection, members: [alpha], missingMemberIDs: [], allCollections: [collection])

        await #expect(throws: NativeCollectionService.ServiceError.previewStale) {
            try await service.apply(preview, collection: collection, members: [alpha])
        }

        #expect(try service.ledger().isEmpty)
        #expect(collection.mountedAgentIDs.isEmpty)
        #expect(!FileManager.default.fileExists(
            atPath: fixture.materializer.collectionsDirectory.appendingPathComponent("sm-c1").path))
        #expect(FileManager.default.fileExists(atPath: alpha.directoryPath.appendingPathComponent("SKILL.md").path))
    }

    @Test
    func disablingOneHarnessKeepsTheDirectoryAnotherHarnessStillLoads() async throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let context = try Self.context()
        let collection = CollectionRecord(name: "C", slug: "sm-c1")
        context.insert(collection)
        let alpha = try fixture.librarySkill("alpha")
        fixture.runner.respond = Self.cliWithMarketplace(fixture.marketplaceRoot.path)
        try FileManager.default.createDirectory(
            at: fixture.root.appendingPathComponent(".pi/agent"), withIntermediateDirectories: true)
        let claude = fixture.service(context)
        let pi = NativeCollectionService(
            materializer: fixture.materializer,
            adapter: PiNativeAdapter(
                home: fixture.root,
                collectionsDirectory: fixture.materializer.collectionsDirectory,
                backupRoot: fixture.marketplaceRoot.appendingPathComponent("backups")
            ),
            modelContext: context
        )
        let directory = fixture.materializer.collectionsDirectory.appendingPathComponent("sm-c1")

        for service in [claude, pi] {
            let preview = try service.preview(.enable, collection: collection, members: [alpha], missingMemberIDs: [], allCollections: [collection])
            _ = try await service.apply(preview, collection: collection, members: [alpha])
        }
        #expect(Set(collection.mountedAgentIDs) == ["claude-code", "pi"])

        let offClaude = try claude.preview(.disable, collection: collection, members: [alpha], missingMemberIDs: [], allCollections: [collection])
        _ = try await claude.apply(offClaude, collection: collection, members: [alpha])
        #expect(collection.mountedAgentIDs == ["pi"])
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("skills/alpha/SKILL.md").path))

        let offPi = try pi.preview(.disable, collection: collection, members: [alpha], missingMemberIDs: [], allCollections: [collection])
        _ = try await pi.apply(offPi, collection: collection, members: [alpha])
        #expect(collection.mountedAgentIDs.isEmpty)
        #expect(try claude.ledger().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    static let cliWithoutMarketplace: ([String]) -> (Int32, String) = { arguments in
        switch arguments {
        case ["--version"]: (0, "2.1.331 (Claude Code)")
        case ["plugin", "marketplace", "list", "--json"]: (0, "[]")
        default: (0, "")
        }
    }

    static func cliWithMarketplace(_ path: String) -> ([String]) -> (Int32, String) {
        { arguments in
            arguments == ["plugin", "marketplace", "list", "--json"]
                ? (0, "[{\"name\":\"skills-manager\",\"path\":\"\(path)\"}]")
                : (0, "")
        }
    }
}

extension NativeFixture {
    @MainActor
    func service(_ context: ModelContext) -> NativeCollectionService {
        NativeCollectionService(materializer: materializer, adapter: adapter, modelContext: context)
    }
}

/// Changes the settings file once, right before the first write, like a concurrent editor.
final class Interference: @unchecked Sendable {
    let settings: URL
    private(set) var count = 0

    init(settings: URL) { self.settings = settings }

    func strikeOnce() throws {
        guard count == 0 else { return }
        count += 1
        try "{\n  \"theme\": \"dark\"\n}\n".write(to: settings, atomically: true, encoding: .utf8)
    }
}

struct InterferingAdapter: NativeHarnessAdapter {
    let base: ClaudeCodeNativeAdapter
    let interference: Interference

    var harnessID: String { base.harnessID }
    func prepare() throws -> NativePreparation { try base.prepare() }
    func preparationPreview() -> [String] { base.preparationPreview() }
    func plan(_ action: NativeAction, collection: NativeCollectionRef, scope: NativeConfigScope, ledger: [ManagedConfigEntry]) throws -> NativeConfigChange {
        try base.plan(action, collection: collection, scope: scope, ledger: ledger)
    }
    func execute(_ change: NativeConfigChange) throws -> NativeExecutionResult {
        try interference.strikeOnce()
        return try base.execute(change)
    }
    func observe(scope: NativeConfigScope, ledger: [ManagedConfigEntry]) -> NativeObservation {
        base.observe(scope: scope, ledger: ledger)
    }
}
