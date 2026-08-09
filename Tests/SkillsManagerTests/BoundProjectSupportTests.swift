import Darwin
import Foundation
import Testing
@testable import SkillsManager

struct BoundProjectSupportTests {
    private func temporaryDirectory(named name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("bound-project-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func runGit(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        environment["LANG"] = "C"
        process.environment = environment
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw GitSetupError.failed(arguments, process.terminationStatus)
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

    private func record(from snapshot: BoundProjectSnapshot, id: UUID = UUID()) -> BoundProjectRecord {
        snapshot.makeRecord(id: id, manageGitExclude: true)
    }

    @Test
    func capturesStableIdentityAndDetectsReplacementAtTheSamePath() throws {
        let root = try temporaryDirectory(named: "replacement")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

        let initial = try BoundProjectSupport.inspectNewRoot(at: project).get()
        let stored = record(from: initial)
        let original = root.appendingPathComponent("original", isDirectory: true)
        try FileManager.default.moveItem(at: project, to: original)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try "gitdir: /definitely/missing/replacement-git-dir\n".write(
            to: project.appendingPathComponent(".git"),
            atomically: true,
            encoding: .utf8
        )

        #expect(BoundProjectSupport.validate(stored) == .failure(.replaced))
    }

    @Test
    func missingRootsFilesAndMissingVolumesRemainDifferentFailures() throws {
        let root = try temporaryDirectory(named: "root-errors")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("not-a-directory")
        try "fixture".write(to: file, atomically: true, encoding: .utf8)
        let missing = root.appendingPathComponent("missing", isDirectory: true)

        #expect(BoundProjectSupport.inspectNewRoot(at: file) == .failure(.notDirectory))
        #expect(BoundProjectSupport.inspectNewRoot(at: missing) == .failure(.notFound))

        let identityUnavailable = BoundProjectRecord(path: root.path)
        #expect(BoundProjectSupport.validate(identityUnavailable) == .failure(.identityUnavailable))

        let stored = BoundProjectRecord(
            path: missing.path,
            volumeIdentifier: "data:bWlzc2luZw==",
            fileResourceIdentifier: "data:ZmlsZQ=="
        )
        #expect(BoundProjectSupport.validate(
            stored,
            mountedVolumeIdentifiers: ["data:bW91bnRlZA=="]
        ) == .failure(.volumeUnavailable))
    }

    @Test
    func gitInitAtTheSameRootAndGitRemovalRemainValid() throws {
        let root = try temporaryDirectory(named: "git-transition")
        defer { try? FileManager.default.removeItem(at: root) }

        let nonGit = try BoundProjectSupport.inspectNewRoot(at: root).get()
        let stored = record(from: nonGit)
        try initializeRepository(at: root)

        let afterInit = try BoundProjectSupport.validate(stored).get()
        #expect(afterInit.gitTopology?.topLevelPath == root.resolvingSymlinksInPath().standardizedFileURL.path)

        try FileManager.default.moveItem(
            at: root.appendingPathComponent(".git"),
            to: root.appendingPathComponent(".git-disabled")
        )
        let afterRemoval = try BoundProjectSupport.validate(stored).get()
        #expect(afterRemoval.gitTopology == nil)
    }

    @Test
    func parentGitInitChangesStoredChildScopeAndNewChildIsNotATopLevel() throws {
        let root = try temporaryDirectory(named: "parent-scope")
        defer { try? FileManager.default.removeItem(at: root) }
        let child = root.appendingPathComponent("child", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)

        let stored = record(from: try BoundProjectSupport.inspectNewRoot(at: child).get())
        try initializeRepository(at: root)
        let repositoryPath = root.resolvingSymlinksInPath().standardizedFileURL.path

        #expect(BoundProjectSupport.validate(stored) == .failure(.scopeChanged(repositoryRoot: repositoryPath)))
        #expect(BoundProjectSupport.inspectNewRoot(at: child) == .failure(.nonTopLevel(repositoryRoot: repositoryPath)))
    }

