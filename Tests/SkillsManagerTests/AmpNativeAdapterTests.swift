import Foundation
import Testing
@testable import SkillsManager

struct AmpNativeAdapterTests {
    private let collection = NativeCollectionRef(
        id: UUID(uuidString: "AB12CD34-0000-0000-0000-000000000006")!,
        slug: "sm-ab12cd34",
        name: "Writing"
    )
    private let other = NativeCollectionRef(
        id: UUID(uuidString: "EF56AB78-0000-0000-0000-000000000006")!,
        slug: "sm-ef56ab78",
        name: "Research"
    )

    // MARK: - Global

    @Test
    func enableAppendsToTheListAndKeepsCommentsAndForeignItems() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        let original = "{\n  // my skills\n  \"amp.skills.path\": \"~/mine:/opt/team/skills\",\n  \"amp.showCosts\": false,\n}\n"
        try fixture.writeGlobal(original)

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        let result = try fixture.adapter.execute(change)

        let item = fixture.adapter.pathItem(slug: collection.slug)
        #expect(item.hasSuffix("/collections/sm-ab12cd34/skills"))
        let text = try fixture.global()
        #expect(text == "{\n  // my skills\n  \"amp.skills.path\": \"~/mine:/opt/team/skills:\(item)\",\n  \"amp.showCosts\": false,\n}\n")
        #expect(result.insertedEntries.map(\.writtenValue) == [item])
        #expect(result.insertedEntries.first?.entryKind == .pathListItem)
        #expect(result.insertedEntries.first?.keyPath == ["amp.skills.path"])
        #expect(result.backups.count == 1)
    }

    @Test
    func enableCreatesTheKeyInAMissingFile() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        _ = try fixture.adapter.execute(change)

        #expect(try ConfigTextEditor.string(at: ["amp.skills.path"], in: fixture.global())
            == fixture.adapter.pathItem(slug: collection.slug))
    }

    @Test
    func enableRefusesWhenAmpIsNotSetUp() throws {
        let fixture = try AmpFixture(createConfigDirectory: false)
        defer { fixture.remove() }

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        guard case .configNotEditable = change.refusal else {
            Issue.record("expected configNotEditable, got \(String(describing: change.refusal))")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.globalURL.path))
    }

    @Test
    func enableRefusesANonStringValue() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{\"amp.skills.path\": [\"/a\"]}\n")

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        guard case .configNotEditable = change.refusal else {
            Issue.record("expected configNotEditable, got \(String(describing: change.refusal))")
            return
        }
    }

    @Test
    func anotherFormOfTheSamePathIsTheUsersAndNeverDuplicated() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        let item = fixture.adapter.pathItem(slug: collection.slug)
        let tilde = "~/" + item.dropFirst(fixture.home.path.count + 1) + "/"
        let original = "{\"amp.skills.path\": \"\(tilde)\"}\n"
        try fixture.writeGlobal(original)

        let enable = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        let disable = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [])

        #expect(enable.refusal == .unownedEntry(file: fixture.globalURL.path, keyPath: ["amp.skills.path"]))
        #expect(disable.refusal == .unownedEntry(file: fixture.globalURL.path, keyPath: ["amp.skills.path"]))
        #expect(try fixture.global() == original)
        let observation = fixture.adapter.observe(scope: .global, ledger: [])
        #expect(observation.isEnabled(slug: collection.slug))
        #expect(observation.unowned.count == 1)
    }

    @Test
    func disableRemovesOnlyTheOwnedItemAndKeepsForeignOrder() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        let item = fixture.adapter.pathItem(slug: collection.slug)
        try fixture.writeGlobal("{\n  \"amp.skills.path\": \"/b:\(item):/a\"\n}\n")
        let owned = fixture.entry(collection.id, value: item)

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [owned])
        let result = try fixture.adapter.execute(change)

        #expect(try fixture.global() == "{\n  \"amp.skills.path\": \"/b:/a\"\n}\n")
        #expect(result.deletedEntryIDs == [owned.id])
    }

    @Test
    func enableThenDisableGivesBackTheOriginalBytes() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        let original = "{\n\t\"amp.skills.path\": \"/a\", // keep\n\t\"amp.showCosts\": true\n}\n"
        try fixture.writeGlobal(original)

        let enable = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        let inserted = try fixture.adapter.execute(enable).insertedEntries
        let disable = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: inserted)
        _ = try fixture.adapter.execute(disable)

        #expect(try fixture.global() == original)
    }

    @Test
    func disablingTheLastItemRemovesTheGlobalKey() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        let original = "{\n  \"amp.showCosts\": true\n}\n"
        try fixture.writeGlobal(original)

        let enable = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [])
        let inserted = try fixture.adapter.execute(enable).insertedEntries
        let disable = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: inserted)
        _ = try fixture.adapter.execute(disable)

        #expect(try fixture.global() == original)
    }

    @Test
    func disableReportsAnItemRewrittenToAnotherForm() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        let item = fixture.adapter.pathItem(slug: collection.slug)
        try fixture.writeGlobal("{\"amp.skills.path\": \"\(item)/\"}\n")
        let owned = fixture.entry(collection.id, value: item)

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [owned])

        #expect(change.refusal == .changedExternally(file: fixture.globalURL.path, keyPath: ["amp.skills.path"], expected: item))
        #expect(change.edits.isEmpty)
    }

    @Test
    func disableForgetsAnItemTheUserAlreadyRemoved() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{\"amp.skills.path\": \"/a\"}\n")
        let owned = fixture.entry(collection.id, value: fixture.adapter.pathItem(slug: collection.slug))

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: .global, ledger: [owned])
        let result = try fixture.adapter.execute(change)

        #expect(change.edits.isEmpty)
        #expect(result.deletedEntryIDs == [owned.id])
    }

    @Test
    func reEnableAfterTheItemVanishedReusesTheLedgerRow() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{}\n")
        let owned = fixture.entry(collection.id, value: fixture.adapter.pathItem(slug: collection.slug))

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: .global, ledger: [owned])

        #expect(change.edits.count == 1)
        #expect(change.ledgerInserts.isEmpty)
    }

    @Test
    func observeIgnoresItemsOutsideCollections() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        let item = fixture.adapter.pathItem(slug: collection.slug)
        let collectionRoot = (item as NSString).deletingLastPathComponent
        try fixture.writeGlobal("{\"amp.skills.path\": \"/a::\(collectionRoot):relative/skills:\(item)\"}\n")
        let owned = fixture.entry(collection.id, value: item)

        let observation = fixture.adapter.observe(scope: .global, ledger: [owned])

        #expect(observation.entries == [.init(slug: collection.slug, enabled: true, ledgerEntryID: owned.id)])
    }

    @Test
    func emptyItemsSurviveARoundTrip() {
        #expect(AmpNativeAdapter.items(of: "/a::/b:") == ["/a", "", "/b", ""])
        #expect(AmpNativeAdapter.join(AmpNativeAdapter.items(of: "/a::/b:")) == "/a::/b:")
        #expect(AmpNativeAdapter.items(of: "").isEmpty)
    }

    // MARK: - Project

    @Test
    func projectValueMissingMeansTheUserValueApplies() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        let globalItem = fixture.adapter.pathItem(slug: other.slug)
        try fixture.writeGlobal("{\"amp.skills.path\": \"/mine:\(globalItem)\"}\n")
        let globalRow = fixture.entry(other.id, value: globalItem)

        let change = try fixture.adapter.plan(.enable, collection: collection, scope: fixture.projectScope, ledger: [globalRow])
        let result = try fixture.adapter.execute(change)

        let item = fixture.adapter.pathItem(slug: collection.slug)
        #expect(try ConfigTextEditor.string(at: ["amp.skills.path"], in: fixture.projectText()) == "/mine:\(globalItem):\(item)")
        #expect(change.notes == ["Copied from your Amp settings into \(fixture.projectURL.path): /mine"])
        let rows = result.insertedEntries.map { "\($0.scope) \($0.collectionID == collection.id) \($0.writtenValue)" }
        #expect(rows == ["project true \(item)", "project-mirror false \(globalItem)"])
        #expect(result.insertedEntries.allSatisfy { $0.projectID == fixture.projectID })
    }

    @Test
    func projectDisableRemovesTheKeyWhenOnlyTheUserValueRemains() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        let globalItem = fixture.adapter.pathItem(slug: other.slug)
        try fixture.writeGlobal("{\"amp.skills.path\": \"/mine:\(globalItem)\"}\n")
        let globalRow = fixture.entry(other.id, value: globalItem)
        let original = "{\n  // project\n  \"amp.showCosts\": true\n}\n"
        try fixture.writeProject(original)

        let enable = try fixture.adapter.plan(.enable, collection: collection, scope: fixture.projectScope, ledger: [globalRow])
        #expect(enable.createdKeyFiles == [fixture.projectURL.path])
        let inserted = try fixture.adapter.execute(enable).insertedEntries
        var marked = fixture.adapter
        marked.appCreatedKeyFiles = Set(enable.createdKeyFiles)
        let disable = try marked.plan(.disable, collection: collection, scope: fixture.projectScope, ledger: [globalRow] + inserted)
        #expect(disable.releasedKeyFiles == [fixture.projectURL.path])
        let result = try marked.execute(disable)

        #expect(try fixture.projectText() == original)
        #expect(Set(result.deletedEntryIDs) == Set(inserted.map(\.id)))
    }

    /// The user wrote the project key with the same value as their user key. A disable must not
    /// remove it: no marker says Skills Manager created it.
    @Test
    func projectDisableKeepsAKeyTheUserWroteWithTheUserValue() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{\"amp.skills.path\": \"/mine\"}\n")
        try fixture.writeProject("{\"amp.skills.path\": \"/mine\"}\n")

        let enable = try fixture.adapter.plan(.enable, collection: collection, scope: fixture.projectScope, ledger: [])
        #expect(enable.createdKeyFiles.isEmpty)
        let inserted = try fixture.adapter.execute(enable).insertedEntries
        let disable = try fixture.adapter.plan(.disable, collection: collection, scope: fixture.projectScope, ledger: inserted)
        _ = try fixture.adapter.execute(disable)

        #expect(disable.releasedKeyFiles.isEmpty)
        #expect(try fixture.projectText() == "{\"amp.skills.path\": \"/mine\"}\n")
    }

    @Test
    func projectDisableKeepsAnEmptyProjectValue() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{\"amp.skills.path\": \"/mine\"}\n")
        let item = fixture.adapter.pathItem(slug: collection.slug)
        // The user chose to hide their paths in this project. Removing the key would undo that.
        try fixture.writeProject("{\"amp.skills.path\": \"\(item)\"}\n")
        let owned = fixture.entry(collection.id, value: item, scope: fixture.projectScope, file: fixture.projectURL.path)

        let change = try fixture.adapter.plan(.disable, collection: collection, scope: fixture.projectScope, ledger: [owned])
        _ = try fixture.adapter.execute(change)

        #expect(try fixture.projectText() == "{\"amp.skills.path\": \"\"}\n")
    }

    @Test
    func globalChangeFansOutToProjectsWithTheirOwnValueInOneChange() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{\"amp.skills.path\": \"/mine\"}\n")
        try fixture.writeProject("{\"amp.skills.path\": \"/mine:/proj\"}\n")
        let bare = fixture.home.appendingPathComponent("work/bare")
        try FileManager.default.createDirectory(at: bare.appendingPathComponent(".amp"), withIntermediateDirectories: true)
        try "{}\n".write(to: bare.appendingPathComponent(".amp/settings.json"), atomically: true, encoding: .utf8)
        let bareScope = NativeConfigScope.project(id: UUID(), root: bare)

        let adapter = fixture.adapter(projects: [fixture.projectScope, bareScope])
        let enable = try adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        #expect(enable.edits.map(\.snapshot.url.path) == [fixture.globalURL.path, fixture.projectURL.path])
        let inserted = try adapter.execute(enable).insertedEntries
        let item = adapter.pathItem(slug: collection.slug)
        #expect(try ConfigTextEditor.string(at: ["amp.skills.path"], in: fixture.projectText()) == "/mine:/proj:\(item)")
        #expect(inserted.map(\.scope) == ["global", "project-mirror"])
        #expect(try String(contentsOf: bare.appendingPathComponent(".amp/settings.json"), encoding: .utf8) == "{}\n")

        let disable = try adapter.plan(.disable, collection: collection, scope: .global, ledger: inserted)
        let result = try adapter.execute(disable)
        #expect(try ConfigTextEditor.string(at: ["amp.skills.path"], in: fixture.projectText()) == "/mine:/proj")
        #expect(try ConfigTextEditor.string(at: ["amp.skills.path"], in: fixture.global()) == "/mine")
        #expect(Set(result.deletedEntryIDs) == Set(inserted.map(\.id)))
    }

    @Test
    func aProjectTheFanOutCannotUpdateIsNamedInThePreview() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{}\n")
        let item = fixture.adapter.pathItem(slug: collection.slug)
        try fixture.writeProject("{\"amp.skills.path\": \"\(item)/\"}\n")

        let change = try fixture.adapter(projects: [fixture.projectScope])
            .plan(.enable, collection: collection, scope: .global, ledger: [])

        #expect(change.refusal == nil)
        #expect(change.edits.map(\.snapshot.url.path) == [fixture.globalURL.path])
        #expect(change.notes.count == 1)
        #expect(change.notes.first?.contains(fixture.projectURL.path) == true)
    }

    @Test
    func aFailedSecondFileKeepsTheFirstFilesLedgerRows() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{}\n")
        try fixture.writeProject("{\"amp.skills.path\": \"/proj\"}\n")
        let adapter = fixture.adapter(projects: [fixture.projectScope])
        let change = try adapter.plan(.enable, collection: collection, scope: .global, ledger: [])

        // Someone edits the project file between plan and write.
        try fixture.writeProject("{\"amp.skills.path\": \"/proj:/new\"}\n")
        let result = try adapter.execute(change)

        #expect(result.insertedEntries.map(\.scope) == ["global"])
        #expect(result.warnings.count == 1)
        #expect(try fixture.projectText() == "{\"amp.skills.path\": \"/proj:/new\"}\n")
    }

    @Test
    func projectThenGlobalEnableSharesOneItem() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{\"amp.skills.path\": \"/mine\"}\n")
        let adapter = fixture.adapter(projects: [fixture.projectScope])
        let item = adapter.pathItem(slug: collection.slug)

        var ledger = try adapter.execute(adapter.plan(.enable, collection: collection, scope: fixture.projectScope, ledger: [])).insertedEntries
        let global = try adapter.plan(.enable, collection: collection, scope: .global, ledger: ledger)
        #expect(global.refusal == nil)
        #expect(global.notes.isEmpty)
        #expect(global.edits.map(\.snapshot.url.path) == [fixture.globalURL.path])
        ledger += try adapter.execute(global).insertedEntries
        #expect(try ConfigTextEditor.string(at: ["amp.skills.path"], in: fixture.projectText()) == "/mine:\(item)")

        // The project disable keeps the item: the global enable still needs it there.
        let projectOff = try adapter.plan(.disable, collection: collection, scope: fixture.projectScope, ledger: ledger)
        #expect(projectOff.edits.isEmpty)
        let deleted = Set(try adapter.execute(projectOff).deletedEntryIDs)
        ledger.removeAll { deleted.contains($0.id) }
        #expect(try ConfigTextEditor.string(at: ["amp.skills.path"], in: fixture.projectText()) == "/mine:\(item)")

        let globalOff = try adapter.plan(.disable, collection: collection, scope: .global, ledger: ledger)
        let gone = Set(try adapter.execute(globalOff).deletedEntryIDs)
        #expect(gone == Set(ledger.map(\.id)))
        #expect(try ConfigTextEditor.string(at: ["amp.skills.path"], in: fixture.projectText()) == "/mine")
    }

    @Test
    func globalThenProjectEnableDoesNotDuplicateTheItem() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{\"amp.skills.path\": \"/mine\"}\n")
        let adapter = fixture.adapter(projects: [fixture.projectScope])
        let item = adapter.pathItem(slug: collection.slug)

        var ledger = try adapter.execute(adapter.plan(.enable, collection: collection, scope: .global, ledger: [])).insertedEntries
        let project = try adapter.plan(.enable, collection: collection, scope: fixture.projectScope, ledger: ledger)
        ledger += try adapter.execute(project).insertedEntries

        #expect(try ConfigTextEditor.string(at: ["amp.skills.path"], in: fixture.projectText()) == "/mine:\(item)")
        #expect(ledger.filter { $0.projectID == fixture.projectID }.map(\.scope).sorted() == ["project", "project-mirror"])

        let globalOff = try adapter.plan(.disable, collection: collection, scope: .global, ledger: ledger)
        let deleted = Set(try adapter.execute(globalOff).deletedEntryIDs)
        ledger.removeAll { deleted.contains($0.id) }
        #expect(try ConfigTextEditor.string(at: ["amp.skills.path"], in: fixture.projectText()) == "/mine:\(item)")
        #expect(ledger.map(\.scope) == ["project"])
    }

    /// The Collection is enabled for the user too, so the project disable removes no item. The
    /// project value then equals the user value, and the key Skills Manager created goes, so
    /// later user changes reach the project again.
    @Test
    func projectDisableOfAGloballyEnabledCollectionStillRemovesTheCreatedKey() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{\"amp.skills.path\": \"/mine\"}\n")
        let original = "{\n  \"amp.showCosts\": true\n}\n"
        try fixture.writeProject(original)
        var adapter = fixture.adapter(projects: [fixture.projectScope])

        var ledger = try adapter.execute(adapter.plan(.enable, collection: collection, scope: .global, ledger: [])).insertedEntries
        let enable = try adapter.plan(.enable, collection: collection, scope: fixture.projectScope, ledger: ledger)
        ledger += try adapter.execute(enable).insertedEntries
        adapter.appCreatedKeyFiles = Set(enable.createdKeyFiles)

        let disable = try adapter.plan(.disable, collection: collection, scope: fixture.projectScope, ledger: ledger)
        #expect(disable.releasedKeyFiles == [fixture.projectURL.path])
        let deleted = Set(try adapter.execute(disable).deletedEntryIDs)
        ledger.removeAll { deleted.contains($0.id) }

        #expect(try fixture.projectText() == original)
        #expect(ledger.map(\.scope) == ["global"])
    }

    @Test
    func anUnreadableProjectFileIsNamedInTheFanOut() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{}\n")
        try fixture.writeProject("{\"amp.skills.path\": [\"/a\"]}\n")

        let change = try fixture.adapter(projects: [fixture.projectScope])
            .plan(.enable, collection: collection, scope: .global, ledger: [])

        #expect(change.refusal == nil)
        #expect(change.notes.count == 1)
        #expect(change.notes.first?.hasPrefix("Not updated: \(fixture.projectURL.path)") == true)
    }

    // MARK: - Toggles

    @Test
    func togglesSetAndClearOnlyWhatTheAppSet() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        let original = "{\n  \"amp.showCosts\": true\n}\n"
        try fixture.writeGlobal(original)
        let key = AmpNativeAdapter.disableGlobalAgentsSkillsKey

        guard case let .edit(on) = fixture.adapter.planToggle(key: key, enabled: true, setByApp: false) else {
            Issue.record("expected an edit"); return
        }
        _ = try ConfigFileWriter(backupRoot: fixture.backupRoot).write(on.newText, replacing: on.snapshot)
        #expect(try ConfigTextEditor.bool(at: [key], in: fixture.global()) == true)
        #expect(fixture.adapter.planToggle(key: key, enabled: true, setByApp: true) == .unchanged)

        guard case .refused(.unownedEntry) = fixture.adapter.planToggle(key: key, enabled: false, setByApp: false) else {
            Issue.record("a key the app did not set must not be removed"); return
        }
        guard case let .edit(off) = fixture.adapter.planToggle(key: key, enabled: false, setByApp: true) else {
            Issue.record("expected an edit"); return
        }
        _ = try ConfigFileWriter(backupRoot: fixture.backupRoot).write(off.newText, replacing: off.snapshot)
        #expect(try fixture.global() == original)
    }

    @Test
    func aToggleTheUserSetToFalseIsTheirs() throws {
        let fixture = try AmpFixture()
        defer { fixture.remove() }
        try fixture.writeGlobal("{\"amp.skills.disableClaudeCodeSkills\": false}\n")

        let outcome = fixture.adapter.planToggle(key: AmpNativeAdapter.disableClaudeCodeSkillsKey, enabled: true, setByApp: false)

        guard case .refused(.unownedEntry) = outcome else {
            Issue.record("expected unownedEntry, got \(outcome)"); return
        }
    }
}

