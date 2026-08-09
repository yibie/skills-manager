import Darwin
import Foundation
import Testing
@testable import SkillsManager

private struct InjectedGitExcludeFailure: Error, LocalizedError {
    var errorDescription: String? { "Injected atomic failure" }
}

struct GitExcludeServiceTests {
    private func temporaryDirectory(named name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("git-exclude-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func runGit(_ arguments: [String]) throws {
        let result = try BoundedProcessRunner(timeout: 5).run(
            executableURL: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: arguments
        )
        guard result.terminationStatus == 0 else {
            throw InjectedGitExcludeFailure()
        }
    }

    private func initializeRepository(at directory: URL, withCommit: Bool = false) throws {
        try runGit(["init", directory.path])
        guard withCommit else { return }
        try "fixture".write(
            to: directory.appendingPathComponent("fixture.txt"),
            atomically: true,
            encoding: .utf8
        )
        try runGit(["-C", directory.path, "config", "user.name", "Skills Manager Tests"])
        try runGit(["-C", directory.path, "config", "user.email", "tests@example.invalid"])
        try runGit(["-C", directory.path, "add", "fixture.txt"])
        try runGit(["-C", directory.path, "commit", "-m", "fixture"])
    }

    private func project(
        at root: URL,
        manageGitExclude: Bool = true
    ) throws -> (BoundProjectRecord, BoundProjectSnapshot) {
        let snapshot = try BoundProjectSupport.inspectNewRoot(at: root).get()
        return (snapshot.makeRecord(manageGitExclude: manageGitExclude), snapshot)
    }

    private func excludeURL(_ snapshot: BoundProjectSnapshot) throws -> URL {
        let topology = try #require(snapshot.gitTopology)
        return URL(fileURLWithPath: topology.commonDirectoryPath)
            .appendingPathComponent("info/exclude")
    }

    @Test
    func normalRepositoryPreservesSurroundingBytesAndReplacesOnlyTheMarkerAtomically() throws {
        let root = try temporaryDirectory(named: "normal")
        defer { try? FileManager.default.removeItem(at: root) }
        try initializeRepository(at: root)
        let (record, snapshot) = try project(at: root)
        let exclude = try excludeURL(snapshot)
        let original = Data("# user rule\n/private\n".utf8)
        try original.write(to: exclude)
        let firstEntries = ["/.agents/skills/deploy"]

        let initial = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: record.manageGitExclude,
            projectValidation: .success(snapshot),
            desiredEntries: firstEntries
        )
        #expect(initial.state == .needsApply)
        let firstEdit = try #require(initial.edit)
        #expect(GitExcludeService.execute(firstEdit, projectValidation: .success(snapshot)) == .applied)
        let afterFirst = try Data(contentsOf: exclude)
        #expect(afterFirst.starts(with: original))
        #expect(String(decoding: afterFirst, as: UTF8.self).contains(GitExcludeService.beginMarker))
        #expect(GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: firstEntries
        ).state == .inSync)

        let secondEntries = ["/.agents/skills/deploy", "/.agents/skills/review"]
        let second = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: secondEntries
        )
        #expect(GitExcludeService.execute(
            try #require(second.edit),
            projectValidation: .success(snapshot)
        ) == .applied)
        let afterSecond = try Data(contentsOf: exclude)
        #expect(afterSecond.starts(with: original))
        #expect(String(decoding: afterSecond, as: UTF8.self).contains("/.agents/skills/review\n"))

        let removal = GitExcludeService.repositoryWideRemovalProbe(
            projectID: record.id,
            projectValidation: .success(snapshot),
            affectedProjectIDs: [record.id],
            affectedBindingIDs: [UUID(), UUID()]
        )
        let removalEdit = try #require(removal.edit)
        #expect(removalEdit.affectedProjectIDs == [record.id])
        #expect(removalEdit.affectedBindingIDs.count == 2)
        #expect(GitExcludeService.execute(
            removalEdit,
            projectValidation: .success(snapshot)
        ) == .applied)
        #expect(try Data(contentsOf: exclude) == original)
    }

    @Test
    func markerInTheMiddleStaysInPlaceAndNeverJoinsUserRules() throws {
        let root = try temporaryDirectory(named: "middle-marker")
        defer { try? FileManager.default.removeItem(at: root) }
        try initializeRepository(at: root)
        let (record, snapshot) = try project(at: root)
        let exclude = try excludeURL(snapshot)
        try Data("foo".utf8).write(to: exclude)

        let first = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: ["/.agents/skills/deploy"]
        )
        #expect(GitExcludeService.execute(
            try #require(first.edit),
            projectValidation: .success(snapshot)
        ) == .applied)
        var middle = try Data(contentsOf: exclude)
        middle.append(Data("bar\n".utf8))
        try middle.write(to: exclude)

        let update = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: ["/.agents/skills/deploy", "/.agents/skills/review"]
        )
        #expect(GitExcludeService.execute(
            try #require(update.edit),
            projectValidation: .success(snapshot)
        ) == .applied)
        let updated = try String(contentsOf: exclude, encoding: .utf8)
        let markerIndex = try #require(updated.range(of: GitExcludeService.beginMarker))
        let suffixIndex = try #require(updated.range(of: "bar\n"))
        #expect(updated.hasPrefix("foo\n"))
        #expect(markerIndex.lowerBound < suffixIndex.lowerBound)

        let removal = GitExcludeService.repositoryWideRemovalProbe(
            projectID: record.id,
            projectValidation: .success(snapshot),
            affectedProjectIDs: [record.id],
            affectedBindingIDs: []
        )
        #expect(GitExcludeService.execute(
            try #require(removal.edit),
            projectValidation: .success(snapshot)
        ) == .applied)
        #expect(try Data(contentsOf: exclude) == Data("foo\nbar\n".utf8))
    }

    @Test
    func nonGitProjectBecomesNeedsApplyAfterGitInitWithoutProbeWritingAnything() throws {
        let root = try temporaryDirectory(named: "git-init")
        defer { try? FileManager.default.removeItem(at: root) }
        let (record, beforeGit) = try project(at: root)
        let before = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(beforeGit),
            desiredEntries: ["/.agents/skills/deploy"]
        )
        #expect(before.state == .notGitRepository)
        #expect(GitExcludeService.repositoryWideRemovalProbe(
            projectID: record.id,
            projectValidation: .success(beforeGit),
            affectedProjectIDs: [record.id],
            affectedBindingIDs: []
        ).state == .notGitRepository)

        try initializeRepository(at: root)
        let afterGit = try BoundProjectSupport.validate(record).get()
        let exclude = try excludeURL(afterGit)
        let beforeProbe = try Data(contentsOf: exclude)
        let after = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(afterGit),
            desiredEntries: ["/.agents/skills/deploy"]
        )
        #expect(after.state == .needsApply)
        #expect(try Data(contentsOf: exclude) == beforeProbe)
    }

    @Test
    func addingAWorktreeBlocksApplyFromMainAndLinkedButExplicitRemovalRemainsRepositoryWide() throws {
        let root = try temporaryDirectory(named: "worktree")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = root.appendingPathComponent("repository")
        let linked = root.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try initializeRepository(at: repository, withCommit: true)
        let (record, singleSnapshot) = try project(at: repository)
        let singleProbe = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(singleSnapshot),
            desiredEntries: ["/.agents/skills/deploy"]
        )
        let singleEdit = try #require(singleProbe.edit)
        #expect(GitExcludeService.execute(
            singleEdit,
            projectValidation: .success(singleSnapshot)
        ) == .applied)

        try runGit(["-C", repository.path, "worktree", "add", "-b", "linked-fixture", linked.path])
        let mainSnapshot = try BoundProjectSupport.validate(record).get()
        let linkedSnapshot = try BoundProjectSupport.inspectNewRoot(at: linked).get()
        let mainBlocked = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(mainSnapshot),
            desiredEntries: ["/.agents/skills/deploy", "/.agents/skills/review"]
        )
        let linkedBlocked = GitExcludeService.probe(
            projectID: UUID(),
            manageGitExclude: true,
            projectValidation: .success(linkedSnapshot),
            desiredEntries: ["/.agents/skills/deploy", "/.agents/skills/review"]
        )
        guard case .sharedWorktreePolicyBlocked = mainBlocked.state,
              case .sharedWorktreePolicyBlocked = linkedBlocked.state else {
            Issue.record("Both worktree surfaces must block shared marker updates")
            return
        }
        #expect(GitExcludeService.execute(
            singleEdit,
            projectValidation: .success(mainSnapshot)
        ) == .skipped(.sharedWorktreePolicyBlocked(
            mainSnapshot.gitTopology!.registeredWorktreePaths.sorted()
        )))

        let removal = GitExcludeService.repositoryWideRemovalProbe(
            projectID: record.id,
            projectValidation: .success(mainSnapshot),
            affectedProjectIDs: [record.id],
            affectedBindingIDs: [UUID()]
        )
        let edit = try #require(removal.edit)
        #expect(Set(edit.affectedWorktreePaths) == Set([repository.path, linked.path]))
        #expect(GitExcludeService.execute(
            edit,
            projectValidation: .success(mainSnapshot)
        ) == .applied)
        #expect(GitExcludeService.repositoryWideRemovalProbe(
            projectID: record.id,
            projectValidation: .success(linkedSnapshot),
            affectedProjectIDs: [record.id],
            affectedBindingIDs: [UUID()]
        ).state == .inSync)
    }

    @Test
    func twoCollectionsShareOneProjectPolicyAndRecomputeOneAggregateMarker() throws {
        let root = try temporaryDirectory(named: "collections")
        defer { try? FileManager.default.removeItem(at: root) }
        try initializeRepository(at: root)
        let (record, snapshot) = try project(at: root)
        let first = "/.agents/skills/first"
        let second = "/.agents/skills/second"

        for desired in [[first, second], [second], [String]()] {
            let probe = GitExcludeService.probe(
                projectID: record.id,
                manageGitExclude: record.manageGitExclude,
                projectValidation: .success(snapshot),
                desiredEntries: desired
            )
            if let edit = probe.edit {
                #expect(GitExcludeService.execute(
                    edit,
                    projectValidation: .success(snapshot)
                ) == .applied)
            } else {
                #expect(probe.state == .inSync)
            }
        }

        #expect(GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: []
        ).state == .inSync)
        #expect(!String(
            decoding: try Data(contentsOf: excludeURL(snapshot)),
            as: UTF8.self
        ).contains(GitExcludeService.beginMarker))
    }

    @Test
    func malformedMissingUnavailableAndAccessDeniedStatesRemainIndependent() throws {
        let root = try temporaryDirectory(named: "states")
        defer { try? FileManager.default.removeItem(at: root) }
        try initializeRepository(at: root)
        let (record, snapshot) = try project(at: root)
        let exclude = try excludeURL(snapshot)
        let malformed = "\(GitExcludeService.beginMarker)\n/.agents/skills/deploy\n"
        try malformed.write(to: exclude, atomically: true, encoding: .utf8)
        #expect(GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: ["/.agents/skills/deploy"]
        ).state == .markerModifiedExternally)

        try FileManager.default.removeItem(at: exclude)
        #expect(GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: ["/.agents/skills/deploy"]
        ).state == .needsApply)
        #expect(GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: false,
            projectValidation: .success(snapshot),
            desiredEntries: ["/.agents/skills/deploy"]
        ).state == .off)
        #expect(GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .failure(.accessDenied),
            desiredEntries: []
        ).state == .accessDenied)
        let gitFailure = BoundProjectGitFailure(reason: .launchFailed, message: "git missing")
        #expect(GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .failure(.gitCommandFailed(gitFailure)),
            desiredEntries: []
        ).state == .gitUnavailable("git missing"))
    }

    @Test
    func realPermissionAndBoundedGitFailuresMapToDistinctStates() throws {
        let root = try temporaryDirectory(named: "real-failures")
        defer { try? FileManager.default.removeItem(at: root) }
        try initializeRepository(at: root)
        let (record, snapshot) = try project(at: root)
        let exclude = try excludeURL(snapshot)
        let infoDirectory = exclude.deletingLastPathComponent()

        #expect(Darwin.chmod(infoDirectory.path, 0) == 0)
        defer { _ = Darwin.chmod(infoDirectory.path, 0o755) }
        #expect(GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: ["/.agents/skills/deploy"]
        ).state == .accessDenied)
        #expect(Darwin.chmod(infoDirectory.path, 0o755) == 0)

        let writeProbe = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: ["/.agents/skills/deploy"]
        )
        #expect(Darwin.chmod(infoDirectory.path, 0o555) == 0)
        #expect(GitExcludeService.execute(
            try #require(writeProbe.edit),
            projectValidation: .success(snapshot)
        ) == .skipped(.accessDenied))
        #expect(Darwin.chmod(infoDirectory.path, 0o755) == 0)

        let unavailable = BoundProjectSupport.validate(
            record,
            processRunner: BoundedProcessRunner(maximumRetainedBytes: 0, timeout: 2)
        )
        guard case let .failure(issue) = unavailable,
              case .gitCommandFailed = issue else {
            Issue.record("A real bounded Git command must fail validation")
            return
        }
        guard case .gitUnavailable = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: unavailable,
            desiredEntries: []
        ).state else {
            Issue.record("Git command failure must remain distinct from access denial")
            return
        }
    }

    @Test
    func checksumAndRawMarkerGrammarRejectPlausibleExternalEdits() throws {
        let root = try temporaryDirectory(named: "marker-integrity")
        defer { try? FileManager.default.removeItem(at: root) }
        try initializeRepository(at: root)
        let (record, snapshot) = try project(at: root)
        let exclude = try excludeURL(snapshot)
        let initial = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: ["/.agents/skills/deploy"]
        )
        #expect(GitExcludeService.execute(
            try #require(initial.edit),
            projectValidation: .success(snapshot)
        ) == .applied)

        let validBlock = try String(contentsOf: exclude, encoding: .utf8)
        let bodyEdited = validBlock.replacingOccurrences(
            of: "/.agents/skills/deploy\n",
            with: "/.agents/skills/review\n"
        )
        try bodyEdited.write(to: exclude, atomically: true, encoding: .utf8)
        #expect(GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: ["/.agents/skills/review"]
        ).state == .markerModifiedExternally)

        try GitExcludeService.beginMarker.write(
            to: exclude,
            atomically: true,
            encoding: .utf8
        )
        #expect(GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: []
        ).state == .markerModifiedExternally)

        try (validBlock + validBlock).write(
            to: exclude,
            atomically: true,
            encoding: .utf8
        )
        #expect(GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: ["/.agents/skills/deploy"]
        ).state == .markerModifiedExternally)
    }

    @Test
    func staleMarkerAndAtomicFailureNeverOverwriteCurrentRepositoryMetadata() throws {
        let root = try temporaryDirectory(named: "atomic")
        defer { try? FileManager.default.removeItem(at: root) }
        try initializeRepository(at: root)
        let (record, snapshot) = try project(at: root)
        let exclude = try excludeURL(snapshot)
        let original = Data("# keep exactly\n".utf8)
        try original.write(to: exclude)
        let probe = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: ["/.agents/skills/deploy"]
        )
        let edit = try #require(probe.edit)

        try Data("# changed after preview\n".utf8).write(to: exclude)
        #expect(GitExcludeService.execute(
            edit,
            projectValidation: .success(snapshot)
        ) == .applied)
        let changedOutsideMarker = try Data(contentsOf: exclude)
        #expect(changedOutsideMarker.starts(with: Data("# changed after preview\n".utf8)))

        let nextProbe = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: ["/.agents/skills/deploy", "/.agents/skills/review"]
        )
        let nextEdit = try #require(nextProbe.edit)
        let beforeFailure = try Data(contentsOf: exclude)
        let result = GitExcludeService.execute(
            nextEdit,
            projectValidation: .success(snapshot),
            hooks: GitExcludeServiceHooks(beforeAtomicRename: { _, _ in
                throw InjectedGitExcludeFailure()
            })
        )
        guard case .failed = result else {
            Issue.record("Expected injected atomic failure")
            return
        }
        #expect(try Data(contentsOf: exclude) == beforeFailure)
        let temporaryNames = try FileManager.default.contentsOfDirectory(
            atPath: exclude.deletingLastPathComponent().path
        ).filter { $0.hasPrefix(".skills-manager-exclude-") }
        #expect(temporaryNames.isEmpty)
    }

    @Test
    func destinationMutationImmediatelyBeforeRenameIsDetectedWithoutOverwrite() throws {
        let root = try temporaryDirectory(named: "rename-race")
        defer { try? FileManager.default.removeItem(at: root) }
        try initializeRepository(at: root)
        let (record, snapshot) = try project(at: root)
        let exclude = try excludeURL(snapshot)
        let first = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: ["/.agents/skills/deploy"]
        )
        #expect(GitExcludeService.execute(
            try #require(first.edit),
            projectValidation: .success(snapshot)
        ) == .applied)
        let second = GitExcludeService.probe(
            projectID: record.id,
            manageGitExclude: true,
            projectValidation: .success(snapshot),
            desiredEntries: ["/.agents/skills/deploy", "/.agents/skills/review"]
        )
        let rival = Data("# concurrent repository metadata edit\n".utf8)
        let result = GitExcludeService.execute(
            try #require(second.edit),
            projectValidation: .success(snapshot),
            hooks: GitExcludeServiceHooks(beforeAtomicRename: { _, destination in
                try rival.write(to: destination)
            })
        )
        #expect(result == .skipped(.needsApply))
        #expect(try Data(contentsOf: exclude) == rival)
    }

    @Test
    func exclusionEntriesAreProjectRelativeAndRejectEscapes() {
        #expect(GitExcludeService.exclusionEntry(
            forLinkPath: "/repo/.agents/skills/deploy",
            projectRootPath: "/repo"
        ) == "/.agents/skills/deploy")
        #expect(GitExcludeService.exclusionEntry(
            forLinkPath: "/repository/.agents/skills/deploy",
            projectRootPath: "/repo"
        ) == nil)
        #expect(GitExcludeService.exclusionEntry(
            forLinkPath: "/repo/../external/deploy",
            projectRootPath: "/repo"
        ) == nil)
    }
}
