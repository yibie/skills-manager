import Foundation
import SwiftData
import Testing
@testable import SkillsManager

private struct InjectedProjectBindingFailure: Error, LocalizedError {
    let label: String

    var errorDescription: String? { "Injected failure: \(label)" }
}

@MainActor
private final class ProjectBindingExecutionFixture {
    struct Preview {
        let graph: ExpectedProjectGraph
        let disk: ProjectBindingDiskSnapshot
        let changeSet: ProjectBindingChangeSet
    }

    let root: URL
    let projectRoot: URL
    let libraryRoot: URL
    let context: ModelContext
    let projectRecord: BoundProjectRecord
    let compatibility: ProjectBindingCompatibility
    let destinationID = "agents-project-skills"

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("project-binding-execution-\(UUID().uuidString)")
        projectRoot = root.appendingPathComponent("project")
        libraryRoot = root.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)

        let schema = SkillsManagerSchema.current
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)]
        )
        context = ModelContext(container)
        let snapshot = try BoundProjectSupport.inspectNewRoot(at: projectRoot).get()
        projectRecord = snapshot.makeRecord(manageGitExclude: false)
        context.insert(projectRecord)
        try context.save()
        compatibility = try ProjectBindingCompatibility.loadBundled()
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    func makeSkill(name: String, leaf: String? = nil) throws -> Skill {
        let safeLeaf = leaf ?? SymlinkInstaller.sanitize(name)
        let canonical = libraryRoot.appendingPathComponent(safeLeaf)
        try FileManager.default.createDirectory(at: canonical, withIntermediateDirectories: true)
        try "# \(name)".write(
            to: canonical.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        let origin = root.appendingPathComponent("origins/\(safeLeaf)")
        return Skill(
            id: "local:\(safeLeaf)",
            name: name,
            displayName: name,
            baseDescription: "",
            baseDescriptionLocale: "en",
            localizedDescription: nil,
            source: .local,
            version: nil,
            filePath: origin.appendingPathComponent("SKILL.md"),
            directoryPath: origin,
            canonicalPath: canonical,
            compatibleAgents: [],
            tags: [],
            markdownContent: "",
            frontmatter: [:]
        )
    }

    func moved(_ skill: Skill, to leaf: String) throws -> Skill {
        let canonical = libraryRoot.appendingPathComponent(leaf)
        try FileManager.default.createDirectory(at: canonical, withIntermediateDirectories: true)
        try "# \(skill.name) moved".write(
            to: canonical.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        var result = skill
        result.canonicalPath = canonical
        return result
    }

    func makeCollection(skills: [Skill], name: String = "Project tools") throws -> CollectionRecord {
        let collection = CollectionRecord(
            name: name,
            memberSkillIDs: skills.map(\.persistenceID)
        )
        context.insert(collection)
        try context.save()
        return collection
    }

    func makeBinding(collection: CollectionRecord) -> ProjectCollectionBindingRecord {
        ProjectCollectionBindingRecord(
            projectID: projectRecord.id,
            collectionID: collection.id,
            destinationIDs: [destinationID]
        )
    }

    func enableGitExclude() throws -> BoundProjectSnapshot {
        try runGit(["init", projectRoot.path])
        projectRecord.manageGitExclude = true
        try context.save()
        return try BoundProjectSupport.validate(projectRecord).get()
    }

    func runGit(_ arguments: [String]) throws {
        let result = try BoundedProcessRunner(timeout: 5).run(
            executableURL: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: arguments
        )
        guard result.terminationStatus == 0 else {
            throw InjectedProjectBindingFailure(label: "git \(arguments.joined(separator: " "))")
        }
    }

    func gitExcludeURL() throws -> URL {
        let snapshot = try BoundProjectSupport.validate(projectRecord).get()
        let topology = try #require(snapshot.gitTopology)
        return URL(fileURLWithPath: topology.commonDirectoryPath)
            .appendingPathComponent("info/exclude")
    }

    func persistedBindingSnapshots() throws -> [ProjectBindingIntentSnapshot] {
        try context.fetch(FetchDescriptor<ProjectCollectionBindingRecord>())
            .map(ProjectBindingIntentSnapshot.init)
    }

    func preview(
        bindings: [ProjectBindingIntentSnapshot],
        skills: [Skill]
    ) throws -> Preview {
        let projectSnapshot = try BoundProjectSupport.validate(projectRecord).get()
        let collections = try context.fetch(FetchDescriptor<CollectionRecord>())
            .map(ProjectBindingCollectionSnapshot.init)
        let graph = ProjectBindingService.buildExpectedGraph(ProjectBindingGraphInput(
            projects: [ProjectBindingProjectSnapshot(
                id: projectRecord.id,
                locatorPath: projectRecord.path,
                availability: .available(projectSnapshot)
            )],
            bindings: bindings,
            collections: collections,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: libraryRoot,
            homeURL: root.appendingPathComponent("home")
        ))
        let managed = try context.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
            .map(ManagedProjectLinkSnapshot.init)
        let disk = ProjectBindingDiskSnapshot.capture(graph: graph, managedLinks: managed)
        return Preview(
            graph: graph,
            disk: disk,
            changeSet: ProjectBindingService.plan(ProjectBindingPlannerInput(
                graph: graph,
                disk: disk,
                managedLinks: managed
            ))
        )
    }

    func installManagedLink(_ link: ExpectedProjectLink) throws -> ManagedProjectLinkRecord {
        try FileManager.default.createDirectory(
            at: link.linkURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: link.linkURL.path,
            withDestinationPath: link.canonicalSourceURL.path
        )
        let ledger = ManagedProjectLinkRecord(
            projectID: link.key.projectID,
            destinationID: link.destinationIDs[0],
            skillID: link.skillIDs[0],
            linkPath: link.linkURL.path,
            lastWrittenTargetPath: link.canonicalSourceURL.path
        )
        context.insert(ledger)
        try context.save()
        return ledger
    }

    func prepareUnownedLink(
        for skill: Skill
    ) throws -> (ExpectedProjectLink, ProjectUnownedLinkRemovalPreview) {
        let collection = try makeCollection(skills: [skill])
        let binding = makeBinding(collection: collection)
        context.insert(binding)
        try context.save()
        let snapshot = ProjectBindingIntentSnapshot(binding)
        let expected = try preview(bindings: [snapshot], skills: [skill])
        let link = try #require(expected.graph.links.first)
        try FileManager.default.createDirectory(
            at: link.linkURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: link.linkURL.path,
            withDestinationPath: link.canonicalSourceURL.path
        )
        let unowned = try preview(bindings: [snapshot], skills: [skill])
        let removal = try #require(ProjectBindingService.unownedLinkRemovalPreview(
            projectID: projectRecord.id,
            destinationID: destinationID,
            linkPath: link.linkURL.path,
            changeSet: unowned.changeSet,
            disk: unowned.disk
        ))
        return (link, removal)
    }

    func execute(
        _ preview: ProjectBindingChangeSet,
        skills: @escaping () -> [Skill],
        projection: ProjectBindingIntentProjection = .current,
        hooks: ProjectBindingExecutionHooks = ProjectBindingExecutionHooks()
    ) -> ProjectBindingExecutionReport {
        ProjectBindingService.execute(
            preview,
            modelContext: context,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: libraryRoot,
            homeURL: root.appendingPathComponent("home"),
            intentProjection: projection,
            hooks: hooks
        )
    }
}

struct ProjectBindingExecutionTests {
    @Test @MainActor
    func confirmedBindPersistsIntentBeforeWritingAndCreatesLedgerAfterLink() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.makeSkill(name: "Deploy")
        let collection = try fixture.makeCollection(skills: [skill])
        let binding = fixture.makeBinding(collection: collection)
        let preview = try fixture.preview(
            bindings: [ProjectBindingIntentSnapshot(binding)],
            skills: [skill]
        )
        let link = try #require(preview.graph.links.first)
        var sawPersistedIntentBeforeWrite = false
        var sawMissingLinkBeforeWrite = false
        let hooks = ProjectBindingExecutionHooks(beforeRevalidation: { _ in
            sawPersistedIntentBeforeWrite = (try? fixture.persistedBindingSnapshots())
                == [ProjectBindingIntentSnapshot(binding)]
            sawMissingLinkBeforeWrite = ProjectBindingDiskSnapshot.inspectObject(
                at: link.linkURL,
                fileManager: .default
            ) == .missing
        })

        let report = try ProjectBindingService.confirmBindingAndExecute(
            ProjectBindingConfirmationPreview(
                intent: ProjectBindingIntentSnapshot(binding),
                changeSet: preview.changeSet
            ),
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home"),
            hooks: hooks
        )

