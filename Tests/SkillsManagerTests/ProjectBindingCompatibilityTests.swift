import Foundation
import Testing
@testable import SkillsManager

struct ProjectBindingCompatibilityTests {
    @Test
    func bundledMatrixAdmitsOnlyValidatedStableProjectDestinations() throws {
        let compatibility = try ProjectBindingCompatibility.loadBundled()
        let project = URL(fileURLWithPath: "/tmp/example-project")
        let destinations = compatibility.stableProjectDestinations(projectURL: project)

        #expect(destinations.map(\.definition.id) == ["agents-project-skills"])
        #expect(destinations.first?.destinationURL.path == "/tmp/example-project/.agents/skills")
        #expect(destinations.first?.readerSurfaceIDs == ["codex-cli"])
        #expect(
            compatibility.edge(
                surfaceID: "claude-code-cli",
                destinationID: "claude-project-skills",
                purpose: .stableQualification
            )?.documentation?.minimumCapabilityVersion == nil
        )
        #expect(
            !destinations.contains { $0.definition.id == "codex-legacy-user-skills" }
        )
        #expect(
            !destinations.contains { $0.definition.id == "claude-project-skills" }
        )
    }

    @Test
    func migrationReaderInventoriesAreEvidenceBackedAndExcludeUndocumentedReaders() throws {
        let compatibility = try ProjectBindingCompatibility.loadBundled()
        let version = InstalledReaderVersion.detected(
            rawOutput: "codex-cli 0.147.0",
            version: try #require(SemanticReaderVersion.parse(from: "0.147.0"))
        )
        let installed = ["codex-cli": version]
        let legacy = compatibility.migrationReaderSetAssessment(
            destinationID: "codex-legacy-user-skills",
            installedVersions: installed
        )
        let official = compatibility.migrationReaderSetAssessment(
            destinationID: "agents-user-skills",
            installedVersions: installed
        )

        #expect(legacy.cleanupEvidenceComplete)
        #expect(official.cleanupEvidenceComplete)
        #expect(Set(legacy.evidenceByReader.keys.map(\.displayName)) == [
            "Codex CLI", "Cursor", "Warp",
        ])
        #expect(Set(official.evidenceByReader.keys.map(\.displayName)) == [
            "Codex CLI", "Cursor", "Warp",
        ])
        #expect(!legacy.evidenceByReader.keys.contains { $0.displayName == "Cline" })
        #expect(!official.evidenceByReader.keys.contains { $0.displayName == "Cline" })
    }

    @Test
    func missingMigrationReaderInventoryFailsClosed() throws {
        let compatibility = try ProjectBindingCompatibility(data: jsonData(validMatrix()))
        let assessment = compatibility.migrationReaderSetAssessment(
            destinationID: "codex-legacy-user-skills",
            installedVersions: [:]
        )

        #expect(!assessment.cleanupEvidenceComplete)
        #expect(assessment.inventoryError != nil)
    }

    @Test
    func strictSchemaRejectsUnknownKeysAndEnums() throws {
        var root = validMatrix()
        root["unexpected"] = true
        #expect(throws: ProjectBindingCompatibilityError.self) {
            _ = try ProjectBindingCompatibility(data: jsonData(root))
        }

        var invalidEnum = validMatrix()
        var edges = try #require(invalidEnum["edges"] as? [[String: Any]])
        edges[0]["purpose"] = "stableMaybe"
        invalidEnum["edges"] = edges
        #expect(throws: ProjectBindingCompatibilityError.self) {
            _ = try ProjectBindingCompatibility(data: jsonData(invalidEnum))
        }
    }

    @Test
    func duplicateAndUnknownEdgesFailClosed() throws {
        var duplicate = validMatrix()
        let edge = try #require((duplicate["edges"] as? [[String: Any]])?.first)
        duplicate["edges"] = [edge, edge]
        #expect(throws: ProjectBindingCompatibilityError.self) {
            _ = try ProjectBindingCompatibility(data: jsonData(duplicate))
        }

        var unknown = validMatrix()
        var edges = try #require(unknown["edges"] as? [[String: Any]])
        edges[0]["destinationID"] = "unregistered-project-skills"
        unknown["edges"] = edges
        #expect(throws: ProjectBindingCompatibilityError.self) {
            _ = try ProjectBindingCompatibility(data: jsonData(unknown))
        }
    }

    @Test
    func readerDestinationAssociationsCannotBeInferredFromSharedNames() throws {
        var root = validMatrix()
        var edges = try #require(root["edges"] as? [[String: Any]])
        edges[0]["readerID"] = "claude-code"
        edges[0]["surfaceID"] = "claude-code-cli"
        root["edges"] = edges

        #expect(throws: ProjectBindingCompatibilityError.self) {
            _ = try ProjectBindingCompatibility(data: jsonData(root))
        }
    }

    @Test
    func stableAdmissionRequiresAllThreePassedScenarios() throws {
        var root = validMatrix()
        var edges = try #require(root["edges"] as? [[String: Any]])
        var validations = try #require(edges[0]["validations"] as? [[String: Any]])
        var scenarios = try #require(validations[0]["scenarios"] as? [[String: Any]])
        scenarios.removeLast()
        validations[0]["scenarios"] = scenarios
        edges[0]["validations"] = validations
        root["edges"] = edges

        #expect(throws: ProjectBindingCompatibilityError.self) {
            _ = try ProjectBindingCompatibility(data: jsonData(root))
        }
    }

    @Test
    func candidateAndMigrationEvidenceNeverAdmitAProjectDestination() throws {
        var candidate = validEdge()
        candidate["status"] = "candidate"
        var migration = validEdge()
        migration["destinationID"] = "codex-legacy-user-skills"
        migration["purpose"] = "migrationImpact"
        migration["status"] = "observed"
        migration["documentation"] = NSNull()
        migration["evidenceReason"] = "Migration observation only"
        migration["validations"] = [[
            "readerVersion": "codex-cli 0.147.0",
            "testedAt": "2026-08-09T03:12:26Z",
            "result": "passed",
            "evidenceFiles": ["legacy.json", "same.json", "different.json"],
            "scenarios": [
                scenario("legacy-only"),
                scenario("canonical-legacy-same"),
                scenario("canonical-legacy-different"),
            ],
        ]]

        let compatibility = try ProjectBindingCompatibility(
            data: jsonData([
                "schemaVersion": 1,
                "generatedAt": "2026-08-09",
                "edges": [candidate, migration],
            ])
        )

        #expect(
            compatibility.stableProjectDestinations(
                projectURL: URL(fileURLWithPath: "/tmp/project")
            ).isEmpty
        )
    }

    @Test
    func versionsUseExactCanaryMatchesAndOnlyExplicitMinimums() throws {
        let compatibility = try ProjectBindingCompatibility(data: jsonData(validMatrix()))
        let edge = try #require(
            compatibility.edge(
                surfaceID: "codex-cli",
                destinationID: "agents-project-skills",
                purpose: .stableQualification
            )
        )

        #expect(
            compatibility.versionAssessment(
                for: edge,
                installedVersion: .detected(
                    rawOutput: "codex-cli 0.147.0",
                    version: try #require(SemanticReaderVersion.parse(from: "0.147.0"))
                )
            ) == .validated(try #require(SemanticReaderVersion.parse(from: "0.147.0")))
        )
        #expect(
            compatibility.versionAssessment(
                for: edge,
                installedVersion: .detected(
                    rawOutput: "codex-cli 0.1.0",
                    version: try #require(SemanticReaderVersion.parse(from: "0.1.0"))
                )
            ) == .allowedNotRevalidated(try #require(SemanticReaderVersion.parse(from: "0.1.0")))
        )

        var minimumRoot = validMatrix()
        var edges = try #require(minimumRoot["edges"] as? [[String: Any]])
        var documentation = try #require(edges[0]["documentation"] as? [String: Any])
        documentation["minimumCapabilityVersion"] = "1.2.3"
        edges[0]["documentation"] = documentation
        minimumRoot["edges"] = edges
        let withMinimum = try ProjectBindingCompatibility(data: jsonData(minimumRoot))
        let minimumEdge = try #require(
            withMinimum.edge(
                surfaceID: "codex-cli",
                destinationID: "agents-project-skills",
                purpose: .stableQualification
            )
        )
        let installed = try #require(SemanticReaderVersion.parse(from: "1.2.2"))
        let minimum = try #require(SemanticReaderVersion.parse(from: "1.2.3"))

        let unsupported = withMinimum.versionAssessment(
            for: minimumEdge,
            installedVersion: .detected(rawOutput: "1.2.2", version: installed)
        )

        #expect(
            unsupported == .unsupported(installed: installed, minimum: minimum)
        )
        #expect(unsupported.requiresAction)
        #expect(!unsupported.isCompatibilityNote)
        #expect(
            withMinimum.versionAssessment(for: minimumEdge, installedVersion: .versionUnknown(rawOutput: nil))
                == .versionUnknown
        )
        #expect(
            compatibility.versionAssessment(
                for: edge,
                installedVersion: .detected(
                    rawOutput: "0.1.0",
                    version: try #require(SemanticReaderVersion.parse(from: "0.1.0"))
                )
            ).isCompatibilityNote
        )
    }

    @Test
    func versionDetectorUsesTheRegisteredVersionCommandWithoutConfigurationWrites() throws {
        let surface = ProjectReaderSurfaceDefinition(
            id: "test-cli",
            readerID: "test",
            executableName: "printf",
            versionArguments: ["test-cli 9.8.7"],
            scopes: []
        )
        let detected = ReaderVersionDetector().detect(
            surface: surface,
            executableResolver: { _, _, _ in "/usr/bin/printf" }
        )

        #expect(
            detected == .detected(
                rawOutput: "test-cli 9.8.7",
                version: try #require(SemanticReaderVersion.parse(from: "9.8.7"))
            )
        )
        #expect(
            ReaderVersionDetector().detect(
                surface: surface,
                executableResolver: { _, _, _ in nil }
            ) == .notInstalled
        )
    }

    @Test
    func legacyMigrationEvidenceRequiresAnExactInstalledVersionAndAllThreeScenarios() throws {
        let compatibility = try ProjectBindingCompatibility.loadBundled()
        let validatedVersion = try #require(SemanticReaderVersion.parse(from: "0.147.0"))

        let assessment = compatibility.migrationImpactAssessment(
            surfaceID: "codex-cli",
            destinationID: "codex-legacy-user-skills",
            installedVersion: .detected(
                rawOutput: "codex-cli 0.147.0",
                version: validatedVersion
            )
        )
        guard case let .observed(evidence) = assessment else {
            Issue.record("Expected committed migration evidence, got \(assessment)")
            return
        }
        #expect(Set(evidence.scenarios.map(\.scenarioID)) == [
            "legacy-only",
            "canonical-legacy-same",
            "canonical-legacy-different",
        ])
        #expect(evidence.scenario("legacy-only")?.discoveryBehavior == "discoveredAndInvoked")

        let unvalidatedVersion = try #require(SemanticReaderVersion.parse(from: "0.146.0"))
        guard case .unknown = compatibility.migrationImpactAssessment(
            surfaceID: "codex-cli",
            destinationID: "codex-legacy-user-skills",
            installedVersion: .detected(
                rawOutput: "codex-cli 0.146.0",
                version: unvalidatedVersion
            )
        ) else {
            Issue.record("Unvalidated versions must preserve legacy links.")
            return
        }
    }

    private func validMatrix() -> [String: Any] {
        [
            "schemaVersion": 1,
            "generatedAt": "2026-08-09",
            "edges": [validEdge()],
        ]
    }

    private func validEdge() -> [String: Any] {
        [
            "readerID": "codex",
            "surfaceID": "codex-cli",
            "destinationID": "agents-project-skills",
            "purpose": "stableQualification",
            "status": "validated",
            "documentation": [
                "sourceURL": "https://developers.openai.com/codex/skills/",
                "section": "Where Codex loads local skills",
                "verifiedAt": "2026-08-09",
                "verbatimEvidence": "Codex supports symlinked skill folders.",
                "minimumCapabilityVersion": NSNull(),
            ],
            "validations": [
                [
                    "readerVersion": "codex-cli 0.147.0",
                    "testedAt": "2026-08-09T03:12:26Z",
                    "result": "passed",
                    "evidenceFiles": ["one.json", "two.json", "three.json"],
                    "scenarios": [
                        scenario("project-only"),
                        scenario("user-project-same"),
                        scenario("user-project-different"),
                    ],
                ],
            ],
        ]
    }

    private func scenario(_ id: String) -> [String: Any] {
        [
            "scenarioID": id,
            "result": "passed",
            "symlinkResult": "followed",
            "discoveryBehavior": "discoveredAndInvoked",
            "invocationBehavior": "project",
            "duplicateDiscovery": "unverified",
            "verbatimOutput": "nonce",
        ]
    }

    private func jsonData(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
