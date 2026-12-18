import Foundation
import SwiftData

// 分组:用户自定义的技能集合 + 装载意图(希望挂载到哪些 agent)。
// 磁盘是挂载状态的真相;mountedAgentIDs 只记意图,供 reconcile 对比。
@Model
final class CollectionRecord {
    @Attribute(.unique) var id: UUID
    var name: String
    var sortOrder: Int
    var memberSkillIDs: [String]      // Skill.persistenceID; legacy skill.id reads remain compatible
    var mountedAgentIDs: [String]     // AgentRegistry id(装载意图)
    /// Directory and plugin name under `~/.skills-manager/collections/`. Set once, never changed.
    /// Empty only for rows from before 3.0 until the launch backfill runs.
    var slug: String = ""

    init(
        id: UUID = UUID(),
        name: String,
        sortOrder: Int = 0,
        memberSkillIDs: [String] = [],
        mountedAgentIDs: [String] = [],
        slug: String = ""
    ) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
        self.memberSkillIDs = memberSkillIDs
        self.mountedAgentIDs = mountedAgentIDs
        self.slug = slug
    }
}

/// Collection slugs: `sm-` plus a hex prefix of the record ID, unique across all records.
enum CollectionSlug {
    static let minimumHexLength = 8

    /// `^sm-[a-z0-9-]{1,40}$`. Every path built from a slug is checked against this first.
    static func isValid(_ slug: String) -> Bool {
        guard slug.hasPrefix("sm-") else { return false }
        let body = slug.dropFirst(3)
        guard (1...40).contains(body.count) else { return false }
        return body.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    /// The shortest default slug for `id` that is not in `taken`, starting at 8 hex characters.
    static func unique(for id: UUID, taken: Set<String>) -> String {
        let hex = id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        for length in minimumHexLength...hex.count {
            let candidate = "sm-" + hex.prefix(length)
            if !taken.contains(candidate) { return candidate }
        }
        // 32 hex characters is the whole UUID; a collision there means a duplicate ID.
        return "sm-" + hex
    }

    /// Gives every record with an empty slug its default, in ID order. Non-empty slugs never change.
    /// Returns the number of records changed.
    @discardableResult
    static func assignMissing(_ records: [CollectionRecord]) -> Int {
        var taken = Set(records.map(\.slug).filter { !$0.isEmpty })
        var changed = 0
        for record in records.sorted(by: { $0.id.uuidString < $1.id.uuidString }) where record.slug.isEmpty {
            let slug = unique(for: record.id, taken: taken)
            record.slug = slug
            taken.insert(slug)
            changed += 1
        }
        return changed
    }

    /// Launch backfill for stores written before 3.0.
    @MainActor
    static func backfill(in context: ModelContext) throws {
        let records = try context.fetch(FetchDescriptor<CollectionRecord>())
        if assignMissing(records) > 0 {
            try context.save()
        }
    }
}
