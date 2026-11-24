import Foundation
import Testing
@testable import SkillsManager

struct PiNativeAdapterTests {
    private let collection = NativeCollectionRef(
        id: UUID(uuidString: "AB12CD34-0000-0000-0000-000000000001")!,
        slug: "sm-ab12cd34",
        name: "Writing"
    )

    // MARK: - Global enable

    @Test
    func enableAppendsTheAbsolutePathAndKeepsTheRest() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        let original = "{\n  \"defaultModel\": \"x\",\n  \"packages\": [\n    \"npm:pi-foo\"\n  ],\n  \"theme\": \"dark\"\n}\n"
        try fixture.writeGlobal(original)

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        let result = try fixture.adapter.execute(change)

        let path = fixture.adapter.packagePath(slug: collection.slug)
        #expect(!path.hasSuffix("/"))
        #expect(path.hasPrefix("/"))
        let text = try fixture.global()
        #expect(text.hasPrefix("{\n  \"defaultModel\": \"x\",\n  \"packages\": [\n    \"npm:pi-foo\","))
        #expect(text.hasSuffix("  ],\n  \"theme\": \"dark\"\n}\n"))
        #expect(try JSONSerialization.jsonObject(with: Data(text.utf8)) is [String: Any])
        #expect(try ConfigTextEditor.stringElements(at: ["packages"], in: text) == ["npm:pi-foo", path])
        #expect(result.insertedEntries.map(\.writtenValue) == [path])
        #expect(result.insertedEntries.first?.entryKind == .arrayElement)
        #expect(result.insertedEntries.first?.filePath == fixture.globalURL.path)
        #expect(result.backups.count == 1)
    }

    @Test
    func enableCreatesPackagesInAMissingFile() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        _ = try fixture.adapter.execute(change)

        let text = try fixture.global()
        #expect(try ConfigTextEditor.stringElements(at: ["packages"], in: text)
            == [fixture.adapter.packagePath(slug: collection.slug)])
    }

    @Test
    func enableRefusesAFilePiCannotParse() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        let original = "{\n  // mine\n  \"packages\": [\"npm:pi-foo\",],\n}\n"
        try fixture.writeGlobal(original)

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        guard case let .configNotEditable(_, reason, manualEntry) = change.refusal else {
            Issue.record("expected configNotEditable, got \(String(describing: change.refusal))")
            return
        }
        #expect(reason.contains("not plain JSON"))
        #expect(manualEntry.contains(fixture.adapter.packagePath(slug: collection.slug)))
        #expect(change.edits.isEmpty)
        #expect(try fixture.global() == original)
        let observation = fixture.adapter.observe(scope: .global, ledger: [])
        #expect(observation.unreadableReason?.contains("not plain JSON") == true)
    }

    @Test
    func enableAcceptsALeadingByteOrderMark() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("\u{FEFF}{\"packages\": []}\n")

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        #expect(change.refusal == nil)
        #expect(change.edits.count == 1)
    }

    @Test
    func enableRefusesWhenPiIsNotSetUp() throws {
        let fixture = try PiFixture(createAgentDirectory: false)
        defer { fixture.remove() }

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        guard case .configNotEditable = change.refusal else {
            Issue.record("expected configNotEditable, got \(String(describing: change.refusal))")
            return
        }
        #expect(change.edits.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.agentDirectory.path))
    }

    @Test
    func enableNeverAddsASecondEntryForAPathTheUserWrote() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        // Same directory in `~` form with a trailing slash.
        let text = "{\"packages\": [\"~/.skills-manager/collections/\(collection.slug)/\"]}"
        try fixture.writeGlobal(text)

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        #expect(change.refusal == .unownedEntry(file: fixture.globalURL.path, keyPath: ["packages"]))
        #expect(change.edits.isEmpty)
        #expect(change.ledgerInserts.isEmpty)
    }

    @Test
    func enableTwiceIsANoOp() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        let first = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        let result = try fixture.adapter.execute(first)

        let second = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: result.insertedEntries)

        #expect(second.isNoOp)
    }

    // MARK: - Disable

    @Test
    func disableRemovesOnlyTheOwnedString() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{\n  \"packages\": [\"npm:pi-foo\"]\n}\n")
        let enabled = try fixture.adapter.execute(
            fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: []))
        let owned = try #require(enabled.insertedEntries.first)

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [owned])
        let result = try fixture.adapter.execute(change)

        #expect(result.deletedEntryIDs == [owned.id])
        let text = try fixture.global()
        #expect(try ConfigTextEditor.stringElements(at: ["packages"], in: text) == ["npm:pi-foo"])
    }

    @Test
    func disableLeavesAnEntryRewrittenToAnotherForm() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        let owned = fixture.entry(value: fixture.adapter.packagePath(slug: collection.slug))
        // `pi install` or the user turned our string into the object form.
        let text = "{\"packages\": [{\"source\": \"\(owned.writtenValue)/\", \"skills\": []}]}"
        try fixture.writeGlobal(text)

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [owned])

        #expect(change.refusal == .changedExternally(file: fixture.globalURL.path, keyPath: ["packages"], expected: owned.writtenValue))
        #expect(change.ledgerDeletes.isEmpty)
        _ = try fixture.adapter.execute(change)
        #expect(try fixture.global() == text)
    }

    @Test
    func disableWithTheEntryGoneOnlyForgets() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{\"packages\": []}")
        let owned = fixture.entry(value: fixture.adapter.packagePath(slug: collection.slug))

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [owned])

        #expect(change.edits.isEmpty)
        #expect(change.ledgerDeletes == [owned.id])
    }

    @Test
    func reEnableAfterTheEntryVanishedReusesTheLedgerRow() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{\"packages\": []}")
        let owned = fixture.entry(value: fixture.adapter.packagePath(slug: collection.slug))

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [owned])

        #expect(change.edits.count == 1)
        #expect(change.ledgerInserts.isEmpty)
        #expect(change.ledgerDeletes.isEmpty)
    }

    @Test
    func enableThenDisableOnAFileWithoutPackagesLeavesAnEmptyList() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{\n  \"theme\": \"dark\"\n}\n")

        let on = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        let result = try fixture.adapter.execute(on)
        let off = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: result.insertedEntries)
        _ = try fixture.adapter.execute(off)

        // The key is not removed: Pi treats a missing and an empty list the same way.
        let text = try fixture.global()
        #expect(try ConfigTextEditor.stringElements(at: ["packages"], in: text) == [])
        #expect(text.hasPrefix("{\n  \"theme\": \"dark\""))
        #expect(PiNativeAdapter.isStrictJSONObject(text))
    }

    @Test
    @MainActor
    func everyNativeHarnessIsARegisteredAgent() {
        let registered = Set(AgentRegistry.all.map(\.id))
        for id in NativeCollectionService.supportedHarnessIDs {
            #expect(registered.contains(id), "\(id) is not an AgentRegistry agent ID")
        }
    }

    @Test
    func disableNeverRemovesAnUnownedEntry() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        let text = "{\"packages\": [\"\(fixture.adapter.packagePath(slug: collection.slug))\"]}"
        try fixture.writeGlobal(text)

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [])

        #expect(change.refusal == .unownedEntry(file: fixture.globalURL.path, keyPath: ["packages"]))
        _ = try fixture.adapter.execute(change)
        #expect(try fixture.global() == text)
    }

    @Test
    func malformedSettingsAreNotRewritten() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        let text = "{\"packages\": \"not-an-array\"}"
        try fixture.writeGlobal(text)

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        guard case let .configNotEditable(_, _, manualEntry) = change.refusal else {
            Issue.record("expected configNotEditable")
            return
        }
        #expect(manualEntry.contains(fixture.adapter.packagePath(slug: collection.slug)))
        #expect(try fixture.global() == text)
    }

    // MARK: - Observe

    @Test
    func observeMatchesAbsoluteTildeAndRelativeEntries() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        let absolute = fixture.adapter.packagePath(slug: "sm-aaaa1111")
        try fixture.writeGlobal("""
        {"packages": [
          "\(absolute)",
          "~/.skills-manager/collections/sm-bbbb2222/",
          "../../.skills-manager/collections/sm-cccc3333",
          "npm:pi-foo",
          "~/elsewhere/sm-dddd4444"
        ]}
        """)
        let owned = fixture.entry(value: absolute)

        let observation = fixture.adapter.observe(scope: .global, ledger: [owned])

        #expect(observation.entries.map(\.slug) == ["sm-aaaa1111", "sm-bbbb2222", "sm-cccc3333"])
        let allEnabled = observation.entries.allSatisfy { $0.enabled }
        #expect(allEnabled)
        #expect(observation.entries.map(\.ledgerEntryID) == [owned.id, nil, nil])
        #expect(observation.unreadableReason == nil)
    }

    @Test
    func observeReportsTheObjectFormAsUnowned() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        let path = fixture.adapter.packagePath(slug: collection.slug)
        try fixture.writeGlobal("{\"packages\": [{\"source\": \"\(path)\", \"skills\": []}]}")

        let observation = fixture.adapter.observe(scope: .global, ledger: [fixture.entry(value: path)])

        #expect(observation.entries == [.init(slug: collection.slug, enabled: false, ledgerEntryID: nil)])
    }

    @Test
    func observeReportsAnUnreadableFile() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{\"packages\": [")

        let observation = fixture.adapter.observe(scope: .global, ledger: [])

        #expect(observation.unreadableReason != nil)
    }

    // MARK: - Project scope and trust

    @Test
    func projectEnableWritesTheProjectFile() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        let scope = NativeConfigScope.project(id: UUID(), root: fixture.project)

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: scope, ledger: [])
        let result = try fixture.adapter.execute(change)

        let file = fixture.project.appendingPathComponent(".pi/settings.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(try ConfigTextEditor.stringElements(at: ["packages"], in: text) == [fixture.adapter.packagePath(slug: collection.slug)])
        #expect(result.insertedEntries.first?.projectID == scope.projectID)
        #expect(result.insertedEntries.first?.scope == "project")
        #expect(!FileManager.default.fileExists(atPath: fixture.globalURL.path))
    }

    @Test
    func aGlobalLedgerRowDoesNotOwnAProjectEntry() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        let scope = NativeConfigScope.project(id: UUID(), root: fixture.project)
        let path = fixture.adapter.packagePath(slug: collection.slug)
        try fixture.writeProject("{\"packages\": [\"\(path)\"]}")

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: scope, ledger: [fixture.entry(value: path)])

        guard case .unownedEntry = change.refusal else {
            Issue.record("expected unownedEntry, got \(String(describing: change.refusal))")
            return
        }
    }

    @Test
    func untrustedProjectIsConfiguredButNotActive() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        let scope = NativeConfigScope.project(id: UUID(), root: fixture.project)
        try fixture.writeProject("{\"packages\": [\"\(fixture.adapter.packagePath(slug: collection.slug))\"]}")

        // No trust file: Pi starts the project untrusted.
        #expect(fixture.adapter.observe(scope: scope, ledger: []).inactiveReason
            == "Configured, not active: project not trusted in Pi")

        try fixture.writeTrust("{\"\(fixture.canonicalProject)\": false}")
        #expect(fixture.adapter.projectTrust(fixture.project) == .notTrusted)

        try fixture.writeTrust("{\"\(fixture.canonicalProject)\": true}")
        #expect(fixture.adapter.observe(scope: scope, ledger: []).inactiveReason == nil)
    }

    @Test
    func trustIsInheritedFromTheNearestDecidedAncestor() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        let parent = (fixture.canonicalProject as NSString).deletingLastPathComponent
        // `null` on the project itself is skipped; the parent decides.
        try fixture.writeTrust("{\"\(fixture.canonicalProject)\": null, \"\(parent)\": true}")

        #expect(fixture.adapter.projectTrust(fixture.project) == .trusted)
    }

    @Test
    func trustIsNeverWritten() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        let scope = NativeConfigScope.project(id: UUID(), root: fixture.project)
        _ = try fixture.adapter.execute(fixture.adapter.plan(.enable, collection: collection, scope: scope, ledger: []))
        _ = fixture.adapter.observe(scope: scope, ledger: [])

        #expect(!FileManager.default.fileExists(atPath: fixture.adapter.trustFile.path))
    }

    @Test
    func unreadableTrustIsUnknownNotGreen() throws {
        let fixture = try PiFixture()
        defer { fixture.remove() }
        try fixture.writeTrust("[1]")

        guard case .unknown = fixture.adapter.projectTrust(fixture.project) else {
            Issue.record("expected unknown")
            return
        }
    }

    // MARK: - Editor helper

    @Test
    func arrayElementsReadsStringsAndObjects() throws {
        let text = "{\"packages\": [\"a\", {\"source\": \"b\", \"skills\": []}, {\"source\": \"c\", \"skills\": [\"x\"]}, 3]}"

        let elements = try ConfigTextEditor.arrayElements(at: ["packages"], in: text)

        #expect(elements == [
            .string("a"),
            .object(source: "b", emptySkills: true),
            .object(source: "c", emptySkills: false),
            .other,
        ])
    }
}

