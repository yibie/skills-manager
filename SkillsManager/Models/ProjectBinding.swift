import Foundation
import SwiftData

enum SkillsManagerSchema {
    static var current: Schema {
        Schema([
            SkillRecord.self,
            CollectionRecord.self,
            BoundProjectRecord.self,
            ProjectCollectionBindingRecord.self,
            ManagedProjectLinkRecord.self,
            NativeHarnessSettingsRecord.self,
            ManagedConfigEntryRecord.self,
        ])
    }
}

enum ManagedProjectLinkCleanupState: String, Codable, CaseIterable, Sendable {
    case active
    case unresolved
}

@Model
final class BoundProjectRecord {
    @Attribute(.unique) var id: UUID
    var path: String
    var volumeIdentifier: String?
    var fileResourceIdentifier: String?
    var manageGitExclude: Bool
    var createdAt: Date
    /// Native config facts no ledger row can hold, because they outlive any one Collection:
    /// `file:<path>` (Skills Manager created this config file, so it may Git-exclude it) and
    /// `key:<path>` (Skills Manager created the Amp project path key, so it may remove it).
    var nativeConfigMarkers: [String] = []

    init(
        id: UUID = UUID(),
        path: String,
        volumeIdentifier: String? = nil,
        fileResourceIdentifier: String? = nil,
        manageGitExclude: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.path = path
        self.volumeIdentifier = volumeIdentifier
        self.fileResourceIdentifier = fileResourceIdentifier
        self.manageGitExclude = manageGitExclude
        self.createdAt = createdAt
    }
}

@Model
final class ProjectCollectionBindingRecord {
    @Attribute(.unique) var id: UUID
    var projectID: UUID
    var collectionID: UUID
    var destinationIDs: [String]
    var createdAt: Date

    init(
        id: UUID = UUID(),
        projectID: UUID,
        collectionID: UUID,
        destinationIDs: [String],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.projectID = projectID
        self.collectionID = collectionID
        var seen = Set<String>()
        self.destinationIDs = destinationIDs.filter { seen.insert($0).inserted }
        self.createdAt = createdAt
    }
}

@Model
final class ManagedProjectLinkRecord {
    @Attribute(.unique) var id: UUID
    var projectID: UUID
    var destinationID: String
    var skillID: String
    var linkPath: String
    var lastWrittenTargetPath: String
    var cleanupState: String
    var createdAt: Date

    init(
        id: UUID = UUID(),
        projectID: UUID,
        destinationID: String,
        skillID: String,
        linkPath: String,
        lastWrittenTargetPath: String,
        cleanupState: ManagedProjectLinkCleanupState = .active,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.projectID = projectID
        self.destinationID = destinationID
        self.skillID = skillID
        self.linkPath = linkPath
        self.lastWrittenTargetPath = lastWrittenTargetPath
        self.cleanupState = cleanupState.rawValue
        self.createdAt = createdAt
    }

    var typedCleanupState: ManagedProjectLinkCleanupState? {
        ManagedProjectLinkCleanupState(rawValue: cleanupState)
    }
}
