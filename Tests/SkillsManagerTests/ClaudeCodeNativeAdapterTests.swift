import Foundation
import Testing
@testable import SkillsManager

struct ClaudeCodeNativeAdapterTests {
    private let collection = NativeCollectionRef(
        id: UUID(uuidString: "AB12CD34-0000-0000-0000-000000000001")!,
        slug: "sm-ab12cd34",
        name: "Writing"
    )
    private var key: String { "sm-ab12cd34@skills-manager" }

    // MARK: - Enable

    @Test
    func enableRoundTripKeepsTheRestOfTheFile() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        // Claude Code reads settings.json as plain JSON, so no comments here; the odd spacing
        // and key order stand in for "the user's own formatting".
        let original = """
        {
            "model":"opus",
            "enabledPlugins": {
                "other@market": true
            },
            "theme": "dark"
        }
        """
        try fixture.writeSettings(original)

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        #expect(change.refusal == nil)
        #expect(change.ledgerInserts.count == 1)
        #expect(change.ledgerInserts.first?.keyPath == ["enabledPlugins", key])
        #expect(change.ledgerInserts.first?.writtenValue == "true")
        #expect(fixture.runner.calls.isEmpty)

        let result = try fixture.adapter.execute(change)
        #expect(result.insertedEntries == change.ledgerInserts)
        #expect(result.backups.count == 1)
        #expect(try String(contentsOf: try #require(result.backups.first), encoding: .utf8) == original)
        let written = try fixture.settings()
        #expect(written.hasPrefix("{\n    \"model\":\"opus\",\n    \"enabledPlugins\": {\n        \"other@market\": true,"))
        #expect(written.hasSuffix("    },\n    \"theme\": \"dark\"\n}"))
        #expect(StrictJSON.isObject(written))
        #expect(try ConfigTextEditor.boolMap(at: ["enabledPlugins"], in: written)?[key] == true)

