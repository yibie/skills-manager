import Darwin
import Foundation

struct BoundedProcessResult: Sendable {
    let terminationStatus: Int32
    let stdout: Data
    let stderr: Data
    let stdoutTruncated: Bool
    let stderrTruncated: Bool
    let timedOut: Bool
}

struct BoundedProcessRunner: Sendable {
    var maximumRetainedBytes = 64 * 1024
    var timeout: TimeInterval = 2
    var terminationGracePeriod: TimeInterval = 0.25

    func run(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL? = nil,
        environment: [String: String]? = nil
    ) throws -> BoundedProcessResult {
        let process = Process()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        let output = BoundedOutputBuffer(limit: maximumRetainedBytes)
        let errors = BoundedOutputBuffer(limit: maximumRetainedBytes)
        let drains = DispatchGroup()
        let processFinished = DispatchSemaphore(value: 0)

        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = currentDirectoryURL
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        var processEnvironment = environment ?? ProcessInfo.processInfo.environment
        processEnvironment["LC_ALL"] = "C"
        processEnvironment["LANG"] = "C"
        process.environment = processEnvironment

        process.terminationHandler = { _ in processFinished.signal() }

        try process.run()
        startDrain(on: outputPipe.fileHandleForReading, into: output, group: drains)
        startDrain(on: errorPipe.fileHandleForReading, into: errors, group: drains)

        var timedOut = processFinished.wait(timeout: deadline(after: timeout)) == .timedOut
        if timedOut {
            process.terminate()
            if processFinished.wait(timeout: deadline(after: terminationGracePeriod)) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = processFinished.wait(timeout: deadline(after: 1))
            }
        }

        if process.isRunning {
            timedOut = true
            kill(process.processIdentifier, SIGKILL)
        }

        if drains.wait(timeout: deadline(after: 1)) == .timedOut {
            output.markTruncated()
            errors.markTruncated()
            try? outputPipe.fileHandleForReading.close()
            try? errorPipe.fileHandleForReading.close()
        }

        let outputSnapshot = output.snapshot()
        let errorSnapshot = errors.snapshot()
        return BoundedProcessResult(
            terminationStatus: process.isRunning ? -1 : process.terminationStatus,
            stdout: outputSnapshot.data,
            stderr: errorSnapshot.data,
            stdoutTruncated: outputSnapshot.truncated,
            stderrTruncated: errorSnapshot.truncated,
            timedOut: timedOut
        )
    }

    private func startDrain(
        on handle: FileHandle,
        into buffer: BoundedOutputBuffer,
        group: DispatchGroup
    ) {
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { group.leave() }
            do {
                while let data = try handle.read(upToCount: 16 * 1_024), !data.isEmpty {
                    buffer.append(data)
                }
            } catch {
                buffer.markTruncated()
            }
        }
    }

    private func deadline(after interval: TimeInterval) -> DispatchTime {
        .now() + .milliseconds(max(1, Int(interval * 1_000)))
    }
}

private final class BoundedOutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var data = Data()
    private var truncated = false

    init(limit: Int) {
        self.limit = max(0, limit)
    }

    func append(_ incoming: Data) {
        lock.lock()
        defer { lock.unlock() }
        let remaining = max(0, limit - data.count)
        if remaining > 0 {
            data.append(incoming.prefix(remaining))
        }
        if incoming.count > remaining {
            truncated = true
        }
    }

    func markTruncated() {
        lock.lock()
        truncated = true
        lock.unlock()
    }

    func snapshot() -> (data: Data, truncated: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (data, truncated)
    }
}

struct BoundProjectGitFailure: Error, Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case launchFailed
        case timedOut
        case outputLimitExceeded
        case invalidOutput
        case exited(Int32)
    }

    let reason: Reason
    let message: String
}

enum BoundProjectIssue: Error, Equatable, Sendable {
    case notFound
    case accessDenied
    case volumeUnavailable
    case projectUnavailable
    case notDirectory
    case identityUnavailable
    case replaced
    case scopeChanged(repositoryRoot: String)
    case nonTopLevel(repositoryRoot: String)
    case overlaps(existingProjectID: UUID)
    case gitCommandFailed(BoundProjectGitFailure)
}

struct BoundProjectGitTopology: Equatable, Sendable {
    let topLevelPath: String
    let gitDirectoryPath: String
    let commonDirectoryPath: String
    let registeredWorktreePaths: [String]

