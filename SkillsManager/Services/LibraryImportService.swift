import Foundation
import SwiftData

/// The back-link fact, kept beside the library entry (`.skills-manager-import.json`), so a store
/// reset cannot lose it. A link it names is never removed as a Mount link: other agents may read
/// the folder it sits in.
enum LibraryBackLinks {
    static let fileName = ".skills-manager-import.json"

    struct Record: Codable, Equatable {
        var backLinks: [String]
        var importedAt: Date
    }

    static func record(in libraryEntry: URL) -> Record? {
        guard let data = try? Data(contentsOf: libraryEntry.appendingPathComponent(fileName)) else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    static func write(_ record: Record, in libraryEntry: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: libraryEntry.appendingPathComponent(fileName), options: .atomic)
    }

    /// True when `link` is a symlink whose target directory lists it as its import back-link.
    static func isBackLink(_ link: URL) -> Bool {
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil else { return false }
        let target = link.resolvingSymlinksInPath()
        guard let record = record(in: target) else { return false }
        let path = canonical(link.deletingLastPathComponent()).appendingPathComponent(link.lastPathComponent).path
        return record.backLinks.contains { canonical(URL(fileURLWithPath: $0).deletingLastPathComponent())
            .appendingPathComponent(URL(fileURLWithPath: $0).lastPathComponent).path == path }
    }

    /// The parent resolved, the leaf kept: a link must not be followed when naming it.
    private static func canonical(_ url: URL) -> URL { ConfigFileWriter.canonicalURL(url) }
}

struct LibraryImportCandidate: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case ready
        case warning(String)
        case blocked(String)

        var isImportable: Bool {
            if case .blocked = self { return false }
            return true
        }
    }

    /// The Skill's persistence ID when it was listed. Stored: `Skill.persistenceID` resolves the
    /// live path, so after the move it would already read as the new ID.
    let id: String
    let skill: Skill
    /// The real directory that moves.
    let realDirectory: URL
    /// The folder the real directory sits in.
    let location: String
    let owner: String
    let state: State
    let libraryDirectory: URL
    /// The persistence ID after the move: GitHub IDs stay, path IDs follow the directory.
    let newID: String
}

struct LibraryImportPreview: Equatable, Sendable {
    struct Row: Equatable, Sendable {
        let candidate: LibraryImportCandidate
        /// Collections whose member reference is rewritten (and rematerialized when native).
        let collectionNames: [String]
        let rewritesSkillRecord: Bool
        let projectLinkCount: Int
    }

    let rows: [Row]
}

struct LibraryImportResult: Equatable, Sendable {
    var imported: [String] = []
    var skipped: [(String, String)] = []
    var failed: [(String, String)] = []

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.imported == rhs.imported && lhs.skipped.map(\.0) == rhs.skipped.map(\.0) && lhs.failed.map(\.0) == rhs.failed.map(\.0)
    }
}

/// Moves user-chosen Skills into `~/.skills-manager/library/skills` (plan §1.6, Task 10). Each
/// Skill is one unit: move, managed marker, back-link at the old path, every persisted
/// reference rewritten, one save. Any failure puts the directory back.
@MainActor
struct LibraryImportService {
    let skillsManagerHome: URL
    let modelContext: ModelContext
    /// Bound project roots and the open project: v1 imports global locations only.
    var projectRoots: [URL] = []
    /// Injected so a failing save can be tested.
    var save: (ModelContext) throws -> Void = { try $0.save() }
    /// Injected so the copy-and-park path can be tested on one volume.
    var sameVolume: ((URL, URL) -> Bool)? = nil

    var libraryDirectory: URL { CollectionMaterializer(root: skillsManagerHome).librarySkillsDirectory }

    static func live(modelContext: ModelContext, openProject: URL?) -> LibraryImportService {
        let projects = ((try? modelContext.fetch(FetchDescriptor<BoundProjectRecord>())) ?? []).map { URL(fileURLWithPath: $0.path) }
        return LibraryImportService(
            skillsManagerHome: AgentRegistry.skillsManagerHome(),
            modelContext: modelContext,
            projectRoots: projects + (openProject.map { [$0] } ?? [])
        )
    }