    @Test
    func corruptGitMetadataIsUnavailableRatherThanPretendingTheRootIsNonGit() throws {
        let root = try temporaryDirectory(named: "corrupt-git")
        defer { try? FileManager.default.removeItem(at: root) }
        let child = root.appendingPathComponent("child", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try "gitdir: /definitely/missing/skills-manager-git-dir\n".write(
            to: root.appendingPathComponent(".git"),
            atomically: true,
            encoding: .utf8
        )

        let result = BoundProjectSupport.inspectNewRoot(at: root)
        guard case let .failure(.gitCommandFailed(failure)) = result else {
            Issue.record("Expected corrupt Git metadata to remain an explicit Git failure")
            return
        }
        #expect(failure.reason != .timedOut)

        let childResult = BoundProjectSupport.inspectNewRoot(at: child)
        guard case .failure(.gitCommandFailed) = childResult else {
            Issue.record("Expected corrupt parent Git metadata to block child classification")
            return
        }
    }

    @Test
    func nestedSubmoduleIsAcceptedAsItsOwnGitProject() throws {
        let root = try temporaryDirectory(named: "submodule")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let parent = root.appendingPathComponent("parent", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try initializeRepository(at: source, withCommit: true)
        try initializeRepository(at: parent, withCommit: true)
        try runGit([
            "-C", parent.path,
            "-c", "protocol.file.allow=always",
            "submodule", "add", source.path, "Modules/Fixture",
        ])
        let submodule = parent.appendingPathComponent("Modules/Fixture", isDirectory: true)

        let snapshot = try BoundProjectSupport.inspectNewRoot(at: submodule).get()
        #expect(snapshot.gitTopology?.topLevelPath == submodule.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    @Test
    func topologyReportsAllRegisteredWorktreesAndTheirSharedCommonDirectory() throws {
        let root = try temporaryDirectory(named: "worktrees")
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = root.appendingPathComponent("repository", isDirectory: true)
        let linked = root.appendingPathComponent("linked worktree", isDirectory: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try initializeRepository(at: repository, withCommit: true)
        try runGit(["-C", repository.path, "worktree", "add", "-b", "fixture-linked", linked.path])

        let mainSnapshot = try BoundProjectSupport.inspectNewRoot(at: repository).get()
        let linkedSnapshot = try BoundProjectSupport.inspectNewRoot(at: linked).get()
        let mainTopology = try #require(mainSnapshot.gitTopology)
        let linkedTopology = try #require(linkedSnapshot.gitTopology)
        #expect(mainTopology.hasMultipleWorktrees)
        #expect(mainTopology.registeredWorktreePaths.count == 2)
        #expect(Set(mainTopology.registeredWorktreePaths) == Set(linkedTopology.registeredWorktreePaths))
        #expect(mainTopology.commonDirectoryPath == linkedTopology.commonDirectoryPath)
    }

    @Test
    func worktreePorcelainParserRequiresCompleteNulTerminatedRecords() {
        let firstPath = "/tmp/with spaces"
        let secondPath = "/tmp/with\na-newline"
        let valid = Data("worktree \(firstPath)\0HEAD aaaaaaaa\0branch refs/heads/main\0\0worktree \(secondPath)\0HEAD bbbbbbbb\0detached\0prunable stale\0\0".utf8)

        #expect(BoundProjectSupport.parseWorktreePaths(valid) == [firstPath, secondPath])
        #expect(BoundProjectSupport.parseWorktreePaths(Data("worktree /tmp/truncated\0HEAD aaaaaaaa\0".utf8)) == nil)
        #expect(BoundProjectSupport.parseWorktreePaths(Data("HEAD aaaaaaaa\0\0".utf8)) == nil)
    }

    @Test
    func nonGitOverlapUsesPathComponentsAndPhysicalAliases() throws {
        let root = try temporaryDirectory(named: "overlap")
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("bar", isDirectory: true)
        let child = parent.appendingPathComponent("child", isDirectory: true)
        let prefixTrap = root.appendingPathComponent("barista", isDirectory: true)
        let alias = root.appendingPathComponent("bar-alias", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: prefixTrap, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: parent.path)

        let projectID = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
        let parentRecord = record(
            from: try BoundProjectSupport.inspectNewRoot(at: parent).get(),
            id: projectID
        )

        #expect(BoundProjectSupport.inspectNewRoot(at: child, existingProjects: [parentRecord]) == .failure(.overlaps(existingProjectID: projectID)))
        #expect(BoundProjectSupport.inspectNewRoot(at: alias, existingProjects: [parentRecord]) == .failure(.overlaps(existingProjectID: projectID)))
        _ = try BoundProjectSupport.inspectNewRoot(at: prefixTrap, existingProjects: [parentRecord]).get()
    }

    @Test
    func nonGitRootsCannotContainOrBeContainedByAnIndependentGitProject() throws {
        let root = try temporaryDirectory(named: "mixed-overlap")
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        let repository = workspace.appendingPathComponent("repository", isDirectory: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)

        let workspaceID = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!
        let workspaceRecord = record(
            from: try BoundProjectSupport.inspectNewRoot(at: workspace).get(),
            id: workspaceID
        )
        try initializeRepository(at: repository)

        #expect(BoundProjectSupport.inspectNewRoot(
            at: repository,
            existingProjects: [workspaceRecord]
        ) == .failure(.overlaps(existingProjectID: workspaceID)))

        let repositoryID = UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC")!
        let repositoryRecord = record(
            from: try BoundProjectSupport.inspectNewRoot(at: repository).get(),
            id: repositoryID
        )
        #expect(BoundProjectSupport.inspectNewRoot(
            at: workspace,
            existingProjects: [repositoryRecord]
        ) == .failure(.overlaps(existingProjectID: repositoryID)))
    }

