import Foundation
import SwiftData
import Testing
@testable import SkillsManager

/// Task 9: an agent moves from links to native loading and back, with the links' readers shown
/// before anything is removed.
@MainActor
struct MountToNativeSwitchTests {
    @Test
    func claudeCodeSwitchesLoadsEachSkillOnceAndSwitchesBack() async throws {
        let fixture = try SwitchFixture()
        defer { fixture.remove() }
        let original = "{\n  \"theme\": \"dark\"\n}\n"
        try fixture.native.writeSettings(original)
        let alpha = try fixture.native.librarySkill("alpha")
        let beta = try fixture.native.librarySkill("beta")
        let first = try fixture.mountedCollection("First", [alpha, beta])
        let second = try fixture.mountedCollection("Second", [beta])
        let skills = [alpha, beta]
        #expect(fixture.links() == ["alpha", "beta"])

        let switcher = fixture.switcher()
        let plan = try switcher.plan(.toNative, skills: skills)
        #expect(!plan.isBlocked)
        #expect(plan.changes.map(\.collectionID) == [first.id, second.id])
        #expect(plan.linkRemovals.map(\.linkName).sorted() == ["alpha", "beta"])
        // Every other reader of ~/.claude/skills is named before anything is removed.
        #expect(plan.readers.map(\.agentID).contains("amp"))
        #expect(plan.warnings.contains { $0.hasPrefix("beta is in First, Second") })

        let result = try await switcher.execute(plan, skills: skills)

        #expect(result.failed.isEmpty)
        #expect(result.modeChanged)
        #expect(fixture.links().isEmpty)
        let plugins = try ConfigTextEditor.boolMap(at: ["enabledPlugins"], in: fixture.native.settings()) ?? [:]
        #expect(plugins == ["\(first.slug)@skills-manager": true, "\(second.slug)@skills-manager": true])
        #expect(first.mountedAgentIDs == ["claude-code"])
        #expect(NativeHarnessSettingsRecord.mode(of: "claude-code", in: try fixture.settingsRecords()) == .native)

        let back = try switcher.plan(.toMount, skills: skills)
        #expect(back.batchFollowUps.map(\.arguments) == [["plugin", "marketplace", "remove", "skills-manager"]])
        let restored = try await switcher.execute(back, skills: skills)

        #expect(restored.failed.isEmpty)
        #expect(fixture.links() == ["alpha", "beta"])
        #expect(try fixture.context.fetch(FetchDescriptor<ManagedConfigEntryRecord>()).isEmpty)
        #expect(Set(first.mountedAgentIDs) == ["claude-code"])
        #expect(Set(second.mountedAgentIDs) == ["claude-code"])
        #expect(NativeHarnessSettingsRecord.mode(of: "claude-code", in: try fixture.settingsRecords()) == .mount)
        // Claude Code's CLI rewrites settings.json itself, so compare parsed JSON. Only an empty
        // `enabledPlugins` object stays: Skills Manager removes its own keys, not the container.
        let expected = try fixture.json(original).mutableCopy() as! NSMutableDictionary
        expected["enabledPlugins"] = NSDictionary()
        #expect(try fixture.json(fixture.native.settings()) == expected)
        #expect(fixture.native.runner.calls.map(\.arguments).filter { $0.contains("remove") }
            == [["plugin", "marketplace", "remove", "skills-manager"]])
    }

    @Test
    func aSingleCollectionListsTheMarketplaceRemovalOnce() async throws {
        let fixture = try SwitchFixture()
        defer { fixture.remove() }
        try fixture.native.writeSettings("{}")
        let alpha = try fixture.native.librarySkill("alpha")
        _ = try fixture.mountedCollection("Only", [alpha])
        let switcher = fixture.switcher()
        _ = try await switcher.execute(try switcher.plan(.toNative, skills: [alpha]), skills: [alpha])

        let back = try switcher.plan(.toMount, skills: [alpha])
        let removal = ["plugin", "marketplace", "remove", "skills-manager"]
        let perCollection: [NativeFollowUpCommand] = back.changes.flatMap { $0.change?.followUps ?? [] }
        let all: [[String]] = (perCollection + back.batchFollowUps).map(\.arguments)
        #expect(all.filter { $0 == removal }.count == 1)
        let restored = try await switcher.execute(back, skills: [alpha])
        #expect(restored.failed.isEmpty)
        #expect(fixture.native.runner.calls.map(\.arguments).filter { $0 == removal }.count == 1)
    }

    @Test
    func keptLinksKeepTheBareNames() async throws {
        let fixture = try SwitchFixture()
        defer { fixture.remove() }
        try fixture.native.writeSettings("{}")
        let alpha = try fixture.native.librarySkill("alpha")
        _ = try fixture.mountedCollection("First", [alpha])

        let plan = try fixture.switcher().plan(.toNative, keepLinks: true, skills: [alpha])
        #expect(plan.linkRemovals.isEmpty)
        #expect(plan.readers.isEmpty)
        #expect(plan.warnings.contains { $0.contains("under its bare name") && $0.contains("alpha") })
        _ = try await fixture.switcher().execute(plan, skills: [alpha])
        #expect(fixture.links() == ["alpha"])
    }

    @Test
    func aCollectionOutsideTheLibraryStaysOnMountAndProtectsItsLinks() async throws {
        let fixture = try SwitchFixture()
        defer { fixture.remove() }
        try fixture.native.writeSettings("{}")
        let alpha = try fixture.native.librarySkill("alpha")
        let legacy = try fixture.canonicalSkill("legacy")
        let native = try fixture.mountedCollection("Native", [alpha])
        let mixed = try fixture.mountedCollection("Mixed", [alpha, legacy])

        let plan = try fixture.switcher().plan(.toNative, skills: [alpha, legacy])
        #expect(plan.changes.map(\.collectionID) == [native.id])
        #expect(plan.stayOnMount.map(\.collectionID) == [mixed.id])
        // Mixed still mounts alpha by link, so that link stays.
        #expect(plan.linkRemovals.isEmpty)
        #expect(plan.protectedLinkNames == ["alpha"])

        _ = try await fixture.switcher().execute(plan, skills: [alpha, legacy])
        #expect(fixture.links() == ["alpha", "legacy"])
    }

    @Test
    func aCollectionClaudeCodeDoesNotLoadKeepsItsLinksAndTheModeStays() async throws {
        let fixture = try SwitchFixture(detailsFail: true)
        defer { fixture.remove() }
        try fixture.native.writeSettings("{}")
        let alpha = try fixture.native.librarySkill("alpha")
        _ = try fixture.mountedCollection("First", [alpha])

        let plan = try fixture.switcher().plan(.toNative, skills: [alpha])
        let result = try await fixture.switcher().execute(plan, skills: [alpha])

        #expect(result.failed.count == 1)
        #expect(result.keptLinks == ["alpha"])
        #expect(!result.modeChanged)
        #expect(fixture.links() == ["alpha"])
        #expect(NativeHarnessSettingsRecord.mode(of: "claude-code", in: try fixture.settingsRecords()) == .mount)
    }

    @Test
    func aSharedLinkStaysWhileAnotherCollectionHoldingItStaysOnLinks() async throws {
        let fixture = try SwitchFixture()
        defer { fixture.remove() }
        try fixture.native.writeSettings("{}")
        let alpha = try fixture.native.librarySkill("alpha")
        let beta = try fixture.native.librarySkill("beta")
        let first = try fixture.mountedCollection("First", [alpha])
        let second = try fixture.mountedCollection("Second", [alpha, beta])
        // Claude Code does not load Second, so Second keeps its links.
        let failing = second.slug
        let respond = try #require(fixture.native.runner.respond)
        fixture.native.runner.respond = { arguments in
            if Array(arguments.prefix(2)) == ["plugin", "details"], arguments[2].hasPrefix(failing) {
                return (1, "Plugin \"\(arguments[2])\" not found.")
            }
            return respond(arguments)
        }

        let plan = try fixture.switcher().plan(.toNative, skills: [alpha, beta])
        let result = try await fixture.switcher().execute(plan, skills: [alpha, beta])

        #expect(result.switched == [first.id])
        #expect(result.failed.map(\.0) == [second.id])
        #expect(fixture.links() == ["alpha", "beta"])
        #expect(!result.modeChanged)
    }

    @Test
    func aCheckThatCannotDecideAlsoKeepsTheLinks() async throws {
        let fixture = try SwitchFixture(detailsGarbled: true)
        defer { fixture.remove() }
        try fixture.native.writeSettings("{}")
        let alpha = try fixture.native.librarySkill("alpha")
        _ = try fixture.mountedCollection("First", [alpha])

        let result = try await fixture.switcher().execute(try fixture.switcher().plan(.toNative, skills: [alpha]), skills: [alpha])

        #expect(result.keptLinks == ["alpha"])
        #expect(fixture.links() == ["alpha"])
        #expect(!result.modeChanged)
    }

    @Test
    func ampSwitchesTwoCollectionsInOneFileAndBack() async throws {
        let fixture = try SwitchFixture(harness: "amp")
        defer { fixture.remove() }
        let alpha = try fixture.native.librarySkill("alpha")
        let beta = try fixture.native.librarySkill("beta")
        _ = try fixture.mountedCollection("First", [alpha])
        _ = try fixture.mountedCollection("Second", [beta])
        let original = "{\n  // mine\n  \"amp.showCosts\": true\n}\n"
        try original.write(to: fixture.ampSettings, atomically: true, encoding: .utf8)

        let switcher = fixture.switcher()
        let result = try await switcher.execute(try switcher.plan(.toNative, skills: [alpha, beta]), skills: [alpha, beta])
        #expect(result.failed.isEmpty)
        #expect(fixture.links().isEmpty)
        let value = try ConfigTextEditor.string(at: ["amp.skills.path"], in: String(contentsOf: fixture.ampSettings, encoding: .utf8))
        #expect(value?.split(separator: ":").count == 2)

        let restored = try await switcher.execute(try switcher.plan(.toMount, skills: [alpha, beta]), skills: [alpha, beta])
        #expect(restored.failed.isEmpty)
        #expect(fixture.links() == ["alpha", "beta"])
        #expect(try String(contentsOf: fixture.ampSettings, encoding: .utf8) == original)
    }

    @Test(arguments: ["pi", "opencode"])
    func piAndOpenCodeSwitchTwoCollectionsAndBack(harness: String) async throws {
        let fixture = try SwitchFixture(harness: harness)
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.native.root.appendingPathComponent(".pi/agent"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fixture.native.root.appendingPathComponent(".config/opencode"), withIntermediateDirectories: true)
        let alpha = try fixture.native.librarySkill("alpha")
        let beta = try fixture.native.librarySkill("beta")
        let first = try fixture.mountedCollection("First", [alpha])
        let second = try fixture.mountedCollection("Second", [beta])
        let switcher = fixture.switcher()

        let result = try await switcher.execute(try switcher.plan(.toNative, skills: [alpha, beta]), skills: [alpha, beta])
        #expect(result.failed.isEmpty)
        #expect(result.modeChanged)
        #expect(fixture.links().isEmpty)
        let observation = fixture.service().adapter.observe(scope: .global, ledger: try fixture.service().ledger())
        #expect(observation.isEnabled(slug: first.slug) && observation.isEnabled(slug: second.slug))

        let back = try await switcher.execute(try switcher.plan(.toMount, skills: [alpha, beta]), skills: [alpha, beta])
        #expect(back.failed.isEmpty)
        #expect(fixture.links() == ["alpha", "beta"])
        #expect(fixture.service().adapter.observe(scope: .global, ledger: []).entries.isEmpty)
        #expect(Set(first.mountedAgentIDs) == [harness])
    }

    @Test
    func aChangeAfterThePreviewStopsTheSwitch() async throws {
        let fixture = try SwitchFixture()
        defer { fixture.remove() }
        try fixture.native.writeSettings("{}")
        let alpha = try fixture.native.librarySkill("alpha")
        let beta = try fixture.native.librarySkill("beta")
        _ = try fixture.mountedCollection("First", [alpha])
        let plan = try fixture.switcher().plan(.toNative, skills: [alpha, beta])
        _ = try fixture.mountedCollection("Late", [beta])

        await #expect(throws: MountToNativeSwitch.SwitchError.previewStale) {
            try await fixture.switcher().execute(plan, skills: [alpha, beta])
        }
        #expect(fixture.links() == ["alpha", "beta"])
    }

    @Test
    func switchingBackIsBlockedWhileProjectsLoadThroughProjectConfig() throws {
        let fixture = try SwitchFixture()
        defer { fixture.remove() }
        try fixture.native.writeSettings("{}")
        let alpha = try fixture.native.librarySkill("alpha")
        let collection = try fixture.mountedCollection("First", [alpha])
        let project = BoundProjectRecord(path: fixture.native.root.appendingPathComponent("repo").path)
        fixture.context.insert(project)
        fixture.context.insert(ProjectCollectionBindingRecord(
            projectID: project.id, collectionID: collection.id, destinationIDs: ["native:claude-code"]))
        try fixture.context.save()

        let plan = try fixture.switcher().plan(.toMount, skills: [alpha])
        #expect(plan.isBlocked)
        #expect(plan.blockers.first?.contains("project") == true)
    }
}

