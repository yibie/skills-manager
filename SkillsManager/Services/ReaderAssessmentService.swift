import Darwin
import Foundation

enum ReaderDiagnosticSeverity: String, Equatable, Sendable {
    case actionRequired
    case compatibilityNote
    case informational
}

enum ReaderDiagnosticKind: Equatable, Sendable {
    case noKnownConflict
    case claudeSameSourceAtAnotherScope(scope: ReaderScopeDefinition.Kind)
    case claudeShadowedByDifferentSource(scope: ReaderScopeDefinition.Kind)
    case codexCoexistingDuplicate(scope: ReaderScopeDefinition.Kind)
    case codexCoexistingConflict(scope: ReaderScopeDefinition.Kind)
    case invocationSelectionUnverified(scope: ReaderScopeDefinition.Kind)
    case environmentNotFullyVerifiable(scopeID: String, reason: String)
    case claudeCommandNameCollisionSkillWins
}

struct ReaderDiagnostic: Equatable, Sendable {
    let readerID: String
    let surfaceID: String
    let kind: ReaderDiagnosticKind
    let severity: ReaderDiagnosticSeverity
    let relatedPath: URL?
}

enum ReaderScopeEntryOverride: Equatable, Sendable {
    case absent
    case definition(sourceURL: URL)
    case unavailable(reason: String)
}

struct ReaderAssessmentRequest: Sendable {
    let surfaceID: String
    let destinationID: String
    let projectURL: URL
    let invocationName: String
    let canonicalSourceURL: URL
    let homeURL: URL
    let scopeEntryOverrides: [String: ReaderScopeEntryOverride]

    init(
        surfaceID: String,
        destinationID: String,
        projectURL: URL,
        invocationName: String,
        canonicalSourceURL: URL,
        homeURL: URL,
        scopeEntryOverrides: [String: ReaderScopeEntryOverride] = [:]
    ) {
        self.surfaceID = surfaceID
        self.destinationID = destinationID
        self.projectURL = projectURL
        self.invocationName = invocationName
        self.canonicalSourceURL = canonicalSourceURL
        self.homeURL = homeURL
        self.scopeEntryOverrides = scopeEntryOverrides
    }
}

enum ReaderAssessmentError: Error, Equatable, LocalizedError {
    case unknownSurface(String)
    case destinationDoesNotBelongToSurface(destinationID: String, surfaceID: String)
    case invalidInvocationName(String)
    case unsupportedReader(String)

    var errorDescription: String? {
        switch self {
        case let .unknownSurface(surfaceID):
            String(localized: "Unknown Reader Surface: \(surfaceID)")
        case let .destinationDoesNotBelongToSurface(destinationID, surfaceID):
            String(localized: "Destination \(destinationID) does not belong to Reader Surface \(surfaceID).")
        case let .invalidInvocationName(name):
            String(localized: "Invalid Skill invocation name: \(name)")
        case let .unsupportedReader(readerID):
            String(localized: "Reader \(readerID) has no 2.1 assessment rules.")
        }
    }
}

struct ReaderAssessmentService {
    private let surfacesByID: [String: ProjectReaderSurfaceDefinition]
    private let destinationsByID: [String: SkillDestinationDefinition]

    init(
        readerSurfaces: [ProjectReaderSurfaceDefinition] = AgentRegistry.projectReaderSurfaces,
        destinations: [SkillDestinationDefinition] = AgentRegistry.skillDestinations
    ) {
        surfacesByID = Dictionary(uniqueKeysWithValues: readerSurfaces.map { ($0.id, $0) })
        destinationsByID = Dictionary(uniqueKeysWithValues: destinations.map { ($0.id, $0) })
    }

    func assess(_ request: ReaderAssessmentRequest) throws -> [ReaderDiagnostic] {
        guard isSafePathComponent(request.invocationName) else {
            throw ReaderAssessmentError.invalidInvocationName(request.invocationName)
        }
        guard let surface = surfacesByID[request.surfaceID] else {
            throw ReaderAssessmentError.unknownSurface(request.surfaceID)
        }
        guard let destination = destinationsByID[request.destinationID],
              destination.readerSurfaceIDs.contains(surface.id)
        else {
            throw ReaderAssessmentError.destinationDoesNotBelongToSurface(
                destinationID: request.destinationID,
                surfaceID: surface.id
            )
        }

        switch surface.readerID {
        case "claude-code":
            return assessClaude(request, surface: surface)
        case "codex":
            return assessCodex(request, surface: surface)
        default:
            throw ReaderAssessmentError.unsupportedReader(surface.readerID)
        }
    }

