import CryptoKit
import Foundation
import SwiftData
import Testing
@testable import SkillsManager

struct UpgradeCompatibilityTests {
    private struct Manifest: Decodable {
        struct Release: Decodable {
            let tag: String
            let commitSHA: String
            let appVersion: String
            let build: String
        }

        struct Store: Decodable {
            let file: String
            let sha256: String
            let walCheckpointed: Bool
        }

        struct SourceFile: Decodable {
            let path: String
            let sha256: String
        }

        struct Expected: Decodable {
            struct Skill: Decodable {
                let skillID: String
                let isStarred: Bool
                let installState: String
                let installedAtUnixSeconds: Double?
                let notes: String?
            }

            struct Collection: Decodable {
                let id: UUID
                let name: String
                let sortOrder: Int
                let memberSkillIDs: [String]
                let mountedAgentIDs: [String]
                let projectPaths: [String]
            }

            let skills: [Skill]
            let collections: [Collection]
        }

        let schemaVersion: Int
        let release: Release
        let sourceFiles: [SourceFile]
        let store: Store
        let expected: Expected
    }

    private static let releaseCommit = "79e1d278674608054637f225cdbb65cc017f5308"

    private var fixtureDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Upgrade/v2.0.0", isDirectory: true)
    }

    private func loadManifest() throws -> Manifest {
        let data = try Data(contentsOf: fixtureDirectory.appendingPathComponent("manifest.json"))
        return try JSONDecoder().decode(Manifest.self, from: data)
    }

    private func sha256(of url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    @MainActor
    private func makeCurrentContext(storeURL: URL) throws -> ModelContext {
        let currentSchema = SkillsManagerSchema.current
        let container = try ModelContainer(
            for: currentSchema,
            configurations: [
                ModelConfiguration("SkillsManager", schema: currentSchema, url: storeURL),
            ]
        )
        return ModelContext(container)
    }

    @MainActor
    private func verifyReleasedRows(in context: ModelContext, expected: Manifest.Expected) throws {
        let skills = try context.fetch(FetchDescriptor<SkillRecord>()).sorted { $0.skillID < $1.skillID }
        let expectedSkills = expected.skills.sorted { $0.skillID < $1.skillID }
        #expect(skills.count == expectedSkills.count)

        for (skill, expectedSkill) in zip(skills, expectedSkills) {
            #expect(skill.skillID == expectedSkill.skillID)
            #expect(skill.isStarred == expectedSkill.isStarred)
            #expect(skill.installState == expectedSkill.installState)
            #expect(skill.notes == expectedSkill.notes)
            if let expectedTimestamp = expectedSkill.installedAtUnixSeconds {
                #expect(skill.installedAt != nil)
                if let installedAt = skill.installedAt {
                    #expect(abs(installedAt.timeIntervalSince1970 - expectedTimestamp) < 0.001)
                }
            } else {
                #expect(skill.installedAt == nil)
            }
        }

        let collections = try context.fetch(FetchDescriptor<CollectionRecord>()).sorted { $0.id.uuidString < $1.id.uuidString }
        let expectedCollections = expected.collections.sorted { $0.id.uuidString < $1.id.uuidString }
        #expect(collections.count == expectedCollections.count)

        for (collection, expectedCollection) in zip(collections, expectedCollections) {
            #expect(collection.id == expectedCollection.id)
            #expect(collection.name == expectedCollection.name)
            #expect(collection.sortOrder == expectedCollection.sortOrder)
            #expect(collection.memberSkillIDs == expectedCollection.memberSkillIDs)
            #expect(collection.mountedAgentIDs == expectedCollection.mountedAgentIDs)
        }
    }

    @Test @MainActor
    func releasedV2StoreOpensWithCurrentSchemaAndSurvivesRoundTrip() throws {
        let manifest = try loadManifest()
        #expect(manifest.release.tag == "v2.0.0")
        #expect(manifest.release.commitSHA == Self.releaseCommit)
        #expect(manifest.release.appVersion == "2.0.0")
        #expect(manifest.release.build == "200")
        #expect(manifest.schemaVersion == 1)
        #expect(manifest.store.walCheckpointed)

        let sourceHashes = Dictionary(uniqueKeysWithValues: manifest.sourceFiles.map { ($0.path, $0.sha256) })
        #expect(sourceHashes == [
            "SkillsManager/Models/Skill.swift": "b709ee6ff42808a0f77423d382daf170c18be5ae67918cf75f5206f314a4db5b",
            "SkillsManager/Models/Collection.swift": "2d4e4e8f4336f33260e9ff1be5a0265584516479fc2f95ba24d141f716d72e35",
        ])

        let review = try #require(manifest.expected.skills.first { $0.skillID == "legacy:review" })
        #expect(review.isStarred)
        #expect(review.installState == "trial")
        #expect(review.installedAtUnixSeconds == 1_700_000_000)
        #expect(review.notes == "Persisted by the released v2.0.0 schema")

        let format = try #require(manifest.expected.skills.first { $0.skillID == "legacy:format" })
        #expect(!format.isStarred)
        #expect(format.installState == "installed")

        let releasedCollection = try #require(manifest.expected.collections.first)
        #expect(releasedCollection.id == UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
        #expect(releasedCollection.memberSkillIDs == ["legacy:review", "legacy:format"])
        #expect(releasedCollection.mountedAgentIDs == ["claude-code", "codex"])
        #expect(releasedCollection.projectPaths == ["/Users/released-user/Projects/legacy-binding-placeholder"])

        let releasedStore = fixtureDirectory.appendingPathComponent(manifest.store.file)
        #expect(try sha256(of: releasedStore) == manifest.store.sha256)

        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("skills-manager-v2-upgrade-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let storeURL = temporaryDirectory.appendingPathComponent(manifest.store.file)
        try FileManager.default.copyItem(at: releasedStore, to: storeURL)
        let projectID = UUID(uuidString: "77777777-7777-7777-7777-777777777777")!

        do {
            let context = try makeCurrentContext(storeURL: storeURL)
            try verifyReleasedRows(in: context, expected: manifest.expected)
            #expect(try context.fetch(FetchDescriptor<BoundProjectRecord>()).isEmpty)
            #expect(try context.fetch(FetchDescriptor<ProjectCollectionBindingRecord>()).isEmpty)
            #expect(try context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).isEmpty)

            context.insert(SkillRecord(skillID: "upgrade:round-trip", installState: "installed"))
            context.insert(CollectionRecord(
                id: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
                name: "Upgrade round trip"
            ))
            context.insert(BoundProjectRecord(
                id: projectID,
                path: "/tmp/upgraded-project",
                volumeIdentifier: "data:dXBncmFkZS12b2x1bWU=",
                fileResourceIdentifier: "data:dXBncmFkZS1maWxl",
                manageGitExclude: true
            ))
            context.insert(ProjectCollectionBindingRecord(
                projectID: projectID,
                collectionID: manifest.expected.collections[0].id,
                destinationIDs: ["claude-project"]
            ))
            context.insert(ManagedProjectLinkRecord(
                projectID: projectID,
                destinationID: "claude-project",
                skillID: "legacy:review",
                linkPath: "/tmp/upgraded-project/.claude/skills/review",
                lastWrittenTargetPath: "/tmp/library/review"
            ))
            try context.save()
        }

        do {
            let context = try makeCurrentContext(storeURL: storeURL)
            let skills = try context.fetch(FetchDescriptor<SkillRecord>())
            let collections = try context.fetch(FetchDescriptor<CollectionRecord>())
            #expect(skills.contains { $0.skillID == "upgrade:round-trip" })
            #expect(collections.contains { $0.name == "Upgrade round trip" })
            let project = try #require(context.fetch(FetchDescriptor<BoundProjectRecord>()).first)
            #expect(project.id == projectID)
            #expect(project.path == "/tmp/upgraded-project")
            #expect(project.manageGitExclude)
            let binding = try #require(context.fetch(FetchDescriptor<ProjectCollectionBindingRecord>()).first)
            #expect(binding.projectID == projectID)
            #expect(binding.collectionID == manifest.expected.collections[0].id)
            #expect(binding.destinationIDs == ["claude-project"])
            let link = try #require(context.fetch(FetchDescriptor<ManagedProjectLinkRecord>()).first)
            #expect(link.projectID == projectID)
            #expect(link.destinationID == "claude-project")
            #expect(link.skillID == "legacy:review")
            #expect(link.linkPath == "/tmp/upgraded-project/.claude/skills/review")
            #expect(link.lastWrittenTargetPath == "/tmp/library/review")
            #expect(link.typedCleanupState == .active)

            let releasedSkillIDs = Set(manifest.expected.skills.map(\.skillID))
            #expect(Set(skills.map(\.skillID)).isSuperset(of: releasedSkillIDs))
            let releasedCollectionIDs = Set(manifest.expected.collections.map(\.id))
            #expect(Set(collections.map(\.id)).isSuperset(of: releasedCollectionIDs))
            for expectedSkill in manifest.expected.skills {
                let skill = try #require(skills.first { $0.skillID == expectedSkill.skillID })
                #expect(skill.isStarred == expectedSkill.isStarred)
                #expect(skill.installState == expectedSkill.installState)
                #expect(skill.notes == expectedSkill.notes)
            }
            for expectedCollection in manifest.expected.collections {
                let collection = try #require(collections.first { $0.id == expectedCollection.id })
                #expect(collection.name == expectedCollection.name)
                #expect(collection.sortOrder == expectedCollection.sortOrder)
                #expect(collection.memberSkillIDs == expectedCollection.memberSkillIDs)
                #expect(collection.mountedAgentIDs == expectedCollection.mountedAgentIDs)
            }
        }
    }

    /// No v2.1 release store exists as a fixture, so the v2.0.0 store stands in for "a store
    /// written before 3.0": both lack the slug column.
    @Test @MainActor
    func preSlugStoreGetsSlugsOnceAndKeepsThemAcrossReopen() throws {
        let manifest = try loadManifest()
        let releasedStore = fixtureDirectory.appendingPathComponent(manifest.store.file)
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("skills-manager-slug-backfill-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let storeURL = temporaryDirectory.appendingPathComponent(manifest.store.file)
        try FileManager.default.copyItem(at: releasedStore, to: storeURL)

        var assigned: [UUID: String] = [:]
        do {
            let context = try makeCurrentContext(storeURL: storeURL)
            let before = try context.fetch(FetchDescriptor<CollectionRecord>())
            #expect(!before.isEmpty)
            #expect(before.allSatisfy { $0.slug.isEmpty })

            try CollectionSlug.backfill(in: context)

            let after = try context.fetch(FetchDescriptor<CollectionRecord>())
            #expect(after.allSatisfy { CollectionSlug.isValid($0.slug) })
            #expect(Set(after.map(\.slug)).count == after.count)
            assigned = Dictionary(uniqueKeysWithValues: after.map { ($0.id, $0.slug) })
            let released = try #require(after.first { $0.id == manifest.expected.collections[0].id })
            #expect(released.slug == "sm-11111111")
        }

        do {
            let context = try makeCurrentContext(storeURL: storeURL)
            let reopened = try context.fetch(FetchDescriptor<CollectionRecord>())
            #expect(Dictionary(uniqueKeysWithValues: reopened.map { ($0.id, $0.slug) }) == assigned)
            #expect(CollectionSlug.assignMissing(reopened) == 0)
            try verifyReleasedRows(in: context, expected: manifest.expected)
        }
    }
}
