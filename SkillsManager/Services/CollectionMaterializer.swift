import Foundation

/// Writes each Collection as a directory harnesses can load:
///
/// ```text
/// <root>/.claude-plugin/marketplace.json
/// <root>/collections/<slug>/skills/<name> -> ../../../library/skills/<dir>
/// <root>/collections/<slug>/.claude-plugin/plugin.json
/// <root>/collections/<slug>/package.json
/// ```
///
/// Member links are owned by Skills Manager when they point into this root's library.
/// Any other entry in `skills/` is reported and never touched.
struct CollectionMaterializer: Sendable {
    /// `~/.skills-manager`. Required: tests pass a temp root, the app passes the real one.
    let root: URL

    init(root: URL) {
        self.root = root.standardizedFileURL
    }

    var librarySkillsDirectory: URL { root.appendingPathComponent("library/skills", isDirectory: true) }
    var collectionsDirectory: URL { root.appendingPathComponent("collections", isDirectory: true) }
    var marketplaceFile: URL { root.appendingPathComponent(".claude-plugin/marketplace.json") }

    static let pluginVersion = "1.0.0"
    static let managedBy = "skills-manager"
    static let authorName = "Skills Manager"

    func collectionDirectory(slug: String) throws -> URL {
        guard CollectionSlug.isValid(slug) else { throw MaterializerError.invalidSlug(slug) }
        return collectionsDirectory.appendingPathComponent(slug, isDirectory: true)
    }

    // MARK: - Materialize