    var hasMultipleWorktrees: Bool {
        registeredWorktreePaths.count > 1
    }
}

struct BoundProjectSnapshot: Equatable, Sendable {
    let locatorPath: String
    let resolvedPath: String
    let volumeIdentifier: String
    let fileResourceIdentifier: String
    let volumeSupportsCaseSensitiveNames: Bool
    let gitTopology: BoundProjectGitTopology?

    func makeRecord(
        id: UUID = UUID(),
        manageGitExclude: Bool,
        createdAt: Date = Date()
    ) -> BoundProjectRecord {
        BoundProjectRecord(
            id: id,
            path: locatorPath,
            volumeIdentifier: volumeIdentifier,
            fileResourceIdentifier: fileResourceIdentifier,
            manageGitExclude: manageGitExclude,
            createdAt: createdAt
        )
    }
}

enum BoundProjectSupport {
    static func inspectNewRoot(
        at url: URL,
        existingProjects: [BoundProjectRecord] = [],
        processRunner: BoundedProcessRunner = BoundedProcessRunner()
    ) -> Result<BoundProjectSnapshot, BoundProjectIssue> {
        do {
            let snapshot = try snapshot(at: url, processRunner: processRunner)
            if let git = snapshot.gitTopology,
               !samePhysicalPath(git.topLevelPath, snapshot.resolvedPath, caseSensitive: snapshot.volumeSupportsCaseSensitiveNames) {
                return .failure(.nonTopLevel(repositoryRoot: git.topLevelPath))
            }
            if let overlap = try overlappingProject(
                snapshot: snapshot,
                existingProjects: existingProjects,
                processRunner: processRunner
            ) {
                return .failure(.overlaps(existingProjectID: overlap.id))
            }
            return .success(snapshot)
        } catch let issue as BoundProjectIssue {
            return .failure(issue)
        } catch {
            return .failure(.projectUnavailable)
        }
    }

    static func validate(
        _ record: BoundProjectRecord,
        otherProjects: [BoundProjectRecord] = [],
        processRunner: BoundedProcessRunner = BoundedProcessRunner(),
        mountedVolumeIdentifiers: Set<String>? = currentMountedVolumeIdentifiers()
    ) -> Result<BoundProjectSnapshot, BoundProjectIssue> {
        do {
            let filesystemSnapshot = try filesystemSnapshot(at: URL(fileURLWithPath: record.path))
            guard let rememberedVolume = record.volumeIdentifier,
                  let rememberedFile = record.fileResourceIdentifier else {
                return .failure(.identityUnavailable)
            }
            guard filesystemSnapshot.volumeIdentifier == rememberedVolume,
                  filesystemSnapshot.fileResourceIdentifier == rememberedFile else {
                return .failure(.replaced)
            }
            let snapshot = try addingGitTopology(
                to: filesystemSnapshot,
                processRunner: processRunner
            )
            if let git = snapshot.gitTopology,
               !samePhysicalPath(git.topLevelPath, snapshot.resolvedPath, caseSensitive: snapshot.volumeSupportsCaseSensitiveNames) {
                return .failure(.scopeChanged(repositoryRoot: git.topLevelPath))
            }
            if let overlap = try overlappingProject(
                snapshot: snapshot,
                existingProjects: otherProjects.filter { $0.id != record.id },
                processRunner: processRunner
            ) {
                return .failure(.overlaps(existingProjectID: overlap.id))
            }
            return .success(snapshot)
        } catch {
            return .failure(issue(
                for: error,
                rememberedVolumeIdentifier: record.volumeIdentifier,
                mountedVolumeIdentifiers: mountedVolumeIdentifiers
            ))
        }
    }