        let observed = fixture.adapter.observe(scope: .global, ledger: result.insertedEntries)
        #expect(observed.entries == [.init(slug: "sm-ab12cd34", enabled: true, ledgerEntryID: result.insertedEntries[0].id)])
        #expect(observed.isEnabled(slug: "sm-ab12cd34"))
        // No CLI call on enable: never `claude plugin install`.
        #expect(fixture.runner.calls.isEmpty)
    }

    /// Claude Code 2.1.331 ignores `enabledPlugins` in a settings.json with a comment or a
    /// trailing comma (`plugin details` reports the plugin not found). Never edit such a file.
    @Test
    func enableAndObserveRefuseAFileClaudeCodeCannotParse() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let original = "{\n  // mine\n  \"enabledPlugins\": {\"\(key)\": true,},\n}\n"
        try fixture.writeSettings(original)

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        guard case let .configNotEditable(_, reason, manualEntry) = change.refusal else {
            Issue.record("expected configNotEditable, got \(String(describing: change.refusal))")
            return
        }
        #expect(reason.contains("not plain JSON"))
        #expect(manualEntry.contains(key))
        #expect(change.edits.isEmpty)
        #expect(try fixture.settings() == original)
        let observed = fixture.adapter.observe(scope: .global, ledger: [])
        #expect(observed.unreadableReason?.contains("not plain JSON") == true)
        #expect(!observed.isEnabled(slug: "sm-ab12cd34"))
    }

    @Test
    func enableCreatesAMissingSettingsFile() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        let result = try fixture.adapter.execute(change)

        #expect(result.backups.isEmpty)
        #expect(try ConfigTextEditor.boolMap(at: ["enabledPlugins"], in: fixture.settings())?[key] == true)
    }

    @Test
    func enableNeverClaimsAnUnownedKey() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        try fixture.writeSettings("{\"enabledPlugins\": {\"\(key)\": true}}")

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        #expect(change.refusal == .unownedEntry(file: fixture.settingsURL.path, keyPath: ["enabledPlugins", key]))
        #expect(change.edits.isEmpty && change.ledgerInserts.isEmpty)
    }

    @Test
    func enableWhenAlreadyOwnedIsANoOp() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        try fixture.writeSettings("{\"enabledPlugins\": {\"\(key)\": true}}")

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [fixture.entry(key)])

        #expect(change.isNoOp)
    }

    @Test
    func unparseableSettingsAreRefusedWithAManualEntry() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        try fixture.writeSettings("{\"enabledPlugins\": [}")

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        guard case let .configNotEditable(_, _, manual)? = change.refusal else {
            Issue.record("expected configNotEditable, got \(String(describing: change.refusal))")
            return
        }
        #expect(manual.contains(key))
        #expect(try fixture.settings() == "{\"enabledPlugins\": [}")
    }

    @Test
    func nonBooleanSiblingDoesNotBreakObserve() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        try fixture.writeSettings("{\"enabledPlugins\": {\"odd@x\": \"yes\", \"\(key)\": true}}")

        let observed = fixture.adapter.observe(scope: .global, ledger: [])

        #expect(observed.unreadableReason == nil)
        #expect(observed.unowned.map(\.slug) == ["sm-ab12cd34"])
    }

    @Test
    func projectScopeWritesSettingsLocalAndLeavesUserSettingsAlone() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let userSettings = "{\"enabledPlugins\": {}}"
        try fixture.writeSettings(userSettings)
        let project = fixture.root.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let scope = NativeConfigScope.project(id: UUID(), root: project)
        let local = project.appendingPathComponent(".claude/settings.local.json")

        let enable = try fixture.adapter.plan(.enable, collection: collection, scope: scope, ledger: [])
        #expect(enable.refusal == nil)
        #expect(enable.edits.map(\.snapshot.url.path) == [local.path])
        #expect(enable.createdFiles == [local.path])
        #expect(enable.ledgerInserts.first?.scope == "project")
        #expect(enable.ledgerInserts.first?.projectID == scope.projectID)
        let enabled = try fixture.adapter.execute(enable)

        #expect(try fixture.settings() == userSettings)
        #expect(try ConfigTextEditor.boolMap(at: ["enabledPlugins"], in: String(contentsOf: local, encoding: .utf8))?[key] == true)
        #expect(fixture.adapter.observe(scope: scope, ledger: enabled.insertedEntries).isEnabled(slug: collection.slug))
        #expect(!fixture.adapter.observe(scope: .global, ledger: enabled.insertedEntries).isEnabled(slug: collection.slug))
        // A global ledger row for the same Collection does not own the project key.
        #expect(fixture.adapter.observe(scope: scope, ledger: [fixture.entry(key)]).unowned.count == 1)

        // The user's key keeps the marketplace: disabling the last project row must not remove it.
        try fixture.writeSettings("{\"enabledPlugins\": {\"sm-other000@skills-manager\": true}}")
        let disable = try fixture.adapter.plan(.disable, collection: collection, scope: scope, ledger: enabled.insertedEntries)
        #expect(disable.refusal == nil)
        #expect(disable.followUps.isEmpty)
        _ = try fixture.adapter.execute(disable)
        #expect(try ConfigTextEditor.boolMap(at: ["enabledPlugins"], in: String(contentsOf: local, encoding: .utf8))?[key] == nil)
        #expect(fixture.runner.calls.isEmpty)
    }

    @Test
    func projectDisableClearsOnlyThisProjectsLocalRecordFromTheProject() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let project = fixture.root.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: project.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        let scope = NativeConfigScope.project(id: UUID(), root: project)
        let local = project.appendingPathComponent(".claude/settings.local.json")
        try "{\"enabledPlugins\": {\"\(key)\": true}}".write(to: local, atomically: true, encoding: .utf8)
        let row = ManagedConfigEntry(
            id: UUID(), harnessID: "claude-code", scope: "project", projectID: scope.projectID,
            collectionID: collection.id, filePath: local.path, entryKind: .objectKey,
            keyPath: ["enabledPlugins", key], writtenValue: "true", createdAt: Date()
        )
        let records = fixture.root.appendingPathComponent(".claude/plugins/installed_plugins.json")
        try FileManager.default.createDirectory(at: records.deletingLastPathComponent(), withIntermediateDirectories: true)

        // A local record for another project, and a user record: neither is this project's.
        try """
        {"version": 2, "plugins": {"\(key)": [{"scope": "user"}, {"scope": "local", "projectPath": "/elsewhere"}]}}
        """.write(to: records, atomically: true, encoding: .utf8)
        let without = try fixture.adapter.plan(.disable, collection: collection, scope: scope, ledger: [row])
        #expect(without.followUps.map(\.arguments).contains { $0.contains("uninstall") } == false)

        try """
        {"version": 2, "plugins": {"\(key)": [{"scope": "local", "projectPath": "\(project.path)"}]}}
        """.write(to: records, atomically: true, encoding: .utf8)
        let with = try fixture.adapter.plan(.disable, collection: collection, scope: scope, ledger: [row])
        let uninstall = try #require(with.followUps.first)
        #expect(uninstall.arguments == ["plugin", "uninstall", key, "--scope", "local"])
        #expect(uninstall.workingDirectory == project)

        _ = try fixture.adapter.execute(with)
        #expect(fixture.runner.calls.first?.directory == project)
        // The last row went, and no other key needs it: unregister, from home.
        #expect(fixture.runner.calls.last?.arguments == ["plugin", "marketplace", "remove", "skills-manager"])
        #expect(fixture.runner.calls.last?.directory == nil)
    }

    // MARK: - Verify

    @Test
    func verifyReadsTheSkillsLineOfPluginDetails() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let details = "sm-ab12cd34 1.0.0\n  Source: x\n\nComponent inventory\n  Skills (2)  alpha, beta\n  Agents (0)\n"
        fixture.runner.respond = { _ in (0, details) }
        #expect(fixture.adapter.verify(slug: collection.slug, expectedSkillNames: ["alpha", "beta"]) == .healthy)
        #expect(fixture.runner.calls.last?.arguments == ["plugin", "details", key])
        guard case .broken = fixture.adapter.verify(slug: collection.slug, expectedSkillNames: ["alpha", "gamma"]) else {
            Issue.record("a missing member is broken"); return
        }

        // Claude Code 2.1.332: exit 1 and "not found" when the key has no effect.
        fixture.runner.respond = { _ in (1, "Plugin \"\(self.key)\" not found. Run `claude plugin list`") }
        guard case .broken = fixture.adapter.verify(slug: collection.slug, expectedSkillNames: ["alpha"]) else {
            Issue.record("not found is broken"); return
        }
        // Anything else cannot decide.
        fixture.runner.respond = { _ in (0, "new output format") }
        guard case .unverified = fixture.adapter.verify(slug: collection.slug, expectedSkillNames: ["alpha"]) else {
            Issue.record("unparseable output is unverified"); return
        }
        fixture.runner.respond = { _ in (2, "boom") }
        guard case .unverified = fixture.adapter.verify(slug: collection.slug, expectedSkillNames: ["alpha"]) else {
            Issue.record("another failure is unverified"); return
        }
    }

    @Test
    func skillNamesNeedTheCountToMatch() {
        #expect(ClaudeCodeNativeAdapter.skillNames(fromDetails: "  Skills (1)  note") == ["note"])
        #expect(ClaudeCodeNativeAdapter.skillNames(fromDetails: "  Skills (0)") == [])
        #expect(ClaudeCodeNativeAdapter.skillNames(fromDetails: "  Skills (3)  a, b") == nil)
        #expect(ClaudeCodeNativeAdapter.skillNames(fromDetails: "nothing") == nil)
    }

    // MARK: - Disable

    @Test
    func disableRemovesKeyThenUninstallsThenUnregisters() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        try fixture.writeSettings("{\n  \"enabledPlugins\": {\n    \"\(key)\": true\n  }\n}\n")
        try fixture.writeInstallRecord(key)
        let owned = fixture.entry(key)
        fixture.runner.onRun = { arguments in
            // Claude Code rewrites settings.json on uninstall if the key is still there (Task 0 G4).
            if arguments.starts(with: ["plugin", "uninstall"]) {
                let present = try ConfigTextEditor.boolMap(at: ["enabledPlugins"], in: fixture.settings())?[key]
                #expect(present == nil)
            }
        }

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [owned])
        #expect(change.ledgerDeletes == [owned.id])
        #expect(change.followUps.map(\.arguments) == [
            ["plugin", "uninstall", key, "--scope", "user"],
            ["plugin", "marketplace", "remove", "skills-manager"],
        ])

        let result = try fixture.adapter.execute(change)

        #expect(result.deletedEntryIDs == [owned.id])
        #expect(result.warnings.isEmpty)
        #expect(fixture.runner.calls.map(\.arguments) == change.followUps.map(\.arguments))
        #expect(fixture.runner.calls.allSatisfy { $0.home == fixture.root })
    }

    /// The app never installs, so the normal disable has no record and must not run an
    /// `uninstall` that is certain to exit 1 and show a warning.
    @Test
    func disableWithoutAnInstallRecordSkipsUninstall() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        try fixture.writeSettings("{\"enabledPlugins\": {\"\(key)\": true}}")
        try fixture.writeInstallRecord("someone-else@other")

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [fixture.entry(key)])
        let result = try fixture.adapter.execute(change)

        #expect(change.followUps.map(\.arguments) == [["plugin", "marketplace", "remove", "skills-manager"]])
        #expect(result.warnings.isEmpty)
    }

    @Test
    func disableKeepsTheMarketplaceWhileAnotherCollectionUsesIt() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        try fixture.writeSettings("{\"enabledPlugins\": {\"\(key)\": true, \"sm-other@skills-manager\": true}}")
        try fixture.writeInstallRecord(key)

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [fixture.entry(key)])

        #expect(change.followUps.map(\.arguments) == [["plugin", "uninstall", key, "--scope", "user"]])
    }

    @Test
    func failingUninstallIsAWarningNotAnError() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        try fixture.writeSettings("{\"enabledPlugins\": {\"\(key)\": true}}")
        try fixture.writeInstallRecord(key)
        fixture.runner.status = 1
        fixture.runner.output = "Plugin not found in installed plugins"

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [fixture.entry(key)])
        let result = try fixture.adapter.execute(change)

        #expect(result.deletedEntryIDs.count == 1)
        #expect(result.warnings.count == 2)
        #expect(try ConfigTextEditor.boolMap(at: ["enabledPlugins"], in: fixture.settings())?[key] == nil)
    }

    @Test
    func disableNeverRemovesAnUnownedKey() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let text = "{\"enabledPlugins\": {\"\(key)\": true}}"
        try fixture.writeSettings(text)

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [])
        _ = try fixture.adapter.execute(change)

        #expect(change.refusal == .unownedEntry(file: fixture.settingsURL.path, keyPath: ["enabledPlugins", key]))
        #expect(try fixture.settings() == text)
        #expect(fixture.runner.calls.isEmpty)
    }

    @Test
    func disableLeavesAValueChangedOutsideTheApp() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let text = "{\"enabledPlugins\": {\"\(key)\": false}}"
        try fixture.writeSettings(text)

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [fixture.entry(key)])

        #expect(change.refusal == .changedExternally(file: fixture.settingsURL.path, keyPath: ["enabledPlugins", key], expected: "true"))
        #expect(change.ledgerDeletes.isEmpty)
    }

    @Test
    func disableWithTheKeyAlreadyGoneOnlyForgetsAndClears() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        try fixture.writeSettings("{}")
        try fixture.writeInstallRecord(key)
        let owned = fixture.entry(key)

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [owned])

        #expect(change.edits.isEmpty)
        #expect(change.ledgerDeletes == [owned.id])
        #expect(change.followUps.first?.arguments.starts(with: ["plugin", "uninstall"]) == true)
    }

    @Test
    func executeRefusesAFileChangedSincePlan() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        try fixture.writeSettings("{}")
        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        try fixture.writeSettings("{\"theme\": \"dark\"}")

        #expect(throws: ConfigFileWriteError.changedSinceRead(fixture.settingsURL)) {
            try fixture.adapter.execute(change)
        }
        #expect(try fixture.settings() == "{\"theme\": \"dark\"}")
    }

    // MARK: - Prepare

    @Test
    func prepareAddsTheMarketplaceWhenMissing() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        fixture.runner.respond = { arguments in
            switch arguments {
            case ["--version"]: return (0, "2.1.331 (Claude Code)")
            case ["plugin", "marketplace", "list", "--json"]: return (0, "[{\"name\":\"other\",\"path\":\"/x\"}]")
            default: return (0, "ok")
            }
        }

        let preparation = try fixture.adapter.prepare()

        #expect(preparation == NativePreparation(version: "2.1.331 (Claude Code)", registeredMarketplace: true))
        #expect(fixture.runner.calls.last?.arguments == ["plugin", "marketplace", "add", fixture.marketplaceRoot.path])
        #expect(!fixture.runner.calls.contains { $0.arguments.contains("install") })
    }

    @Test
    func prepareSkipsAnAlreadyRegisteredMarketplace() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        let path = fixture.marketplaceRoot.path
        fixture.runner.respond = { arguments in
            arguments == ["plugin", "marketplace", "list", "--json"]
                ? (0, "noise\n[{\"name\":\"skills-manager\",\"source\":\"directory\",\"path\":\"\(path)\"}]")
                : (0, "")
        }

        let preparation = try fixture.adapter.prepare()

        #expect(!preparation.registeredMarketplace)
        #expect(!fixture.runner.calls.contains { $0.arguments.contains("add") })
    }

    @Test
    func prepareRefusesAForeignMarketplaceWithOurName() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        fixture.runner.respond = { arguments in
            arguments == ["plugin", "marketplace", "list", "--json"]
                ? (0, "[{\"name\":\"skills-manager\",\"path\":\"/somewhere/else\"}]")
                : (0, "")
        }

        #expect(throws: NativeHarnessError.marketplaceConflict(name: "skills-manager", existingPath: "/somewhere/else")) {
            try fixture.adapter.prepare()
        }
        #expect(!fixture.runner.calls.contains { $0.arguments.contains("add") })
    }

    @Test
    func prepareFailsWithoutClaude() throws {
        let fixture = try NativeFixture(claudeFound: false)
        defer { fixture.remove() }

        #expect(throws: NativeHarnessError.executableNotFound("claude")) {
            try fixture.adapter.prepare()
        }
    }

    @Test
    func preparationPreviewListsMarketplaceAddOnlyWhenNeeded() throws {
        let fixture = try NativeFixture()
        defer { fixture.remove() }
        #expect(fixture.adapter.preparationPreview().count == 1)

        try fixture.writeSettings("""
        {"extraKnownMarketplaces": {"skills-manager": {"source": {"source": "directory", "path": "\(fixture.marketplaceRoot.path)"}}}}
        """)
        #expect(fixture.adapter.preparationPreview().isEmpty)
    }
}

