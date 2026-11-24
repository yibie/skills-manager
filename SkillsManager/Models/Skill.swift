import Foundation
import SwiftData

// Persistent record for local metadata (stars, install state)
@Model
final class SkillRecord {
    @Attribute(.unique) var skillID: String  // derived from source + name
    var isStarred: Bool
    var installState: String  // "notInstalled", "installed", "trial"
    var installedAt: Date?
    var notes: String?

    init(skillID: String, isStarred: Bool = false, installState: String = "notInstalled") {
        self.skillID = skillID
        self.isStarred = isStarred
        self.installState = installState
    }
}

extension SkillRecord {
    @MainActor
    static func recordForStarWrite(for skill: Skill, in modelContext: ModelContext) -> SkillRecord {
        let persistenceID = skill.persistenceID
        let stableDescriptor = FetchDescriptor<SkillRecord>(
            predicate: #Predicate { $0.skillID == persistenceID }
        )
        if let record = try? modelContext.fetch(stableDescriptor).first {
            return record
        }

        let legacyID = skill.id
        if legacyID != persistenceID {
            let legacyDescriptor = FetchDescriptor<SkillRecord>(
                predicate: #Predicate { $0.skillID == legacyID }
            )
            if let record = try? modelContext.fetch(legacyDescriptor).first {
                record.skillID = persistenceID
                return record
            }
        }

        let record = SkillRecord(
            skillID: persistenceID,
            installState: skill.installState.rawValue
        )
        modelContext.insert(record)
        return record
    }
}

// In-memory skill representation (not persisted via SwiftData, built from file scanning)
struct Skill: Identifiable, Hashable, Sendable {
    let id: String              // unique: "{source}:{name}"
    var name: String
    var displayName: String
    var baseDescription: String
    var baseDescriptionLocale: String
    var localizedDescription: String?
    var source: SkillSource
    var version: String?
    var filePath: URL           // primary file (SKILL.md)
    var directoryPath: URL      // skill directory
    /// Path to the canonical .agents/skills/<name>/ directory, if known.
    /// Nil for skills that were not installed via the universal symlink mechanism.
    var canonicalPath: URL? = nil
    /// Which managed root holds `canonicalPath`. Nil when the Skill is not managed there.
    var storeRoot: SkillStoreRoot? = nil
    var provenance: SkillProvenance = .manual
    var compatibleAgents: [String]
    var tags: [String]
    var markdownContent: String // raw SKILL.md content
    var frontmatter: [String: String] // parsed YAML frontmatter

    // Merged from SkillRecord
    var isStarred: Bool = false
    var installState: InstallState = .installed

    var description: String {
        localizedDescription ?? baseDescription
    }

    var isDescriptionTranslated: Bool {
        guard let localizedDescription else { return false }
        return localizedDescription != baseDescription
    }

    var canMoveToTrash: Bool {
        provenance.provider == .manual && canonicalPath == nil
    }

    var canUpdate: Bool {
        provenance.sourceURL != nil
    }

    var isDedicatedDirectory: Bool {
        filePath.lastPathComponent == "SKILL.md"
            && filePath.deletingLastPathComponent().standardizedFileURL.path
                == directoryPath.standardizedFileURL.path
    }

    var trashTargetURL: URL {
        isDedicatedDirectory ? directoryPath.standardizedFileURL : filePath.standardizedFileURL
    }

    var persistenceID: String {
        if let sourceURL = provenance.trustedGitHubRepoIdentity,
           let skillID = provenance.skillID?.trimmingCharacters(in: .whitespacesAndNewlines),
           !skillID.isEmpty {
            return "github:\(sourceURL):\(skillID)"
        }

        let url = isDedicatedDirectory ? directoryPath : filePath
        return "path:\(url.resolvingSymlinksInPath().standardizedFileURL.path)"
    }
}

/// The managed root a Skill's real directory lives in.
enum SkillStoreRoot: String, Hashable, Sendable {
    /// `~/.skills-manager/library/skills`. New installs go here.
    case library
    /// `~/.config/agents/skills`. Installs from before 2.2 stay and update here.
    case canonical

    var displayName: String {
        switch self {
        case .library: "Library"
        case .canonical: "Canonical"
        }
    }
}

enum SkillManagementProvider: String, Codable, Hashable, Sendable {
    case skillsManager
    case skillsCLI
    case manual
    case plugin
    case openClaw

    var displayName: String {
        switch self {
        case .skillsManager: "Skills Manager"
        case .skillsCLI: "Skills CLI"
        case .manual: "External"
        case .plugin: "Plugin"
        case .openClaw: "OpenClaw"
        }
    }
}

struct SkillProvenance: Codable, Hashable, Sendable {
    var provider: SkillManagementProvider
    var sourceURL: URL?
    var skillID: String?
    var sourceRef: String? = nil

    static let manual = SkillProvenance(provider: .manual, sourceURL: nil, skillID: nil)

    var trustedGitHubRepoIdentity: String? {
        guard let sourceURL else { return nil }
        return DiscoverLibraryMatcher.canonicalGitHubRepoIdentity(sourceURL)
    }
}

enum SkillSource: Hashable, Codable, Sendable {
    case local           // user-created in ~/.claude/skills/
    case openClaw(root: String)
    case plugin(pluginSource: String, pluginName: String)  // scanned from local plugin cache
    case symlinked       // symlinked from another location
    case projectLocal(projectURL: URL)
}

enum InstallState: String, Codable, CaseIterable, Sendable {
    case notInstalled
    case installed
    case trial
}