    // MARK: - Candidates

    /// Every Skill whose real directory is outside the library, classified.
    func candidates(skills: [Skill]) -> [LibraryImportCandidate] {
        let library = resolved(libraryDirectory)
        return skills.compactMap { skill -> LibraryImportCandidate? in
            let real = resolved(skill.isDedicatedDirectory ? skill.directoryPath : skill.filePath)
            guard !isInside(real, library) else { return nil }
            let entry = libraryDirectory.appendingPathComponent(SymlinkInstaller.sanitize(skill.name))
            return LibraryImportCandidate(
                id: skill.persistenceID,
                skill: skill,
                realDirectory: real,
                location: real.deletingLastPathComponent().path,
                owner: skill.provenance.provider.displayName,
                state: state(of: skill, real: real, entry: entry),
                libraryDirectory: entry,
                newID: newID(for: skill, entry: entry)
            )
        }
        .sorted { ($0.location, $0.skill.name) < ($1.location, $1.skill.name) }
    }

    /// Skills from a folder the user picks: each subdirectory with a SKILL.md.
    func candidates(inFolder folder: URL) -> [LibraryImportCandidate] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        let skills = names.compactMap { name -> Skill? in
            let directory = folder.appendingPathComponent(name)
            let file = directory.appendingPathComponent("SKILL.md")
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            let content = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            let frontmatter = SkillParser.parse(content: content).frontmatter
            return Skill(
                id: "universal:\(resolved(directory).path)", name: name, displayName: frontmatter["name"] ?? name,
                baseDescription: frontmatter["description"] ?? "", baseDescriptionLocale: "en", localizedDescription: nil,
                source: .local, version: nil, filePath: file, directoryPath: directory,
                compatibleAgents: [], tags: [], markdownContent: content, frontmatter: frontmatter
            )
        }
        return candidates(skills: skills)
    }

    private func state(of skill: Skill, real: URL, entry: URL) -> LibraryImportCandidate.State {
        if skill.provenance.provider == .plugin {
            return .blocked(String(localized: "Lives in a harness plugin cache, which that harness owns."))
        }
        if case .plugin = skill.source {
            return .blocked(String(localized: "Lives in a harness plugin cache, which that harness owns."))
        }
        if !skill.isDedicatedDirectory {
            return .blocked(String(localized: "A loose file in a shared skills folder, not a Skill directory of its own."))
        }
        if case .projectLocal = skill.source {
            return .blocked(String(localized: "Inside a project. Only global locations are imported in this version."))
        }
        if projectRoots.contains(where: { isInside(real, resolved($0)) }) {
            return .blocked(String(localized: "Inside a project. Only global locations are imported in this version."))
        }
        if isInside(real, resolved(skillsManagerHome)) {
            return .blocked(String(localized: "Already inside \(skillsManagerHome.path)."))
        }
        if (try? FileManager.default.attributesOfItem(atPath: entry.path)) != nil {
            return .blocked(String(localized: "The library already has \(entry.lastPathComponent)."))
        }
        switch skill.provenance.provider {
        case .skillsCLI, .openClaw:
            return .warning(String(localized: "Owned by \(skill.provenance.provider.displayName). Its updater may replace the back-link with a fresh copy; the library copy then stops updating and a duplicate appears."))
        default:
            break
        }
        if !SymlinkInstaller.isManagedCanonicalDirectory(real) {
            return .warning(String(localized: "Not installed by Skills Manager. If another tool installed it, that tool's updater may replace the back-link with a fresh copy; the library copy then stops updating and a duplicate appears."))
        }
        return .ready
    }

    private func newID(for skill: Skill, entry: URL) -> String {
        var moved = skill
        moved.directoryPath = entry
        moved.filePath = entry.appendingPathComponent("SKILL.md")
        if moved.persistenceID.hasPrefix("github:") { return moved.persistenceID }
        return "path:\(resolved(libraryDirectory).appendingPathComponent(entry.lastPathComponent).path)"
    }

    // MARK: - Preview

    func preview(selected: Set<String>, candidates: [LibraryImportCandidate], skills: [Skill]) throws -> LibraryImportPreview {
        let collections = try modelContext.fetch(FetchDescriptor<CollectionRecord>())
        let records = try modelContext.fetch(FetchDescriptor<SkillRecord>())
        let links = try modelContext.fetch(FetchDescriptor<ManagedProjectLinkRecord>())
        // Two Skills with one library name: only the first is imported; the second is blocked
        // by the first at execute time.
        var names = Set<String>()
        let unique = candidates.filter { selected.contains($0.id) && $0.state.isImportable }
            .filter { names.insert($0.libraryDirectory.lastPathComponent).inserted }
        let rows = unique.map { candidate in
            LibraryImportPreview.Row(
                candidate: candidate,
                collectionNames: collections.filter { collection in
                    collection.memberSkillIDs.contains { CollectionSupport.memberID($0, matches: candidate.skill, skills: skills) }
                }.map(\.name).sorted(),
                rewritesSkillRecord: records.contains { $0.skillID == candidate.id || $0.skillID == candidate.skill.id },
                projectLinkCount: links.filter { $0.skillID == candidate.id || $0.skillID == candidate.skill.id }.count
            )
        }
        return LibraryImportPreview(rows: rows)
    }

    // MARK: - Execute

    /// Re-derives each row from its own Skill and the disk just before its move (a row from
    /// "Choose Folder…" is in no scan); a row that changed is skipped. `skills` (a fresh scan)
    /// resolves Collection members.
    func execute(_ preview: LibraryImportPreview, skills: [Skill]) -> LibraryImportResult {
        var result = LibraryImportResult()
        for row in preview.rows {
            let previewed = row.candidate
            guard let now = candidates(skills: [previewed.skill]).first,
                  now.id == previewed.id, now.realDirectory == previewed.realDirectory,
                  now.state == previewed.state, now.libraryDirectory == previewed.libraryDirectory
            else {
                result.skipped.append((previewed.skill.name, String(localized: "It changed after the preview.")))
                continue
            }
            do {
                try importOne(now, skills: skills)
                result.imported.append(now.skill.name)
            } catch {
                result.failed.append((now.skill.name, error.localizedDescription))
            }
        }
        return result
    }

    private func importOne(_ candidate: LibraryImportCandidate, skills: [Skill]) throws {
        let fm = FileManager.default
        let real = candidate.realDirectory
        let entry = candidate.libraryDirectory
        try fm.createDirectory(at: libraryDirectory, withIntermediateDirectories: true)
        // Match references while the old paths still resolve to the old directory.
        let references = try matchingReferences(candidate, skills: skills)

        // Same volume: a rename. Otherwise copy, and keep the original under a hidden name in its
        // own folder until the save succeeds, so a rollback never loses the Skill.
        let sameVolume = self.sameVolume?(real, libraryDirectory) ?? (volume(of: real) == volume(of: libraryDirectory))
        let parked = real.deletingLastPathComponent().appendingPathComponent(".\(real.lastPathComponent)-import-\(UUID().uuidString)")
        // Undo only what this call created: the entry may belong to another Skill.
        var moved = false
        var copied = false
        var isParked = false
        var wroteRecord = false
        var wroteMarker = false
        var wroteManifest = false
        var linked = false
        do {
            guard (try? fm.attributesOfItem(atPath: entry.path)) == nil else {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: entry.path])
            }
            if sameVolume {
                try fm.moveItem(at: real, to: entry)
                moved = true
            } else {
                try fm.copyItem(at: real, to: entry)
                copied = true
                try fm.moveItem(at: real, to: parked)
                isParked = true
            }
            if !SymlinkInstaller.isManagedCanonicalDirectory(entry) {
                try "1\n".write(to: entry.appendingPathComponent(SymlinkInstaller.managedMarkerName), atomically: true, encoding: .utf8)
                wroteMarker = true
            }
            wroteManifest = try LibraryImportManifest.writeIfMissing(provenance: candidate.skill.provenance, in: entry)
            try LibraryBackLinks.write(.init(backLinks: [real.path], importedAt: Date()), in: entry)
            wroteRecord = true
            try fm.createSymbolicLink(at: real, withDestinationURL: entry)
            linked = true
            try rewrite(references, to: candidate.newID)
            try save(modelContext)
        } catch {
            modelContext.rollback()
            if linked { try? fm.removeItem(at: real) }
            if wroteRecord { try? fm.removeItem(at: entry.appendingPathComponent(LibraryBackLinks.fileName)) }
            if wroteManifest { try? fm.removeItem(at: entry.appendingPathComponent(SymlinkInstaller.managedManifestName)) }
            if wroteMarker { try? fm.removeItem(at: entry.appendingPathComponent(SymlinkInstaller.managedMarkerName)) }
            if moved { try? fm.moveItem(at: entry, to: real) }
            if isParked { try? fm.moveItem(at: parked, to: real) }
            if copied { try? fm.removeItem(at: entry) }
            throw error
        }
        if !sameVolume { try? fm.removeItem(at: parked) }
    }

    private struct References {
        /// Stored member strings (legacy forms included) that resolve to the Skill.
        var memberIDs: Set<String>
        var oldIDs: Set<String>
    }

    private func matchingReferences(_ candidate: LibraryImportCandidate, skills: [Skill]) throws -> References {
        var memberIDs = Set<String>()
        for collection in try modelContext.fetch(FetchDescriptor<CollectionRecord>()) {
            for id in collection.memberSkillIDs where CollectionSupport.memberID(id, matches: candidate.skill, skills: skills) {
                memberIDs.insert(id)
            }
        }
        return References(memberIDs: memberIDs, oldIDs: [candidate.id, candidate.skill.id])
    }

    /// Collections by resolution, SkillRecord (merged when the new ID already has one), and
    /// project link ledger rows.
    private func rewrite(_ references: References, to newID: String) throws {
        let oldIDs = references.oldIDs
        for collection in try modelContext.fetch(FetchDescriptor<CollectionRecord>())
        where collection.memberSkillIDs.contains(where: references.memberIDs.contains) {
            var rewritten: [String] = []
            for id in collection.memberSkillIDs {
                let next = references.memberIDs.contains(id) ? newID : id
                if !rewritten.contains(next) { rewritten.append(next) }
            }
            collection.memberSkillIDs = rewritten
        }

        let records = try modelContext.fetch(FetchDescriptor<SkillRecord>())
        // SkillRecord.skillID is unique: the first renamed record absorbs every later match.
        var existing = records.first { $0.skillID == newID }
        for record in records where oldIDs.contains(record.skillID) && record.skillID != newID {
            if let existing {
                existing.isStarred = existing.isStarred || record.isStarred
                existing.notes = existing.notes ?? record.notes
                existing.installedAt = existing.installedAt ?? record.installedAt
                modelContext.delete(record)
            } else {
                record.skillID = newID
                existing = record
            }
        }

        for link in try modelContext.fetch(FetchDescriptor<ManagedProjectLinkRecord>()) where oldIDs.contains(link.skillID) {
            link.skillID = newID
        }
    }

    // MARK: - Paths

    private func resolved(_ url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }

    private func isInside(_ url: URL, _ root: URL) -> Bool {
        let child = url.pathComponents
        let parent = root.pathComponents
        return child.count >= parent.count && Array(child.prefix(parent.count)) == parent
    }

    private func volume(of url: URL) -> AnyHashable? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
            probe = probe.deletingLastPathComponent()
        }
        return (try? probe.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier.map { AnyHashable($0 as! NSObject) }
    }
}