struct AmpFixture {
    let home: URL
    let adapter: AmpNativeAdapter
    let projectID = UUID()
    var configDirectory: URL { home.appendingPathComponent(".config/amp") }
    var globalURL: URL { configDirectory.appendingPathComponent("settings.json") }
    var project: URL { home.appendingPathComponent("work/project") }
    var projectURL: URL { project.appendingPathComponent(".amp/settings.json") }
    var projectScope: NativeConfigScope { .project(id: projectID, root: project) }
    var backupRoot: URL { home.appendingPathComponent(".skills-manager/backups") }
    var collections: URL { home.appendingPathComponent(".skills-manager/collections") }

    init(createConfigDirectory: Bool = true) throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("amp-native-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        home = ConfigFileWriter.canonicalURL(base)
        let collections = home.appendingPathComponent(".skills-manager/collections")
        try FileManager.default.createDirectory(at: collections, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("work/project"), withIntermediateDirectories: true)
        if createConfigDirectory {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(".config/amp"), withIntermediateDirectories: true)
        }
        adapter = AmpNativeAdapter(
            home: home,
            collectionsDirectory: collections,
            backupRoot: home.appendingPathComponent(".skills-manager/backups")
        )
    }

    func adapter(projects: [NativeConfigScope]) -> AmpNativeAdapter {
        AmpNativeAdapter(home: home, collectionsDirectory: collections, backupRoot: backupRoot, boundProjects: projects)
    }

    func writeGlobal(_ text: String) throws {
        try text.write(to: globalURL, atomically: true, encoding: .utf8)
    }

    func global() throws -> String {
        try String(contentsOf: globalURL, encoding: .utf8)
    }

    func writeProject(_ text: String) throws {
        try FileManager.default.createDirectory(at: projectURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: projectURL, atomically: true, encoding: .utf8)
    }

    func projectText() throws -> String {
        try String(contentsOf: projectURL, encoding: .utf8)
    }

    func entry(_ collectionID: UUID, value: String, scope: NativeConfigScope = .global, file: String? = nil) -> ManagedConfigEntry {
        ManagedConfigEntry(
            id: UUID(),
            harnessID: "amp",
            scope: scope.storageName,
            projectID: scope.projectID,
            collectionID: collectionID,
            filePath: file ?? globalURL.path,
            entryKind: .pathListItem,
            keyPath: ["amp.skills.path"],
            writtenValue: value,
            createdAt: Date()
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: home)
    }
}