    static func issue(
        for error: Error,
        rememberedVolumeIdentifier: String? = nil,
        mountedVolumeIdentifiers: Set<String>? = nil
    ) -> BoundProjectIssue {
        if let issue = error as? BoundProjectIssue {
            if issue == .notFound,
               let rememberedVolumeIdentifier,
               let mountedVolumeIdentifiers,
               !mountedVolumeIdentifiers.contains(rememberedVolumeIdentifier) {
                return .volumeUnavailable
            }
            return issue
        }
        let nsError = error as NSError
        let posixCode = underlyingPOSIXCode(in: nsError)
        let isMissing = posixCode.map { [Int(ENOENT), Int(ENOTDIR)].contains($0) } ?? false
            || nsError.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(nsError.code)
        if isMissing {
            if let rememberedVolumeIdentifier,
               let mountedVolumeIdentifiers,
               !mountedVolumeIdentifiers.contains(rememberedVolumeIdentifier) {
                return .volumeUnavailable
            }
            return .notFound
        }
        if posixCode.map({ [Int(EACCES), Int(EPERM)].contains($0) }) ?? false
            || nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoPermissionError {
            return .accessDenied
        }
        return .projectUnavailable
    }

    static func encodeResourceIdentifier(_ value: Any?) -> String? {
        guard let value else { return nil }
        if let data = value as? Data {
            return "data:\(data.base64EncodedString())"
        }
        if let uuid = value as? UUID {
            return "uuid:\(uuid.uuidString.lowercased())"
        }
        if let number = value as? NSNumber {
            return "number:\(number.stringValue)"
        }
        if let string = value as? String {
            return "string:\(Data(string.utf8).base64EncodedString())"
        }
        return nil
    }

    private static func snapshot(
        at url: URL,
        processRunner: BoundedProcessRunner
    ) throws -> BoundProjectSnapshot {
        try addingGitTopology(
            to: filesystemSnapshot(at: url),
            processRunner: processRunner
        )
    }

