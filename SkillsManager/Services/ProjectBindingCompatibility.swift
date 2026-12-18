import Foundation

enum CompatibilityPurpose: String, Decodable, Sendable {
    case stableQualification
    case migrationImpact
}

enum CompatibilityEdgeStatus: String, Decodable, Sendable {
    case candidate
    case validated
    case observed
}

enum CompatibilityValidationResult: String, Decodable, Sendable {
    case passed
    case failed
    case notRun
    case legacyNotDiscovered
}

struct CompatibilityDocumentation: Decodable, Equatable, Sendable {
    let sourceURL: String
    let section: String
    let verifiedAt: String
    let verbatimEvidence: String
    let minimumCapabilityVersion: String?
}

struct CompatibilityScenario: Decodable, Equatable, Sendable {
    let scenarioID: String
    let result: CompatibilityValidationResult
    let symlinkResult: String
    let discoveryBehavior: String
    let invocationBehavior: String
    let duplicateDiscovery: String
    let invocation: String?
    let verbatimOutput: String
}

struct CompatibilityValidation: Decodable, Equatable, Sendable {
    let readerVersion: String
    let testedAt: String
    let result: CompatibilityValidationResult
    let failureReason: String?
    let evidenceFile: String?
    let evidenceFiles: [String]?
    let scenarios: [CompatibilityScenario]

    var allEvidenceFiles: [String] {
        if let evidenceFiles {
            return evidenceFiles
        }
        return evidenceFile.map { [$0] } ?? []
    }
}

struct CompatibilityEdge: Decodable, Equatable, Sendable {
    let readerID: String
    let surfaceID: String
    let destinationID: String
    let purpose: CompatibilityPurpose
    let status: CompatibilityEdgeStatus
    let documentation: CompatibilityDocumentation?
    let evidenceReason: String?
    let validations: [CompatibilityValidation]
}

enum MigrationReaderEvidenceKind: String, Decodable, Sendable {
    case documented
    case versionedCanary
}

struct MigrationReaderInventoryEntry: Decodable, Equatable, Sendable {
    let readerID: String
    let displayName: String
    let evidenceKind: MigrationReaderEvidenceKind
    let surfaceID: String?
    let documentation: CompatibilityDocumentation?
    let evidenceReason: String?
}

struct MigrationReaderInventory: Decodable, Equatable, Sendable {
    let destinationID: String
    let readers: [MigrationReaderInventoryEntry]
}

struct ProjectBindingCompatibilityMatrix: Decodable, Equatable, Sendable {
    let schemaVersion: Int
    let generatedAt: String
    let edges: [CompatibilityEdge]
    let migrationReaderInventories: [MigrationReaderInventory]?
}

enum ProjectBindingCompatibilityError: Error, Equatable, LocalizedError {
    case missingResource
    case malformedJSON(String)
    case unsupportedSchemaVersion(Int)
    case invalidMatrix(String)

    var errorDescription: String? {
        switch self {
        case .missingResource:
            String(localized: "Project Binding compatibility evidence is missing.")
        case let .malformedJSON(reason):
            String(localized: "Project Binding compatibility evidence is malformed: \(reason)")
        case let .unsupportedSchemaVersion(version):
            String(localized: "Project Binding compatibility schema \(version) is not supported.")
        case let .invalidMatrix(reason):
            String(localized: "Project Binding compatibility evidence is invalid: \(reason)")
        }
    }
}

struct QualifiedProjectDestination: Equatable, Sendable {
    let definition: SkillDestinationDefinition
    let destinationURL: URL
    let readerSurfaceIDs: Set<String>
}

struct SemanticReaderVersion: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible {
    let major: Int
    let minor: Int
    let patch: Int
    let prerelease: String?

    var description: String {
        let base = "\(major).\(minor).\(patch)"
        return prerelease.map { "\(base)-\($0)" } ?? base
    }