    func detectInstalledVersion(
        surfaceID: String,
        detector: ReaderVersionDetector = ReaderVersionDetector(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> InstalledReaderVersion {
        guard let surface = surfacesByID[surfaceID] else {
            throw ReaderAssessmentError.unknownSurface(surfaceID)
        }
        return detector.detect(surface: surface, environment: environment, homeURL: homeURL)
    }

    private func assessClaude(
        _ request: ReaderAssessmentRequest,
        surface: ProjectReaderSurfaceDefinition
    ) -> [ReaderDiagnostic] {
        var diagnostics: [ReaderDiagnostic] = []
        var foundDefinition = false
        var incomplete = false
        let orderedScopes = surface.scopes.sorted {
            claudePrecedence($0.kind) < claudePrecedence($1.kind)
        }

        for scope in orderedScopes {
            let inspection = inspect(scope: scope, request: request)
            switch inspection {
            case .absent:
                continue
            case let .unavailable(path, reason):
                incomplete = true
                diagnostics.append(
                    diagnostic(
                        readerID: surface.readerID,
                        surfaceID: surface.id,
                        kind: .environmentNotFullyVerifiable(scopeID: scope.id, reason: reason),
                        severity: .compatibilityNote,
                        path: path
                    )
                )
            case let .definition(path, sourceURL):
                foundDefinition = true
                if sameCanonicalSource(sourceURL, request.canonicalSourceURL) {
                    diagnostics.append(
                        diagnostic(
                            readerID: surface.readerID,
                            surfaceID: surface.id,
                            kind: .claudeSameSourceAtAnotherScope(scope: scope.kind),
                            severity: .compatibilityNote,
                            path: path
                        )
                    )
                } else {
                    diagnostics.append(
                        diagnostic(
                            readerID: surface.readerID,
                            surfaceID: surface.id,
                            kind: .claudeShadowedByDifferentSource(scope: scope.kind),
                            severity: .actionRequired,
                            path: path
                        )
                    )
                }
                // Claude uses the highest present enterprise/personal definition. Lower
                // scopes cannot change that outcome and must not create false diagnostics.
                break
            }

            if foundDefinition {
                break
            }
        }

        switch inspectClaudeCommand(request) {
        case .absent:
            break
        case let .definition(path, _):
            diagnostics.append(
                diagnostic(
                    readerID: surface.readerID,
                    surfaceID: surface.id,
                    kind: .claudeCommandNameCollisionSkillWins,
                    severity: .compatibilityNote,
                    path: path
                )
            )
        case let .unavailable(path, reason):
            incomplete = true
            diagnostics.append(
                diagnostic(
                    readerID: surface.readerID,
                    surfaceID: surface.id,
                    kind: .environmentNotFullyVerifiable(
                        scopeID: "claude-project-commands",
                        reason: reason
                    ),
                    severity: .compatibilityNote,
                    path: path
                )
            )
        }

        if !foundDefinition && !incomplete {
            diagnostics.insert(
                diagnostic(
                    readerID: surface.readerID,
                    surfaceID: surface.id,
                    kind: .noKnownConflict,
                    severity: .informational,
                    path: nil
                ),
                at: 0
            )
        }
        return diagnostics
    }

    private func assessCodex(
        _ request: ReaderAssessmentRequest,
        surface: ProjectReaderSurfaceDefinition
    ) -> [ReaderDiagnostic] {
        var diagnostics: [ReaderDiagnostic] = []
        var foundDefinition = false
        var incomplete = false

        for scope in surface.scopes {
            switch inspect(scope: scope, request: request) {
            case .absent:
                continue
            case let .unavailable(path, reason):
                incomplete = true
                diagnostics.append(
                    diagnostic(
                        readerID: surface.readerID,
                        surfaceID: surface.id,
                        kind: .environmentNotFullyVerifiable(scopeID: scope.id, reason: reason),
                        severity: .compatibilityNote,
                        path: path
                    )
                )
            case let .definition(path, sourceURL):
                foundDefinition = true
                let sameSource = sameCanonicalSource(sourceURL, request.canonicalSourceURL)
                diagnostics.append(
                    diagnostic(
                        readerID: surface.readerID,
                        surfaceID: surface.id,
                        kind: sameSource
                            ? .codexCoexistingDuplicate(scope: scope.kind)
                            : .codexCoexistingConflict(scope: scope.kind),
                        severity: sameSource ? .compatibilityNote : .actionRequired,
                        path: path
                    )
                )
                diagnostics.append(
                    diagnostic(
                        readerID: surface.readerID,
                        surfaceID: surface.id,
                        kind: .invocationSelectionUnverified(scope: scope.kind),
                        severity: .compatibilityNote,
                        path: path
                    )
                )
            }
        }

        if !foundDefinition && !incomplete {
            diagnostics.append(
                diagnostic(
                    readerID: surface.readerID,
                    surfaceID: surface.id,
                    kind: .noKnownConflict,
                    severity: .informational,
                    path: nil
                )
            )
        }
        return diagnostics
    }

    private func inspect(
        scope: ReaderScopeDefinition,
        request: ReaderAssessmentRequest
    ) -> ScopeEntryInspection {
        if let override = request.scopeEntryOverrides[scope.id] {
            let path = scope.location.resolve(homeURL: request.homeURL)?
                .appendingPathComponent(request.invocationName)
            switch override {
            case .absent:
                return .absent
            case let .definition(sourceURL):
                return .definition(path: path ?? sourceURL, sourceURL: sourceURL)
            case let .unavailable(reason):
                return .unavailable(path: path, reason: reason)
            }
        }
        switch scope.location {
        case let .unavailable(reason):
            return .unavailable(path: nil, reason: reason)
        case .homeRelative, .absolute:
            guard let root = scope.location.resolve(homeURL: request.homeURL) else {
                return .unavailable(path: nil, reason: String(localized: "The Reader scope cannot be resolved."))
            }
            let entry = root.appendingPathComponent(request.invocationName)
            return inspectSkillEntry(at: entry)
        }
    }

    private func inspectClaudeCommand(_ request: ReaderAssessmentRequest) -> ScopeEntryInspection {
        let command = request.projectURL
            .appendingPathComponent(".claude/commands")
            .appendingPathComponent(request.invocationName)
            .appendingPathExtension("md")
        return inspectFileEntry(at: command)
    }

    private func inspectSkillEntry(at entryURL: URL) -> ScopeEntryInspection {
        switch fileType(at: entryURL) {
        case .missing:
            return .absent
        case let .unavailable(reason):
            return .unavailable(path: entryURL, reason: reason)
        case .symbolicLink:
            do {
                let rawTarget = try FileManager.default.destinationOfSymbolicLink(atPath: entryURL.path)
                let target: URL
                if rawTarget.hasPrefix("/") {
                    target = URL(fileURLWithPath: rawTarget)
                } else {
                    target = entryURL.deletingLastPathComponent().appendingPathComponent(rawTarget)
                }
                return inspectResolvedSkillDirectory(target, reportedPath: entryURL)
            } catch {
                return .unavailable(path: entryURL, reason: error.localizedDescription)
            }
        case .directory:
            return inspectResolvedSkillDirectory(entryURL, reportedPath: entryURL)
        case .other:
            return .unavailable(path: entryURL, reason: String(localized: "The same-name Reader entry is not a Skill directory."))
        }
    }

    private func inspectResolvedSkillDirectory(
        _ directoryURL: URL,
        reportedPath: URL
    ) -> ScopeEntryInspection {
        let canonicalDirectory = directoryURL.standardizedFileURL.resolvingSymlinksInPath()
        switch fileType(at: canonicalDirectory) {
        case .missing:
            return .unavailable(path: reportedPath, reason: String(localized: "The same-name Reader entry is dangling."))
        case let .unavailable(reason):
            return .unavailable(path: reportedPath, reason: reason)
        case .directory:
            let skillFile = canonicalDirectory.appendingPathComponent("SKILL.md")
            switch fileType(at: skillFile) {
            case .missing:
                return .absent
            case let .unavailable(reason):
                return .unavailable(path: reportedPath, reason: reason)
            case .directory:
                return .unavailable(path: reportedPath, reason: String(localized: "SKILL.md is a directory."))
            case .symbolicLink, .other:
                guard access(skillFile.path, R_OK) == 0 else {
                    return .unavailable(
                        path: reportedPath,
                        reason: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO).localizedDescription
                    )
                }
                return .definition(path: reportedPath, sourceURL: canonicalDirectory)
            }
        case .symbolicLink, .other:
            return .unavailable(path: reportedPath, reason: String(localized: "The Reader entry target is not a Skill directory."))
        }
    }

    private func inspectFileEntry(at entryURL: URL) -> ScopeEntryInspection {
        switch fileType(at: entryURL) {
        case .missing:
            return .absent
        case let .unavailable(reason):
            return .unavailable(path: entryURL, reason: reason)
        case .directory:
            return .unavailable(path: entryURL, reason: String(localized: "The command entry is a directory."))
        case .symbolicLink, .other:
            guard access(entryURL.path, R_OK) == 0 else {
                return .unavailable(
                    path: entryURL,
                    reason: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO).localizedDescription
                )
            }
            return .definition(path: entryURL, sourceURL: entryURL)
        }
    }

