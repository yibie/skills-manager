import Darwin
import CryptoKit
import Foundation

enum GitExcludeState: Equatable, Sendable {
    case off
    case notGitRepository
    case inSync
    case needsApply
    case markerModifiedExternally
    case sharedWorktreePolicyBlocked([String])
    case accessDenied
    case gitUnavailable(String)
}

enum GitExcludeMarkerSnapshot: Equatable, Sendable {
    case absent
    case managed(entries: [String])
}

enum GitExcludeEditKind: Equatable, Sendable {
    case apply
    case removeRepositoryWide
}

struct GitExcludeEdit: Equatable, Sendable {
    let projectID: UUID
    let repositoryTopLevelPath: String
    let commonDirectoryPath: String
    let excludeFilePath: String
    let expectedMarker: GitExcludeMarkerSnapshot
    let desiredEntries: [String]
    let affectedProjectIDs: [UUID]
    let affectedBindingIDs: [UUID]
    let affectedWorktreePaths: [String]
    let kind: GitExcludeEditKind
}

struct GitExcludeProbe: Equatable, Sendable {
    let projectID: UUID
    let state: GitExcludeState
    let currentEntries: [String]
    let desiredEntries: [String]
    let edit: GitExcludeEdit?
}

enum GitExcludeExecutionResult: Equatable, Sendable {
    case applied
    case skipped(GitExcludeState)
    case failed(String)
}

struct GitExcludeServiceHooks {
    var beforeAtomicRename: (URL, URL) throws -> Void = { _, _ in }
}

enum GitExcludeService {
    static let beginMarker = "# >>> Skills Manager project bindings >>>"
    static let endMarker = "# <<< Skills Manager project bindings <<<"
    static let checksumPrefix = "# skills-manager-marker v1 sha256:"

    static func exclusionEntry(
        forLinkPath linkPath: String,
        projectRootPath: String
    ) -> String? {
        let rootComponents = URL(fileURLWithPath: projectRootPath)
            .standardizedFileURL.pathComponents
        let linkComponents = URL(fileURLWithPath: linkPath)
            .standardizedFileURL.pathComponents
        guard linkComponents.count > rootComponents.count,
              Array(linkComponents.prefix(rootComponents.count)) == rootComponents
        else { return nil }
        let relative = linkComponents.dropFirst(rootComponents.count)
        guard relative.allSatisfy({ component in
            !component.isEmpty
                && component != "."
                && component != ".."
                && !component.contains("\n")
                && !component.contains("\r")
                && !component.contains("\0")
        }) else { return nil }
        return "/" + relative.joined(separator: "/")
    }