// MARK: - Fixture

final class RecordingCommandRunner: NativeCommandRunning, @unchecked Sendable {
    struct Call: Equatable {
        let executable: URL
        let arguments: [String]
        let home: URL
        var directory: URL? = nil
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    var status: Int32 = 0
    var output = ""
    var respond: ((([String]) -> (Int32, String)))?
    var onRun: (([String]) throws -> Void)?

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func run(executable: URL, arguments: [String], home: URL, directory: URL?, timeout: TimeInterval) throws -> BoundedProcessResult {
        lock.lock()
        recorded.append(Call(executable: executable, arguments: arguments, home: home, directory: directory))
        lock.unlock()
        try onRun?(arguments)
        let (code, text) = respond?(arguments) ?? (status, output)
        return BoundedProcessResult(
            terminationStatus: code,
            stdout: Data(text.utf8),
            stderr: Data(),
            stdoutTruncated: false,
            stderrTruncated: false,
            timedOut: false
        )
    }
}

struct NativeFixture {
    let root: URL
    let runner = RecordingCommandRunner()
    let adapter: ClaudeCodeNativeAdapter
    var marketplaceRoot: URL { root.appendingPathComponent(".skills-manager") }
    var settingsURL: URL { root.appendingPathComponent(".claude/settings.json") }
    var materializer: CollectionMaterializer { CollectionMaterializer(root: marketplaceRoot) }