    private func fileType(at url: URL) -> InspectedFileType {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR {
                return .missing
            }
            return .unavailable(
                POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription
            )
        }

        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            return .directory
        case S_IFLNK:
            return .symbolicLink
        default:
            return .other
        }
    }

    private func sameCanonicalSource(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.standardizedFileURL.resolvingSymlinksInPath().path
            == rhs.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func claudePrecedence(_ scope: ReaderScopeDefinition.Kind) -> Int {
        switch scope {
        case .enterprise:
            0
        case .personal:
            1
        case .user, .admin, .system:
            2
        }
    }

    private func diagnostic(
        readerID: String,
        surfaceID: String,
        kind: ReaderDiagnosticKind,
        severity: ReaderDiagnosticSeverity,
        path: URL?
    ) -> ReaderDiagnostic {
        ReaderDiagnostic(
            readerID: readerID,
            surfaceID: surfaceID,
            kind: kind,
            severity: severity,
            relatedPath: path
        )
    }

    private func isSafePathComponent(_ value: String) -> Bool {
        !value.isEmpty
            && value != "."
            && value != ".."
            && !value.contains("/")
            && !value.contains("\0")
    }
}

private enum ScopeEntryInspection {
    case absent
    case definition(path: URL, sourceURL: URL)
    case unavailable(path: URL?, reason: String)
}

private enum InspectedFileType {
    case missing
    case directory
    case symbolicLink
    case other
    case unavailable(String)
}