    @Test
    func filesystemErrorsRemainDistinctAndVolumeLossRequiresEvidence() {
        let missing = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))
        let notDirectory = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTDIR))
        let denied = NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileReadUnknownError,
            userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))]
        )
        let operationNotPermitted = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
        let cocoaDenied = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
        let unavailable = NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))
        let stale = NSError(domain: NSPOSIXErrorDomain, code: Int(ESTALE))
        let noDevice = NSError(domain: NSPOSIXErrorDomain, code: Int(ENXIO))

        #expect(BoundProjectSupport.issue(for: missing) == .notFound)
        #expect(BoundProjectSupport.issue(for: notDirectory) == .notFound)
        #expect(BoundProjectSupport.issue(
            for: missing,
            rememberedVolumeIdentifier: "data:bWlzc2luZw==",
            mountedVolumeIdentifiers: ["data:bW91bnRlZA=="]
        ) == .volumeUnavailable)
        #expect(BoundProjectSupport.issue(
            for: missing,
            rememberedVolumeIdentifier: "data:bW91bnRlZA==",
            mountedVolumeIdentifiers: ["data:bW91bnRlZA=="]
        ) == .notFound)
        #expect(BoundProjectSupport.issue(for: denied) == .accessDenied)
        #expect(BoundProjectSupport.issue(for: operationNotPermitted) == .accessDenied)
        #expect(BoundProjectSupport.issue(for: cocoaDenied) == .accessDenied)
        #expect(BoundProjectSupport.issue(for: unavailable) == .projectUnavailable)
        #expect(BoundProjectSupport.issue(for: stale) == .projectUnavailable)
        #expect(BoundProjectSupport.issue(for: noDevice) == .projectUnavailable)
    }

    @Test
    func opaqueResourceIdentifiersUseTypedDeterministicEncoding() {
        let data = Data([0x01, 0x02, 0xFF])
        #expect(BoundProjectSupport.encodeResourceIdentifier(data as NSData) == "data:AQL/")
        #expect(BoundProjectSupport.encodeResourceIdentifier(UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!) == "uuid:aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")
        #expect(BoundProjectSupport.encodeResourceIdentifier(NSNumber(value: 42)) == "number:42")
        #expect(BoundProjectSupport.encodeResourceIdentifier(NSObject()) == nil)
    }

    @Test
    func processRunnerDrainsBothStreamsWhileBoundingRetainedOutput() throws {
        let runner = BoundedProcessRunner(maximumRetainedBytes: 1_024, timeout: 5)
        let result = try runner.run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: [
                "-c",
                "i=0; while [ $i -lt 20000 ]; do printf 0123456789; printf abcdefghij >&2; i=$((i+1)); done",
            ]
        )

        #expect(result.terminationStatus == 0)
        #expect(!result.timedOut)
        #expect(result.stdout.count == 1_024)
        #expect(result.stderr.count == 1_024)
        #expect(result.stdoutTruncated)
        #expect(result.stderrTruncated)
    }

    @Test
    func gitOutputBeyondTheConfiguredLimitFailsClosed() throws {
        let root = try temporaryDirectory(named: "git-output-limit")
        defer { try? FileManager.default.removeItem(at: root) }
        try initializeRepository(at: root)

        let result = BoundProjectSupport.inspectNewRoot(
            at: root,
            processRunner: BoundedProcessRunner(maximumRetainedBytes: 1, timeout: 2)
        )
        guard case let .failure(.gitCommandFailed(failure)) = result else {
            Issue.record("Expected bounded Git output to fail closed")
            return
        }
        #expect(failure.reason == .outputLimitExceeded)
    }

    @Test
    func processRunnerEscalatesPastIgnoredTerminationWithoutUnboundedWaiting() throws {
        let runner = BoundedProcessRunner(
            maximumRetainedBytes: 128,
            timeout: 0.05,
            terminationGracePeriod: 0.05
        )
        let start = Date()
        let result = try runner.run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "trap '' TERM; while :; do :; done"]
        )

        #expect(result.timedOut)
        #expect(Date().timeIntervalSince(start) < 1)
    }

    private enum GitSetupError: Error {
        case failed([String], Int32)
    }
}
