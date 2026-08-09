import Foundation
import Testing
@testable import SkillsManager

struct ReaderAssessmentTests {
    @Test
    func claudeUsesOnlyClaudeScopesAndDeduplicatesTheSameSource() throws {
        try withFixture { fixture in
            try fixture.link(
                scopeRoot: fixture.home.appendingPathComponent(".claude/skills"),
                to: fixture.canonical
            )
            let unrelated = fixture.home.appendingPathComponent(".agents/skills/review")
            try fixture.createSkill(at: unrelated)

            let diagnostics = try claudeService(scopes: [
                .init(id: "personal", kind: .personal, location: .homeRelative(".claude/skills")),
            ]).assess(fixture.claudeRequest)

            #expect(
                diagnostics.map(\.kind).contains(
                    .claudeSameSourceAtAnotherScope(scope: .personal)
                )
            )
            #expect(!diagnostics.contains { $0.severity == .actionRequired })
            #expect(!diagnostics.map(\.relatedPath).contains(unrelated))
        }
    }

    @Test
    func claudeDifferentPersonalSourceIsActionable() throws {
        try withFixture { fixture in
            let personal = fixture.home.appendingPathComponent(".claude/skills/review")
            try fixture.createSkill(at: personal)

            let diagnostics = try claudeService(scopes: [
                .init(id: "personal", kind: .personal, location: .homeRelative(".claude/skills")),
            ]).assess(fixture.claudeRequest)

            #expect(
                diagnostics.contains {
                    $0.kind == .claudeShadowedByDifferentSource(scope: .personal)
                        && $0.severity == .actionRequired
                }
            )
        }
    }

    @Test
    func claudeStopsAtTheHighestPresentScope() throws {
        try withFixture { fixture in
            let personal = fixture.home.appendingPathComponent(".claude/skills/review")
            try fixture.createSkill(at: personal)
            try fixture.link(
                scopeRoot: fixture.home.appendingPathComponent("enterprise/skills"),
                to: fixture.canonical
            )

            let diagnostics = try claudeService(scopes: [
                .init(id: "personal", kind: .personal, location: .homeRelative(".claude/skills")),
                .init(id: "enterprise", kind: .enterprise, location: .homeRelative("enterprise/skills")),
            ]).assess(fixture.claudeRequest)

            #expect(
                diagnostics.map(\.kind).contains(
                    .claudeSameSourceAtAnotherScope(scope: .enterprise)
                )
            )
            #expect(
                !diagnostics.map(\.kind).contains(
                    .claudeShadowedByDifferentSource(scope: .personal)
                )
            )
            #expect(!diagnostics.contains { $0.severity == .actionRequired })
        }
    }

    @Test
    func claudeEnterpriseDifferentSourceWinsOverPersonalSameSource() throws {
        try withFixture { fixture in
            try fixture.link(
                scopeRoot: fixture.home.appendingPathComponent(".claude/skills"),
                to: fixture.canonical
            )
            let enterprise = fixture.home.appendingPathComponent("enterprise/skills/review")
            try fixture.createSkill(at: enterprise)

            let diagnostics = try claudeService(scopes: [
                .init(id: "personal", kind: .personal, location: .homeRelative(".claude/skills")),
                .init(id: "enterprise", kind: .enterprise, location: .homeRelative("enterprise/skills")),
            ]).assess(fixture.claudeRequest)

            #expect(
                diagnostics.contains {
                    $0.kind == .claudeShadowedByDifferentSource(scope: .enterprise)
                        && $0.severity == .actionRequired
                }
            )
            #expect(
                !diagnostics.map(\.kind).contains(
                    .claudeSameSourceAtAnotherScope(scope: .personal)
                )
            )
        }
    }

    @Test
    func unavailableClaudeEnterpriseScopeIsANeutralCompatibilityNote() throws {
        try withFixture { fixture in
            let diagnostics = try claudeService(scopes: [
                .init(
                    id: "enterprise",
                    kind: .enterprise,
                    location: .unavailable("Managed settings do not expose a portable path.")
                ),
            ]).assess(fixture.claudeRequest)

            #expect(
                diagnostics.contains {
                    $0.kind == .environmentNotFullyVerifiable(
                        scopeID: "enterprise",
                        reason: "Managed settings do not expose a portable path."
                    ) && $0.severity == .compatibilityNote
                }
            )
            #expect(!diagnostics.map(\.kind).contains(.noKnownConflict))
        }
    }

    @Test
    func claudeCommandCollisionIsNeutralAndSkillWins() throws {
        try withFixture { fixture in
            let command = fixture.project.appendingPathComponent(".claude/commands/review.md")
            try FileManager.default.createDirectory(
                at: command.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try "legacy command".write(to: command, atomically: true, encoding: .utf8)

            let diagnostics = try claudeService(scopes: []).assess(fixture.claudeRequest)

            #expect(
                diagnostics.contains {
                    $0.kind == .claudeCommandNameCollisionSkillWins
                        && $0.severity == .compatibilityNote
                        && $0.relatedPath == command
                }
            )
            #expect(!diagnostics.contains { $0.severity == .actionRequired })
        }
    }

    @Test
    func codexSameSourceCoexistsAndSelectionRemainsUnverified() throws {
        try withFixture { fixture in
            try fixture.link(
                scopeRoot: fixture.home.appendingPathComponent(".agents/skills"),
                to: fixture.canonical
            )

            let diagnostics = try codexService(scopes: [
                .init(id: "user", kind: .user, location: .homeRelative(".agents/skills")),
            ]).assess(fixture.codexRequest)

            #expect(
                diagnostics.map(\.kind).contains(
                    .codexCoexistingDuplicate(scope: .user)
                )
            )
            #expect(
                diagnostics.map(\.kind).contains(
                    .invocationSelectionUnverified(scope: .user)
                )
            )
            #expect(!diagnostics.contains { $0.severity == .actionRequired })
        }
    }

    @Test
    func codexKeepsIndependentUserAndAdminDiagnostics() throws {
        try withFixture { fixture in
            try fixture.link(
                scopeRoot: fixture.home.appendingPathComponent(".agents/skills"),
                to: fixture.canonical
            )
            let admin = fixture.home.appendingPathComponent("admin/skills/review")
            try fixture.createSkill(at: admin)

            let diagnostics = try codexService(scopes: [
                .init(id: "user", kind: .user, location: .homeRelative(".agents/skills")),
                .init(id: "admin", kind: .admin, location: .homeRelative("admin/skills")),
            ]).assess(fixture.codexRequest)

            #expect(
                diagnostics.map(\.kind).contains(
                    .codexCoexistingDuplicate(scope: .user)
                )
            )
            #expect(
                diagnostics.contains {
                    $0.kind == .codexCoexistingConflict(scope: .admin)
                        && $0.severity == .actionRequired
                }
            )
            #expect(
                diagnostics.map(\.kind).contains(
                    .invocationSelectionUnverified(scope: .admin)
                )
            )
        }
    }

    @Test
    func codexIgnoresClaudeScope() throws {
        try withFixture { fixture in
            let claude = fixture.home.appendingPathComponent(".claude/skills/review")
            try fixture.createSkill(at: claude)

            let diagnostics = try codexService(scopes: [
                .init(id: "user", kind: .user, location: .homeRelative(".agents/skills")),
            ]).assess(fixture.codexRequest)

            #expect(diagnostics.map(\.kind) == [.noKnownConflict])
            #expect(diagnostics.map(\.severity) == [.informational])
        }
    }

    @Test
    func danglingScopeEntryDoesNotGuessItsSource() throws {
        try withFixture { fixture in
            let root = fixture.home.appendingPathComponent(".agents/skills")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent("review"),
                withDestinationURL: fixture.root.appendingPathComponent("missing-source")
            )

            let diagnostics = try codexService(scopes: [
                .init(id: "user", kind: .user, location: .homeRelative(".agents/skills")),
            ]).assess(fixture.codexRequest)

            #expect(
                diagnostics.contains {
                    if case .environmentNotFullyVerifiable(scopeID: "user", reason: _) = $0.kind {
                        return $0.severity == .compatibilityNote
                    }
                    return false
                }
            )
            #expect(!diagnostics.map(\.kind).contains(.noKnownConflict))
            #expect(!diagnostics.contains { $0.severity == .actionRequired })
        }
    }

    @Test
    func defaultUninspectableSystemScopeDoesNotClaimNoKnownConflict() throws {
        try withFixture { fixture in
            let diagnostics = try ReaderAssessmentService().assess(fixture.codexRequest)

            #expect(
                diagnostics.contains {
                    if case .environmentNotFullyVerifiable(scopeID: "codex-system", reason: _) = $0.kind {
                        return true
                    }
                    return false
                }
            )
            #expect(!diagnostics.map(\.kind).contains(.noKnownConflict))
        }
    }

    @Test
    func invocationNameCannotEscapeAReaderScope() throws {
        try withFixture { fixture in
            let request = ReaderAssessmentRequest(
                surfaceID: "codex-cli",
                destinationID: "agents-project-skills",
                projectURL: fixture.project,
                invocationName: "../outside",
                canonicalSourceURL: fixture.canonical,
                homeURL: fixture.home
            )

            #expect(throws: ReaderAssessmentError.self) {
                _ = try codexService(scopes: []).assess(request)
            }
        }
    }

    @Test
    func projectedScopeDefinitionUsesReaderSpecificRulesWithoutWritingDisk() throws {
        try withFixture { fixture in
            let scope = ReaderScopeDefinition(
                id: "codex-user",
                kind: .user,
                location: .homeRelative(".agents/skills")
            )
            let request = ReaderAssessmentRequest(
                surfaceID: "codex-cli",
                destinationID: "agents-project-skills",
                projectURL: fixture.project,
                invocationName: "review",
                canonicalSourceURL: fixture.canonical,
                homeURL: fixture.home,
                scopeEntryOverrides: [
                    scope.id: .definition(sourceURL: fixture.canonical),
                ]
            )

            let diagnostics = try codexService(scopes: [scope]).assess(request)

            #expect(diagnostics.map(\.kind) == [
                .codexCoexistingDuplicate(scope: .user),
                .invocationSelectionUnverified(scope: .user),
            ])
            #expect(!FileManager.default.fileExists(
                atPath: fixture.home.appendingPathComponent(".agents/skills/review").path
            ))
        }
    }

    @Test
    func projectedAbsenceMasksAnExistingScopeEntry() throws {
        try withFixture { fixture in
            let scope = ReaderScopeDefinition(
                id: "claude-personal",
                kind: .personal,
                location: .homeRelative(".claude/skills")
            )
            try fixture.link(
                scopeRoot: fixture.home.appendingPathComponent(".claude/skills"),
                to: fixture.canonical
            )
            let request = ReaderAssessmentRequest(
                surfaceID: "claude-code-cli",
                destinationID: "claude-project-skills",
                projectURL: fixture.project,
                invocationName: "review",
                canonicalSourceURL: fixture.canonical,
                homeURL: fixture.home,
                scopeEntryOverrides: [scope.id: .absent]
            )

            #expect(try claudeService(scopes: [scope]).assess(request).map(\.kind) == [
                .noKnownConflict,
            ])
        }
    }

    private func claudeService(scopes: [ReaderScopeDefinition]) -> ReaderAssessmentService {
        ReaderAssessmentService(readerSurfaces: [
            .init(
                id: "claude-code-cli",
                readerID: "claude-code",
                executableName: "claude",
                versionArguments: ["--version"],
                scopes: scopes
            ),
        ])
    }

    private func codexService(scopes: [ReaderScopeDefinition]) -> ReaderAssessmentService {
        ReaderAssessmentService(readerSurfaces: [
            .init(
                id: "codex-cli",
                readerID: "codex",
                executableName: "codex",
                versionArguments: ["--version"],
                scopes: scopes
            ),
        ])
    }

    private func withFixture(_ body: (ReaderFixture) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("reader-assessment-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let fixture = ReaderFixture(root: root)
        try fixture.createSkill(at: fixture.canonical)
        try FileManager.default.createDirectory(at: fixture.project, withIntermediateDirectories: true)
        try body(fixture)
    }
}

private struct ReaderFixture {
    let root: URL

    var home: URL { root.appendingPathComponent("home") }
    var project: URL { root.appendingPathComponent("project") }
    var canonical: URL { root.appendingPathComponent("library/review") }

    var claudeRequest: ReaderAssessmentRequest {
        ReaderAssessmentRequest(
            surfaceID: "claude-code-cli",
            destinationID: "claude-project-skills",
            projectURL: project,
            invocationName: "review",
            canonicalSourceURL: canonical,
            homeURL: home
        )
    }

    var codexRequest: ReaderAssessmentRequest {
        ReaderAssessmentRequest(
            surfaceID: "codex-cli",
            destinationID: "agents-project-skills",
            projectURL: project,
            invocationName: "review",
            canonicalSourceURL: canonical,
            homeURL: home
        )
    }

    func createSkill(at directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try "---\nname: review\ndescription: test\n---\n".write(
            to: directory.appendingPathComponent("SKILL.md"),
            atomically: true,
            encoding: .utf8
        )
    }

    func link(scopeRoot: URL, to target: URL) throws {
        try FileManager.default.createDirectory(at: scopeRoot, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: scopeRoot.appendingPathComponent("review"),
            withDestinationURL: target
        )
    }
}