    static func probe(
        projectID: UUID,
        manageGitExclude: Bool,
        projectValidation: Result<BoundProjectSnapshot, BoundProjectIssue>,
        desiredEntries: [String],
        affectedProjectIDs: [UUID]? = nil,
        affectedBindingIDs: [UUID] = [],
        fileManager: FileManager = .default
    ) -> GitExcludeProbe {
        let desired = normalizedEntries(desiredEntries)
        guard manageGitExclude else {
            return GitExcludeProbe(
                projectID: projectID,
                state: .off,
                currentEntries: [],
                desiredEntries: desired,
                edit: nil
            )
        }
        guard case let .success(project) = projectValidation else {
            let issue: BoundProjectIssue
            if case let .failure(value) = projectValidation {
                issue = value
            } else {
                issue = .projectUnavailable
            }
            return unavailableProbe(projectID: projectID, desiredEntries: desired, issue: issue)
        }
        guard let topology = project.gitTopology else {
            return GitExcludeProbe(
                projectID: projectID,
                state: .notGitRepository,
                currentEntries: [],
                desiredEntries: desired,
                edit: nil
            )
        }
        if topology.hasMultipleWorktrees {
            return GitExcludeProbe(
                projectID: projectID,
                state: .sharedWorktreePolicyBlocked(topology.registeredWorktreePaths.sorted()),
                currentEntries: [],
                desiredEntries: desired,
                edit: nil
            )
        }

        let excludeURL = excludeFileURL(topology: topology)
        switch readInspection(at: excludeURL, fileManager: fileManager) {
        case let .success(inspection):
            switch inspection.marker {
            case .absent:
                guard !desired.isEmpty else {
                    return GitExcludeProbe(
                        projectID: projectID,
                        state: .inSync,
                        currentEntries: [],
                        desiredEntries: desired,
                        edit: nil
                    )
                }
                return editableProbe(
                    projectID: projectID,
                    project: project,
                    topology: topology,
                    excludeURL: excludeURL,
                    current: .absent,
                    currentEntries: [],
                    desiredEntries: desired,
                    affectedProjectIDs: affectedProjectIDs ?? [projectID],
                    affectedBindingIDs: affectedBindingIDs,
                    kind: .apply
                )
            case let .managed(entries):
                guard entries != desired else {
                    return GitExcludeProbe(
                        projectID: projectID,
                        state: .inSync,
                        currentEntries: entries,
                        desiredEntries: desired,
                        edit: nil
                    )
                }
                return editableProbe(
                    projectID: projectID,
                    project: project,
                    topology: topology,
                    excludeURL: excludeURL,
                    current: .managed(entries: entries),
                    currentEntries: entries,
                    desiredEntries: desired,
                    affectedProjectIDs: affectedProjectIDs ?? [projectID],
                    affectedBindingIDs: affectedBindingIDs,
                    kind: .apply
                )
            case .modified:
                return GitExcludeProbe(
                    projectID: projectID,
                    state: .markerModifiedExternally,
                    currentEntries: [],
                    desiredEntries: desired,
                    edit: nil
                )
            }
        case let .failure(error):
            return GitExcludeProbe(
                projectID: projectID,
                state: state(for: error),
                currentEntries: [],
                desiredEntries: desired,
                edit: nil
            )
        }
    }

    static func repositoryWideRemovalProbe(
        projectID: UUID,
        projectValidation: Result<BoundProjectSnapshot, BoundProjectIssue>,
        affectedProjectIDs: [UUID],
        affectedBindingIDs: [UUID],
        fileManager: FileManager = .default
    ) -> GitExcludeProbe {
        guard case let .success(project) = projectValidation else {
            let issue: BoundProjectIssue
            if case let .failure(value) = projectValidation {
                issue = value
            } else {
                issue = .projectUnavailable
            }
            return unavailableProbe(projectID: projectID, desiredEntries: [], issue: issue)
        }
        guard let topology = project.gitTopology else {
            return GitExcludeProbe(
                projectID: projectID,
                state: .notGitRepository,
                currentEntries: [],
                desiredEntries: [],
                edit: nil
            )
        }
        let excludeURL = excludeFileURL(topology: topology)
        switch readInspection(at: excludeURL, fileManager: fileManager) {
        case let .success(inspection):
            switch inspection.marker {
            case .absent:
                return GitExcludeProbe(
                    projectID: projectID,
                    state: .inSync,
                    currentEntries: [],
                    desiredEntries: [],
                    edit: nil
                )
            case let .managed(entries):
                return GitExcludeProbe(
                    projectID: projectID,
                    state: .needsApply,
                    currentEntries: entries,
                    desiredEntries: [],
                    edit: GitExcludeEdit(
                        projectID: projectID,
                        repositoryTopLevelPath: project.resolvedPath,
                        commonDirectoryPath: topology.commonDirectoryPath,
                        excludeFilePath: excludeURL.path,
                        expectedMarker: .managed(entries: entries),
                        desiredEntries: [],
                        affectedProjectIDs: affectedProjectIDs.sorted(by: uuidLess),
                        affectedBindingIDs: affectedBindingIDs.sorted(by: uuidLess),
                        affectedWorktreePaths: topology.registeredWorktreePaths.sorted(),
                        kind: .removeRepositoryWide
                    )
                )
            case .modified:
                return GitExcludeProbe(
                    projectID: projectID,
                    state: .markerModifiedExternally,
                    currentEntries: [],
                    desiredEntries: [],
                    edit: nil
                )
            }
        case let .failure(error):
            return GitExcludeProbe(
                projectID: projectID,
                state: state(for: error),
                currentEntries: [],
                desiredEntries: [],
                edit: nil
            )
        }
    }

