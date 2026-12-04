import Foundation
import SwiftData
import Testing
@testable import SkillsManager

/// Task 10: the user picks Skills; each real directory moves into the library, a back-link stays
/// at the old path, and every persisted reference follows. Scans use the real adapters.
@MainActor
struct LibraryImportTests {
    @Test
    func aDirectoryInClaudeSkillsMovesAndKeepsItsReferences() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        let real = fixture.claudeSkills.appendingPathComponent("hyper")
        try fixture.makeSkill(at: real)
        let before = try #require(await fixture.scan().first { $0.name == "hyper" })
        let collection = CollectionRecord(name: "C", memberSkillIDs: [before.persistenceID])
        fixture.context.insert(collection)
        let record = SkillRecord(skillID: before.persistenceID, isStarred: true, installState: "installed")
        fixture.context.insert(record)
        let projectID = UUID()
        fixture.context.insert(ManagedProjectLinkRecord(
            projectID: projectID, destinationID: "agents-project-skills", skillID: before.persistenceID,
            linkPath: "/p/.agents/skills/hyper", lastWrittenTargetPath: real.path))
        try fixture.context.save()

        let service = fixture.service()
        let candidate = try #require(service.candidates(skills: [before]).first)
        guard case .warning = candidate.state else { Issue.record("an unmarked directory warns"); return }
        let preview = try service.preview(selected: [candidate.id], candidates: [candidate], skills: [before])
        #expect(preview.rows.first?.collectionNames == ["C"])
        #expect(preview.rows.first?.rewritesSkillRecord == true)
        #expect(preview.rows.first?.projectLinkCount == 1)

        let result = service.execute(preview, skills: try await fixture.scan())