struct PiFixture {
    let home: URL
    let adapter: PiNativeAdapter
    var agentDirectory: URL { home.appendingPathComponent(".pi/agent") }
    var globalURL: URL { agentDirectory.appendingPathComponent("settings.json") }
    var project: URL { home.appendingPathComponent("work/project") }
    var canonicalProject: String { ConfigFileWriter.canonicalURL(project).path }

    init(createAgentDirectory: Bool = true) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("pi-native-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        home = ConfigFileWriter.canonicalURL(base)
        let collections = home.appendingPathComponent(".skills-manager/collections")
        try FileManager.default.createDirectory(at: collections, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("work/project"), withIntermediateDirectories: true)
        if createAgentDirectory {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(".pi/agent"), withIntermediateDirectories: true)
        }
        adapter = PiNativeAdapter(
            home: home,
            collectionsDirectory: collections,
            backupRoot: home.appendingPathComponent(".skills-manager/backups")
        )
    }

    func writeGlobal(_ text: String) throws {
        try text.write(to: globalURL, atomically: true, encoding: .utf8)
    }

    func global() throws -> String {
        try String(contentsOf: globalURL, encoding: .utf8)
    }

    func writeProject(_ text: String) throws {
        let url = project.appendingPathComponent(".pi/settings.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func writeTrust(_ text: String) throws {
        try text.write(to: adapter.trustFile, atomically: true, encoding: .utf8)
    }

    func entry(value: String) -> ManagedConfigEntry {
        ManagedConfigEntry(
            id: UUID(),
            harnessID: "pi",
            scope: "global",
            projectID: nil,
            collectionID: UUID(uuidString: "AB12CD34-0000-0000-0000-000000000001")!,
            filePath: globalURL.path,
            entryKind: .arrayElement,
            keyPath: ["packages"],
            writtenValue: value,
            createdAt: Date()
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: home)
    }
}