    static func execute(
        _ edit: GitExcludeEdit,
        projectValidation: Result<BoundProjectSnapshot, BoundProjectIssue>,
        fileManager: FileManager = .default,
        hooks: GitExcludeServiceHooks = GitExcludeServiceHooks()
    ) -> GitExcludeExecutionResult {
        guard case let .success(project) = projectValidation,
              project.resolvedPath == edit.repositoryTopLevelPath,
              let topology = project.gitTopology,
              topology.commonDirectoryPath == edit.commonDirectoryPath,
              excludeFileURL(topology: topology).standardizedFileURL.path
                == URL(fileURLWithPath: edit.excludeFilePath).standardizedFileURL.path
        else {
            if case let .failure(issue) = projectValidation {
                return .skipped(unavailableState(for: issue))
            }
            return .skipped(.gitUnavailable(String(localized: "Repository identity or Git scope changed.")))
        }
        if edit.kind == .apply, topology.hasMultipleWorktrees {
            return .skipped(.sharedWorktreePolicyBlocked(topology.registeredWorktreePaths.sorted()))
        }
        guard topology.registeredWorktreePaths.sorted() == edit.affectedWorktreePaths else {
            return .skipped(.needsApply)
        }

        let excludeURL = URL(fileURLWithPath: edit.excludeFilePath).standardizedFileURL
        let inspection: MarkerInspection
        switch readInspection(at: excludeURL, fileManager: fileManager) {
        case let .success(value):
            inspection = value
        case let .failure(error):
            return .skipped(state(for: error))
        }
        let currentSnapshot: GitExcludeMarkerSnapshot
        switch inspection.marker {
        case .absent:
            currentSnapshot = .absent
        case let .managed(entries):
            currentSnapshot = .managed(entries: entries)
        case .modified:
            return .skipped(.markerModifiedExternally)
        }
        guard currentSnapshot == edit.expectedMarker else {
            return .skipped(.needsApply)
        }

        let desired = normalizedEntries(edit.desiredEntries)
        let updated: Data
        switch edit.kind {
        case .apply:
            updated = replacingMarker(in: inspection, desiredEntries: desired)
        case .removeRepositoryWide:
            guard desired.isEmpty else {
                return .failed(String(localized: "Repository-wide marker removal cannot add exclusions."))
            }
            updated = replacingMarker(in: inspection, desiredEntries: [])
        }
        guard updated != inspection.fileData else { return .applied }
        do {
            try atomicReplace(
                data: updated,
                at: excludeURL,
                expectedPreimage: inspection.preimage,
                expectedData: inspection.fileData,
                fileManager: fileManager,
                hooks: hooks
            )
            return .applied
        } catch GitExcludeMutationError.preimageChanged {
            return .skipped(.needsApply)
        } catch {
            if isAccessDenied(error) {
                return .skipped(.accessDenied)
            }
            return .failed(error.localizedDescription)
        }
    }
}