// MARK: - Fixture

@MainActor
private final class SwitchFixture {
    let native: NativeFixture
    let harness: String
    let context: ModelContext
    var agentDirectory: URL { native.root.appendingPathComponent(harness == "amp" ? "agents-folder" : ".claude/skills") }
    var canonical: URL { native.root.appendingPathComponent(".agents/skills") }
    var ampSettings: URL { native.root.appendingPathComponent(".config/amp/settings.json") }

    init(harness: String = "claude-code", detailsFail: Bool = false, detailsGarbled: Bool = false) throws {
        native = try NativeFixture()
        self.harness = harness
        let schema = SkillsManagerSchema.current
        context = ModelContext(try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
        try FileManager.default.createDirectory(at: agentDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ampSettings.deletingLastPathComponent(), withIntermediateDirectories: true)
        let marketplace = native.marketplaceRoot.path
        let collections = native.materializer.collectionsDirectory
        native.runner.respond = { arguments in
            switch Array(arguments.prefix(2)) {
            case ["plugin", "marketplace"] where arguments.contains("list"):
                return (0, "[{\"name\":\"skills-manager\",\"path\":\"\(marketplace)\"}]")
            case ["plugin", "details"]:
                if detailsFail { return (1, "Plugin \"\(arguments[2])\" not found.") }
                if detailsGarbled { return (0, "a format nobody parses") }
                let slug = String(arguments[2].split(separator: "@")[0])
                let names = ((try? FileManager.default.contentsOfDirectory(atPath: collections.appendingPathComponent("\(slug)/skills").path)) ?? []).sorted()
                return (0, "  Skills (\(names.count))  \(names.joined(separator: ", "))")
            default:
                return (0, "")
            }
        }
    }

    func remove() { native.remove() }

    func service() -> NativeCollectionService {
        let collections = native.materializer.collectionsDirectory
        let backups = native.root.appendingPathComponent(".skills-manager/backups")
        let adapter: any NativeHarnessAdapter
        switch harness {
        case "amp": adapter = AmpNativeAdapter(home: native.root, collectionsDirectory: collections, backupRoot: backups)
        case "pi": adapter = PiNativeAdapter(home: native.root, collectionsDirectory: collections, backupRoot: backups)
        case "opencode":
            adapter = OpenCodeNativeAdapter(home: native.root, configDirectory: native.root.appendingPathComponent(".config/opencode"),
                                            collectionsDirectory: collections, backupRoot: backups)
        default: adapter = native.adapter
        }
        return NativeCollectionService(materializer: native.materializer, adapter: adapter, modelContext: context)
    }

    func switcher() -> MountToNativeSwitch {
        MountToNativeSwitch(
            service: service(),
            modelContext: context,
            agentSkillsDirectory: agentDirectory,
            canonicalDirectory: canonical,
            projectProtectedSkillIDs: { _ in [] },
            readerOutcomeChanges: { _ in [] }
        )
    }

    func canonicalSkill(_ name: String) throws -> Skill {
        let directory = canonical.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "---\nname: \(name)\n---\n".write(to: directory.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        var skill = Skill(
            id: "universal:\(directory.path)", name: name, displayName: name, baseDescription: "",
            baseDescriptionLocale: "en", localizedDescription: nil, source: .local, version: nil,
            filePath: directory.appendingPathComponent("SKILL.md"), directoryPath: directory,
            compatibleAgents: [], tags: [], markdownContent: "", frontmatter: [:])
        skill.canonicalPath = directory
        skill.storeRoot = .canonical
        return skill
    }

    /// A Collection mounted the 2.1 way: intent plus links.
    func mountedCollection(_ name: String, _ members: [Skill]) throws -> CollectionRecord {
        let collection = CollectionRecord(name: name, memberSkillIDs: members.map(\.persistenceID), mountedAgentIDs: [harness])
        collection.sortOrder = (try context.fetch(FetchDescriptor<CollectionRecord>())).count
        CollectionSlug.assignMissing([collection])
        context.insert(collection)
        try context.save()
        _ = try ActivationService.mount(skills: members, agentSkillsDir: agentDirectory, canonicalDir: canonical)
        return collection
    }

    func links() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: agentDirectory.path)) ?? []).sorted()
    }

    func settingsRecords() throws -> [NativeHarnessSettingsRecord] {
        try context.fetch(FetchDescriptor<NativeHarnessSettingsRecord>())
    }

    func json(_ text: String) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
    }
}