    private static func filesystemSnapshot(at url: URL) throws -> BoundProjectSnapshot {
        do {
            guard try url.checkResourceIsReachable() else {
                throw BoundProjectIssue.notFound
            }
        } catch {
            throw issue(for: error)
        }
        let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .volumeIdentifierKey,
            .fileResourceIdentifierKey,
            .volumeSupportsCaseSensitiveNamesKey,
        ]
        let values: URLResourceValues
        do {
            values = try resolvedURL.resourceValues(forKeys: keys)
        } catch {
            throw issue(for: error)
        }
        guard values.isDirectory == true else {
            throw BoundProjectIssue.notDirectory
        }
        guard let volumeIdentifier = encodeResourceIdentifier(values.volumeIdentifier),
              let fileResourceIdentifier = encodeResourceIdentifier(values.fileResourceIdentifier),
              let volumeSupportsCaseSensitiveNames = values.volumeSupportsCaseSensitiveNames else {
            throw BoundProjectIssue.identityUnavailable
        }
        return BoundProjectSnapshot(
            locatorPath: url.standardizedFileURL.path,
            resolvedPath: resolvedURL.path,
            volumeIdentifier: volumeIdentifier,
            fileResourceIdentifier: fileResourceIdentifier,
            volumeSupportsCaseSensitiveNames: volumeSupportsCaseSensitiveNames,
            gitTopology: nil
        )
    }

    private static func addingGitTopology(
        to snapshot: BoundProjectSnapshot,
        processRunner: BoundedProcessRunner
    ) throws -> BoundProjectSnapshot {
        BoundProjectSnapshot(
            locatorPath: snapshot.locatorPath,
            resolvedPath: snapshot.resolvedPath,
            volumeIdentifier: snapshot.volumeIdentifier,
            fileResourceIdentifier: snapshot.fileResourceIdentifier,
            volumeSupportsCaseSensitiveNames: snapshot.volumeSupportsCaseSensitiveNames,
            gitTopology: try gitTopology(
                at: URL(fileURLWithPath: snapshot.resolvedPath),
                processRunner: processRunner
            )
        )
    }

    private static func overlappingProject(
        snapshot candidate: BoundProjectSnapshot,
        existingProjects: [BoundProjectRecord],
        processRunner: BoundedProcessRunner
    ) throws -> BoundProjectRecord? {
        for project in existingProjects {
            let existingFilesystem: BoundProjectSnapshot
            do {
                existingFilesystem = try filesystemSnapshot(at: URL(fileURLWithPath: project.path))
            } catch {
                throw BoundProjectIssue.projectUnavailable
            }
            guard let rememberedVolume = project.volumeIdentifier,
                  let rememberedFile = project.fileResourceIdentifier,
                  existingFilesystem.volumeIdentifier == rememberedVolume,
                  existingFilesystem.fileResourceIdentifier == rememberedFile else {
                throw BoundProjectIssue.projectUnavailable
            }
            let existing = try addingGitTopology(
                to: existingFilesystem,
                processRunner: processRunner
            )
            if candidate.volumeIdentifier == existing.volumeIdentifier,
               candidate.fileResourceIdentifier == existing.fileResourceIdentifier {
                return project
            }
            guard candidate.gitTopology == nil || existing.gitTopology == nil,
                  candidate.volumeIdentifier == existing.volumeIdentifier else {
                continue
            }
            let caseSensitive = candidate.volumeSupportsCaseSensitiveNames
                && existing.volumeSupportsCaseSensitiveNames
            if isSameOrAncestor(candidate.resolvedPath, of: existing.resolvedPath, caseSensitive: caseSensitive)
                || isSameOrAncestor(existing.resolvedPath, of: candidate.resolvedPath, caseSensitive: caseSensitive) {
                return project
            }
        }
        return nil
    }

    private static func gitTopology(
        at root: URL,
        processRunner: BoundedProcessRunner
    ) throws -> BoundProjectGitTopology? {
        let topLevelResult: BoundedProcessResult
        do {
            topLevelResult = try runGit(
                ["-C", root.path, "rev-parse", "--path-format=absolute", "--show-toplevel"],
                processRunner: processRunner
            )
        } catch {
            throw BoundProjectIssue.gitCommandFailed(.init(reason: .launchFailed, message: error.localizedDescription))
        }
        if topLevelResult.terminationStatus != 0 {
            let stderr = String(decoding: topLevelResult.stderr, as: UTF8.self)
            if !topLevelResult.timedOut,
               !topLevelResult.stdoutTruncated,
               !topLevelResult.stderrTruncated,
               stderr.contains("not a git repository"),
               !gitMetadataEntryExistsAtOrAbove(root) {
                return nil
            }
            throw gitFailure(from: topLevelResult)
        }
        let topLevel = try singlePath(from: topLevelResult)
        let gitDirectory = try gitPath(
            ["-C", root.path, "rev-parse", "--path-format=absolute", "--absolute-git-dir"],
            processRunner: processRunner
        )
        let commonDirectory = try gitPath(
            ["-C", root.path, "rev-parse", "--path-format=absolute", "--git-common-dir"],
            processRunner: processRunner
        )
        let worktreeResult: BoundedProcessResult
        do {
            worktreeResult = try runGit(
                ["-C", root.path, "worktree", "list", "--porcelain", "-z"],
                processRunner: processRunner
            )
        } catch {
            throw BoundProjectIssue.gitCommandFailed(.init(reason: .launchFailed, message: error.localizedDescription))
        }
        guard worktreeResult.terminationStatus == 0 else {
            throw gitFailure(from: worktreeResult)
        }
        guard !worktreeResult.timedOut,
              !worktreeResult.stdoutTruncated,
              !worktreeResult.stderrTruncated,
              let worktrees = parseWorktreePaths(worktreeResult.stdout),
              !worktrees.isEmpty else {
            throw BoundProjectIssue.gitCommandFailed(.init(
                reason: invalidOutputReason(for: worktreeResult),
                message: String(decoding: worktreeResult.stderr, as: UTF8.self)
            ))
        }
        return BoundProjectGitTopology(
            topLevelPath: topLevel,
            gitDirectoryPath: gitDirectory,
            commonDirectoryPath: commonDirectory,
            registeredWorktreePaths: worktrees
        )
    }

    private static func runGit(
        _ arguments: [String],
        processRunner: BoundedProcessRunner
    ) throws -> BoundedProcessResult {
        try processRunner.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: arguments
        )
    }

    private static func gitPath(
        _ arguments: [String],
        processRunner: BoundedProcessRunner
    ) throws -> String {
        let result: BoundedProcessResult
        do {
            result = try runGit(arguments, processRunner: processRunner)
        } catch {
            throw BoundProjectIssue.gitCommandFailed(.init(reason: .launchFailed, message: error.localizedDescription))
        }
        guard result.terminationStatus == 0 else {
            throw gitFailure(from: result)
        }
        return try singlePath(from: result)
    }

    private static func singlePath(from result: BoundedProcessResult) throws -> String {
        guard !result.timedOut else {
            throw BoundProjectIssue.gitCommandFailed(.init(reason: .timedOut, message: ""))
        }
        guard !result.stdoutTruncated, !result.stderrTruncated else {
            throw BoundProjectIssue.gitCommandFailed(.init(reason: .outputLimitExceeded, message: ""))
        }
        var data = result.stdout
        if data.last == 0x0A {
            data.removeLast()
            if data.last == 0x0D {
                data.removeLast()
            }
        }
        guard !data.isEmpty, let path = String(data: data, encoding: .utf8) else {
            throw BoundProjectIssue.gitCommandFailed(.init(reason: .invalidOutput, message: ""))
        }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    static func parseWorktreePaths(_ data: Data) -> [String]? {
        guard data.count >= 2, data.suffix(2).allSatisfy({ $0 == 0 }) else { return nil }
        let fields = data.split(separator: 0, omittingEmptySubsequences: false)
        var paths: [String] = []
        var currentRecordHasWorktree = false
        for field in fields {
            if field.isEmpty {
                if currentRecordHasWorktree {
                    currentRecordHasWorktree = false
                }
                continue
            }
            guard let text = String(data: Data(field), encoding: .utf8) else { return nil }
            if text.hasPrefix("worktree ") {
                guard !currentRecordHasWorktree else { return nil }
                let path = String(text.dropFirst("worktree ".count))
                guard !path.isEmpty else { return nil }
                paths.append(URL(fileURLWithPath: path).standardizedFileURL.path)
                currentRecordHasWorktree = true
            } else if !currentRecordHasWorktree {
                return nil
            }
        }
        return paths
    }

    private static func gitFailure(from result: BoundedProcessResult) -> BoundProjectIssue {
        let reason: BoundProjectGitFailure.Reason
        if result.timedOut {
            reason = .timedOut
        } else if result.stdoutTruncated || result.stderrTruncated {
            reason = .outputLimitExceeded
        } else {
            reason = .exited(result.terminationStatus)
        }
        return .gitCommandFailed(.init(
            reason: reason,
            message: String(decoding: result.stderr, as: UTF8.self)
        ))
    }

    private static func invalidOutputReason(
        for result: BoundedProcessResult
    ) -> BoundProjectGitFailure.Reason {
        if result.timedOut {
            return .timedOut
        }
        if result.stdoutTruncated || result.stderrTruncated {
            return .outputLimitExceeded
        }
        return .invalidOutput
    }

    private static func currentMountedVolumeIdentifiers() -> Set<String>? {
        guard let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeIdentifierKey],
            options: []
        ) else {
            return nil
        }
        return Set(volumes.compactMap { url in
            guard let value = try? url.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier else {
                return nil
            }
            return encodeResourceIdentifier(value)
        })
    }

    private static func gitMetadataEntryExistsAtOrAbove(_ root: URL) -> Bool {
        var candidate = root.standardizedFileURL
        while true {
            var metadata = stat()
            let outcome = candidate.appendingPathComponent(".git").path.withCString { path in
                let result = lstat(path, &metadata)
                return (result, errno)
            }
            if outcome.0 == 0 || outcome.1 != ENOENT {
                return true
            }
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path {
                return false
            }
            candidate = parent
        }
    }

    private static func underlyingPOSIXCode(in error: NSError) -> Int? {
        if error.domain == NSPOSIXErrorDomain {
            return error.code
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return underlyingPOSIXCode(in: underlying)
        }
        return nil
    }

    private static func samePhysicalPath(
        _ lhs: String,
        _ rhs: String,
        caseSensitive: Bool
    ) -> Bool {
        pathComponents(lhs, caseSensitive: caseSensitive)
            == pathComponents(rhs, caseSensitive: caseSensitive)
    }

    private static func isSameOrAncestor(
        _ ancestor: String,
        of descendant: String,
        caseSensitive: Bool
    ) -> Bool {
        let ancestorComponents = pathComponents(ancestor, caseSensitive: caseSensitive)
        let descendantComponents = pathComponents(descendant, caseSensitive: caseSensitive)
        guard ancestorComponents.count <= descendantComponents.count else { return false }
        return Array(descendantComponents.prefix(ancestorComponents.count)) == ancestorComponents
    }

    private static func pathComponents(_ path: String, caseSensitive: Bool) -> [String] {
        let components = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        return caseSensitive ? components : components.map { $0.lowercased() }
    }
}