private extension GitExcludeService {
    struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
        let generation: UInt32
    }

    enum FilePreimage: Equatable {
        case missing
        case regular(FileIdentity)
        case other
    }

    enum ParsedMarker {
        case absent
        case managed(entries: [String])
        case modified
    }

    struct MarkerInspection {
        let fileData: Data
        let preimage: FilePreimage
        let marker: ParsedMarker
        let markerRange: Range<Data.Index>?
        let ownsLeadingSeparator: Bool
    }

    static let beginLine = Data((beginMarker + "\n").utf8)
    static let endLine = Data((endMarker + "\n").utf8)

    enum GitExcludeMutationError: Error {
        case preimageChanged
    }

    static func normalizedEntries(_ entries: [String]) -> [String] {
        Array(Set(entries.filter { entry in
            entry.hasPrefix("/")
                && !entry.contains("\n")
                && !entry.contains("\r")
                && !entry.contains("\0")
        })).sorted()
    }

    static func editableProbe(
        projectID: UUID,
        project: BoundProjectSnapshot,
        topology: BoundProjectGitTopology,
        excludeURL: URL,
        current: GitExcludeMarkerSnapshot,
        currentEntries: [String],
        desiredEntries: [String],
        affectedProjectIDs: [UUID],
        affectedBindingIDs: [UUID],
        kind: GitExcludeEditKind
    ) -> GitExcludeProbe {
        GitExcludeProbe(
            projectID: projectID,
            state: .needsApply,
            currentEntries: currentEntries,
            desiredEntries: desiredEntries,
            edit: GitExcludeEdit(
                projectID: projectID,
                repositoryTopLevelPath: project.resolvedPath,
                commonDirectoryPath: topology.commonDirectoryPath,
                excludeFilePath: excludeURL.path,
                expectedMarker: current,
                desiredEntries: desiredEntries,
                affectedProjectIDs: affectedProjectIDs.sorted(by: uuidLess),
                affectedBindingIDs: affectedBindingIDs.sorted(by: uuidLess),
                affectedWorktreePaths: topology.registeredWorktreePaths.sorted(),
                kind: kind
            )
        )
    }

    static func unavailableProbe(
        projectID: UUID,
        desiredEntries: [String],
        issue: BoundProjectIssue
    ) -> GitExcludeProbe {
        GitExcludeProbe(
            projectID: projectID,
            state: unavailableState(for: issue),
            currentEntries: [],
            desiredEntries: desiredEntries,
            edit: nil
        )
    }

    static func unavailableState(for issue: BoundProjectIssue) -> GitExcludeState {
        if issue == .accessDenied {
            return .accessDenied
        }
        if case let .gitCommandFailed(failure) = issue {
            return .gitUnavailable(failure.message)
        }
        return .gitUnavailable(String(describing: issue))
    }

    static func excludeFileURL(topology: BoundProjectGitTopology) -> URL {
        URL(fileURLWithPath: topology.commonDirectoryPath)
            .appendingPathComponent("info/exclude")
            .standardizedFileURL
    }

    static func readInspection(
        at url: URL,
        fileManager: FileManager
    ) -> Result<MarkerInspection, Error> {
        var info = stat()
        if Darwin.lstat(url.path, &info) != 0 {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                return .success(MarkerInspection(
                    fileData: Data(),
                    preimage: .missing,
                    marker: .absent,
                    markerRange: nil,
                    ownsLeadingSeparator: false
                ))
            }
            return .failure(posixError(code))
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            return .success(MarkerInspection(
                fileData: Data(),
                preimage: .other,
                marker: .modified,
                markerRange: nil,
                ownsLeadingSeparator: false
            ))
        }
        do {
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            return .success(inspectMarker(
                in: data,
                preimage: .regular(FileIdentity(
                    device: info.st_dev,
                    inode: info.st_ino,
                    generation: info.st_gen
                ))
            ))
        } catch {
            return .failure(error)
        }
    }

    static func inspectMarker(
        in data: Data,
        preimage: FilePreimage
    ) -> MarkerInspection {
        let begins = ranges(of: beginLine, in: data)
        let ends = ranges(of: endLine, in: data)
        guard !begins.isEmpty || !ends.isEmpty else {
            let hasMarkerToken = data.range(of: Data(beginMarker.utf8)) != nil
                || data.range(of: Data(endMarker.utf8)) != nil
            return MarkerInspection(
                fileData: data,
                preimage: preimage,
                marker: hasMarkerToken ? .modified : .absent,
                markerRange: nil,
                ownsLeadingSeparator: false
            )
        }
        guard begins.count == 1, ends.count == 1,
              begins[0].lowerBound < ends[0].lowerBound,
              begins[0].lowerBound == data.startIndex
                || data[data.index(before: begins[0].lowerBound)] == 0x0A
        else {
            return MarkerInspection(
                fileData: data,
                preimage: preimage,
                marker: .modified,
                markerRange: nil,
                ownsLeadingSeparator: false
            )
        }
        let contentRange = begins[0].upperBound..<ends[0].lowerBound
        guard let content = String(data: data[contentRange], encoding: .utf8) else {
            return MarkerInspection(
                fileData: data,
                preimage: preimage,
                marker: .modified,
                markerRange: nil,
                ownsLeadingSeparator: false
            )
        }
        guard !content.isEmpty, content.hasSuffix("\n") else {
            return MarkerInspection(
                fileData: data,
                preimage: preimage,
                marker: .modified,
                markerRange: nil,
                ownsLeadingSeparator: false
            )
        }
        let lines = String(content.dropLast()).split(
            separator: "\n",
            omittingEmptySubsequences: false
        ).map(String.init)
        guard let checksum = lines.first,
              let metadata = parseChecksumLine(checksum) else {
            return MarkerInspection(
                fileData: data,
                preimage: preimage,
                marker: .modified,
                markerRange: nil,
                ownsLeadingSeparator: false
            )
        }
        let entries = Array(lines.dropFirst())
        guard checksum == checksumLine(
            for: entries,
            ownsLeadingSeparator: metadata.ownsLeadingSeparator
        ) else {
            return MarkerInspection(
                fileData: data,
                preimage: preimage,
                marker: .modified,
                markerRange: nil,
                ownsLeadingSeparator: false
            )
        }
        guard entries == normalizedEntries(entries),
              entries.allSatisfy({ $0.hasPrefix("/") })
        else {
            return MarkerInspection(
                fileData: data,
                preimage: preimage,
                marker: .modified,
                markerRange: nil,
                ownsLeadingSeparator: false
            )
        }
        if metadata.ownsLeadingSeparator {
            guard begins[0].lowerBound > data.startIndex,
                  data[data.index(before: begins[0].lowerBound)] == 0x0A else {
                return MarkerInspection(
                    fileData: data,
                    preimage: preimage,
                    marker: .modified,
                    markerRange: nil,
                    ownsLeadingSeparator: false
                )
            }
        }
        return MarkerInspection(
            fileData: data,
            preimage: preimage,
            marker: .managed(entries: entries),
            markerRange: begins[0].lowerBound..<ends[0].upperBound,
            ownsLeadingSeparator: metadata.ownsLeadingSeparator
        )
    }

    static func replacingMarker(
        in inspection: MarkerInspection,
        desiredEntries: [String]
    ) -> Data {
        var result = inspection.fileData
        if let range = inspection.markerRange {
            if desiredEntries.isEmpty {
                result.removeSubrange(range)
                if inspection.ownsLeadingSeparator,
                   range.upperBound == inspection.fileData.endIndex {
                    let separatorIndex = result.index(before: range.lowerBound)
                    result.remove(at: separatorIndex)
                }
            } else {
                result.replaceSubrange(
                    range,
                    with: renderedBlock(
                        entries: desiredEntries,
                        ownsLeadingSeparator: inspection.ownsLeadingSeparator
                    )
                )
            }
            return result
        }
        guard !desiredEntries.isEmpty else { return result }
        let ownsLeadingSeparator = !result.isEmpty && result.last != 0x0A
        if ownsLeadingSeparator {
            result.append(0x0A)
        }
        result.append(renderedBlock(
            entries: desiredEntries,
            ownsLeadingSeparator: ownsLeadingSeparator
        ))
        return result
    }

    static func renderedBlock(
        entries: [String],
        ownsLeadingSeparator: Bool
    ) -> Data {
        Data((
            beginMarker + "\n"
                + checksumLine(
                    for: entries,
                    ownsLeadingSeparator: ownsLeadingSeparator
                ) + "\n"
                + entries.joined(separator: "\n") + "\n"
                + endMarker + "\n"
        ).utf8)
    }

    static func checksumLine(
        for entries: [String],
        ownsLeadingSeparator: Bool
    ) -> String {
        let separatorValue = ownsLeadingSeparator ? "1" : "0"
        let payload = Data((
            "leading-newline:\(separatorValue)\n"
                + entries.joined(separator: "\n") + "\n"
        ).utf8)
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        return checksumPrefix + digest + " leading-newline:" + separatorValue
    }

    static func parseChecksumLine(
        _ line: String
    ) -> (digest: String, ownsLeadingSeparator: Bool)? {
        guard line.hasPrefix(checksumPrefix) else { return nil }
        let fields = line.dropFirst(checksumPrefix.count).split(separator: " ")
        guard fields.count == 2,
              fields[0].count == 64,
              fields[0].allSatisfy({ $0.isHexDigit }) else { return nil }
        let ownsLeadingSeparator: Bool
        switch fields[1] {
        case "leading-newline:0": ownsLeadingSeparator = false
        case "leading-newline:1": ownsLeadingSeparator = true
        default: return nil
        }
        return (String(fields[0]), ownsLeadingSeparator)
    }

    static func ranges(of needle: Data, in haystack: Data) -> [Range<Data.Index>] {
        guard !needle.isEmpty else { return [] }
        var result: [Range<Data.Index>] = []
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let range = haystack.range(of: needle, in: searchStart..<haystack.endIndex) {
            result.append(range)
            searchStart = range.upperBound
        }
        return result
    }

    static func atomicReplace(
        data: Data,
        at destination: URL,
        expectedPreimage: FilePreimage,
        expectedData: Data,
        fileManager: FileManager,
        hooks: GitExcludeServiceHooks
    ) throws {
        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)

        var existing = stat()
        let existingMode: mode_t
        if Darwin.lstat(destination.path, &existing) == 0,
           existing.st_mode & S_IFMT == S_IFREG {
            existingMode = existing.st_mode & 0o777
        } else {
            existingMode = mode_t(0o644)
        }

        let temporary = parent.appendingPathComponent(
            ".skills-manager-exclude-\(UUID().uuidString).tmp"
        )
        let descriptor = Darwin.open(
            temporary.path,
            O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC,
            existingMode
        )
        guard descriptor >= 0 else { throw posixError(errno) }
        var shouldRemoveTemporary = true
        defer {
            Darwin.close(descriptor)
            if shouldRemoveTemporary {
                Darwin.unlink(temporary.path)
            }
        }

        try data.withUnsafeBytes { rawBuffer in
            guard var address = rawBuffer.baseAddress else { return }
            var remaining = rawBuffer.count
            while remaining > 0 {
                let written = Darwin.write(descriptor, address, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw posixError(errno)
                }
                remaining -= written
                address = address.advanced(by: written)
            }
        }
        guard Darwin.fsync(descriptor) == 0 else { throw posixError(errno) }
        try hooks.beforeAtomicRename(temporary, destination)
        let current: MarkerInspection
        switch readInspection(at: destination, fileManager: fileManager) {
        case let .success(inspection):
            current = inspection
        case .failure:
            throw GitExcludeMutationError.preimageChanged
        }
        guard current.preimage == expectedPreimage,
              current.fileData == expectedData else {
            throw GitExcludeMutationError.preimageChanged
        }
        guard Darwin.rename(temporary.path, destination.path) == 0 else {
            throw posixError(errno)
        }
        shouldRemoveTemporary = false

        let directoryFD = Darwin.open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if directoryFD >= 0 {
            _ = Darwin.fsync(directoryFD)
            Darwin.close(directoryFD)
        }
    }

    static func state(for error: Error) -> GitExcludeState {
        isAccessDenied(error) ? .accessDenied : .gitUnavailable(error.localizedDescription)
    }

    static func isAccessDenied(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain,
           [Int(EACCES), Int(EPERM)].contains(nsError.code) {
            return true
        }
        return nsError.domain == NSCocoaErrorDomain
            && nsError.code == NSFileReadNoPermissionError
    }

    static func posixError(_ code: Int32) -> Error {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    static func uuidLess(_ lhs: UUID, _ rhs: UUID) -> Bool {
        lhs.uuidString < rhs.uuidString
    }
}