        #expect(result.imported == ["hyper"])
        let entry = fixture.library.appendingPathComponent("hyper")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: real.path) == entry.path)
        #expect(LibraryBackLinks.isBackLink(real))
        // The rescan, through both adapters, shows one Skill from the library with the new ID.
        let after = try await fixture.scan().filter { $0.name == "hyper" }
        #expect(after.count == 1)
        #expect(after.first?.storeRoot == .library)
        #expect(after.first?.persistenceID == candidate.newID)
        #expect(collection.memberSkillIDs == [candidate.newID])
        #expect(record.skillID == candidate.newID && record.isStarred)
        #expect(try fixture.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).first?.skillID == candidate.newID)
        // Now it can load natively.
        #expect(CollectionMaterializer(root: fixture.skillsManager).refusals(for: after).isEmpty)
    }

    @Test
    func twoRecordsForOneSkillMergeIntoOne() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        try fixture.makeSkill(at: fixture.claudeSkills.appendingPathComponent("twin"))
        let before = try #require(await fixture.scan().first { $0.name == "twin" })
        #expect(before.id != before.persistenceID)
        fixture.context.insert(SkillRecord(skillID: before.id, isStarred: true, installState: "installed"))
        let notes = SkillRecord(skillID: before.persistenceID, isStarred: false, installState: "installed")
        notes.notes = "keep"
        fixture.context.insert(notes)
        try fixture.context.save()

        let service = fixture.service()
        let candidate = try #require(service.candidates(skills: [before]).first)
        let preview = try service.preview(selected: [candidate.id], candidates: [candidate], skills: [before])
        let result = service.execute(preview, skills: try await fixture.scan())

        #expect(result.imported == ["twin"])
        let records = try fixture.context.fetch(FetchDescriptor<SkillRecord>())
        #expect(records.count == 1)
        #expect(records.first?.skillID == candidate.newID)
        #expect(records.first?.isStarred == true)
        #expect(records.first?.notes == "keep")
    }

    @Test
    func aLinkChainMovesTheRealDirectoryAndKeepsResolving() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        let real = fixture.canonical.appendingPathComponent("chain")
        try fixture.makeSkill(at: real, managed: true)
        try FileManager.default.createDirectory(at: fixture.claudeSkills, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fixture.claudeSkills.appendingPathComponent("chain"), withDestinationURL: real)
        let skills = try await fixture.scan()
        let service = fixture.service()
        let candidate = try #require(service.candidates(skills: skills).first { $0.skill.name == "chain" })
        #expect(candidate.realDirectory.path == real.path)
        #expect(candidate.state == .ready)

        _ = service.execute(try service.preview(selected: [candidate.id], candidates: [candidate], skills: skills), skills: skills)

        let entry = fixture.library.appendingPathComponent("chain")
        #expect(fixture.claudeSkills.appendingPathComponent("chain").resolvingSymlinksInPath() == entry.resolvingSymlinksInPath())
        #expect(LibraryBackLinks.isBackLink(real))
        #expect(try await fixture.scan().filter { $0.name == "chain" }.count == 1)
    }

    @Test
    func everyBlockedReason() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        let project = fixture.root.appendingPathComponent("repo")
        try fixture.makeSkill(at: project.appendingPathComponent(".agents/skills/inproject"))
        try fixture.makeSkill(at: fixture.claudeSkills.appendingPathComponent("taken"))
        try fixture.makeSkill(at: fixture.library.appendingPathComponent("taken"))
        try fixture.makeSkill(at: fixture.skillsManager.appendingPathComponent("collections/sm-x/inside"))
        var plugin = fixture.skill("plug", at: fixture.claudeSkills.appendingPathComponent("plug"))
        plugin.provenance = SkillProvenance(provider: .plugin, sourceURL: nil, skillID: nil)
        var loose = fixture.skill("loose", at: fixture.claudeSkills)
        loose.filePath = fixture.claudeSkills.appendingPathComponent("loose.md")
        let skills = [
            plugin, loose,
            fixture.skill("inproject", at: project.appendingPathComponent(".agents/skills/inproject")),
            fixture.skill("taken", at: fixture.claudeSkills.appendingPathComponent("taken")),
            fixture.skill("inside", at: fixture.skillsManager.appendingPathComponent("collections/sm-x/inside")),
        ]
        var service = fixture.service()
        service.projectRoots = [project]

        let states = Dictionary(uniqueKeysWithValues: service.candidates(skills: skills).map { ($0.skill.name, $0.state) })
        for name in ["plug", "loose", "inproject", "taken", "inside"] {
            guard case .blocked = states[name] else { Issue.record("\(name) should be blocked: \(String(describing: states[name]))"); continue }
        }
        let preview = try service.preview(selected: Set(skills.map(\.persistenceID)), candidates: service.candidates(skills: skills), skills: skills)
        #expect(preview.rows.isEmpty)
    }

    @Test
    func aWarningRowImportsOnlyWhenSelected() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        try fixture.makeSkill(at: fixture.claudeSkills.appendingPathComponent("one"))
        try fixture.makeSkill(at: fixture.claudeSkills.appendingPathComponent("two"))
        let skills = try await fixture.scan()
        let service = fixture.service()
        let candidates = service.candidates(skills: skills)
        let one = try #require(candidates.first { $0.skill.name == "one" })

        let result = service.execute(try service.preview(selected: [one.id], candidates: candidates, skills: skills), skills: skills)

        #expect(result.imported == ["one"])
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: fixture.claudeSkills.appendingPathComponent("two").path)) == nil)
    }

    @Test
    func aFailedSaveMovesTheDirectoryBack() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        let real = fixture.claudeSkills.appendingPathComponent("hyper")
        try fixture.makeSkill(at: real)
        let skills = try await fixture.scan()
        let collection = CollectionRecord(name: "C", memberSkillIDs: skills.map(\.persistenceID))
        fixture.context.insert(collection)
        try fixture.context.save()
        var service = fixture.service()
        struct SaveFailed: Error {}
        service.save = { _ in throw SaveFailed() }
        let candidates = service.candidates(skills: skills)

        let result = service.execute(try service.preview(selected: Set(candidates.map(\.id)), candidates: candidates, skills: skills), skills: skills)

        #expect(result.failed.map(\.0) == ["hyper"])
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: real.path)) == nil)
        #expect(FileManager.default.fileExists(atPath: real.appendingPathComponent("SKILL.md").path))
        #expect(!FileManager.default.fileExists(atPath: real.appendingPathComponent(SymlinkInstaller.managedMarkerName).path))
        #expect(!FileManager.default.fileExists(atPath: fixture.library.appendingPathComponent("hyper").path))
        #expect(collection.memberSkillIDs == skills.map(\.persistenceID))
    }

    @Test
    func aRowThatChangedAfterThePreviewIsSkipped() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        try fixture.makeSkill(at: fixture.claudeSkills.appendingPathComponent("hyper"))
        let skills = try await fixture.scan()
        let service = fixture.service()
        let candidates = service.candidates(skills: skills)
        let preview = try service.preview(selected: Set(candidates.map(\.id)), candidates: candidates, skills: skills)
        try fixture.makeSkill(at: fixture.library.appendingPathComponent("hyper"))

        let result = service.execute(preview, skills: try await fixture.scan())

        #expect(result.skipped.map(\.0) == ["hyper"])
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: fixture.claudeSkills.appendingPathComponent("hyper").path)) == nil)
    }

    @Test
    func unmountAndAnUpdateLeaveTheBackLinkInPlace() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        let real = fixture.canonical.appendingPathComponent("kept")
        try fixture.makeSkill(at: real, managed: true)
        let skills = try await fixture.scan()
        let service = fixture.service()
        let candidates = service.candidates(skills: skills)
        _ = service.execute(try service.preview(selected: Set(candidates.map(\.id)), candidates: candidates, skills: skills), skills: skills)
        let imported = try #require(await fixture.scan().first { $0.name == "kept" })

        // Amp mounts into canonical: turning a Collection off must not remove the back-link.
        let report = ActivationService.unmount(skills: [imported], agentSkillsDir: fixture.canonical, canonicalDir: fixture.canonical)
        #expect(report.changed.isEmpty && report.skipped.isEmpty)
        #expect(LibraryBackLinks.isBackLink(real))

        // An update replaces the library directory and keeps the record.
        let source = fixture.root.appendingPathComponent("download/kept")
        try fixture.makeSkill(at: source)
        try SymlinkInstaller.install(sourceDirectory: source, skillName: "kept", agentIDs: [], canonicalSkillsDirectory: fixture.library)
        #expect(LibraryBackLinks.isBackLink(real))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: real.path)) != nil)
    }

    /// Two Skills that want one library name: the preview keeps one, and a stale preview that
    /// lists both never touches the first one's entry, on either move path.
    @Test(arguments: [true, false])
    func twoSkillsWithOneNameNeverHarmEachOther(sameVolume: Bool) async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        try fixture.makeSkill(at: fixture.claudeSkills.appendingPathComponent("twin"))
        try fixture.makeSkill(at: fixture.canonical.appendingPathComponent("twin"), managed: true)
        let skills = try await fixture.scan()
        var service = fixture.service()
        service.sameVolume = { _, _ in sameVolume }
        let candidates = service.candidates(skills: skills).filter { $0.skill.name == "twin" }
        #expect(candidates.count == 2)
        let preview = try service.preview(selected: Set(candidates.map(\.id)), candidates: candidates, skills: skills)
        #expect(preview.rows.count == 1)

        let stale = LibraryImportPreview(rows: candidates.map {
            .init(candidate: $0, collectionNames: [], rewritesSkillRecord: false, projectLinkCount: 0)
        })
        let result = service.execute(stale, skills: skills)

        #expect(result.imported.count == 1)
        #expect(result.skipped.count + result.failed.count == 1)
        let entry = fixture.library.appendingPathComponent("twin")
        #expect(FileManager.default.fileExists(atPath: entry.appendingPathComponent("SKILL.md").path))
        #expect(LibraryBackLinks.record(in: entry) != nil)
        // The second Skill is still where it was, as a real directory.
        let second = candidates[1].realDirectory
        #expect(FileManager.default.fileExists(atPath: second.appendingPathComponent("SKILL.md").path))
    }

    @Test
    func theCopyPathRollsBackToTheOriginal() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        let real = fixture.claudeSkills.appendingPathComponent("far")
        try fixture.makeSkill(at: real)
        let skills = try await fixture.scan()
        var service = fixture.service()
        service.sameVolume = { _, _ in false }
        struct SaveFailed: Error {}
        service.save = { _ in throw SaveFailed() }
        let candidates = service.candidates(skills: skills)

        let failed = service.execute(try service.preview(selected: Set(candidates.map(\.id)), candidates: candidates, skills: skills), skills: skills)
        #expect(failed.failed.count == 1)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: real.path)) == nil)
        #expect(FileManager.default.fileExists(atPath: real.appendingPathComponent("SKILL.md").path))
        #expect(!FileManager.default.fileExists(atPath: fixture.library.appendingPathComponent("far").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.claudeSkills.path) == ["far"])

        service.save = { try $0.save() }
        let ok = service.execute(try service.preview(selected: Set(candidates.map(\.id)), candidates: candidates, skills: skills), skills: skills)
        #expect(ok.imported == ["far"])
        #expect(LibraryBackLinks.isBackLink(real))
        // The parked original is gone once the save succeeded.
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.claudeSkills.path) == ["far"])
    }

    @Test
    func aChosenFolderImports() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        let folder = fixture.root.appendingPathComponent("Downloads/pack")
        try fixture.makeSkill(at: folder.appendingPathComponent("picked"))
        let service = fixture.service()
        let candidates = service.candidates(inFolder: folder)
        #expect(candidates.map(\.skill.name) == ["picked"])

        let result = service.execute(try service.preview(selected: Set(candidates.map(\.id)), candidates: candidates, skills: []), skills: [])

        #expect(result.imported == ["picked"])
        #expect(LibraryBackLinks.isBackLink(folder.appendingPathComponent("picked")))
    }

    @Test
    func aGitHubIdentitySurvivesTheMove() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        try fixture.makeSkill(at: fixture.claudeSkills.appendingPathComponent("remote"))
        var skill = try #require(await fixture.scan().first { $0.name == "remote" })
        // As the Skills CLI lock file would describe it.
        skill.provenance = SkillProvenance(provider: .skillsCLI, sourceURL: URL(string: "https://github.com/owner/repo")!, skillID: "remote")
        let oldID = skill.persistenceID
        #expect(oldID.hasPrefix("github:"))
        let service = fixture.service()
        let candidate = try #require(service.candidates(skills: [skill]).first)
        #expect(candidate.newID == oldID)

        _ = service.execute(try service.preview(selected: [candidate.id], candidates: [candidate], skills: [skill]), skills: [skill])

        let after = try #require(await fixture.scan().first { $0.name == "remote" })
        #expect(after.persistenceID == oldID)
    }

    /// A Skills CLI Skill whose star sits on the pre-2.2 shared ID keeps it after import: the
    /// manifest written at import carries the old ID.
    @Test
    func thePre22SharedIDSurvivesImport() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        try fixture.makeSkill(at: fixture.claudeSkills.appendingPathComponent("remote"))
        var skill = try #require(await fixture.scan().first { $0.name == "remote" })
        skill.provenance = SkillProvenance(
            provider: .skillsCLI, sourceURL: URL(string: "https://github.com/owner/repo")!,
            skillID: "remote", legacySkillID: "SKILL.md")
        let shared = "github:owner/repo:SKILL.md"
        #expect(skill.legacyPersistenceID == shared)
        fixture.context.insert(SkillRecord(skillID: shared, isStarred: true, installState: "installed"))
        try fixture.context.save()

        let service = fixture.service()
        let candidate = try #require(service.candidates(skills: [skill]).first)
        let result = service.execute(try service.preview(selected: [candidate.id], candidates: [candidate], skills: [skill]), skills: [skill])
        #expect(result.imported == ["remote"])

        let after = try #require(await fixture.scan().first { $0.name == "remote" })
        #expect(after.storeRoot == .library)
        #expect(after.legacyPersistenceID == shared)
        // The shared record is untouched, so the star still reads through the alias.
        let records = try fixture.context.fetch(FetchDescriptor<SkillRecord>())
        #expect(records.map(\.skillID) == [shared])
        #expect(SkillRecord.recordForStarWrite(for: after, in: fixture.context).isStarred)
    }

    @Test
    func aBackLinkAndItsLibraryEntryAreNotAConflict() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        try fixture.makeSkill(at: fixture.claudeSkills.appendingPathComponent("hyper"))
        let skills = try await fixture.scan()
        let service = fixture.service()
        let candidates = service.candidates(skills: skills)
        _ = service.execute(try service.preview(selected: Set(candidates.map(\.id)), candidates: candidates, skills: skills), skills: skills)

        let claude = try await ClaudeCodeAdapter(home: fixture.root).scanSkills()
        let universal = try await UniversalAdapter(
            canonicalSkillsDirectory: fixture.canonical, librarySkillsDirectory: fixture.library,
            sharedSkillsDirectories: [fixture.canonical], installedAgents: [], importedPaths: [:]).scanSkills()
        #expect(SkillConflictDetection.detect(in: claude + universal).isEmpty)
    }

    @Test
    func aMountLinkToTheOldPathStaysHealthy() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        try fixture.makeSkill(at: fixture.canonical.appendingPathComponent("mounted"), managed: true)
        let agentFolder = fixture.root.appendingPathComponent(".cursor/skills")
        let skills = try await fixture.scan()
        _ = try ActivationService.mount(skills: skills, agentSkillsDir: agentFolder, canonicalDir: fixture.canonical)
        #expect(ActivationService.probeMount(memberSkills: skills, missingMemberIDs: [], agentSkillsDir: agentFolder, canonicalDir: fixture.canonical).report.skipped.isEmpty)

        let service = fixture.service()
        let candidates = service.candidates(skills: skills)
        _ = service.execute(try service.preview(selected: Set(candidates.map(\.id)), candidates: candidates, skills: skills), skills: skills)
        let after = try await fixture.scan()

        // The link still names canonical/mounted, now a back-link: same directory, so healthy.
        let probe = ActivationService.probeMount(memberSkills: after, missingMemberIDs: [], agentSkillsDir: agentFolder, canonicalDir: fixture.canonical)
        #expect(probe.report.skipped.isEmpty)
        #expect(probe.linkedCount == 1)
    }

    @Test
    func projectLinksToTheOldPathStayHealthy() async throws {
        let fixture = try ImportFixture()
        defer { fixture.remove() }
        let projectRoot = fixture.root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        let snapshot = try BoundProjectSupport.inspectNewRoot(at: projectRoot).get()
        let project = snapshot.makeRecord(manageGitExclude: false)
        fixture.context.insert(project)
        try fixture.makeSkill(at: fixture.canonical.appendingPathComponent("bound"), managed: true)
        let skills = try await fixture.scan()
        let collection = CollectionRecord(name: "C", memberSkillIDs: skills.map(\.persistenceID))
        fixture.context.insert(collection)
        try fixture.context.save()
        let compatibility = try ProjectBindingCompatibility.loadBundled()
        let intent = ProjectBindingIntentSnapshot(id: UUID(), projectID: project.id, collectionID: collection.id, destinationIDs: ["agents-project-skills"])
        let bind = try ProjectBindingService.bindingConfirmationPreview(
            intent: intent, modelContext: fixture.context, skills: skills, compatibility: compatibility,
            canonicalLibraryURL: fixture.canonical, homeURL: fixture.root)
        let report = try ProjectBindingService.confirmBindingAndExecute(
            bind, modelContext: fixture.context, skills: { skills }, compatibility: compatibility,
            canonicalLibraryURL: fixture.canonical, homeURL: fixture.root)
        #expect(report.failed.isEmpty)

        let service = fixture.service()
        let candidates = service.candidates(skills: skills)
        _ = service.execute(try service.preview(selected: Set(candidates.map(\.id)), candidates: candidates, skills: skills), skills: skills)
        let after = try await fixture.scan()

        let changeSet = try ProjectBindingService.currentBindingChangeSet(
            modelContext: fixture.context, skills: after, compatibility: compatibility,
            canonicalLibraryURL: fixture.canonical, homeURL: fixture.root)
        #expect(changeSet.linksToRetarget.isEmpty)
        #expect(changeSet.linksToCreate.isEmpty)
        #expect(changeSet.linksToRemove.isEmpty)
        #expect(changeSet.conflicts.isEmpty)
    }
}

