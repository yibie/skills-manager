import Foundation
import SwiftData
import Testing
@testable import SkillsManager

private struct InjectedLifecycleFailure: Error, LocalizedError {
    var errorDescription: String? { "Injected lifecycle failure" }
}

@MainActor
private final class ProjectBindingLifecycleFixture {
    let root: URL
    let projectRoot: URL
    let libraryRoot: URL
    let context: ModelContext
    let project: BoundProjectRecord
    let compatibility: ProjectBindingCompatibility
    let destinationID = "agents-project-skills"

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("project-binding-lifecycle-\(UUID().uuidString)")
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
        project = snapshot.makeRecord(manageGitExclude: false)
        context.insert(project)
        try context.save()
        compatibility = try ProjectBindingCompatibility.loadBundled()
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func makeSkill(
        _ name: String,
        identityLeaf: String? = nil,
        canonicalLeaf: String? = nil
    ) throws -> Skill {
        let leaf = identityLeaf ?? SymlinkInstaller.sanitize(name)
        let canonical = libraryRoot.appendingPathComponent(canonicalLeaf ?? leaf)
        try FileManager.default.createDirectory(at: canonical, withIntermediateDirectories: true)
        try "# \(name)".write(
            to: canonical.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
        let origin = root.appendingPathComponent("origin/\(leaf)")
        return Skill(
            id: "local:\(leaf)",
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

    func makeCollection(
        _ skills: [Skill],
        name: String = "Project tools"
    ) throws -> CollectionRecord {
        let collection = CollectionRecord(
            name: name,
            memberSkillIDs: skills.map(\.persistenceID)
        )
        context.insert(collection)
        try context.save()
        return collection
    }

    func bind(_ collection: CollectionRecord, skills: [Skill]) throws -> UUID {
        let intent = ProjectBindingIntentSnapshot(
            id: UUID(),
            projectID: project.id,
            collectionID: collection.id,
            destinationIDs: [destinationID]
        )
        let preview = try ProjectBindingService.bindingConfirmationPreview(
            intent: intent,
            modelContext: context,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: libraryRoot,
            homeURL: root.appendingPathComponent("home")
        )
        let report = try ProjectBindingService.confirmBindingAndExecute(
            preview,
            modelContext: context,
            skills: { skills },
            compatibility: compatibility,
            canonicalLibraryURL: libraryRoot,
            homeURL: root.appendingPathComponent("home")
        )
        #expect(report.failed.isEmpty)
        #expect(report.skipped.isEmpty)
        return intent.id
    }

    func memberPreview(
        _ collection: CollectionRecord,
        desired: [String],
        skills: [Skill]
    ) throws -> ProjectCollectionMemberChangePreview {
        try ProjectBindingService.collectionMemberChangePreview(
            collectionID: collection.id,
            desiredMemberSkillIDs: desired,
            modelContext: context,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: libraryRoot,
            homeURL: root.appendingPathComponent("home")
        )
    }

    func collectionDeletionPreview(
        _ collection: CollectionRecord,
        skills: [Skill]
    ) throws -> ProjectCollectionDeletionPreview {
        try ProjectBindingService.collectionDeletionPreview(
            collectionID: collection.id,
            modelContext: context,
            skills: skills,
            compatibility: compatibility,
            canonicalLibraryURL: libraryRoot,
            homeURL: root.appendingPathComponent("home")
        )
    }

    func ledgers() throws -> [ManagedProjectLinkRecord] {
        try context.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
    }

    func bindings() throws -> [ProjectCollectionBindingRecord] {
        try context.fetch(FetchDescriptor<ProjectCollectionBindingRecord>())
    }
}

struct ProjectBindingLifecycleTests {
    @Test @MainActor
    func memberLaterChangesOnlyIntentAndLeavesDerivedReapplyWork() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Review")
        let collection = try fixture.makeCollection([])
        _ = try fixture.bind(collection, skills: [skill])
        let unrelatedRoot = fixture.root.appendingPathComponent("unrelated-project")
        try FileManager.default.createDirectory(
            at: unrelatedRoot,
            withIntermediateDirectories: true
        )
        let unrelated = try BoundProjectSupport.inspectNewRoot(at: unrelatedRoot)
            .get().makeRecord(manageGitExclude: true)
        fixture.context.insert(unrelated)
        try fixture.context.save()
        let preview = try fixture.memberPreview(
            collection,
            desired: [skill.persistenceID],
            skills: [skill]
        )
        #expect(preview.affectedProjectIDs == [fixture.project.id])
        #expect(preview.changeSet.linksToCreate.count == 1)
        #expect(
            Set(preview.changeSet.gitExcludeProbes.map(\.projectID))
                == Set([fixture.project.id])
        )

        let result = try ProjectBindingService.confirmCollectionMemberChange(
            preview,
            choice: .later,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )

        #expect(result.saved)
        #expect(result.executionReport == nil)
        #expect(collection.memberSkillIDs == [skill.persistenceID])
        #expect(try fixture.ledgers().isEmpty)
        let fresh = try ProjectBindingService.reapplyAllPreview(
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(fresh.changeSet.linksToCreate.count == 1)
    }

    @Test @MainActor
    func memberApplyPersistsIntentBeforeCreatingLinks() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Deploy")
        let collection = try fixture.makeCollection([])
        _ = try fixture.bind(collection, skills: [skill])
        let preview = try fixture.memberPreview(
            collection,
            desired: [skill.persistenceID],
            skills: [skill]
        )
        var sawSavedIntent = false
        var hooks = ProjectBindingExecutionHooks()
        hooks.beforeFilesystemMutation = { _ in
            sawSavedIntent = collection.memberSkillIDs == [skill.persistenceID]
        }
        let result = try ProjectBindingService.confirmCollectionMemberChange(
            preview,
            choice: .apply,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home"),
            hooks: hooks
        )
        #expect(sawSavedIntent)
        #expect(result.executionReport?.failed.isEmpty == true)
        #expect(try fixture.ledgers().count == 1)
    }

    @Test @MainActor
    func memberPreviewRejectsANewUnpreviewedBindingBeforeSaving() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Concurrent")
        let collection = try fixture.makeCollection([])
        _ = try fixture.bind(collection, skills: [skill])
        let preview = try fixture.memberPreview(
            collection,
            desired: [skill.persistenceID],
            skills: [skill]
        )
        fixture.context.insert(ProjectCollectionBindingRecord(
            projectID: fixture.project.id,
            collectionID: collection.id,
            destinationIDs: [fixture.destinationID]
        ))
        try fixture.context.save()

        #expect(throws: ProjectBindingExecutionError.self) {
            _ = try ProjectBindingService.confirmCollectionMemberChange(
                preview,
                choice: .apply,
                modelContext: fixture.context,
                skills: { [skill] },
                compatibility: fixture.compatibility,
                canonicalLibraryURL: fixture.libraryRoot,
                homeURL: fixture.root.appendingPathComponent("home")
            )
        }
        #expect(collection.memberSkillIDs.isEmpty)
        #expect(try fixture.ledgers().isEmpty)
    }

    @Test @MainActor
    func collectionDeletionKeepsSharedLinkUntilTheLastBinding() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Shared")
        let first = try fixture.makeCollection([skill], name: "First")
        let second = try fixture.makeCollection([skill], name: "Second")
        _ = try fixture.bind(first, skills: [skill])
        _ = try fixture.bind(second, skills: [skill])
        let linkPath = try #require(fixture.ledgers().first).linkPath

        let firstPreview = try fixture.collectionDeletionPreview(first, skills: [skill])
        #expect(firstPreview.removal.changeSet.linksToRemove.isEmpty)
        let firstResult = try ProjectBindingService.confirmCollectionDeletion(
            firstPreview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(firstResult.finalization == .finalized)
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: URL(fileURLWithPath: linkPath), fileManager: .default) != .missing)
        #expect(try fixture.ledgers().count == 1)

        let secondPreview = try fixture.collectionDeletionPreview(second, skills: [skill])
        #expect(secondPreview.removal.changeSet.linksToRemove.count == 1)
        let secondResult = try ProjectBindingService.confirmCollectionDeletion(
            secondPreview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(secondResult.finalization == .finalized)
        #expect(ProjectBindingDiskSnapshot.inspectObject(at: URL(fileURLWithPath: linkPath), fileManager: .default) == .missing)
        #expect(try fixture.ledgers().isEmpty)
        #expect(try fixture.bindings().isEmpty)
    }

    @Test @MainActor
    func cleanupFailureRetainsCollectionAndBindingForRetry() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Keep Intent")
        let collection = try fixture.makeCollection([skill])
        _ = try fixture.bind(collection, skills: [skill])
        let preview = try fixture.collectionDeletionPreview(collection, skills: [skill])
        var hooks = ProjectBindingExecutionHooks()
        hooks.beforeFilesystemMutation = { operation in
            try? FileManager.default.removeItem(atPath: operation.linkPath)
            FileManager.default.createFile(atPath: operation.linkPath, contents: Data("external".utf8))
        }
        let result = try ProjectBindingService.confirmCollectionDeletion(
            preview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home"),
            hooks: hooks
        )
        #expect(result.finalization == .blocked)
        #expect(try fixture.bindings().count == 1)
        #expect(try fixture.context.fetch(FetchDescriptor<CollectionRecord>()).contains {
            $0.id == collection.id
        })
    }

    @Test @MainActor
    func terminalCollectionSaveFailureRetainsIntentAfterDiskCleanup() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Retry Terminal Save")
        let collection = try fixture.makeCollection([skill])
        _ = try fixture.bind(collection, skills: [skill])
        let preview = try fixture.collectionDeletionPreview(collection, skills: [skill])
        var hooks = ProjectBindingExecutionHooks()
        hooks.saveModelContext = { context, point in
            if point == .deleteCollection(collection.id) {
                throw InjectedLifecycleFailure()
            }
            try context.save()
        }

        #expect(throws: InjectedLifecycleFailure.self) {
            _ = try ProjectBindingService.confirmCollectionDeletion(
                preview,
                modelContext: fixture.context,
                skills: { [skill] },
                compatibility: fixture.compatibility,
                canonicalLibraryURL: fixture.libraryRoot,
                homeURL: fixture.root.appendingPathComponent("home"),
                hooks: hooks
            )
        }
        #expect(try fixture.bindings().count == 1)
        #expect(try fixture.ledgers().isEmpty)
        #expect(try fixture.context.fetch(FetchDescriptor<CollectionRecord>()).contains {
            $0.id == collection.id
        })
        let reapply = try ProjectBindingService.reapplyAllPreview(
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(reapply.changeSet.linksToCreate.count == 1)
    }

    @Test @MainActor
    func missingProjectRequiresForceForgetAndLeavesDurableDebt() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Offline")
        let collection = try fixture.makeCollection([skill])
        _ = try fixture.bind(collection, skills: [skill])
        let ledgerID = try #require(fixture.ledgers().first).id
        try FileManager.default.removeItem(at: fixture.projectRoot)
        let preview = try fixture.collectionDeletionPreview(collection, skills: [skill])

        let result = try ProjectBindingService.confirmCollectionDeletion(
            preview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(result.finalization == .blocked)

        try ProjectBindingService.forceForgetBindings(
            preview.removal,
            deletingCollection: preview,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        let debt = try #require(fixture.ledgers().first { $0.id == ledgerID })
        #expect(debt.typedCleanupState == .unresolved)
        #expect(try fixture.bindings().isEmpty)
    }

    @Test @MainActor
    func libraryDeletionCleansProjectsThenCommitsMemberRemoval() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Delete Me")
        let collection = try fixture.makeCollection([skill])
        _ = try fixture.bind(collection, skills: [skill])
        let preview = try ProjectBindingService.librarySkillDeletionPreview(
            skill: skill,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        let cleanup = try ProjectBindingService.confirmLibrarySkillProjectCleanup(
            preview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(cleanup.finalization == .finalized)
        #expect(try fixture.ledgers().isEmpty)
        try ProjectBindingService.commitLibrarySkillDeletionMembership(
            preview,
            leavingUnresolvedLinks: false,
            modelContext: fixture.context
        )
        #expect(collection.memberSkillIDs.isEmpty)
        #expect(FileManager.default.fileExists(atPath: try #require(skill.canonicalPath).path))
    }

    @Test @MainActor
    func deleteAnywayRemovesIntentButKeepsChangedLinkAsDebt() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Changed")
        let collection = try fixture.makeCollection([skill])
        _ = try fixture.bind(collection, skills: [skill])
        let ledger = try #require(fixture.ledgers().first)
        try FileManager.default.removeItem(atPath: ledger.linkPath)
        try FileManager.default.createSymbolicLink(
            atPath: ledger.linkPath,
            withDestinationPath: fixture.root.appendingPathComponent("external").path
        )
        let preview = try ProjectBindingService.librarySkillDeletionPreview(
            skill: skill,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        let cleanup = try ProjectBindingService.confirmLibrarySkillProjectCleanup(
            preview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(cleanup.finalization == .blocked)
        try ProjectBindingService.commitLibrarySkillDeletionMembership(
            preview,
            leavingUnresolvedLinks: true,
            modelContext: fixture.context
        )
        #expect(collection.memberSkillIDs.isEmpty)
        #expect(try #require(fixture.ledgers().first).typedCleanupState == .unresolved)
        #expect(ProjectBindingDiskSnapshot.inspectObject(
            at: URL(fileURLWithPath: ledger.linkPath),
            fileManager: .default
        ) != .missing)
    }

    @Test @MainActor
    func retryAndDismissDebtRemainExactAndExplicit() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Debt")
        let collection = try fixture.makeCollection([skill])
        _ = try fixture.bind(collection, skills: [skill])
        let ledger = try #require(fixture.ledgers().first)
        ledger.cleanupState = ManagedProjectLinkCleanupState.unresolved.rawValue
        try fixture.context.save()

        let retryPreview = try ProjectBindingService.unresolvedDebtPreview(
            ledgerIDs: [ledger.id],
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        let retry = try ProjectBindingService.retryUnresolvedDebt(
            retryPreview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(retry.finalization == .finalized)
        #expect(try #require(fixture.ledgers().first).typedCleanupState == .active)

        let current = try #require(fixture.ledgers().first)
        current.cleanupState = ManagedProjectLinkCleanupState.unresolved.rawValue
        try fixture.context.save()
        let dismissPreview = try ProjectBindingService.unresolvedDebtPreview(
            ledgerIDs: [current.id],
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        let linkPath = current.linkPath
        let before = ProjectBindingDiskSnapshot.inspectObject(
            at: URL(fileURLWithPath: linkPath),
            fileManager: .default
        )
        try ProjectBindingService.dismissUnresolvedDebt(
            dismissPreview,
            modelContext: fixture.context
        )
        #expect(try fixture.ledgers().isEmpty)
        #expect(ProjectBindingDiskSnapshot.inspectObject(
            at: URL(fileURLWithPath: linkPath),
            fileManager: .default
        ) == before)
    }

    @Test @MainActor
    func blockedDebtRetryNeverPersistsAnActiveLedger() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Offline Debt")
        let collection = try fixture.makeCollection([skill])
        _ = try fixture.bind(collection, skills: [skill])
        let ledger = try #require(fixture.ledgers().first)
        ledger.cleanupState = ManagedProjectLinkCleanupState.unresolved.rawValue
        try fixture.context.save()
        try FileManager.default.removeItem(at: fixture.projectRoot)
        let preview = try ProjectBindingService.unresolvedDebtPreview(
            ledgerIDs: [ledger.id],
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        var hooks = ProjectBindingExecutionHooks()
        hooks.saveModelContext = { context, point in
            if case .retryDebt = point {
                throw InjectedLifecycleFailure()
            }
            try context.save()
        }

        let result = try ProjectBindingService.retryUnresolvedDebt(
            preview,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home"),
            hooks: hooks
        )
        #expect(result.finalization == .blocked)
        #expect(try #require(fixture.ledgers().first).typedCleanupState == .unresolved)
    }

    @Test @MainActor
    func reapplyAndCleanStaleNeverCrossOperationClasses() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let expected = try fixture.makeSkill("Expected")
        let stale = try fixture.makeSkill("Stale")
        let collection = try fixture.makeCollection([expected])
        _ = try fixture.bind(collection, skills: [expected, stale])
        let expectedLedger = try #require(fixture.ledgers().first)
        try FileManager.default.removeItem(atPath: expectedLedger.linkPath)
        fixture.context.delete(expectedLedger)

        let stalePath = fixture.projectRoot
            .appendingPathComponent(".agents/skills")
            .appendingPathComponent(SymlinkInstaller.sanitize(stale.name)).path
        try FileManager.default.createSymbolicLink(
            atPath: stalePath,
            withDestinationPath: try #require(stale.canonicalPath).path
        )
        fixture.context.insert(ManagedProjectLinkRecord(
            projectID: fixture.project.id,
            destinationID: fixture.destinationID,
            skillID: stale.persistenceID,
            linkPath: stalePath,
            lastWrittenTargetPath: try #require(stale.canonicalPath).path
        ))
        try fixture.context.save()

        let reapply = try ProjectBindingService.reapplyAllPreview(
            modelContext: fixture.context,
            skills: [expected, stale],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        let clean = try ProjectBindingService.cleanStaleLinksPreview(
            modelContext: fixture.context,
            skills: [expected, stale],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(reapply.changeSet.linksToCreate.count == 1)
        #expect(reapply.changeSet.linksToRemove.isEmpty)
        #expect(clean.changeSet.linksToCreate.isEmpty)
        #expect(clean.changeSet.linksToRetarget.isEmpty)
        #expect(clean.changeSet.linksToRemove.count == 1)
    }

    @Test @MainActor
    func collectionDeletionRejectsANewBindingBeforeDeletingAnyIntent() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Late Binding")
        let collection = try fixture.makeCollection([skill])
        _ = try fixture.bind(collection, skills: [skill])
        let preview = try fixture.collectionDeletionPreview(collection, skills: [skill])
        fixture.context.insert(ProjectCollectionBindingRecord(
            projectID: fixture.project.id,
            collectionID: collection.id,
            destinationIDs: [fixture.destinationID]
        ))
        try fixture.context.save()

        #expect(throws: ProjectBindingExecutionError.self) {
            _ = try ProjectBindingService.confirmCollectionDeletion(
                preview,
                modelContext: fixture.context,
                skills: { [skill] },
                compatibility: fixture.compatibility,
                canonicalLibraryURL: fixture.libraryRoot,
                homeURL: fixture.root.appendingPathComponent("home")
            )
        }
        #expect(try fixture.bindings().count == 2)
        #expect(try fixture.context.fetch(FetchDescriptor<CollectionRecord>()).contains {
            $0.id == collection.id
        })
    }

    @Test @MainActor
    func forceForgetValidatesCollectionBeforeMutatingLedgersOrBindings() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Stale Force")
        let collection = try fixture.makeCollection([skill])
        _ = try fixture.bind(collection, skills: [skill])
        let ledger = try #require(fixture.ledgers().first)
        let preview = try fixture.collectionDeletionPreview(collection, skills: [skill])
        collection.name = "Changed after preview"
        try fixture.context.save()

        #expect(throws: ProjectBindingExecutionError.self) {
            try ProjectBindingService.forceForgetBindings(
                preview.removal,
                deletingCollection: preview,
                modelContext: fixture.context,
                skills: [skill],
                compatibility: fixture.compatibility,
                canonicalLibraryURL: fixture.libraryRoot,
                homeURL: fixture.root.appendingPathComponent("home")
            )
        }
        #expect(try fixture.bindings().count == 1)
        #expect(try #require(fixture.ledgers().first { $0.id == ledger.id })
            .typedCleanupState == .active)
    }

    @Test @MainActor
    func libraryDeletionRejectsANewBindingBeforeProjectCleanup() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Library Race")
        let collection = try fixture.makeCollection([skill])
        _ = try fixture.bind(collection, skills: [skill])
        let preview = try ProjectBindingService.librarySkillDeletionPreview(
            skill: skill,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        fixture.context.insert(ProjectCollectionBindingRecord(
            projectID: fixture.project.id,
            collectionID: collection.id,
            destinationIDs: [fixture.destinationID]
        ))
        try fixture.context.save()

        #expect(throws: ProjectBindingExecutionError.self) {
            _ = try ProjectBindingService.confirmLibrarySkillProjectCleanup(
                preview,
                modelContext: fixture.context,
                skills: { [skill] },
                compatibility: fixture.compatibility,
                canonicalLibraryURL: fixture.libraryRoot,
                homeURL: fixture.root.appendingPathComponent("home")
            )
        }
        #expect(try fixture.bindings().count == 2)
        #expect(try fixture.ledgers().count == 1)
    }

    @Test @MainActor
    func libraryDeletionIncludesLedgerLeftByMemberLater() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Deferred Cleanup")
        let collection = try fixture.makeCollection([skill])
        _ = try fixture.bind(collection, skills: [skill])
        let memberPreview = try fixture.memberPreview(
            collection,
            desired: [],
            skills: [skill]
        )
        _ = try ProjectBindingService.confirmCollectionMemberChange(
            memberPreview,
            choice: .later,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(collection.memberSkillIDs.isEmpty)
        #expect(try fixture.ledgers().count == 1)

        let deletion = try ProjectBindingService.librarySkillDeletionPreview(
            skill: skill,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(deletion.affectedCollectionIDs.isEmpty)
        #expect(deletion.affectedProjectIDs == [fixture.project.id])
        #expect(deletion.affectedLedgers.count == 1)
        #expect(deletion.changeSet.linksToRemove.count == 1)

        let cleanup = try ProjectBindingService.confirmLibrarySkillProjectCleanup(
            deletion,
            modelContext: fixture.context,
            skills: { [skill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(cleanup.finalization == .finalized)
        #expect(try fixture.ledgers().isEmpty)
    }

    @Test @MainActor
    func libraryMembershipRestoreValidatesEveryCollectionBeforeMutatingAny() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Atomic Restore")
        let first = try fixture.makeCollection([skill], name: "First")
        let second = try fixture.makeCollection([skill], name: "Second")
        let preview = try ProjectBindingService.librarySkillDeletionPreview(
            skill: skill,
            modelContext: fixture.context,
            skills: [skill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        try ProjectBindingService.commitLibrarySkillDeletionMembership(
            preview,
            leavingUnresolvedLinks: false,
            modelContext: fixture.context
        )
        second.memberSkillIDs = ["external-change"]
        try fixture.context.save()

        #expect(throws: ProjectBindingExecutionError.self) {
            try ProjectBindingService.restoreLibrarySkillDeletionMembership(
                preview,
                modelContext: fixture.context
            )
        }
        #expect(first.memberSkillIDs.isEmpty)
        #expect(second.memberSkillIDs == ["external-change"])
    }

    @Test
    func freshGitExcludeDriftKeepsLifecycleInAttentionState() {
        let projectID = UUID()
        let remaining = ProjectBindingChangeSet(
            linksToCreate: [],
            linksToRemove: [],
            linksToRetarget: [],
            excludeEntriesToAdd: [],
            excludeEntriesToRemove: [],
            conflicts: [],
            unavailableProjects: [],
            unresolvedOwnedLinks: [],
            readerOutcomes: [],
            gitExcludeProbes: [GitExcludeProbe(
                projectID: projectID,
                state: .needsApply,
                currentEntries: [],
                desiredEntries: ["/.agents/skills/example"],
                edit: nil
            )]
        )
        let report = ProjectBindingExecutionReport(
            succeeded: [],
            skipped: [],
            failed: [],
            gitExcludeResults: [],
            postExecutionChangeSet: remaining,
            postExecutionProbeFailure: nil
        )

        #expect(ProjectBindingService.lifecycleExecutionNeedsAttention(report))
    }

    @Test @MainActor
    func memberPreviewRejectsBindingContentChangedUnderTheSameID() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let skill = try fixture.makeSkill("Binding Mutation")
        let collection = try fixture.makeCollection([])
        let bindingID = try fixture.bind(collection, skills: [skill])
        let preview = try fixture.memberPreview(
            collection,
            desired: [skill.persistenceID],
            skills: [skill]
        )
        let binding = try #require(try fixture.bindings().first { $0.id == bindingID })
        binding.destinationIDs = ["changed-destination"]
        try fixture.context.save()

        #expect(throws: ProjectBindingExecutionError.self) {
            _ = try ProjectBindingService.confirmCollectionMemberChange(
                preview,
                choice: .apply,
                modelContext: fixture.context,
                skills: { [skill] },
                compatibility: fixture.compatibility,
                canonicalLibraryURL: fixture.libraryRoot,
                homeURL: fixture.root.appendingPathComponent("home")
            )
        }
        #expect(collection.memberSkillIDs.isEmpty)
    }

    @Test @MainActor
    func dismissDebtValidatesEveryRecordBeforeDeletingAny() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let firstSkill = try fixture.makeSkill("First Debt")
        let secondSkill = try fixture.makeSkill("Second Debt")
        let collection = try fixture.makeCollection([firstSkill, secondSkill])
        _ = try fixture.bind(collection, skills: [firstSkill, secondSkill])
        for ledger in try fixture.ledgers() {
            ledger.cleanupState = ManagedProjectLinkCleanupState.unresolved.rawValue
        }
        try fixture.context.save()
        let preview = try ProjectBindingService.unresolvedDebtPreview(
            ledgerIDs: try fixture.ledgers().map(\.id),
            modelContext: fixture.context,
            skills: [firstSkill, secondSkill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        let staleID = try #require(preview.ledgers.last).id
        let stale = try #require(try fixture.ledgers().first { $0.id == staleID })
        stale.lastWrittenTargetPath = fixture.root.appendingPathComponent("changed").path
        try fixture.context.save()

        #expect(throws: ProjectBindingExecutionError.self) {
            try ProjectBindingService.dismissUnresolvedDebt(
                preview,
                modelContext: fixture.context
            )
        }
        try fixture.context.save()
        #expect(try fixture.ledgers().count == 2)
    }

    @Test @MainActor
    func memberRemovalRetargetsAResolvedSameNameConflict() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let firstSkill = try fixture.makeSkill(
            "Deploy",
            identityLeaf: "deploy-a",
            canonicalLeaf: "canonical-a"
        )
        let secondSkill = try fixture.makeSkill(
            "DEPLOY!",
            identityLeaf: "deploy-b",
            canonicalLeaf: "canonical-b"
        )
        let first = try fixture.makeCollection([firstSkill], name: "First")
        let second = try fixture.makeCollection([secondSkill], name: "Second")
        _ = try fixture.bind(first, skills: [firstSkill, secondSkill])
        _ = try fixture.bind(second, skills: [firstSkill, secondSkill])

        let preview = try fixture.memberPreview(
            first,
            desired: [],
            skills: [firstSkill, secondSkill]
        )
        #expect(preview.changeSet.linksToRetarget.count == 1)
        let result = try ProjectBindingService.confirmCollectionMemberChange(
            preview,
            choice: .apply,
            modelContext: fixture.context,
            skills: { [firstSkill, secondSkill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(result.executionReport.map {
            !ProjectBindingService.lifecycleExecutionNeedsAttention($0)
        } == true)
        let ledger = try #require(fixture.ledgers().first)
        let secondCanonicalPath = try #require(secondSkill.canonicalPath).path
        #expect(ledger.skillID == secondSkill.persistenceID)
        #expect(ledger.lastWrittenTargetPath == secondCanonicalPath)
    }

    @Test @MainActor
    func libraryDeletionRetargetsAResolvedSameNameConflictBeforeMembershipRemoval() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let firstSkill = try fixture.makeSkill(
            "Review",
            identityLeaf: "review-a",
            canonicalLeaf: "canonical-review-a"
        )
        let secondSkill = try fixture.makeSkill(
            "REVIEW!",
            identityLeaf: "review-b",
            canonicalLeaf: "canonical-review-b"
        )
        let first = try fixture.makeCollection([firstSkill], name: "First")
        let second = try fixture.makeCollection([secondSkill], name: "Second")
        _ = try fixture.bind(first, skills: [firstSkill, secondSkill])
        _ = try fixture.bind(second, skills: [firstSkill, secondSkill])

        let preview = try ProjectBindingService.librarySkillDeletionPreview(
            skill: firstSkill,
            modelContext: fixture.context,
            skills: [firstSkill, secondSkill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(preview.changeSet.linksToRetarget.count == 1)
        let cleanup = try ProjectBindingService.confirmLibrarySkillProjectCleanup(
            preview,
            modelContext: fixture.context,
            skills: { [firstSkill, secondSkill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(cleanup.finalization == .finalized)
        try ProjectBindingService.commitLibrarySkillDeletionMembership(
            preview,
            leavingUnresolvedLinks: false,
            modelContext: fixture.context
        )
        #expect(first.memberSkillIDs.isEmpty)
        #expect(second.memberSkillIDs == [secondSkill.persistenceID])
        let ledger = try #require(fixture.ledgers().first)
        let secondCanonicalPath = try #require(secondSkill.canonicalPath).path
        #expect(ledger.skillID == secondSkill.persistenceID)
        #expect(ledger.lastWrittenTargetPath == secondCanonicalPath)
    }

    @Test @MainActor
    func retryingAPartiallyCompletedUnbindCanFinalizeFromFreshState() throws {
        let fixture = try ProjectBindingLifecycleFixture()
        let firstSkill = try fixture.makeSkill("Partial First")
        let secondSkill = try fixture.makeSkill("Partial Second")
        let collection = try fixture.makeCollection([firstSkill, secondSkill])
        let bindingID = try fixture.bind(collection, skills: [firstSkill, secondSkill])
        let preview = try ProjectBindingService.bindingRemovalPreview(
            bindingIDs: [bindingID],
            modelContext: fixture.context,
            skills: [firstSkill, secondSkill],
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        let blockedPath = try #require(preview.changeSet.linksToRemove.last).linkPath
        let blockedLedger = try #require(try fixture.ledgers().first {
            $0.linkPath == blockedPath
        })
        var hooks = ProjectBindingExecutionHooks()
        hooks.beforeFilesystemMutation = { operation in
            guard operation.linkPath == blockedPath else { return }
            try? FileManager.default.removeItem(atPath: operation.linkPath)
            FileManager.default.createFile(
                atPath: operation.linkPath,
                contents: Data("external".utf8)
            )
        }
        let firstAttempt = try ProjectBindingService.confirmBindingRemoval(
            preview,
            modelContext: fixture.context,
            skills: { [firstSkill, secondSkill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home"),
            hooks: hooks
        )
        #expect(firstAttempt.finalization == .blocked)
        #expect(try fixture.bindings().count == 1)
        #expect(try fixture.ledgers().count == 1)

        try FileManager.default.removeItem(atPath: blockedPath)
        try FileManager.default.createSymbolicLink(
            atPath: blockedPath,
            withDestinationPath: blockedLedger.lastWrittenTargetPath
        )
        let retry = try ProjectBindingService.confirmBindingRemoval(
            preview,
            modelContext: fixture.context,
            skills: { [firstSkill, secondSkill] },
            compatibility: fixture.compatibility,
            canonicalLibraryURL: fixture.libraryRoot,
            homeURL: fixture.root.appendingPathComponent("home")
        )
        #expect(retry.finalization == .finalized)
        #expect(try fixture.bindings().isEmpty)
        #expect(try fixture.ledgers().isEmpty)
    }
}