    init(claudeFound: Bool = true) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("native-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = ConfigFileWriter.canonicalURL(base)
        let claude: URL? = claudeFound ? URL(fileURLWithPath: "/fake/claude") : nil
        adapter = ClaudeCodeNativeAdapter(
            home: root,
            marketplaceRoot: root.appendingPathComponent(".skills-manager"),
            backupRoot: root.appendingPathComponent(".skills-manager/backups"),
            runner: runner,
            locateClaude: { claude }
        )
    }

    func writeSettings(_ text: String) throws {
        try FileManager.default.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: settingsURL, atomically: true, encoding: .utf8)
    }

    func writeInstallRecord(_ key: String) throws {
        let url = root.appendingPathComponent(".claude/plugins/installed_plugins.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{\"version\": 2, \"plugins\": {\"\(key)\": [{\"scope\": \"user\"}]}}".write(to: url, atomically: true, encoding: .utf8)
    }

    func settings() throws -> String {
        try String(contentsOf: settingsURL, encoding: .utf8)
    }

    func entry(_ key: String, collectionID: UUID = UUID(uuidString: "AB12CD34-0000-0000-0000-000000000001")!) -> ManagedConfigEntry {
        ManagedConfigEntry(
            id: UUID(),
            harnessID: "claude-code",
            scope: "global",
            projectID: nil,
            collectionID: collectionID,
            filePath: settingsURL.path,
            entryKind: .objectKey,
            keyPath: ["enabledPlugins", key],
            writtenValue: "true",
            createdAt: Date()
        )
    }

    func librarySkill(_ name: String) throws -> Skill {
        let directory = materializer.librarySkillsDirectory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "---\nname: \(name)\n---\n".write(to: directory.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        var skill = Self.skill(name: name, directory: directory)
        skill.canonicalPath = directory
        skill.storeRoot = .library
        return skill
    }

    func canonicalSkill(_ name: String) throws -> Skill {
        let directory = root.appendingPathComponent(".config/agents/skills/\(name)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "---\nname: \(name)\n---\n".write(to: directory.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        var skill = Self.skill(name: name, directory: directory)
        skill.canonicalPath = directory
        skill.storeRoot = .canonical
        return skill
    }

    static func skill(name: String, directory: URL) -> Skill {
        Skill(
            id: "universal:\(directory.path)",
            name: name,
            displayName: name,
            baseDescription: "",
            baseDescriptionLocale: "en",
            localizedDescription: nil,
            source: .local,
            version: nil,
            filePath: directory.appendingPathComponent("SKILL.md"),
            directoryPath: directory,
            compatibleAgents: ["Universal"],
            tags: [],
            markdownContent: "",
            frontmatter: [:]
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}