    /// Brings `collections/<slug>/` in line with `members`, then rewrites the marketplace.
    @discardableResult
    func materialize(slug: String, name: String, members: [Skill]) throws -> MaterializeReport {
        let fm = FileManager.default
        let directory = try collectionDirectory(slug: slug)
        let skillsDirectory = directory.appendingPathComponent("skills", isDirectory: true)
        try fm.createDirectory(at: skillsDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(
            at: directory.appendingPathComponent(".claude-plugin", isDirectory: true),
            withIntermediateDirectories: true
        )

        // Marker files first: if a link step fails below, the directory is still recognisably
        // ours, so writeMarketplace and removeCollection can handle it.
        try writeIfChanged(
            Self.json([
                "name": slug,
                "version": Self.pluginVersion,
                "description": name,
                "author": ["name": Self.authorName],
                "metadata": ["managed-by": Self.managedBy],
            ]),
            to: directory.appendingPathComponent(".claude-plugin/plugin.json")
        )
        try writeIfChanged(
            Self.json([
                "name": slug,
                "version": Self.pluginVersion,
                "description": name,
                "pi": ["skills": ["./skills"]],
                "skillsManager": ["managed": true],
            ]),
            to: directory.appendingPathComponent("package.json")
        )
        var report = MaterializeReport()
        let desired = desiredLinks(for: members, report: &report)

        // Existing entries: remove owned links that are stale, keep correct ones, report the rest.
        // Occupancy is compared case-insensitively: the default APFS volume is.
        var occupied: Set<String> = []
        let entries = Self.listing(skillsDirectory)
        for entryName in entries {
            let entry = skillsDirectory.appendingPathComponent(entryName)
            guard let rawTarget = try? fm.destinationOfSymbolicLink(atPath: entry.path),
                  let ownedDirectoryName = ownedLibraryDirectoryName(rawTarget: rawTarget, link: entry)
            else {
                report.foreignEntries.append(entryName)
                occupied.insert(entryName.lowercased())
                continue
            }
            if let wanted = desired[entryName], wanted.directoryName == ownedDirectoryName {
                occupied.insert(entryName.lowercased())
                report.unchanged.append(entryName)
            } else {
                do {
                    try fm.removeItem(at: entry)
                    report.removed.append(entryName)
                } catch {
                    occupied.insert(entryName.lowercased())
                    report.failed.append(entryName)
                }
            }
        }

        let foreign = Set(report.foreignEntries.map { $0.lowercased() })
        for linkName in desired.keys.sorted() {
            guard let wanted = desired[linkName] else { continue }
            if foreign.contains(linkName.lowercased()) {
                report.refused.append(.init(skillID: wanted.skillID, linkName: linkName, reason: .occupiedByForeignEntry))
                continue
            }
            guard !occupied.contains(linkName.lowercased()) else { continue }
            do {
                try fm.createSymbolicLink(
                    atPath: skillsDirectory.appendingPathComponent(linkName).path,
                    withDestinationPath: "../../../library/skills/\(wanted.directoryName)"
                )
                report.added.append(linkName)
            } catch {
                report.failed.append(linkName)
            }
        }

        try writeMarketplace()
        return report
    }

    private struct DesiredLink {
        let skillID: String
        let directoryName: String
    }

    private func desiredLinks(for members: [Skill], report: inout MaterializeReport) -> [String: DesiredLink] {
        let library = librarySkillsDirectory.resolvingSymlinksInPath().standardizedFileURL
        var candidates: [String: [DesiredLink]] = [:]
        for skill in members {
            let linkName = SymlinkInstaller.sanitize(skill.name)
            guard let canonical = skill.canonicalPath else {
                report.refused.append(.init(skillID: skill.persistenceID, linkName: linkName, reason: .outsideLibrary))
                continue
            }
            let resolved = canonical.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.deletingLastPathComponent() == library,
                  FileManager.default.fileExists(atPath: resolved.appendingPathComponent("SKILL.md").path)
            else {
                report.refused.append(.init(skillID: skill.persistenceID, linkName: linkName, reason: .outsideLibrary))
                continue
            }
            let link = DesiredLink(skillID: skill.persistenceID, directoryName: resolved.lastPathComponent)
            if !(candidates[linkName]?.contains { $0.directoryName == link.directoryName } ?? false) {
                candidates[linkName, default: []].append(link)
            }
        }

        var desired: [String: DesiredLink] = [:]
        for (linkName, links) in candidates {
            if links.count == 1 {
                desired[linkName] = links[0]
            } else {
                // Same link name, different sources: neither wins (2.1 collision rule).
                for link in links {
                    report.refused.append(.init(skillID: link.skillID, linkName: linkName, reason: .nameCollision))
                }
            }
        }
        report.refused.sort { ($0.linkName, $0.skillID) < ($1.linkName, $1.skillID) }
        return desired
    }

    /// The members `materialize` would refuse (outside the library, or a link-name collision).
    /// Reads only; writes nothing.
    func refusals(for members: [Skill]) -> [MaterializeReport.Refusal] {
        var report = MaterializeReport()
        _ = desiredLinks(for: members, report: &report)
        return report.refused
    }

    /// The library directory a link points at, when it points directly into this root's library.
    /// Works for dangling links too: only the parent directory is resolved.
    private func ownedLibraryDirectoryName(rawTarget: String, link: URL) -> String? {
        let target = rawTarget.hasPrefix("/")
            ? URL(fileURLWithPath: rawTarget)
            : link.deletingLastPathComponent().appendingPathComponent(rawTarget)
        let standardized = target.standardizedFileURL
        let parent = standardized.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        guard parent == librarySkillsDirectory.resolvingSymlinksInPath().standardizedFileURL else { return nil }
        return standardized.lastPathComponent
    }

    // MARK: - Marketplace

    /// Rewrites `marketplace.json` as a whole from the managed Collection directories on disk.
    func writeMarketplace() throws {
        let fm = FileManager.default
        var plugins: [[String: Any]] = []
        let slugs = ((try? fm.contentsOfDirectory(atPath: collectionsDirectory.path)) ?? []).sorted()
        for slug in slugs where CollectionSlug.isValid(slug) {
            let directory = collectionsDirectory.appendingPathComponent(slug)
            guard isManagedCollectionDirectory(directory) else { continue }
            let pluginFile = directory.appendingPathComponent(".claude-plugin/plugin.json")
            let description = (try? Data(contentsOf: pluginFile))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["description"] as? String
            plugins.append([
                "name": slug,
                "source": "./collections/\(slug)",
                "description": description ?? slug,
            ])
        }
        try fm.createDirectory(at: marketplaceFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try writeIfChanged(
            Self.json([
                "name": AgentRegistry.skillsManagerMarketplaceName,
                "owner": ["name": Self.authorName],
                "description": "Collections managed by Skills Manager. Edit them in the app, not here.",
                "metadata": ["managed-by": Self.managedBy],
                "plugins": plugins,
            ]),
            to: marketplaceFile
        )
    }

    // MARK: - Remove

    /// Removes `collections/<slug>/` when it is plainly ours: the `package.json` marker is set,
    /// `skills/` holds only links, and nothing else sits beside the generated files.
    @discardableResult
    func removeCollection(slug: String) throws -> RemovalResult {
        let fm = FileManager.default
        let directory = try collectionDirectory(slug: slug)
        guard (try? fm.attributesOfItem(atPath: directory.path)) != nil else {
            try writeMarketplace()
            return .absent
        }
        guard isManagedCollectionDirectory(directory) else { return .refused(.notManaged) }

        let allowed: Set<String> = ["skills", ".claude-plugin", "package.json"]
        let topLevel = Self.listing(directory)
        let unexpected = topLevel.filter { !allowed.contains($0) }.sorted()
        guard unexpected.isEmpty else { return .refused(.unexpectedEntries(unexpected)) }

        let skillsDirectory = directory.appendingPathComponent("skills")
        let members = Self.listing(skillsDirectory)
        let realEntries = members.filter {
            (try? fm.destinationOfSymbolicLink(atPath: skillsDirectory.appendingPathComponent($0).path)) == nil
        }.sorted()
        guard realEntries.isEmpty else { return .refused(.unexpectedEntries(realEntries.map { "skills/\($0)" })) }

        try fm.removeItem(at: directory)
        try writeMarketplace()
        return .removed
    }

    /// Directory entries, sorted, without Finder's `.DS_Store`. Removal deletes it with the folder.
    private static func listing(_ directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0 != ".DS_Store" }
            .sorted()
    }

    private func isManagedCollectionDirectory(_ directory: URL) -> Bool {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("package.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let marker = object["skillsManager"] as? [String: Any]
        else { return false }
        return marker["managed"] as? Bool == true
    }

    // MARK: - Files

    private static func json(_ object: [String: Any]) throws -> Data {
        var data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        data.append(0x0A)
        return data
    }

    /// Generated files belong to Skills Manager, so a plain atomic write is enough.
    /// Skipping identical bytes keeps mtimes stable for harnesses that watch these files.
    private func writeIfChanged(_ data: Data, to url: URL) throws {
        if let existing = try? Data(contentsOf: url), existing == data { return }
        try data.write(to: url, options: .atomic)
    }
}

struct MaterializeReport: Equatable, Sendable {
    struct Refusal: Equatable, Sendable {
        enum Reason: Equatable, Sendable {
            /// The member's real directory is not directly in `library/skills`. Claude Code
            /// drops such links without an error, so they are never written.
            case outsideLibrary
            /// Two members share a link name with different sources.
            case nameCollision
            /// A file, directory or foreign link already holds the link name.
            case occupiedByForeignEntry
        }

        let skillID: String
        let linkName: String
        let reason: Reason
    }

    var added: [String] = []
    var removed: [String] = []
    var unchanged: [String] = []
    var refused: [Refusal] = []
    /// Link names whose add or remove failed on disk. The rest of the Collection was still written.
    var failed: [String] = []
    /// Entries in `skills/` Skills Manager did not create. Never modified.
    var foreignEntries: [String] = []
}

enum RemovalResult: Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case notManaged
        case unexpectedEntries([String])
    }

    case removed
    case absent
    case refused(Reason)
}

enum MaterializerError: LocalizedError, Equatable {
    case invalidSlug(String)

    var errorDescription: String? {
        switch self {
        case .invalidSlug(let slug):
            String(localized: "The Collection slug \"\(slug)\" is not valid, so no directory was written.")
        }
    }
}
