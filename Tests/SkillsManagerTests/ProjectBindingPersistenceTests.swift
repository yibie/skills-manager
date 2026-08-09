import Foundation
import SwiftData
import Testing
@testable import SkillsManager

struct ProjectBindingPersistenceTests {
    @MainActor
    private func makeContext(storeURL: URL) throws -> ModelContext {
        let schema = SkillsManagerSchema.current
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration("SkillsManager", schema: schema, url: storeURL)]
        )
        return ModelContext(container)
    }

    @Test @MainActor
    func projectIntentAndManagedLinkLedgerRoundTripWithoutImplicitCascades() throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("project-binding-persistence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let storeURL = temporaryDirectory.appendingPathComponent("SkillsManager.sqlite")
        let projectID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let firstBindingID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let secondBindingID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let firstCollectionID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
        let secondCollectionID = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!

        do {
            let context = try makeContext(storeURL: storeURL)
            context.insert(CollectionRecord(id: secondCollectionID, name: "Binding lifecycle fixture"))
            context.insert(BoundProjectRecord(
                id: projectID,
                path: "/Volumes/Work/project",
                volumeIdentifier: "data:dm9sdW1l",
                fileResourceIdentifier: "data:ZmlsZQ==",
                manageGitExclude: true,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000)
            ))
            context.insert(ProjectCollectionBindingRecord(
                id: firstBindingID,
                projectID: projectID,
                collectionID: firstCollectionID,
                destinationIDs: ["claude-project", "claude-project"],
                createdAt: Date(timeIntervalSince1970: 1_700_000_001)
            ))
            context.insert(ProjectCollectionBindingRecord(
                id: secondBindingID,
                projectID: projectID,
                collectionID: secondCollectionID,
                destinationIDs: ["codex-project"],
                createdAt: Date(timeIntervalSince1970: 1_700_000_002)
            ))
            context.insert(ManagedProjectLinkRecord(
                id: UUID(uuidString: "66666666-6666-6666-6666-666666666666")!,
                projectID: projectID,
                destinationID: "claude-project",
                skillID: "legacy:review",
                linkPath: "/Volumes/Work/project/.claude/skills/review",
                lastWrittenTargetPath: "/Users/released-user/.agents/skills/review",
                cleanupState: .unresolved,
                createdAt: Date(timeIntervalSince1970: 1_700_000_003)
            ))
            try context.save()
        }

        do {
            let context = try makeContext(storeURL: storeURL)
            let projects = try context.fetch(FetchDescriptor<BoundProjectRecord>())
            #expect(projects.count == 1)
            #expect(projects[0].id == projectID)
            #expect(projects[0].path == "/Volumes/Work/project")
            #expect(projects[0].volumeIdentifier == "data:dm9sdW1l")
            #expect(projects[0].fileResourceIdentifier == "data:ZmlsZQ==")
            #expect(projects[0].manageGitExclude)

            var bindings = try context.fetch(FetchDescriptor<ProjectCollectionBindingRecord>())
            #expect(bindings.count == 2)
            #expect(Set(bindings.flatMap(\.destinationIDs)) == ["claude-project", "codex-project"])
            #expect(bindings.first { $0.id == firstBindingID }?.destinationIDs == ["claude-project"])

            let links = try context.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
            #expect(links.count == 1)
            #expect(links[0].projectID == projectID)
            #expect(links[0].skillID == "legacy:review")
            #expect(links[0].cleanupState == "unresolved")
            #expect(links[0].typedCleanupState == .unresolved)

            links[0].cleanupState = "future-state"
            #expect(links[0].typedCleanupState == nil)

            let firstBinding = try #require(bindings.first { $0.id == firstBindingID })
            context.delete(firstBinding)
            try context.save()

            bindings = try context.fetch(FetchDescriptor<ProjectCollectionBindingRecord>())
            #expect(bindings.map(\.id) == [secondBindingID])
            #expect(try context.fetch(FetchDescriptor<BoundProjectRecord>()).count == 1)
            #expect(try context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).count == 1)

            context.delete(projects[0])
            let collection = try #require(context.fetch(FetchDescriptor<CollectionRecord>()).first {
                $0.id == secondCollectionID
            })
            context.delete(collection)
            try context.save()

            #expect(try context.fetch(FetchDescriptor<ProjectCollectionBindingRecord>()).map(\.id) == [secondBindingID])
            #expect(try context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).count == 1)
        }

        do {
            let context = try makeContext(storeURL: storeURL)
            let bindings = try context.fetch(FetchDescriptor<ProjectCollectionBindingRecord>())
            let links = try context.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
            #expect(bindings.map(\.id) == [secondBindingID])
            #expect(try context.fetch(FetchDescriptor<BoundProjectRecord>()).isEmpty)
            #expect(try context.fetch(FetchDescriptor<CollectionRecord>()).isEmpty)
            #expect(links.count == 1)
            #expect(links[0].projectID == projectID)
            #expect(links[0].typedCleanupState == nil)
        }
    }
}