    static func parse(from text: String) -> SemanticReaderVersion? {
        let pattern = #"(?<![0-9])([0-9]+)\.([0-9]+)\.([0-9]+)(?:-([0-9A-Za-z.-]+))?"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                  in: text,
                  range: NSRange(text.startIndex..., in: text)
              ),
              let majorRange = Range(match.range(at: 1), in: text),
              let minorRange = Range(match.range(at: 2), in: text),
              let patchRange = Range(match.range(at: 3), in: text),
              let major = Int(text[majorRange]),
              let minor = Int(text[minorRange]),
              let patch = Int(text[patchRange])
        else {
            return nil
        }

        let prerelease: String?
        if match.range(at: 4).location != NSNotFound,
           let range = Range(match.range(at: 4), in: text) {
            prerelease = String(text[range])
        } else {
            prerelease = nil
        }

        return SemanticReaderVersion(major: major, minor: minor, patch: patch, prerelease: prerelease)
    }

    static func < (lhs: SemanticReaderVersion, rhs: SemanticReaderVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (nil, .some):
            return false
        case (.some, nil):
            return true
        case let (.some(left), .some(right)):
            return left.localizedStandardCompare(right) == .orderedAscending
        }
    }
}

enum InstalledReaderVersion: Equatable, Sendable {
    case detected(rawOutput: String, version: SemanticReaderVersion)
    case versionUnknown(rawOutput: String?)
    case notInstalled
}

enum ReaderVersionAssessment: Equatable, Sendable {
    case validated(SemanticReaderVersion)
    case allowedNotRevalidated(SemanticReaderVersion)
    case unsupported(installed: SemanticReaderVersion, minimum: SemanticReaderVersion)
    case versionUnknown
    case notInstalled

    var requiresAction: Bool {
        if case .unsupported = self {
            return true
        }
        return false
    }

    var isCompatibilityNote: Bool {
        switch self {
        case .allowedNotRevalidated, .versionUnknown:
            true
        case .validated, .unsupported, .notInstalled:
            false
        }
    }
}

struct MigrationImpactEvidence: Equatable, Sendable {
    let readerVersion: SemanticReaderVersion
    let testedAt: String
    let scenarios: [CompatibilityScenario]

    func scenario(_ id: String) -> CompatibilityScenario? {
        scenarios.first { $0.scenarioID == id }
    }
}

enum MigrationImpactAssessment: Equatable, Sendable {
    case observed(MigrationImpactEvidence)
    case legacyNotDiscovered(readerVersion: SemanticReaderVersion, testedAt: String)
    case unknown(String)
}

enum MigrationReaderEvidenceAssessment: Equatable, Sendable {
    case established(String)
    case absent(String)
    case unknown(String)
}

struct MigrationReaderSetAssessment: Equatable, Sendable {
    let destinationID: String
    let evidenceByReader: [GlobalSkillReaderDefinition: MigrationReaderEvidenceAssessment]
    let inventoryError: String?

    var cleanupEvidenceComplete: Bool {
        inventoryError == nil && !evidenceByReader.values.contains {
            if case .unknown = $0 { return true }
            return false
        }
    }
}

struct ProjectBindingCompatibility: Sendable {
    private static let requiredStableScenarios: Set<String> = [
        "project-only",
        "user-project-same",
        "user-project-different",
    ]
    private static let requiredCodexLegacyScenarios: Set<String> = [
        "legacy-only",
        "canonical-legacy-same",
        "canonical-legacy-different",
    ]

    let matrix: ProjectBindingCompatibilityMatrix
    private let destinationsByID: [String: SkillDestinationDefinition]
    private let surfacesByID: [String: ProjectReaderSurfaceDefinition]

    init(
        data: Data,
        destinations: [SkillDestinationDefinition] = AgentRegistry.skillDestinations,
        readerSurfaces: [ProjectReaderSurfaceDefinition] = AgentRegistry.projectReaderSurfaces
    ) throws {
        try CompatibilityJSONSchema.validate(data)

        do {
            matrix = try JSONDecoder().decode(ProjectBindingCompatibilityMatrix.self, from: data)
        } catch {
            throw ProjectBindingCompatibilityError.malformedJSON(error.localizedDescription)
        }

        destinationsByID = Dictionary(uniqueKeysWithValues: destinations.map { ($0.id, $0) })
        surfacesByID = Dictionary(uniqueKeysWithValues: readerSurfaces.map { ($0.id, $0) })
        try validateMatrix()
    }