// MARK: - Fixture

@MainActor
private final class ImportFixture {
    let root: URL
    let context: ModelContext
    var skillsManager: URL { root.appendingPathComponent(".skills-manager") }
    var library: URL { AgentRegistry.librarySkillsDir(home: root) }
    var canonical: URL { root.appendingPathComponent(".config/agents/skills") }
    var claudeSkills: URL { root.appendingPathComponent(".claude/skills") }

    init() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = base.resolvingSymlinksInPath()
        let schema = SkillsManagerSchema.current
        context = ModelContext(try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]))
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func service() -> LibraryImportService {
        LibraryImportService(skillsManagerHome: skillsManager, modelContext: context)
    }

    func scan() async throws -> [Skill] {
        let claude = try await ClaudeCodeAdapter(home: root).scanSkills()
        let universal = try await UniversalAdapter(
            canonicalSkillsDirectory: canonical, librarySkillsDirectory: library,
            sharedSkillsDirectories: [canonical], installedAgents: [], importedPaths: [:]
        ).scanSkills()
        let lifecycle = SkillLifecycleService(home: root, canonicalSkillsDirectory: canonical, librarySkillsDirectory: library)
        return lifecycle.annotate(SkillStore.mergeScannedSkills(claude + universal))
    }

    func makeSkill(at directory: URL, managed: Bool = false) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "---\nname: \(directory.lastPathComponent)\ndescription: d\n---\nBody\n".write(
            to: directory.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        if managed {
            try "1\n".write(to: directory.appendingPathComponent(SymlinkInstaller.managedMarkerName), atomically: true, encoding: .utf8)
        }
    }

    func skill(_ name: String, at directory: URL) -> Skill {
        Skill(
            id: "universal:\(directory.path)", name: name, displayName: name, baseDescription: "",
            baseDescriptionLocale: "en", localizedDescription: nil, source: .local, version: nil,
            filePath: directory.appendingPathComponent("SKILL.md"), directoryPath: directory,
            compatibleAgents: [], tags: [], markdownContent: "", frontmatter: [:])
    }
}