        #expect(sawPersistedIntentBeforeWrite)
        #expect(sawMissingLinkBeforeWrite)
        #expect(report.succeeded == [.create(preview.changeSet.linksToCreate[0])])
        #expect(report.skipped.isEmpty)
        #expect(report.failed.isEmpty)
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: link.linkURL.path)
                == link.canonicalSourceURL.path
        )
        let ledgers = try fixture.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
        #expect(ledgers.count == 1)
        #expect(ledgers[0].lastWrittenTargetPath == link.canonicalSourceURL.path)
        #expect(report.postExecutionChangeSet?.linksToCreate.isEmpty == true)
    }

    @Test @MainActor
    func oneStaleCreateDoesNotBlockAnotherSafeMember() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        let blocked = try fixture.makeSkill(name: "Blocked")
        let safe = try fixture.makeSkill(name: "Safe")
        let collection = try fixture.makeCollection(skills: [blocked, safe])
        let binding = fixture.makeBinding(collection: collection)
        let preview = try fixture.preview(
            bindings: [ProjectBindingIntentSnapshot(binding)],
            skills: [blocked, safe]
        )
        let blockedLink = try #require(preview.graph.links.first { $0.key.linkName == "blocked" })
        let safeLink = try #require(preview.graph.links.first { $0.key.linkName == "safe" })
        try FileManager.default.createDirectory(
            at: blockedLink.linkURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try "mine".write(to: blockedLink.linkURL, atomically: true, encoding: .utf8)

        let report = try ProjectBindingService.confirmBindingAndExecute(
            ProjectBindingConfirmationPreview(
                intent: ProjectBindingIntentSnapshot(binding),
                changeSet: preview.changeSet
            ),
            modelContext: fixture.context,
            skills: { [blocked, safe] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )

        #expect(report.succeeded.count == 1)
        #expect(report.succeeded[0].linkPath == safeLink.linkURL.path)
        #expect(report.skipped.count == 1)
        #expect(report.skipped[0].operation.linkPath == blockedLink.linkURL.path)
        #expect(try String(contentsOf: blockedLink.linkURL, encoding: .utf8) == "mine")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: safeLink.linkURL.path) == safe.canonicalPath?.path)
        #expect(try fixture.persistedBindingSnapshots() == [ProjectBindingIntentSnapshot(binding)])
        #expect(try fixture.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).count == 1)
        #expect(report.postExecutionChangeSet?.conflicts.contains { $0.kind == .realObject } == true)
    }

    @Test @MainActor
    func staleMembershipSourceDestinationAndProjectIdentityAllSkip() throws {
        let membership = try ProjectBindingExecutionFixture()
        defer { membership.cleanup() }
        let memberSkill = try membership.makeSkill(name: "Member")
        let memberCollection = try membership.makeCollection(skills: [memberSkill])
        let memberBinding = membership.makeBinding(collection: memberCollection)
        let memberPreview = try membership.preview(
            bindings: [ProjectBindingIntentSnapshot(memberBinding)],
            skills: [memberSkill]
        )
        memberCollection.memberSkillIDs = []
        try membership.context.save()
        let memberReport = try ProjectBindingService.confirmBindingAndExecute(
            ProjectBindingConfirmationPreview(
                intent: ProjectBindingIntentSnapshot(memberBinding),
                changeSet: memberPreview.changeSet
            ),
            modelContext: membership.context,
            skills: { [memberSkill] },
            compatibility: membership.compatibility,
            canonicalLibraryURL: membership.libraryRoot,
            homeURL: membership.root.appendingPathComponent("home")
        )
        #expect(memberReport.succeeded.isEmpty)
        #expect(memberReport.skipped.map(\.reason) == [.previewStale])

        let source = try ProjectBindingExecutionFixture()
        defer { source.cleanup() }
        let oldSkill = try source.makeSkill(name: "Source")
        let movedSkill = try source.moved(oldSkill, to: "source-moved")
        let sourceCollection = try source.makeCollection(skills: [oldSkill])
        let sourceBinding = source.makeBinding(collection: sourceCollection)
        let sourcePreview = try source.preview(
            bindings: [ProjectBindingIntentSnapshot(sourceBinding)],
            skills: [oldSkill]
        )
        let sourceReport = try ProjectBindingService.confirmBindingAndExecute(
            ProjectBindingConfirmationPreview(
                intent: ProjectBindingIntentSnapshot(sourceBinding),
                changeSet: sourcePreview.changeSet
            ),
            modelContext: source.context,
            skills: { [movedSkill] },
            compatibility: source.compatibility,
            canonicalLibraryURL: source.libraryRoot,
            homeURL: source.root.appendingPathComponent("home")
        )
        #expect(sourceReport.succeeded.isEmpty)
        #expect(sourceReport.skipped.map(\.reason) == [.previewStale])

        let destination = try ProjectBindingExecutionFixture()
        defer { destination.cleanup() }
        let destinationSkill = try destination.makeSkill(name: "Destination")
        let destinationCollection = try destination.makeCollection(skills: [destinationSkill])
        let destinationBinding = destination.makeBinding(collection: destinationCollection)
        let destinationPreview = try destination.preview(
            bindings: [ProjectBindingIntentSnapshot(destinationBinding)],
            skills: [destinationSkill]
        )
        let external = destination.root.appendingPathComponent("external-agents")
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: destination.projectRoot.appendingPathComponent(".agents").path,
            withDestinationPath: external.path
        )
        let destinationReport = try ProjectBindingService.confirmBindingAndExecute(
            ProjectBindingConfirmationPreview(
                intent: ProjectBindingIntentSnapshot(destinationBinding),
                changeSet: destinationPreview.changeSet
            ),
            modelContext: destination.context,
            skills: { [destinationSkill] },
            compatibility: destination.compatibility,
            canonicalLibraryURL: destination.libraryRoot,
            homeURL: destination.root.appendingPathComponent("home")
        )
        #expect(destinationReport.succeeded.isEmpty)
        #expect(destinationReport.skipped.map(\.reason) == [.previewStale])

        let identity = try ProjectBindingExecutionFixture()
        defer { identity.cleanup() }
        let identitySkill = try identity.makeSkill(name: "Identity")
        let identityCollection = try identity.makeCollection(skills: [identitySkill])
        let identityBinding = identity.makeBinding(collection: identityCollection)
        let identityPreview = try identity.preview(
            bindings: [ProjectBindingIntentSnapshot(identityBinding)],
            skills: [identitySkill]
        )
        try FileManager.default.moveItem(
            at: identity.projectRoot,
            to: identity.root.appendingPathComponent("old-project")
        )
        try FileManager.default.createDirectory(at: identity.projectRoot, withIntermediateDirectories: true)
        let identityReport = try ProjectBindingService.confirmBindingAndExecute(
            ProjectBindingConfirmationPreview(
                intent: ProjectBindingIntentSnapshot(identityBinding),
                changeSet: identityPreview.changeSet
            ),
            modelContext: identity.context,
            skills: { [identitySkill] },
            compatibility: identity.compatibility,
            canonicalLibraryURL: identity.libraryRoot,
            homeURL: identity.root.appendingPathComponent("home")
        )
        #expect(identityReport.succeeded.isEmpty)
        #expect(identityReport.skipped.map(\.reason) == [.previewStale])
    }

    @Test @MainActor
    func exactUnbindProjectionRemovesLastReferenceButAnewReferenceCancelsRemoval() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.makeSkill(name: "Remove")
        let collection = try fixture.makeCollection(skills: [skill])
        let binding = fixture.makeBinding(collection: collection)
        fixture.context.insert(binding)
        try fixture.context.save()
        let bindingSnapshot = ProjectBindingIntentSnapshot(binding)
        let linked = try fixture.preview(bindings: [bindingSnapshot], skills: [skill])
        let link = try #require(linked.graph.links.first)
        _ = try fixture.installManagedLink(link)
        let removePreview = try fixture.preview(bindings: [], skills: [skill])

        let report = fixture.execute(
            removePreview.changeSet,
            skills: { [skill] },
            projection: ProjectBindingIntentProjection(excludedBindings: [bindingSnapshot])
        )

        #expect(report.succeeded.count == 1)
        #expect(report.skipped.isEmpty)
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: link.linkURL, fileManager: .default) == .missing)
        #expect(try fixture.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).isEmpty)
        #expect(try fixture.persistedBindingSnapshots() == [bindingSnapshot])

        let shared = try ProjectBindingExecutionFixture()
        defer { shared.cleanup() }
        let sharedSkill = try shared.makeSkill(name: "Shared")
        let firstCollection = try shared.makeCollection(skills: [sharedSkill], name: "First")
        let first = shared.makeBinding(collection: firstCollection)
        shared.context.insert(first)
        try shared.context.save()
        let firstSnapshot = ProjectBindingIntentSnapshot(first)
        let sharedLinked = try shared.preview(bindings: [firstSnapshot], skills: [sharedSkill])
        let sharedLink = try #require(sharedLinked.graph.links.first)
        let sharedLedger = try shared.installManagedLink(sharedLink)
        let staleRemoval = try shared.preview(bindings: [], skills: [sharedSkill])
        let secondCollection = try shared.makeCollection(skills: [sharedSkill], name: "Second")
        let second = shared.makeBinding(collection: secondCollection)
        shared.context.insert(second)
        try shared.context.save()

        let sharedReport = shared.execute(
            staleRemoval.changeSet,
            skills: { [sharedSkill] },
            projection: ProjectBindingIntentProjection(excludedBindings: [firstSnapshot])
        )
        #expect(sharedReport.succeeded.isEmpty)
        #expect(sharedReport.skipped.map(\.reason) == [.previewStale])
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: sharedLink.linkURL.path)
                == sharedLink.canonicalSourceURL.path
        )
        #expect(try shared.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).first?.id == sharedLedger.id)
    }

    @Test @MainActor
    func removalRequiresExactRawLedgerProvenanceAndPreviewedMissingState() throws {
        let changed = try ProjectBindingExecutionFixture()
        defer { changed.cleanup() }
        let changedSkill = try changed.makeSkill(name: "Changed remove")
        let changedCollection = try changed.makeCollection(skills: [changedSkill])
        let changedBinding = changed.makeBinding(collection: changedCollection)
        changed.context.insert(changedBinding)
        try changed.context.save()
        let changedSnapshot = ProjectBindingIntentSnapshot(changedBinding)
        let changedExpected = try changed.preview(bindings: [changedSnapshot], skills: [changedSkill])
        let changedLink = try #require(changedExpected.graph.links.first)
        let changedLedger = try changed.installManagedLink(changedLink)
        let changedPreview = try changed.preview(bindings: [], skills: [changedSkill])
        try FileManager.default.removeItem(at: changedLink.linkURL)
        try FileManager.default.createSymbolicLink(
            atPath: changedLink.linkURL.path,
            withDestinationPath: "/external/change"
        )
        let changedReport = changed.execute(
            changedPreview.changeSet,
            skills: { [changedSkill] },
            projection: .init(excludedBindings: [changedSnapshot])
        )
        #expect(changedReport.succeeded.isEmpty)
        #expect(changedReport.skipped.map(\.reason) == [.previewStale])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: changedLink.linkURL.path) == "/external/change")
        #expect(try changed.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).first?.id == changedLedger.id)

        let provenance = try ProjectBindingExecutionFixture()
        defer { provenance.cleanup() }
        let provenanceSkill = try provenance.makeSkill(name: "Provenance")
        let provenanceCollection = try provenance.makeCollection(skills: [provenanceSkill])
        let provenanceBinding = provenance.makeBinding(collection: provenanceCollection)
        provenance.context.insert(provenanceBinding)
        try provenance.context.save()
        let provenanceSnapshot = ProjectBindingIntentSnapshot(provenanceBinding)
        let provenanceExpected = try provenance.preview(bindings: [provenanceSnapshot], skills: [provenanceSkill])
        let provenanceLink = try #require(provenanceExpected.graph.links.first)
        let provenanceLedger = try provenance.installManagedLink(provenanceLink)
        let provenancePreview = try provenance.preview(bindings: [], skills: [provenanceSkill])
        provenanceLedger.destinationID = "github-project-skills"
        try provenance.context.save()
        let provenanceReport = provenance.execute(
            provenancePreview.changeSet,
            skills: { [provenanceSkill] },
            projection: .init(excludedBindings: [provenanceSnapshot])
        )
        #expect(provenanceReport.succeeded.isEmpty)
        #expect(provenanceReport.skipped.map(\.reason) == [.previewStale])
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: provenanceLink.linkURL, fileManager: .default)
            == .symbolicLink(rawTargetPath: provenanceLink.canonicalSourceURL.path))
        #expect(try provenance.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).first?.id == provenanceLedger.id)

        let missing = try ProjectBindingExecutionFixture()
        defer { missing.cleanup() }
        let missingSkill = try missing.makeSkill(name: "Missing link")
        let missingCollection = try missing.makeCollection(skills: [missingSkill])
        let missingBinding = missing.makeBinding(collection: missingCollection)
        missing.context.insert(missingBinding)
        try missing.context.save()
        let missingSnapshot = ProjectBindingIntentSnapshot(missingBinding)
        let missingExpected = try missing.preview(bindings: [missingSnapshot], skills: [missingSkill])
        let missingLink = try #require(missingExpected.graph.links.first)
        let missingLedger = ManagedProjectLinkRecord(
            projectID: missing.projectRecord.id,
            destinationID: missing.destinationID,
            skillID: missingSkill.persistenceID,
            linkPath: missingLink.linkURL.path,
            lastWrittenTargetPath: missingLink.canonicalSourceURL.path
        )
        missing.context.insert(missingLedger)
        try missing.context.save()
        let missingPreview = try missing.preview(bindings: [], skills: [missingSkill])
        #expect(missingPreview.changeSet.linksToRemove.first?.linkWasMissing == true)
        let missingReport = missing.execute(
            missingPreview.changeSet,
            skills: { [missingSkill] },
            projection: .init(excludedBindings: [missingSnapshot])
        )
        #expect(missingReport.succeeded.count == 1)
        #expect(try missing.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).isEmpty)
    }

    @Test @MainActor
    func retargetRequiresExactOldRawTargetAndUpdatesLedgerOnlyAfterSuccess() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        let oldSkill = try fixture.makeSkill(name: "Retarget")
        let movedSkill = try fixture.moved(oldSkill, to: "retarget-moved")
        let collection = try fixture.makeCollection(skills: [oldSkill])
        let binding = fixture.makeBinding(collection: collection)
        fixture.context.insert(binding)
        try fixture.context.save()
        let bindingSnapshot = ProjectBindingIntentSnapshot(binding)
        let oldState = try fixture.preview(bindings: [bindingSnapshot], skills: [oldSkill])
        let link = try #require(oldState.graph.links.first)
        let ledger = try fixture.installManagedLink(link)
        let retargetPreview = try fixture.preview(bindings: [bindingSnapshot], skills: [movedSkill])
        let operation = try #require(retargetPreview.changeSet.linksToRetarget.first)

        let report = fixture.execute(retargetPreview.changeSet, skills: { [movedSkill] })
        #expect(report.succeeded == [.retarget(operation)])
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: link.linkURL.path)
                == movedSkill.canonicalPath?.path
        )
        #expect(ledger.lastWrittenTargetPath == movedSkill.canonicalPath?.path)

        let stale = try ProjectBindingExecutionFixture()
        defer { stale.cleanup() }
        let staleOld = try stale.makeSkill(name: "Retarget stale")
        let staleMoved = try stale.moved(staleOld, to: "retarget-stale-moved")
        let staleCollection = try stale.makeCollection(skills: [staleOld])
        let staleBinding = stale.makeBinding(collection: staleCollection)
        stale.context.insert(staleBinding)
        try stale.context.save()
        let staleSnapshot = ProjectBindingIntentSnapshot(staleBinding)
        let staleOldState = try stale.preview(bindings: [staleSnapshot], skills: [staleOld])
        let staleLink = try #require(staleOldState.graph.links.first)
        let staleLedger = try stale.installManagedLink(staleLink)
        let stalePreview = try stale.preview(bindings: [staleSnapshot], skills: [staleMoved])
        try FileManager.default.removeItem(at: staleLink.linkURL)
        try FileManager.default.createSymbolicLink(
            atPath: staleLink.linkURL.path,
            withDestinationPath: "/external/change"
        )
        let staleReport = stale.execute(stalePreview.changeSet, skills: { [staleMoved] })
        #expect(staleReport.succeeded.isEmpty)
        #expect(staleReport.skipped.map(\.reason) == [.previewStale])
        #expect(staleLedger.lastWrittenTargetPath == staleOld.canonicalPath?.path)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: staleLink.linkURL.path) == "/external/change")
    }

    @Test @MainActor
    func immediateFilesystemRaceNeverOverwritesARealObject() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.makeSkill(name: "Race")
        let collection = try fixture.makeCollection(skills: [skill])
        let binding = fixture.makeBinding(collection: collection)
        let preview = try fixture.preview(
            bindings: [ProjectBindingIntentSnapshot(binding)],
            skills: [skill]
        )
        let link = try #require(preview.graph.links.first)
        var injected = false
        let hooks = ProjectBindingExecutionHooks(beforeFilesystemMutation: { _ in
            guard !injected else { return }
            injected = true
            try? FileManager.default.createDirectory(
                at: link.linkURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? "arrived after revalidation".write(
                to: link.linkURL,
                atomically: true,
                encoding: .utf8
            )
        })
        let report = try ProjectBindingService.confirmBindingAndExecute(
            ProjectBindingConfirmationPreview(
                intent: ProjectBindingIntentSnapshot(binding),
                changeSet: preview.changeSet
            ),
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home"),
            hooks: hooks
        )

        #expect(report.succeeded.isEmpty)
        #expect(report.skipped.map(\.reason) == [.filesystemChanged])
        #expect(try String(contentsOf: link.linkURL, encoding: .utf8) == "arrived after revalidation")
        #expect(try fixture.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).isEmpty)
    }

    @Test @MainActor
    func unownedRemovalIsSeparateExactAndLibraryContained() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.makeSkill(name: "Unowned")
        let collection = try fixture.makeCollection(skills: [skill])
        let binding = fixture.makeBinding(collection: collection)
        fixture.context.insert(binding)
        try fixture.context.save()
        let snapshot = ProjectBindingIntentSnapshot(binding)
        let expected = try fixture.preview(bindings: [snapshot], skills: [skill])
        let link = try #require(expected.graph.links.first)
        try FileManager.default.createDirectory(
            at: link.linkURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: link.linkURL.path,
            withDestinationPath: link.canonicalSourceURL.path
        )
        let unowned = try fixture.preview(bindings: [snapshot], skills: [skill])
        let removalPreview = try #require(ProjectBindingService.unownedLinkRemovalPreview(
            projectID: fixture.projectRecord.id,
            destinationID: fixture.destinationID,
            linkPath: link.linkURL.path,
            changeSet: unowned.changeSet,
            disk: unowned.disk
        ))

        let ordinaryExecutor = fixture.execute(unowned.changeSet, skills: { [skill] })
        #expect(ordinaryExecutor.succeeded.isEmpty)
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: link.linkURL, fileManager: .default)
            == .symbolicLink(rawTargetPath: link.canonicalSourceURL.path))

        let removed = ProjectBindingService.removeSelectedUnownedLink(
            removalPreview,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(removed == .removed)
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: link.linkURL, fileManager: .default) == .missing)

        let outside = try ProjectBindingExecutionFixture()
        defer { outside.cleanup() }
        let externalSource = outside.root.appendingPathComponent("external-source")
        try FileManager.default.createDirectory(at: externalSource, withIntermediateDirectories: true)
        try "# External".write(
            to: externalSource.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        var outsideSkill = try outside.makeSkill(name: "Outside")
        outsideSkill.canonicalPath = externalSource
        let outsideCollection = try outside.makeCollection(skills: [outsideSkill])
        let outsideBinding = outside.makeBinding(collection: outsideCollection)
        outside.context.insert(outsideBinding)
        try outside.context.save()
        let outsideSnapshot = ProjectBindingIntentSnapshot(outsideBinding)
        let outsideExpected = try outside.preview(bindings: [outsideSnapshot], skills: [outsideSkill])
        let outsideLink = try #require(outsideExpected.graph.links.first)
        try FileManager.default.createDirectory(
            at: outsideLink.linkURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: outsideLink.linkURL.path,
            withDestinationPath: externalSource.path
        )
        let outsideUnowned = try outside.preview(bindings: [outsideSnapshot], skills: [outsideSkill])
        let outsidePreview = try #require(ProjectBindingService.unownedLinkRemovalPreview(
            projectID: outside.projectRecord.id,
            destinationID: outside.destinationID,
            linkPath: outsideLink.linkURL.path,
            changeSet: outsideUnowned.changeSet,
            disk: outsideUnowned.disk
        ))
        let outsideResult = ProjectBindingService.removeSelectedUnownedLink(
            outsidePreview,
            modelContext: outside.context,
            skills: [outsideSkill],
            compatibility: outside.compatibility,
            canonicalLibraryURL: outside.libraryRoot,
            homeURL: outside.root.appendingPathComponent("home")
        )
        #expect(outsideResult == .skipped(.unsafePath))
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: outsideLink.linkURL, fileManager: .default)
            == .symbolicLink(rawTargetPath: externalSource.path))
    }

    @Test @MainActor
    func staleUnownedPreviewNeverDeletesReplacementRawDestinationOrProject() throws {
        let real = try ProjectBindingExecutionFixture()
        defer { real.cleanup() }
        let realSkill = try real.makeSkill(name: "Unowned real")
        let (realLink, realPreview) = try real.prepareUnownedLink(for: realSkill)
        try FileManager.default.removeItem(at: realLink.linkURL)
        try "replacement".write(to: realLink.linkURL, atomically: true, encoding: .utf8)
        let realResult = ProjectBindingService.removeSelectedUnownedLink(
            realPreview,
            modelContext: real.context,
            skills: [realSkill],
            compatibility: real.compatibility,
            canonicalLibraryURL: real.libraryRoot,
            homeURL: real.root.appendingPathComponent("home")
        )
        #expect(realResult != .removed)
        #expect(try String(contentsOf: realLink.linkURL, encoding: .utf8) == "replacement")

        let raw = try ProjectBindingExecutionFixture()
        defer { raw.cleanup() }
        let rawSkill = try raw.makeSkill(name: "Unowned raw")
        let (rawLink, rawPreview) = try raw.prepareUnownedLink(for: rawSkill)
        try FileManager.default.removeItem(at: rawLink.linkURL)
        try FileManager.default.createSymbolicLink(
            atPath: rawLink.linkURL.path,
            withDestinationPath: "/external/change"
        )
        let rawResult = ProjectBindingService.removeSelectedUnownedLink(
            rawPreview,
            modelContext: raw.context,
            skills: [rawSkill],
            compatibility: raw.compatibility,
            canonicalLibraryURL: raw.libraryRoot,
            homeURL: raw.root.appendingPathComponent("home")
        )
        #expect(rawResult != .removed)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: rawLink.linkURL.path) == "/external/change")

        let destination = try ProjectBindingExecutionFixture()
        defer { destination.cleanup() }
        let destinationSkill = try destination.makeSkill(name: "Unowned destination")
        let (destinationLink, destinationPreview) = try destination.prepareUnownedLink(for: destinationSkill)
        try FileManager.default.removeItem(
            at: destination.projectRoot.appendingPathComponent(".agents")
        )
        let externalAgents = destination.root.appendingPathComponent("external-agents")
        let externalSkills = externalAgents.appendingPathComponent("skills")
        try FileManager.default.createDirectory(at: externalSkills, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: destination.projectRoot.appendingPathComponent(".agents").path,
            withDestinationPath: externalAgents.path
        )
        let movedLink = externalSkills.appendingPathComponent(destinationLink.linkURL.lastPathComponent)
        try FileManager.default.createSymbolicLink(
            atPath: movedLink.path,
            withDestinationPath: destinationSkill.canonicalPath!.path
        )
        let destinationResult = ProjectBindingService.removeSelectedUnownedLink(
            destinationPreview,
            modelContext: destination.context,
            skills: [destinationSkill],
            compatibility: destination.compatibility,
            canonicalLibraryURL: destination.libraryRoot,
            homeURL: destination.root.appendingPathComponent("home")
        )
        #expect(destinationResult != .removed)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: movedLink.path)
            == destinationSkill.canonicalPath?.path)

        let project = try ProjectBindingExecutionFixture()
        defer { project.cleanup() }
        let projectSkill = try project.makeSkill(name: "Unowned project")
        let (_, projectPreview) = try project.prepareUnownedLink(for: projectSkill)
        try FileManager.default.moveItem(
            at: project.projectRoot,
            to: project.root.appendingPathComponent("old-project")
        )
        try FileManager.default.createDirectory(
            at: project.projectRoot.appendingPathComponent(".agents/skills"),
            withIntermediateDirectories: true
        )
        let replacementLink = project.projectRoot
            .appendingPathComponent(".agents/skills/unowned-project")
        try FileManager.default.createSymbolicLink(
            atPath: replacementLink.path,
            withDestinationPath: projectSkill.canonicalPath!.path
        )
        let projectResult = ProjectBindingService.removeSelectedUnownedLink(
            projectPreview,
            modelContext: project.context,
            skills: [projectSkill],
            compatibility: project.compatibility,
            canonicalLibraryURL: project.libraryRoot,
            homeURL: project.root.appendingPathComponent("home")
        )
        #expect(projectResult != .removed)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: replacementLink.path)
            == projectSkill.canonicalPath?.path)
    }

    @Test @MainActor
    func bindConfirmationPersistsOnlyTheImmutablePreviewIntent() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.makeSkill(name: "Captured intent")
        let collection = try fixture.makeCollection(skills: [skill])
        let mutableBinding = fixture.makeBinding(collection: collection)
        let capturedIntent = ProjectBindingIntentSnapshot(mutableBinding)
        let planned = try fixture.preview(bindings: [capturedIntent], skills: [skill])

        mutableBinding.collectionID = UUID()
        mutableBinding.destinationIDs = ["github-project-skills"]
        let report = try ProjectBindingService.confirmBindingAndExecute(
            ProjectBindingConfirmationPreview(
                intent: capturedIntent,
                changeSet: planned.changeSet
            ),
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )

        #expect(report.succeeded.count == 1)
        #expect(try fixture.persistedBindingSnapshots() == [capturedIntent])
    }

    @Test @MainActor
    func ancestorSymlinkSwapCannotRedirectCreateRemoveRetargetOrUnownedDelete() throws {
        let create = try ProjectBindingExecutionFixture()
        defer { create.cleanup() }
        let createSkill = try create.makeSkill(name: "Ancestor create")
        let createCollection = try create.makeCollection(skills: [createSkill])
        let createBinding = create.makeBinding(collection: createCollection)
        let createIntent = ProjectBindingIntentSnapshot(createBinding)
        let createPreview = try create.preview(bindings: [createIntent], skills: [createSkill])
        let createLink = try #require(createPreview.graph.links.first)
        let createExternal = create.root.appendingPathComponent("external-create")
        let createExternalSkills = createExternal.appendingPathComponent("skills")
        let createHooks = ProjectBindingExecutionHooks(beforeFilesystemMutation: { _ in
            try? FileManager.default.createDirectory(
                at: createExternalSkills,
                withIntermediateDirectories: true
            )
            try? FileManager.default.createSymbolicLink(
                atPath: create.projectRoot.appendingPathComponent(".agents").path,
                withDestinationPath: createExternal.path
            )
        })
        let createReport = try ProjectBindingService.confirmBindingAndExecute(
            ProjectBindingConfirmationPreview(
                intent: createIntent,
                changeSet: createPreview.changeSet
            ),
            modelContext: create.context,
            skills: { [createSkill] },
            compatibility: create.compatibility,
            canonicalLibraryURL: create.libraryRoot,
            homeURL: create.root.appendingPathComponent("home"),
            hooks: createHooks
        )
        #expect(createReport.succeeded.isEmpty)
        #expect(createReport.skipped.map(\.reason) == [.unsafePath])
        #expect(ProjectBindingDiskSnapshot.inspectObject(
            at: createExternalSkills.appendingPathComponent(createLink.linkURL.lastPathComponent),
            fileManager: .default
        ) == .missing)

        let remove = try ProjectBindingExecutionFixture()
        defer { remove.cleanup() }
        let removeSkill = try remove.makeSkill(name: "Ancestor remove")
        let removeCollection = try remove.makeCollection(skills: [removeSkill])
        let removeBinding = remove.makeBinding(collection: removeCollection)
        remove.context.insert(removeBinding)
        try remove.context.save()
        let removeIntent = ProjectBindingIntentSnapshot(removeBinding)
        let removeExpected = try remove.preview(bindings: [removeIntent], skills: [removeSkill])
        let removeLink = try #require(removeExpected.graph.links.first)
        let removeLedger = try remove.installManagedLink(removeLink)
        let removePreview = try remove.preview(bindings: [], skills: [removeSkill])
        let parkedRemoveAgents = remove.root.appendingPathComponent("parked-remove-agents")
        let removeExternal = remove.root.appendingPathComponent("external-remove")
        let removeExternalSkills = removeExternal.appendingPathComponent("skills")
        let removeExternalLink = removeExternalSkills.appendingPathComponent(removeLink.linkURL.lastPathComponent)
        let removeHooks = ProjectBindingExecutionHooks(beforeFilesystemMutation: { _ in
            try? FileManager.default.moveItem(
                at: remove.projectRoot.appendingPathComponent(".agents"),
                to: parkedRemoveAgents
            )
            try? FileManager.default.createDirectory(at: removeExternalSkills, withIntermediateDirectories: true)
            try? FileManager.default.createSymbolicLink(
                atPath: removeExternalLink.path,
                withDestinationPath: removeLink.canonicalSourceURL.path
            )
            try? FileManager.default.createSymbolicLink(
                atPath: remove.projectRoot.appendingPathComponent(".agents").path,
                withDestinationPath: removeExternal.path
            )
        })
        let removeReport = remove.execute(
            removePreview.changeSet,
            skills: { [removeSkill] },
            projection: .init(excludedBindings: [removeIntent]),
            hooks: removeHooks
        )
        #expect(removeReport.succeeded.isEmpty)
        #expect(removeReport.skipped.map(\.reason) == [.unsafePath])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: removeExternalLink.path)
            == removeLink.canonicalSourceURL.path)
        #expect(try FileManager.default.destinationOfSymbolicLink(
            atPath: parkedRemoveAgents.appendingPathComponent("skills/\(removeLink.linkURL.lastPathComponent)").path
        ) == removeLink.canonicalSourceURL.path)
        #expect(try remove.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).first?.id == removeLedger.id)

        let retarget = try ProjectBindingExecutionFixture()
        defer { retarget.cleanup() }
        let oldSkill = try retarget.makeSkill(name: "Ancestor retarget")
        let newSkill = try retarget.moved(oldSkill, to: "ancestor-retarget-new")
        let retargetCollection = try retarget.makeCollection(skills: [oldSkill])
        let retargetBinding = retarget.makeBinding(collection: retargetCollection)
        retarget.context.insert(retargetBinding)
        try retarget.context.save()
        let retargetIntent = ProjectBindingIntentSnapshot(retargetBinding)
        let retargetExpected = try retarget.preview(bindings: [retargetIntent], skills: [oldSkill])
        let retargetLink = try #require(retargetExpected.graph.links.first)
        let retargetLedger = try retarget.installManagedLink(retargetLink)
        let retargetPreview = try retarget.preview(bindings: [retargetIntent], skills: [newSkill])
        let parkedRetargetAgents = retarget.root.appendingPathComponent("parked-retarget-agents")
        let retargetExternal = retarget.root.appendingPathComponent("external-retarget")
        let retargetExternalSkills = retargetExternal.appendingPathComponent("skills")
        let retargetExternalLink = retargetExternalSkills.appendingPathComponent(retargetLink.linkURL.lastPathComponent)
        let retargetHooks = ProjectBindingExecutionHooks(beforeFilesystemMutation: { _ in
            try? FileManager.default.moveItem(
                at: retarget.projectRoot.appendingPathComponent(".agents"),
                to: parkedRetargetAgents
            )
            try? FileManager.default.createDirectory(at: retargetExternalSkills, withIntermediateDirectories: true)
            try? FileManager.default.createSymbolicLink(
                atPath: retargetExternalLink.path,
                withDestinationPath: retargetLink.canonicalSourceURL.path
            )
            try? FileManager.default.createSymbolicLink(
                atPath: retarget.projectRoot.appendingPathComponent(".agents").path,
                withDestinationPath: retargetExternal.path
            )
        })
        let retargetReport = retarget.execute(
            retargetPreview.changeSet,
            skills: { [newSkill] },
            hooks: retargetHooks
        )
        #expect(retargetReport.succeeded.isEmpty)
        #expect(retargetReport.skipped.map(\.reason) == [.unsafePath])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: retargetExternalLink.path)
            == retargetLink.canonicalSourceURL.path)
        #expect(retargetLedger.lastWrittenTargetPath == retargetLink.canonicalSourceURL.path)

        let unowned = try ProjectBindingExecutionFixture()
        defer { unowned.cleanup() }
        let unownedSkill = try unowned.makeSkill(name: "Ancestor unowned")
        let (unownedLink, unownedPreview) = try unowned.prepareUnownedLink(for: unownedSkill)
        let parkedUnownedAgents = unowned.root.appendingPathComponent("parked-unowned-agents")
        let unownedExternal = unowned.root.appendingPathComponent("external-unowned")
        let unownedExternalSkills = unownedExternal.appendingPathComponent("skills")
        let unownedExternalLink = unownedExternalSkills.appendingPathComponent(unownedLink.linkURL.lastPathComponent)
        let unownedHooks = ProjectBindingExecutionHooks(beforeUnownedFilesystemMutation: { _ in
            try? FileManager.default.moveItem(
                at: unowned.projectRoot.appendingPathComponent(".agents"),
                to: parkedUnownedAgents
            )
            try? FileManager.default.createDirectory(at: unownedExternalSkills, withIntermediateDirectories: true)
            try? FileManager.default.createSymbolicLink(
                atPath: unownedExternalLink.path,
                withDestinationPath: unownedLink.canonicalSourceURL.path
            )
            try? FileManager.default.createSymbolicLink(
                atPath: unowned.projectRoot.appendingPathComponent(".agents").path,
                withDestinationPath: unownedExternal.path
            )
        })
        let unownedResult = ProjectBindingService.removeSelectedUnownedLink(
            unownedPreview,
            modelContext: unowned.context,
            skills: [unownedSkill],
            compatibility: unowned.compatibility,
            canonicalLibraryURL: unowned.libraryRoot,
            homeURL: unowned.root.appendingPathComponent("home"),
            hooks: unownedHooks
        )
        #expect(unownedResult == .skipped(.unsafePath))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: unownedExternalLink.path)
            == unownedLink.canonicalSourceURL.path)
    }

    @Test @MainActor
    func createLedgerSaveFailureCompensatesWithoutLosingConfirmedIntent() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.makeSkill(name: "Create save failure")
        let collection = try fixture.makeCollection(skills: [skill])
        let binding = fixture.makeBinding(collection: collection)
        let intent = ProjectBindingIntentSnapshot(binding)
        let preview = try fixture.preview(bindings: [intent], skills: [skill])
        let link = try #require(preview.graph.links.first)
        let hooks = ProjectBindingExecutionHooks(saveModelContext: { context, point in
            if case .createLedger = point {
                throw InjectedProjectBindingFailure(label: "create ledger save")
            }
            try context.save()
        })

        let report = try ProjectBindingService.confirmBindingAndExecute(
            ProjectBindingConfirmationPreview(intent: intent, changeSet: preview.changeSet),
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home"),
            hooks: hooks
        )

        #expect(report.succeeded.isEmpty)
        #expect(report.failed.first?.recovery == .compensated)
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: link.linkURL, fileManager: .default) == .missing)
        #expect(try fixture.persistedBindingSnapshots() == [intent])
        #expect(try fixture.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).isEmpty)
        #expect(report.postExecutionChangeSet?.linksToCreate.count == 1)
    }

    @Test @MainActor
    func failedPersistenceAndCompensationPersistExplicitCreateRemoveAndRetargetDebt() throws {
        let create = try ProjectBindingExecutionFixture()
        defer { create.cleanup() }
        let createSkill = try create.makeSkill(name: "Create debt")
        let createCollection = try create.makeCollection(skills: [createSkill])
        let createBinding = create.makeBinding(collection: createCollection)
        let createIntent = ProjectBindingIntentSnapshot(createBinding)
        let createPreview = try create.preview(bindings: [createIntent], skills: [createSkill])
        let createLink = try #require(createPreview.graph.links.first)
        let createHooks = ProjectBindingExecutionHooks(
            beforeCompensation: { _ in throw InjectedProjectBindingFailure(label: "create compensation") },
            saveModelContext: { context, point in
                if case .createLedger = point {
                    throw InjectedProjectBindingFailure(label: "create ledger")
                }
                try context.save()
            }
        )
        let createReport = try ProjectBindingService.confirmBindingAndExecute(
            ProjectBindingConfirmationPreview(intent: createIntent, changeSet: createPreview.changeSet),
            modelContext: create.context,
            skills: { [createSkill] },
            compatibility: create.compatibility,
            canonicalLibraryURL: create.libraryRoot,
            homeURL: create.root.appendingPathComponent("home"),
            hooks: createHooks
        )
        let createDebt = try #require(
            create.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).first
        )
        #expect(createDebt.typedCleanupState == .unresolved)
        #expect(createReport.failed.first?.recovery == .unresolvedDebt(
            ledgerID: createDebt.id,
            compensationFailure: "Injected failure: create compensation"
        ))
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: createLink.linkURL, fileManager: .default)
            == .symbolicLink(rawTargetPath: createLink.canonicalSourceURL.path))

        let remove = try ProjectBindingExecutionFixture()
        defer { remove.cleanup() }
        let removeSkill = try remove.makeSkill(name: "Remove debt")
        let removeCollection = try remove.makeCollection(skills: [removeSkill])
        let removeBinding = remove.makeBinding(collection: removeCollection)
        remove.context.insert(removeBinding)
        try remove.context.save()
        let removeIntent = ProjectBindingIntentSnapshot(removeBinding)
        let removeExpected = try remove.preview(bindings: [removeIntent], skills: [removeSkill])
        let removeLink = try #require(removeExpected.graph.links.first)
        let removeLedger = try remove.installManagedLink(removeLink)
        let removePreview = try remove.preview(bindings: [], skills: [removeSkill])
        let removeHooks = ProjectBindingExecutionHooks(
            beforeCompensation: { _ in throw InjectedProjectBindingFailure(label: "remove compensation") },
            saveModelContext: { context, point in
                if case .removeLedger = point {
                    throw InjectedProjectBindingFailure(label: "remove ledger")
                }
                try context.save()
            }
        )
        let removeReport = remove.execute(
            removePreview.changeSet,
            skills: { [removeSkill] },
            projection: .init(excludedBindings: [removeIntent]),
            hooks: removeHooks
        )
        let persistedRemoveDebt = try #require(
            remove.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).first
        )
        #expect(persistedRemoveDebt.id == removeLedger.id)
        #expect(persistedRemoveDebt.typedCleanupState == .unresolved)
        #expect(removeReport.failed.first?.recovery == .unresolvedDebt(
            ledgerID: removeLedger.id,
            compensationFailure: "Injected failure: remove compensation"
        ))
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: removeLink.linkURL, fileManager: .default) == .missing)

        let retarget = try ProjectBindingExecutionFixture()
        defer { retarget.cleanup() }
        let retargetOld = try retarget.makeSkill(name: "Retarget debt")
        let retargetNew = try retarget.moved(retargetOld, to: "retarget-debt-new")
        let retargetCollection = try retarget.makeCollection(skills: [retargetOld])
        let retargetBinding = retarget.makeBinding(collection: retargetCollection)
        retarget.context.insert(retargetBinding)
        try retarget.context.save()
        let retargetIntent = ProjectBindingIntentSnapshot(retargetBinding)
        let retargetExpected = try retarget.preview(bindings: [retargetIntent], skills: [retargetOld])
        let retargetLink = try #require(retargetExpected.graph.links.first)
        let retargetLedger = try retarget.installManagedLink(retargetLink)
        let retargetPreview = try retarget.preview(bindings: [retargetIntent], skills: [retargetNew])
        let retargetHooks = ProjectBindingExecutionHooks(
            beforeCompensation: { _ in throw InjectedProjectBindingFailure(label: "retarget compensation") },
            saveModelContext: { context, point in
                if case .retargetLedger = point {
                    throw InjectedProjectBindingFailure(label: "retarget ledger")
                }
                try context.save()
            }
        )
        let retargetReport = retarget.execute(
            retargetPreview.changeSet,
            skills: { [retargetNew] },
            hooks: retargetHooks
        )
        let persistedRetargetDebt = try #require(
            retarget.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).first
        )
        #expect(persistedRetargetDebt.id == retargetLedger.id)
        #expect(persistedRetargetDebt.typedCleanupState == .unresolved)
        #expect(persistedRetargetDebt.lastWrittenTargetPath == retargetNew.canonicalPath?.path)
        #expect(retargetReport.failed.first?.recovery == .unresolvedDebt(
            ledgerID: retargetLedger.id,
            compensationFailure: "Injected failure: retarget compensation"
        ))
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: retargetLink.linkURL, fileManager: .default)
            == .symbolicLink(rawTargetPath: retargetNew.canonicalPath!.path))
    }

    @Test @MainActor
    func failedDebtPersistenceIsExplicitAndNeverPretendsDebtWasSaved() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        let skill = try fixture.makeSkill(name: "Unpersisted debt")
        let collection = try fixture.makeCollection(skills: [skill])
        let binding = fixture.makeBinding(collection: collection)
        let intent = ProjectBindingIntentSnapshot(binding)
        let preview = try fixture.preview(bindings: [intent], skills: [skill])
        let link = try #require(preview.graph.links.first)
        let hooks = ProjectBindingExecutionHooks(
            beforeCompensation: { _ in
                throw InjectedProjectBindingFailure(label: "compensation unavailable")
            },
            saveModelContext: { context, point in
                switch point {
                case .createLedger:
                    throw InjectedProjectBindingFailure(label: "ledger unavailable")
                case .unresolvedDebt:
                    throw InjectedProjectBindingFailure(label: "debt unavailable")
                default:
                    try context.save()
                }
            }
        )

        let report = try ProjectBindingService.confirmBindingAndExecute(
            ProjectBindingConfirmationPreview(intent: intent, changeSet: preview.changeSet),
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home"),
            hooks: hooks
        )

        guard case let .unpersistedDebt(
            _, compensationFailure, persistenceFailure
        )? = report.failed.first?.recovery else {
            Issue.record("Expected explicit unpersisted debt recovery")
            return
        }
        #expect(compensationFailure == "Injected failure: compensation unavailable")
        #expect(persistenceFailure == "Injected failure: debt unavailable")
        #expect(try fixture.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).isEmpty)
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: link.linkURL, fileManager: .default)
            == .symbolicLink(rawTargetPath: link.canonicalSourceURL.path))
        #expect(report.postExecutionChangeSet?.conflicts.contains {
            $0.kind == .unownedCanonicalLink
        } == true)
    }

    @Test @MainActor
    func proposedProjectIsPersistedOnlyAfterBindingConfirmation() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        let projectRoot = fixture.root.appendingPathComponent("new-project")
        try FileManager.default.createDirectory(
            at: projectRoot,
            withIntermediateDirectories: true
        )
        let skill = try fixture.makeSkill(name: "Preview only")
        let collection = try fixture.makeCollection(skills: [skill])
        let proposal = ProposedBoundProject(
            snapshot: try BoundProjectSupport.inspectNewRoot(
                at: projectRoot,
                existingProjects: [fixture.projectRecord]
            ).get(),
            manageGitExclude: false
        )
        let intent = ProjectBindingIntentSnapshot(
            id: UUID(),
            projectID: proposal.id,
            collectionID: collection.id,
            destinationIDs: [fixture.destinationID]
        )

        let preview = try ProjectBindingService.bindingConfirmationPreview(
            intent: intent,
            proposedProject: proposal,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )

        #expect(preview.proposedProject == proposal)
        #expect(preview.changeSet.linksToCreate.count == 1)
        #expect(try fixture.context.fetch(FetchDescriptor<BoundProjectRecord>()).count == 1)
        #expect(try fixture.context.fetch(
            FetchDescriptor<ProjectCollectionBindingRecord>()
        ).isEmpty)

        _ = try ProjectBindingService.confirmBindingAndExecute(
            preview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )

        #expect(try fixture.context.fetch(FetchDescriptor<BoundProjectRecord>()).count == 2)
        #expect(try fixture.context.fetch(
            FetchDescriptor<ProjectCollectionBindingRecord>()
        ).map(\.id) == [intent.id])
    }

    @Test @MainActor
    func proposedProjectRollsBackWithBindingWhenConfirmationSaveFails() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        let projectRoot = fixture.root.appendingPathComponent("failed-project")
        try FileManager.default.createDirectory(
            at: projectRoot,
            withIntermediateDirectories: true
        )
        let skill = try fixture.makeSkill(name: "Failed proposal")
        let collection = try fixture.makeCollection(skills: [skill])
        let proposal = ProposedBoundProject(
            snapshot: try BoundProjectSupport.inspectNewRoot(
                at: projectRoot,
                existingProjects: [fixture.projectRecord]
            ).get(),
            manageGitExclude: false
        )
        let intent = ProjectBindingIntentSnapshot(
            id: UUID(),
            projectID: proposal.id,
            collectionID: collection.id,
            destinationIDs: [fixture.destinationID]
        )
        let preview = try ProjectBindingService.bindingConfirmationPreview(
            intent: intent,
            proposedProject: proposal,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        let hooks = ProjectBindingExecutionHooks(saveModelContext: { _, point in
            if case .bindingIntent = point {
                throw InjectedProjectBindingFailure(label: "binding intent")
            }
        })

        #expect(throws: InjectedProjectBindingFailure.self) {
            _ = try ProjectBindingService.confirmBindingAndExecute(
                preview,
                modelContext: fixture.context,
                skills: { [skill] },
                compatibility: fixture.compatibility,
                canonicalLibraryURL: fixture.libraryRoot,
                homeURL: fixture.root.appendingPathComponent("home"),
                hooks: hooks
            )
        }

        #expect(try fixture.context.fetch(FetchDescriptor<BoundProjectRecord>()).count == 1)
        #expect(try fixture.context.fetch(
            FetchDescriptor<ProjectCollectionBindingRecord>()
        ).isEmpty)
        #expect(try fixture.context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).isEmpty)
    }

    @Test @MainActor
    func bindAppliesOnlyExclusionsForLinksActuallyCreatedAndReapplyCanBeExcludeOnly() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        _ = try fixture.enableGitExclude()
        let blocked = try fixture.makeSkill(name: "Git blocked")
        let safe = try fixture.makeSkill(name: "Git safe")
        let collection = try fixture.makeCollection(skills: [blocked, safe])
        let binding = fixture.makeBinding(collection: collection)
        let intent = ProjectBindingIntentSnapshot(binding)
        let preview = try ProjectBindingService.bindingConfirmationPreview(
            intent: intent,
            modelContext: fixture.context,
            skills: [blocked, safe],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(Set(preview.changeSet.excludeEntriesToAdd) == Set([
            "/.agents/skills/git-blocked",
            "/.agents/skills/git-safe",
        ]))
        let blockedLink = try #require(preview.changeSet.linksToCreate.first {
            $0.key.linkName == "git-blocked"
        })
        var injected = false
        let hooks = ProjectBindingExecutionHooks(beforeFilesystemMutation: { operation in
            guard !injected, operation.linkPath == blockedLink.linkPath else { return }
            injected = true
            let url = URL(fileURLWithPath: operation.linkPath)
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? FileManager.default.createSymbolicLink(
                at: url,
                withDestinationURL: URL(fileURLWithPath: blockedLink.targetPath)
            )
        })
        let report = try ProjectBindingService.confirmBindingAndExecute(
            preview,
            modelContext: fixture.context,
            skills: { [blocked, safe] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home"),
            hooks: hooks
        )
        #expect(report.succeeded.count == 1)
        #expect(report.skipped.count == 1)
        #expect(report.gitExcludeResults.map(\.result) == [.applied])
        let excludeURL = try fixture.gitExcludeURL()
        let afterBind = try String(contentsOf: excludeURL, encoding: .utf8)
        #expect(afterBind.contains("/.agents/skills/git-safe\n"))
        #expect(!afterBind.contains("/.agents/skills/git-blocked\n"))

        let removal = GitExcludeService.repositoryWideRemovalProbe(
            projectID: fixture.projectRecord.id,
            projectValidation: BoundProjectSupport.validate(fixture.projectRecord),
            affectedProjectIDs: [fixture.projectRecord.id],
            affectedBindingIDs: [intent.id]
        )
        #expect(GitExcludeService.execute(
            try #require(removal.edit),
            projectValidation: BoundProjectSupport.validate(fixture.projectRecord)
        ) == .applied)
        let beforeProbe = try Data(contentsOf: excludeURL)
        let excludeOnly = try ProjectBindingService.currentBindingChangeSet(
            modelContext: fixture.context,
            skills: [blocked, safe],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(excludeOnly.linksToCreate.isEmpty)
        #expect(excludeOnly.linksToRemove.isEmpty)
        #expect(excludeOnly.linksToRetarget.isEmpty)
        #expect(excludeOnly.gitExcludeProbes.first?.state == .needsApply)
        #expect(try Data(contentsOf: excludeURL) == beforeProbe)
        let reapplied = fixture.execute(excludeOnly, skills: { [blocked, safe] })
        #expect(reapplied.gitExcludeResults.map(\.result) == [.applied])
        #expect(try String(contentsOf: excludeURL, encoding: .utf8)
            .contains("/.agents/skills/git-safe\n"))
    }

    @Test @MainActor
    func unbindingCollectionsRecomputesOneProjectMarkerWithoutChangingTheProjectPolicy() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        _ = try fixture.enableGitExclude()
        let firstSkill = try fixture.makeSkill(name: "First collection")
        let secondSkill = try fixture.makeSkill(name: "Second collection")
        let firstCollection = try fixture.makeCollection(skills: [firstSkill], name: "First")
        let secondCollection = try fixture.makeCollection(skills: [secondSkill], name: "Second")
        let firstBinding = fixture.makeBinding(collection: firstCollection)
        let secondBinding = fixture.makeBinding(collection: secondCollection)
        let firstIntent = ProjectBindingIntentSnapshot(firstBinding)
        let secondIntent = ProjectBindingIntentSnapshot(secondBinding)

        let firstPreview = try ProjectBindingService.bindingConfirmationPreview(
            intent: firstIntent,
            modelContext: fixture.context,
            skills: [firstSkill, secondSkill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        _ = try ProjectBindingService.confirmBindingAndExecute(
            firstPreview,
            modelContext: fixture.context,
            skills: { [firstSkill, secondSkill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        let secondPreview = try ProjectBindingService.bindingConfirmationPreview(
            intent: secondIntent,
            modelContext: fixture.context,
            skills: [firstSkill, secondSkill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        _ = try ProjectBindingService.confirmBindingAndExecute(
            secondPreview,
            modelContext: fixture.context,
            skills: { [firstSkill, secondSkill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )

        let unbindFirst = try ProjectBindingService.currentBindingChangeSet(
            modelContext: fixture.context,
            skills: [firstSkill, secondSkill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home"),
            intentProjection: .init(excludedBindings: [firstIntent])
        )
        #expect(unbindFirst.excludeEntriesToRemove == ["/.agents/skills/first-collection"])
        let report = fixture.execute(
            unbindFirst,
            skills: { [firstSkill, secondSkill] },
            projection: .init(excludedBindings: [firstIntent])
        )
        #expect(report.succeeded.count == 1)
        #expect(report.gitExcludeResults.map(\.result) == [.applied])
        #expect(fixture.projectRecord.manageGitExclude)
        let marker = try String(contentsOf: fixture.gitExcludeURL(), encoding: .utf8)
        #expect(!marker.contains("/.agents/skills/first-collection\n"))
        #expect(marker.contains("/.agents/skills/second-collection\n"))

        let unbindSecond = try ProjectBindingService.currentBindingChangeSet(
            modelContext: fixture.context,
            skills: [firstSkill, secondSkill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home"),
            intentProjection: .init(excludedBindings: [firstIntent, secondIntent])
        )
        #expect(unbindSecond.excludeEntriesToRemove == [
            "/.agents/skills/second-collection",
        ])
        let finalReport = fixture.execute(
            unbindSecond,
            skills: { [firstSkill, secondSkill] },
            projection: .init(excludedBindings: [firstIntent, secondIntent])
        )
        #expect(finalReport.succeeded.count == 1)
        #expect(finalReport.gitExcludeResults.map(\.result) == [.applied])
        #expect(fixture.projectRecord.manageGitExclude)
        let markerAfterFinalUnbind = try String(
            contentsOf: fixture.gitExcludeURL(),
            encoding: .utf8
        )
        #expect(!markerAfterFinalUnbind.contains(GitExcludeService.beginMarker))
    }

    @Test @MainActor
    func firstBindOwnsTheVisibleProjectPolicyAndLaterChangesAreProjectLevelAndFailureSafe() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        _ = try fixture.enableGitExclude()
        fixture.projectRecord.manageGitExclude = false
        try fixture.context.save()
        let skill = try fixture.makeSkill(name: "Policy skill")
        let collection = try fixture.makeCollection(skills: [skill])
        let binding = fixture.makeBinding(collection: collection)
        let intent = ProjectBindingIntentSnapshot(binding)
        let firstPreview = try ProjectBindingService.bindingConfirmationPreview(
            intent: intent,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            manageGitExclude: true,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(firstPreview.projectPolicyChange == ProjectGitExcludePolicyChange(
            projectID: fixture.projectRecord.id,
            expectedEnabled: false,
            desiredEnabled: true,
            affectedBindingIDs: [intent.id]
        ))
        let firstReport = try ProjectBindingService.confirmBindingAndExecute(
            firstPreview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(firstReport.gitExcludeResults.map(\.result) == [.applied])
        #expect(fixture.projectRecord.manageGitExclude)

        let laterCollection = try fixture.makeCollection(skills: [skill], name: "Later")
        let laterBinding = fixture.makeBinding(collection: laterCollection)
        do {
            _ = try ProjectBindingService.bindingConfirmationPreview(
                intent: ProjectBindingIntentSnapshot(laterBinding),
                modelContext: fixture.context,
                skills: [skill],
                compatibility: fixture.compatibility,
                manageGitExclude: false,
                canonicalLibraryURL: fixture.libraryRoot,
                homeURL: fixture.root.appendingPathComponent("home")
            )
            Issue.record("A later Bind must not override the Project policy")
        } catch let error as ProjectBindingExecutionError {
            #expect(error == .gitExcludePolicyMustBeChangedAtProjectLevel(
                fixture.projectRecord.id
            ))
        }

        let disablePreview = try ProjectBindingService.gitExcludePolicyPreview(
            projectID: fixture.projectRecord.id,
            enabled: false,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(disablePreview.change.affectedBindingIDs == [intent.id])
        let failedDisable = ProjectBindingService.confirmGitExcludePolicyChange(
            disablePreview,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home"),
            hooks: ProjectBindingExecutionHooks(
                gitExcludeHooks: GitExcludeServiceHooks(beforeAtomicRename: { _, _ in
                    throw InjectedProjectBindingFailure(label: "exclude removal")
                })
            )
        )
        guard case .failed = failedDisable else {
            Issue.record("Expected atomic marker removal failure")
            return
        }
        #expect(fixture.projectRecord.manageGitExclude)

        let successfulDisable = ProjectBindingService.confirmGitExcludePolicyChange(
            disablePreview,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(successfulDisable == .applied)
        #expect(!fixture.projectRecord.manageGitExclude)
        let disabledMarker = try String(
            contentsOf: fixture.gitExcludeURL(),
            encoding: .utf8
        )
        #expect(!disabledMarker.contains(GitExcludeService.beginMarker))
    }

    @Test @MainActor
    func repositoryWideRemovalCoversEveryStoredProjectSharingTheCommonDirectory() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        _ = try fixture.enableGitExclude()
        try fixture.runGit([
            "-C", fixture.projectRoot.path, "config", "user.name", "Skills Manager Tests",
        ])
        try fixture.runGit([
            "-C", fixture.projectRoot.path, "config", "user.email", "tests@example.invalid",
        ])
        try fixture.runGit([
            "-C", fixture.projectRoot.path, "commit", "--allow-empty", "-m", "fixture",
        ])

        let skill = try fixture.makeSkill(name: "Shared worktree skill")
        let collection = try fixture.makeCollection(skills: [skill])
        let mainBinding = fixture.makeBinding(collection: collection)
        let mainIntent = ProjectBindingIntentSnapshot(mainBinding)
        let mainPreview = try ProjectBindingService.bindingConfirmationPreview(
            intent: mainIntent,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        _ = try ProjectBindingService.confirmBindingAndExecute(
            mainPreview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )

        let linkedRoot = fixture.root.appendingPathComponent("linked")
        try fixture.runGit([
            "-C", fixture.projectRoot.path,
            "worktree", "add", "-b", "linked-fixture", linkedRoot.path,
        ])
        let linkedSnapshot = try BoundProjectSupport.inspectNewRoot(
            at: linkedRoot,
            existingProjects: [fixture.projectRecord]
        ).get()
        let linkedProject = linkedSnapshot.makeRecord(manageGitExclude: true)
        let linkedBinding = ProjectCollectionBindingRecord(
            projectID: linkedProject.id,
            collectionID: collection.id,
            destinationIDs: [fixture.destinationID]
        )
        fixture.context.insert(linkedProject)
        fixture.context.insert(linkedBinding)
        try fixture.context.save()

        let preview = try ProjectBindingService.gitExcludePolicyPreview(
            projectID: fixture.projectRecord.id,
            enabled: false,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(Set(preview.change.affectedProjectIDs) == Set([
            fixture.projectRecord.id,
            linkedProject.id,
        ]))
        #expect(Set(preview.change.affectedBindingIDs) == Set([
            mainIntent.id,
            linkedBinding.id,
        ]))
        #expect(Set(preview.change.affectedWorktreePaths) == Set([
            fixture.projectRoot.path,
            linkedRoot.path,
        ]))
        #expect(Set(try #require(preview.probe.edit).affectedWorktreePaths) == Set([
            fixture.projectRoot.path,
            linkedRoot.path,
        ]))

        let failed = ProjectBindingService.confirmGitExcludePolicyChange(
            preview,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home"),
            hooks: ProjectBindingExecutionHooks(
                gitExcludeHooks: GitExcludeServiceHooks(beforeAtomicRename: { _, _ in
                    throw InjectedProjectBindingFailure(label: "shared marker removal")
                })
            )
        )
        guard case .failed = failed else {
            Issue.record("The injected repository-wide removal must fail")
            return
        }
        #expect(fixture.projectRecord.manageGitExclude)
        #expect(linkedProject.manageGitExclude)

        #expect(ProjectBindingService.confirmGitExcludePolicyChange(
            preview,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        ) == .applied)
        #expect(!fixture.projectRecord.manageGitExclude)
        #expect(!linkedProject.manageGitExclude)
        let markerAfterRemoval = try String(
            contentsOf: fixture.gitExcludeURL(),
            encoding: .utf8
        )
        #expect(!markerAfterRemoval.contains(GitExcludeService.beginMarker))
    }

    @Test @MainActor
    func repositoryWideRemovalFailsClosedWhenARegisteredProjectCannotBeValidated() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        _ = try fixture.enableGitExclude()
        try fixture.runGit([
            "-C", fixture.projectRoot.path, "config", "user.name", "Skills Manager Tests",
        ])
        try fixture.runGit([
            "-C", fixture.projectRoot.path, "config", "user.email", "tests@example.invalid",
        ])
        try fixture.runGit([
            "-C", fixture.projectRoot.path, "commit", "--allow-empty", "-m", "fixture",
        ])
        let skill = try fixture.makeSkill(name: "Unavailable worktree")
        let collection = try fixture.makeCollection(skills: [skill])
        let mainBinding = fixture.makeBinding(collection: collection)
        let mainPreview = try ProjectBindingService.bindingConfirmationPreview(
            intent: ProjectBindingIntentSnapshot(mainBinding),
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        _ = try ProjectBindingService.confirmBindingAndExecute(
            mainPreview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )

        let linkedRoot = fixture.root.appendingPathComponent("unavailable-linked")
        try fixture.runGit([
            "-C", fixture.projectRoot.path,
            "worktree", "add", "-b", "unavailable-linked-fixture", linkedRoot.path,
        ])
        let linkedSnapshot = try BoundProjectSupport.inspectNewRoot(
            at: linkedRoot,
            existingProjects: [fixture.projectRecord]
        ).get()
        let linkedProject = linkedSnapshot.makeRecord(manageGitExclude: true)
        let linkedBinding = ProjectCollectionBindingRecord(
            projectID: linkedProject.id,
            collectionID: collection.id,
            destinationIDs: [fixture.destinationID]
        )
        fixture.context.insert(linkedProject)
        fixture.context.insert(linkedBinding)
        try fixture.context.save()
        try FileManager.default.removeItem(at: linkedRoot)

        let preview = try ProjectBindingService.gitExcludePolicyPreview(
            projectID: fixture.projectRecord.id,
            enabled: false,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        guard case .gitUnavailable = preview.probe.state else {
            Issue.record("An incomplete repository scope must block marker removal")
            return
        }
        let result = ProjectBindingService.confirmGitExcludePolicyChange(
            preview,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        guard case .skipped(.gitUnavailable) = result else {
            Issue.record("An inaccessible registered Project must fail closed")
            return
        }
        #expect(fixture.projectRecord.manageGitExclude)
        #expect(linkedProject.manageGitExclude)
        let marker = try String(contentsOf: fixture.gitExcludeURL(), encoding: .utf8)
        #expect(marker.contains(GitExcludeService.beginMarker))
    }

    @Test @MainActor
    func repositoryWideRemovalRejectsAWorktreeSetChangedAfterPreview() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        _ = try fixture.enableGitExclude()
        try fixture.runGit([
            "-C", fixture.projectRoot.path, "config", "user.name", "Skills Manager Tests",
        ])
        try fixture.runGit([
            "-C", fixture.projectRoot.path, "config", "user.email", "tests@example.invalid",
        ])
        try fixture.runGit([
            "-C", fixture.projectRoot.path, "commit", "--allow-empty", "-m", "fixture",
        ])
        let skill = try fixture.makeSkill(name: "Worktree race")
        let collection = try fixture.makeCollection(skills: [skill])
        let binding = fixture.makeBinding(collection: collection)
        let intent = ProjectBindingIntentSnapshot(binding)
        let bindPreview = try ProjectBindingService.bindingConfirmationPreview(
            intent: intent,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        _ = try ProjectBindingService.confirmBindingAndExecute(
            bindPreview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        let policyPreview = try ProjectBindingService.gitExcludePolicyPreview(
            projectID: fixture.projectRecord.id,
            enabled: false,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        let linkedRoot = fixture.root.appendingPathComponent("late-linked")
        var hookError: Error?
        let result = ProjectBindingService.confirmGitExcludePolicyChange(
            policyPreview,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home"),
            hooks: ProjectBindingExecutionHooks(beforeGitExcludeRevalidation: { _ in
                do {
                    try fixture.runGit([
                        "-C", fixture.projectRoot.path,
                        "worktree", "add", "-b", "late-linked-fixture", linkedRoot.path,
                    ])
                } catch {
                    hookError = error
                }
            })
        )
        #expect(hookError == nil)
        #expect(result == .skipped(.needsApply))
        #expect(fixture.projectRecord.manageGitExclude)
        let markerAfterRace = try String(
            contentsOf: fixture.gitExcludeURL(),
            encoding: .utf8
        )
        #expect(markerAfterRace.contains(GitExcludeService.beginMarker))

        let blockedReapply = try ProjectBindingService.currentBindingChangeSet(
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        guard case let .sharedWorktreePolicyBlocked(paths) = blockedReapply
            .gitExcludeProbes.first?.state else {
            Issue.record("Reapply must retain the blocked shared-worktree probe")
            return
        }
        let blockedReport = fixture.execute(blockedReapply, skills: { [skill] })
        #expect(blockedReport.gitExcludeResults.count == 1)
        #expect(blockedReport.gitExcludeResults.first?.edit == nil)
        #expect(blockedReport.gitExcludeResults.first?.result == .skipped(
            .sharedWorktreePolicyBlocked(paths)
        ))
    }

    @Test @MainActor
    func turningOffProjectPolicyDoesNotRequireARepositoryToExistYet() throws {
        let fixture = try ProjectBindingExecutionFixture()
        defer { fixture.cleanup() }
        fixture.projectRecord.manageGitExclude = true
        try fixture.context.save()

        let preview = try ProjectBindingService.gitExcludePolicyPreview(
            projectID: fixture.projectRecord.id,
            enabled: false,
            modelContext: fixture.context,
            skills: [],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(preview.probe.state == .notGitRepository)
        #expect(ProjectBindingService.confirmGitExcludePolicyChange(
            preview,
            modelContext: fixture.context,
            skills: [],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        ) == .applied)
        #expect(!fixture.projectRecord.manageGitExclude)
    }
}
