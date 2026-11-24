import Foundation
import SwiftData

/// How a harness gets a Collection's Skills.
enum NativeHarnessMode: String, Codable, Sendable {
    /// Symlinks in the harness's skills directory (2.1 behaviour, the default).
    case mount
    /// An entry in the harness's own config that points at `~/.skills-manager`.
    case native
}

/// Per-harness native-route settings. One row per harness ID, enforced in code.
/// A missing row means `mount`, so 2.1 users see no change on upgrade.
@Model
final class NativeHarnessSettingsRecord {
    var harnessID: String
    var mode: String = NativeHarnessMode.mount.rawValue
    /// Set by `prepare()`. A change shows a re-verify advisory.
    var lastObservedVersion: String?
    /// Amp only. `nil` means Skills Manager never touched the key.
    var disableGlobalAgentsSkills: Bool?
    /// Amp only. `nil` means Skills Manager never touched the key.
    var disableClaudeCodeSkills: Bool?

    init(harnessID: String, mode: NativeHarnessMode = .mount) {
        self.harnessID = harnessID
        self.mode = mode.rawValue
    }

    var harnessMode: NativeHarnessMode {
        NativeHarnessMode(rawValue: mode) ?? .mount
    }

    /// The mode of `harnessID`, `mount` when there is no row.
    static func mode(of harnessID: String, in records: [NativeHarnessSettingsRecord]) -> NativeHarnessMode {
        records.first { $0.harnessID == harnessID }?.harnessMode ?? .mount
    }
}

enum NativeConfigScope: Equatable, Hashable, Sendable {
    case global
    case project(id: UUID, root: URL)

    var storageName: String {
        switch self {
        case .global: "global"
        case .project: "project"
        }
    }

    var projectID: UUID? {
        if case let .project(id, _) = self { return id }
        return nil
    }
}

enum ManagedConfigEntryKind: String, Codable, Sendable {
    /// A key inside an object, e.g. `enabledPlugins.<slug>@skills-manager`.
    case objectKey
    /// A string element of an array, e.g. Pi `packages`, OpenCode `skills`.
    case arrayElement
    /// One item of a separator-joined path list, e.g. Amp `amp.skills.path`.
    case pathListItem
}

/// One config entry Skills Manager wrote. Removal is allowed only for an entry recorded here
/// whose file still holds `writtenValue` (plan §1.3).
struct ManagedConfigEntry: Equatable, Hashable, Sendable {
    var id: UUID
    var harnessID: String
    var scope: String
    var projectID: UUID?
    var collectionID: UUID
    var filePath: String
    var entryKind: ManagedConfigEntryKind
    var keyPath: [String]
    var writtenValue: String
    var createdAt: Date
}

/// Ledger row. Created only after a successful write; deleted only after a successful
/// removal or by Force Forget.
@Model
final class ManagedConfigEntryRecord {
    @Attribute(.unique) var id: UUID
    var harnessID: String
    var scope: String
    var projectID: UUID?
    var collectionID: UUID
    var filePath: String
    var entryKind: String
    var keyPath: [String]
    var writtenValue: String
    var createdAt: Date

    init(_ entry: ManagedConfigEntry) {
        id = entry.id
        harnessID = entry.harnessID
        scope = entry.scope
        projectID = entry.projectID
        collectionID = entry.collectionID
        filePath = entry.filePath
        entryKind = entry.entryKind.rawValue
        keyPath = entry.keyPath
        writtenValue = entry.writtenValue
        createdAt = entry.createdAt
    }

    var entry: ManagedConfigEntry? {
        guard let kind = ManagedConfigEntryKind(rawValue: entryKind) else { return nil }
        return ManagedConfigEntry(
            id: id,
            harnessID: harnessID,
            scope: scope,
            projectID: projectID,
            collectionID: collectionID,
            filePath: filePath,
            entryKind: kind,
            keyPath: keyPath,
            writtenValue: writtenValue,
            createdAt: createdAt
        )
    }
}