    static func loadBundled(bundle: Bundle = .main) throws -> ProjectBindingCompatibility {
        guard let url = bundle.url(
            forResource: "ProjectBindingCompatibility",
            withExtension: "json"
        ) else {
            throw ProjectBindingCompatibilityError.missingResource
        }
        return try ProjectBindingCompatibility(data: Data(contentsOf: url))
    }

    var stableEdges: [CompatibilityEdge] {
        matrix.edges.filter { edge in
            edge.purpose == .stableQualification
                && edge.status == .validated
                && edge.validations.contains(where: stableValidationPassed)
        }
    }

    func stableProjectDestinations(
        projectURL: URL,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [QualifiedProjectDestination] {
        let grouped = Dictionary(grouping: stableEdges, by: \.destinationID)
        return grouped.compactMap { destinationID, edges in
            guard let definition = destinationsByID[destinationID],
                  definition.stableEligible,
                  case .projectRelative = definition.location
            else {
                return nil
            }

            return QualifiedProjectDestination(
                definition: definition,
                destinationURL: definition.location.resolve(projectURL: projectURL, homeURL: homeURL),
                readerSurfaceIDs: Set(edges.map(\.surfaceID))
            )
        }
        .sorted { $0.definition.id < $1.definition.id }
    }

    func edge(
        surfaceID: String,
        destinationID: String,
        purpose: CompatibilityPurpose
    ) -> CompatibilityEdge? {
        matrix.edges.first {
            $0.surfaceID == surfaceID
                && $0.destinationID == destinationID
                && $0.purpose == purpose
        }
    }

    func versionAssessment(
        for edge: CompatibilityEdge,
        installedVersion: InstalledReaderVersion
    ) -> ReaderVersionAssessment {
        switch installedVersion {
        case .notInstalled:
            return .notInstalled
        case .versionUnknown:
            return .versionUnknown
        case let .detected(_, installed):
            let validatedVersions = Set(
                edge.validations
                    .filter { $0.result == .passed }
                    .compactMap { SemanticReaderVersion.parse(from: $0.readerVersion) }
            )
            if validatedVersions.contains(installed) {
                return .validated(installed)
            }
            if let rawMinimum = edge.documentation?.minimumCapabilityVersion,
               let minimum = SemanticReaderVersion.parse(from: rawMinimum),
               installed < minimum {
                return .unsupported(installed: installed, minimum: minimum)
            }
            return .allowedNotRevalidated(installed)
        }
    }

    func migrationImpactAssessment(
        surfaceID: String,
        destinationID: String,
        installedVersion: InstalledReaderVersion
    ) -> MigrationImpactAssessment {
        guard let edge = edge(
            surfaceID: surfaceID,
            destinationID: destinationID,
            purpose: .migrationImpact
        ) else {
            return .unknown(String(localized: "Migration-impact evidence is missing."))
        }
        guard case let .detected(_, installed) = installedVersion else {
            switch installedVersion {
            case .notInstalled:
                return .unknown(String(localized: "The Reader is not installed."))
            case .versionUnknown:
                return .unknown(String(localized: "The installed Reader version could not be verified."))
            case .detected:
                preconditionFailure("handled above")
            }
        }
        guard let validation = edge.validations.first(where: {
            SemanticReaderVersion.parse(from: $0.readerVersion) == installed
        }) else {
            return .unknown(String(localized: "The installed Reader version has no committed migration Canary."))
        }
        switch validation.result {
        case .legacyNotDiscovered:
            return .legacyNotDiscovered(
                readerVersion: installed,
                testedAt: validation.testedAt
            )
        case .passed:
            let scenarioIDs = Set(validation.scenarios.map(\.scenarioID))
            guard Self.requiredCodexLegacyScenarios.isSubset(of: scenarioIDs),
                  validation.scenarios.allSatisfy({ $0.result == .passed }),
                  validation.scenarios.first(where: { $0.scenarioID == "legacy-only" })?
                    .discoveryBehavior == "discoveredAndInvoked"
            else {
                return .unknown(String(localized: "The migration Canary is missing a required successful scenario."))
            }
            return .observed(MigrationImpactEvidence(
                readerVersion: installed,
                testedAt: validation.testedAt,
                scenarios: validation.scenarios
            ))
        case .failed, .notRun:
            return .unknown(validation.failureReason ?? String(localized: "The migration Canary did not run successfully."))
        }
    }

    func migrationReaderSetAssessment(
        destinationID: String,
        installedVersions: [String: InstalledReaderVersion]
    ) -> MigrationReaderSetAssessment {
        guard let inventory = matrix.migrationReaderInventories?.first(where: {
            $0.destinationID == destinationID
        }) else {
            return MigrationReaderSetAssessment(
                destinationID: destinationID,
                evidenceByReader: [:],
                inventoryError: String(localized: "The migration Reader inventory is missing.")
            )
        }

        var evidenceByReader: [GlobalSkillReaderDefinition: MigrationReaderEvidenceAssessment] = [:]
        for entry in inventory.readers {
            let reader = GlobalSkillReaderDefinition(
                id: entry.readerID,
                displayName: entry.displayName
            )
            switch entry.evidenceKind {
            case .documented:
                guard let documentation = entry.documentation else {
                    evidenceByReader[reader] = .unknown(String(localized: "Official documentation evidence is missing."))
                    continue
                }
                evidenceByReader[reader] = .established(
                    String(localized: "Official docs · \(documentation.section) · verified \(documentation.verifiedAt)")
                )
            case .versionedCanary:
                guard let surfaceID = entry.surfaceID,
                      let installedVersion = installedVersions[surfaceID] else {
                    evidenceByReader[reader] = .unknown(
                        entry.evidenceReason ?? String(localized: "The installed Reader version is unavailable.")
                    )
                    continue
                }
                switch migrationImpactAssessment(
                    surfaceID: surfaceID,
                    destinationID: destinationID,
                    installedVersion: installedVersion
                ) {
                case let .observed(evidence):
                    evidenceByReader[reader] = .established(
                        "Canary \(evidence.readerVersion) · tested \(evidence.testedAt)"
                    )
                case let .legacyNotDiscovered(version, testedAt):
                    evidenceByReader[reader] = .absent(
                        String(localized: "Canary \(version.description) did not discover this root · tested \(testedAt)")
                    )
                case let .unknown(reason):
                    evidenceByReader[reader] = .unknown(reason)
                }
            }
        }
        return MigrationReaderSetAssessment(
            destinationID: destinationID,
            evidenceByReader: evidenceByReader,
            inventoryError: nil
        )
    }

    private func validateMatrix() throws {
        guard matrix.schemaVersion == 1 else {
            throw ProjectBindingCompatibilityError.unsupportedSchemaVersion(matrix.schemaVersion)
        }
        guard !matrix.generatedAt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProjectBindingCompatibilityError.invalidMatrix("generatedAt is empty")
        }
        guard !matrix.edges.isEmpty else {
            throw ProjectBindingCompatibilityError.invalidMatrix("edges is empty")
        }

        var edgeKeys = Set<String>()
        for edge in matrix.edges {
            let edgeKey = [edge.readerID, edge.surfaceID, edge.destinationID, edge.purpose.rawValue]
                .joined(separator: "|")
            guard edgeKeys.insert(edgeKey).inserted else {
                throw ProjectBindingCompatibilityError.invalidMatrix("duplicate edge \(edgeKey)")
            }
            guard let surface = surfacesByID[edge.surfaceID], surface.readerID == edge.readerID else {
                throw ProjectBindingCompatibilityError.invalidMatrix(
                    "unknown Reader Surface \(edge.readerID)/\(edge.surfaceID)"
                )
            }
            guard let destination = destinationsByID[edge.destinationID],
                  destination.readerSurfaceIDs.contains(edge.surfaceID)
            else {
                throw ProjectBindingCompatibilityError.invalidMatrix(
                    "Destination \(edge.destinationID) is not defined for \(edge.surfaceID)"
                )
            }

            switch edge.purpose {
            case .stableQualification:
                guard destination.stableEligible, case .projectRelative = destination.location else {
                    throw ProjectBindingCompatibilityError.invalidMatrix(
                        "Stable edge \(edgeKey) does not identify a project Destination"
                    )
                }
                guard edge.status != .observed else {
                    throw ProjectBindingCompatibilityError.invalidMatrix(
                        "Stable edge \(edgeKey) cannot use migration observation status"
                    )
                }
                try validateDocumentation(edge.documentation, edgeKey: edgeKey)
            case .migrationImpact:
                guard edge.status != .validated else {
                    throw ProjectBindingCompatibilityError.invalidMatrix(
                        "Migration-only edge \(edgeKey) cannot be validated for Stable"
                    )
                }
                if edge.destinationID == "codex-legacy-user-skills",
                   edge.status == .observed,
                   !edge.validations.contains(where: { validation in
                       if validation.result == .legacyNotDiscovered { return true }
                       guard validation.result == .passed else { return false }
                       return Self.requiredCodexLegacyScenarios.isSubset(
                           of: Set(validation.scenarios.map(\.scenarioID))
                       )
                   }) {
                    throw ProjectBindingCompatibilityError.invalidMatrix(
                        "Observed Codex legacy edge lacks the three migration scenarios"
                    )
                }
            }

            for validation in edge.validations {
                guard !validation.readerVersion.isEmpty,
                      !validation.testedAt.isEmpty,
                      !validation.allEvidenceFiles.isEmpty,
                      validation.allEvidenceFiles.allSatisfy({ !$0.isEmpty })
                else {
                    throw ProjectBindingCompatibilityError.invalidMatrix(
                        "Validation metadata is incomplete for \(edgeKey)"
                    )
                }
                if validation.result == .passed {
                    guard !validation.scenarios.isEmpty,
                          validation.scenarios.allSatisfy({ $0.result == .passed }),
                          SemanticReaderVersion.parse(from: validation.readerVersion) != nil,
                          Set(validation.scenarios.map(\.scenarioID)).count == validation.scenarios.count
                    else {
                        throw ProjectBindingCompatibilityError.invalidMatrix(
                            "Passed validation contains incomplete scenarios for \(edgeKey)"
                        )
                    }
                }
            }

            if edge.status == .validated {
                guard edge.purpose == .stableQualification,
                      edge.validations.contains(where: stableValidationPassed)
                else {
                    throw ProjectBindingCompatibilityError.invalidMatrix(
                        "Validated edge \(edgeKey) lacks the Stable three-scenario gate"
                    )
                }
            }
        }

        var inventoryDestinationIDs = Set<String>()
        for inventory in matrix.migrationReaderInventories ?? [] {
            guard inventoryDestinationIDs.insert(inventory.destinationID).inserted else {
                throw ProjectBindingCompatibilityError.invalidMatrix(
                    "duplicate migration Reader inventory \(inventory.destinationID)"
                )
            }
            guard let destination = destinationsByID[inventory.destinationID],
                  !destination.stableEligible,
                  case .homeRelative = destination.location,
                  !inventory.readers.isEmpty else {
                throw ProjectBindingCompatibilityError.invalidMatrix(
                    "invalid migration Reader inventory \(inventory.destinationID)"
                )
            }
            var readerIDs = Set<String>()
            for reader in inventory.readers {
                let key = "\(inventory.destinationID)|\(reader.readerID)"
                guard !reader.readerID.isEmpty,
                      !reader.displayName.isEmpty,
                      readerIDs.insert(reader.readerID).inserted else {
                    throw ProjectBindingCompatibilityError.invalidMatrix(
                        "duplicate or incomplete migration Reader \(key)"
                    )
                }
                switch reader.evidenceKind {
                case .documented:
                    try validateDocumentation(reader.documentation, edgeKey: key)
                    guard reader.surfaceID == nil else {
                        throw ProjectBindingCompatibilityError.invalidMatrix(
                            "documented migration Reader \(key) must not claim a Canary Surface"
                        )
                    }
                case .versionedCanary:
                    guard reader.documentation == nil,
                          let surfaceID = reader.surfaceID,
                          matrix.edges.contains(where: {
                              $0.readerID == reader.readerID
                                  && $0.surfaceID == surfaceID
                                  && $0.destinationID == inventory.destinationID
                                  && $0.purpose == .migrationImpact
                          }) else {
                        throw ProjectBindingCompatibilityError.invalidMatrix(
                            "versioned migration Reader \(key) lacks its migration edge"
                        )
                    }
                }
            }
        }
    }

    private func validateDocumentation(
        _ documentation: CompatibilityDocumentation?,
        edgeKey: String
    ) throws {
        guard let documentation,
              !documentation.sourceURL.isEmpty,
              !documentation.section.isEmpty,
              !documentation.verifiedAt.isEmpty,
              !documentation.verbatimEvidence.isEmpty
        else {
            throw ProjectBindingCompatibilityError.invalidMatrix(
                "Stable edge \(edgeKey) lacks official documentation evidence"
            )
        }

        if let minimum = documentation.minimumCapabilityVersion,
           SemanticReaderVersion.parse(from: minimum) == nil {
            throw ProjectBindingCompatibilityError.invalidMatrix(
                "Stable edge \(edgeKey) has an invalid explicit minimum version"
            )
        }
    }

    private func stableValidationPassed(_ validation: CompatibilityValidation) -> Bool {
        validation.result == .passed
            && Self.requiredStableScenarios.isSubset(of: Set(validation.scenarios.map(\.scenarioID)))
            && validation.scenarios.allSatisfy { $0.result == .passed }
    }
}

struct ReaderVersionDetector {
    var processRunner = BoundedProcessRunner()

    func detect(
        surface: ProjectReaderSurfaceDefinition,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        executableResolver: (String, [String: String], String) -> String? = {
            ExecutableLocator.resolve(command: $0, environment: $1, homePath: $2)
        }
    ) -> InstalledReaderVersion {
        guard let executable = executableResolver(surface.executableName, environment, homeURL.path) else {
            return .notInstalled
        }

        do {
            let result = try processRunner.run(
                executableURL: URL(fileURLWithPath: executable),
                arguments: surface.versionArguments,
                environment: ExecutableLocator.buildEnvironment(
                    base: environment,
                    homePath: homeURL.path,
                    resolvedExecutable: executable
                )
            )
            let output = String(decoding: result.stdout + result.stderr, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard result.terminationStatus == 0,
                  !result.timedOut,
                  !result.stdoutTruncated,
                  !result.stderrTruncated,
                  let version = SemanticReaderVersion.parse(from: output)
            else {
                return .versionUnknown(rawOutput: output.isEmpty ? nil : output)
            }
            return .detected(rawOutput: output, version: version)
        } catch {
            return .versionUnknown(rawOutput: nil)
        }
    }
}

private enum CompatibilityJSONSchema {
    static func validate(_ data: Data) throws {
        let value: Any
        do {
            value = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ProjectBindingCompatibilityError.malformedJSON(error.localizedDescription)
        }

        let root = try object(value, context: "root")
        try keys(
            root,
            allowed: ["schemaVersion", "generatedAt", "edges", "migrationReaderInventories"],
            context: "root"
        )
        let edges = try array(root["edges"], context: "edges")

        for (edgeIndex, edgeValue) in edges.enumerated() {
            let context = "edges[\(edgeIndex)]"
            let edge = try object(edgeValue, context: context)
            try keys(
                edge,
                allowed: [
                    "readerID", "surfaceID", "destinationID", "purpose", "status",
                    "documentation", "evidenceReason", "validations",
                ],
                context: context
            )

            if let documentationValue = edge["documentation"], !(documentationValue is NSNull) {
                let documentation = try object(documentationValue, context: "\(context).documentation")
                try keys(
                    documentation,
                    allowed: [
                        "sourceURL", "section", "verifiedAt", "verbatimEvidence",
                        "minimumCapabilityVersion",
                    ],
                    context: "\(context).documentation"
                )
            }

            let validations = try array(edge["validations"], context: "\(context).validations")
            for (validationIndex, validationValue) in validations.enumerated() {
                let validationContext = "\(context).validations[\(validationIndex)]"
                let validation = try object(validationValue, context: validationContext)
                try keys(
                    validation,
                    allowed: [
                        "readerVersion", "testedAt", "result", "failureReason", "evidenceFile",
                        "evidenceFiles", "scenarios",
                    ],
                    context: validationContext
                )

                let scenarios = try array(validation["scenarios"], context: "\(validationContext).scenarios")
                for (scenarioIndex, scenarioValue) in scenarios.enumerated() {
                    let scenarioContext = "\(validationContext).scenarios[\(scenarioIndex)]"
                    let scenario = try object(scenarioValue, context: scenarioContext)
                    try keys(
                        scenario,
                        allowed: [
                            "scenarioID", "result", "symlinkResult", "discoveryBehavior",
                            "invocationBehavior", "duplicateDiscovery", "invocation", "verbatimOutput",
                        ],
                        context: scenarioContext
                    )
                }
            }
        }


        if let inventoryValue = root["migrationReaderInventories"] {
            let inventories = try array(
                inventoryValue,
                context: "migrationReaderInventories"
            )
            for (inventoryIndex, inventoryValue) in inventories.enumerated() {
                let context = "migrationReaderInventories[\(inventoryIndex)]"
                let inventory = try object(inventoryValue, context: context)
                try keys(
                    inventory,
                    allowed: ["destinationID", "readers"],
                    context: context
                )
                let readers = try array(inventory["readers"], context: "\(context).readers")
                for (readerIndex, readerValue) in readers.enumerated() {
                    let readerContext = "\(context).readers[\(readerIndex)]"
                    let reader = try object(readerValue, context: readerContext)
                    try keys(
                        reader,
                        allowed: [
                            "readerID", "displayName", "evidenceKind", "surfaceID",
                            "documentation", "evidenceReason",
                        ],
                        context: readerContext
                    )
                    if let documentationValue = reader["documentation"],
                       !(documentationValue is NSNull) {
                        let documentation = try object(
                            documentationValue,
                            context: "\(readerContext).documentation"
                        )
                        try keys(
                            documentation,
                            allowed: [
                                "sourceURL", "section", "verifiedAt", "verbatimEvidence",
                                "minimumCapabilityVersion",
                            ],
                            context: "\(readerContext).documentation"
                        )
                    }
                }
            }
        }
    }

    private static func object(_ value: Any?, context: String) throws -> [String: Any] {
        guard let value, let object = value as? [String: Any] else {
            throw ProjectBindingCompatibilityError.malformedJSON("\(context) must be an object")
        }
        return object
    }

    private static func array(_ value: Any?, context: String) throws -> [Any] {
        guard let value, let array = value as? [Any] else {
            throw ProjectBindingCompatibilityError.malformedJSON("\(context) must be an array")
        }
        return array
    }

    private static func keys(
        _ object: [String: Any],
        allowed: Set<String>,
        context: String
    ) throws {
        let unknown = Set(object.keys).subtracting(allowed)
        guard unknown.isEmpty else {
            throw ProjectBindingCompatibilityError.malformedJSON(
                "\(context) contains unknown keys: \(unknown.sorted().joined(separator: ", "))"
            )
        }
    }
}
