import Foundation

/// What the user asked for on one harness.
enum NativeAction: Equatable, Sendable {
    case enable
    case disable
}

/// The Collection facts an adapter needs. Plain values, so `plan` stays pure.
struct NativeCollectionRef: Equatable, Sendable {
    let id: UUID
    let slug: String
    let name: String
}

/// One text edit to one config file, planned against the bytes read in `snapshot`.
struct NativeConfigEdit: Equatable, Sendable {
    enum Operation: Equatable, Sendable {
        case setBool(path: [String], value: Bool)
        case removeKey(path: [String])
        case appendString(path: [String], value: String)
        case removeString(path: [String], value: String)
        case setString(path: [String], value: String)
    }

    let snapshot: ConfigFileSnapshot
    let operation: Operation
    let newText: String
}

/// A harness CLI call that runs after the config edits. A failure is reported, not fatal.
struct NativeFollowUpCommand: Equatable, Sendable {
    let arguments: [String]
    /// Shown in the preview and in the result.
    let summary: String
    /// `nil` runs in the home directory. A project-scope command runs in the project.
    var workingDirectory: URL? = nil
}

/// Why a plan writes nothing for the requested action.
enum NativePlanRefusal: Equatable, Sendable {
    /// The entry is in the file but not in the ledger: someone else wrote it. Never touched.
    case unownedEntry(file: String, keyPath: [String])
    /// The ledger has the entry, but the file now holds a different value.
    case changedExternally(file: String, keyPath: [String], expected: String)
    /// The file cannot be edited safely. `manualEntry` is what the user can add by hand.
    case configNotEditable(file: String, reason: String, manualEntry: String)
}

/// The complete effect of one enable or disable, computed without side effects.
struct NativeConfigChange: Equatable, Sendable {
    let harnessID: String
    let collection: NativeCollectionRef
    let scope: NativeConfigScope
    let action: NativeAction
    var edits: [NativeConfigEdit] = []
    var ledgerInserts: [ManagedConfigEntry] = []
    var ledgerDeletes: [UUID] = []
    var followUps: [NativeFollowUpCommand] = []
    /// The file each `ledgerDeletes` row belongs to, when a change spans several files. A row
    /// is deleted only when its file was written (or needed no edit).
    var ledgerDeleteFiles: [UUID: String] = [:]
    /// Things the preview must say that are not edits, for example entries copied from the
    /// user's settings into a project file, or a project this change cannot update.
    var notes: [String] = []
    var refusal: NativePlanRefusal?
    /// Files whose `amp.skills.path` key this change creates in a project. Recorded as a
    /// project marker, so a later collapse may remove the key again.
    var createdKeyFiles: [String] = []
    /// Files whose app-created key this change removes. Their markers go.
    var releasedKeyFiles: [String] = []

    /// Files this change creates. Only these may get a Git exclusion (plan Task 8).
    var createdFiles: [String] {
        var seen = Set<String>()
        return edits.filter { $0.snapshot.data == nil }.map(\.snapshot.url.path).filter { seen.insert($0).inserted }
    }

    /// Nothing to write and nothing refused: the harness already matches the request.
    var isNoOp: Bool {
        refusal == nil && edits.isEmpty && ledgerInserts.isEmpty && ledgerDeletes.isEmpty && followUps.isEmpty
    }

    /// The parts of the change a preview shows and an execute re-check compares.
    /// Snapshots are left out: `marketplace add` may rewrite the file between the two.
    var comparableEffect: [String] {
        edits.map { "\($0.snapshot.url.path) \($0.operation)" }
            + ledgerInserts.map { "+ledger \($0.filePath) \($0.keyPath)" }
            + ledgerDeletes.map { "-ledger \($0)" }
            + followUps.map { "run \($0.arguments)" }
            + notes.map { "note \($0)" }
            + [refusal.map { "\($0)" } ?? ""]
    }
}

struct NativeExecutionResult: Equatable, Sendable {
    /// Ledger rows to insert. The caller inserts them: the write succeeded.
    var insertedEntries: [ManagedConfigEntry] = []
    /// Ledger rows to delete. The caller deletes them: the removal succeeded.
    var deletedEntryIDs: [UUID] = []
    /// Backups of the original bytes, one per edited file that existed.
    var backups: [URL] = []
    /// Follow-up commands that failed. They do not undo the config edit.
    var warnings: [String] = []
    /// What the harness said after an enable (NativeCollectionService.apply).
    var health: NativeHealth = .notChecked
}

/// What the harness config says, for one scope.
struct NativeObservation: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let slug: String
        let enabled: Bool
        /// `nil` when the ledger has no record of writing this entry.
        let ledgerEntryID: UUID?
    }

    var entries: [Entry] = []
    /// The config could not be read; status cannot be green.
    var unreadableReason: String?
    /// The config names Collections but the harness will not load them, for example an
    /// untrusted Pi project. Status cannot be green. Shown to the user as is.
    var inactiveReason: String?

    func isEnabled(slug: String) -> Bool {
        entries.contains { $0.slug == slug && $0.enabled }
    }

    var unowned: [Entry] { entries.filter { $0.ledgerEntryID == nil } }
}

struct NativePreparation: Equatable, Sendable {
    let version: String?
    /// True when `prepare` registered the marketplace in this call.
    let registeredMarketplace: Bool
    /// Copies of config files taken before the harness CLI rewrote them.
    var backups: [URL] = []
}

enum NativeHarnessError: Error, Equatable, LocalizedError {
    case executableNotFound(String)
    case commandFailed(command: String, status: Int32, output: String)
    case marketplaceConflict(name: String, existingPath: String)

    var errorDescription: String? {
        switch self {
        case let .executableNotFound(name):
            String(localized: "Skills Manager could not find `\(name)`. Install it or check your shell PATH, then try again.")
        case let .commandFailed(command, status, output):
            "`\(command)` failed (exit \(status)): \(output)"
        case let .marketplaceConflict(name, path):
            String(localized: "A Claude Code marketplace named \(name) already points at \(path). Remove it with `claude plugin marketplace remove \(name)` and try again.")
        }
    }
}

/// Whether the harness itself loads an enabled Collection, by asking the harness.
enum NativeHealth: Equatable, Sendable {
    case healthy
    /// The harness does not load the Collection, or loads it without some members.
    case broken(String)
    /// The check ran but could not decide. Never reported as broken.
    case unverified(String)
    /// This harness has no such check.
    case notChecked
}

/// One harness's native route. `plan` reads files only; `execute` re-reads before writing.
protocol NativeHarnessAdapter: Sendable {
    var harnessID: String { get }
    /// Finds the harness and registers what it needs to see `~/.skills-manager`.
    func prepare() throws -> NativePreparation
    /// What `prepare` would change, for the preview. Read-only.
    func preparationPreview() -> [String]
    func plan(
        _ action: NativeAction,
        collection: NativeCollectionRef,
        scope: NativeConfigScope,
        ledger: [ManagedConfigEntry]
    ) throws -> NativeConfigChange
    func execute(_ change: NativeConfigChange) throws -> NativeExecutionResult
    func observe(scope: NativeConfigScope, ledger: [ManagedConfigEntry]) -> NativeObservation
    /// Asks the harness whether it loads the Collection with these Skills. May run its CLI, so
    /// never call it from a status refresh or on the main actor.
    func verify(slug: String, expectedSkillNames: [String]) -> NativeHealth
}

extension NativeHarnessAdapter {
    func verify(slug: String, expectedSkillNames: [String]) -> NativeHealth { .notChecked }
}

// MARK: - Processes

/// Runs harness CLIs. Injected so unit tests never start a real harness.
protocol NativeCommandRunning: Sendable {
    /// `directory` is the working directory; `nil` means `home`.
    func run(executable: URL, arguments: [String], home: URL, directory: URL?, timeout: TimeInterval) throws -> BoundedProcessResult
}

extension NativeCommandRunning {
    func run(executable: URL, arguments: [String], home: URL, timeout: TimeInterval) throws -> BoundedProcessResult {
        try run(executable: executable, arguments: arguments, home: home, directory: nil, timeout: timeout)
    }
}

struct NativeProcessRunner: NativeCommandRunning {
    func run(executable: URL, arguments: [String], home: URL, directory: URL?, timeout: TimeInterval) throws -> BoundedProcessResult {
        var runner = BoundedProcessRunner()
        runner.timeout = timeout
        return try runner.run(
            executableURL: executable,
            arguments: arguments,
            // Never the app's cwd: a project directory there would add project-scope settings.
            // Only a project-scope command names its project on purpose.
            currentDirectoryURL: directory ?? home,
            environment: Self.environment(home: home, executable: executable)
        )
    }

    /// Variables a running Claude Code session sets for its children. Inherited, they make
    /// `claude` act as a nested session (same list as the canary's `claude_env`).
    static let claudeSessionVariables: Set<String> = [
        "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_MESSAGING_SOCKET",
        "CLAUDE_CODE_MESSAGING_TOKEN", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION",
        "CLAUDE_CODE_SESSION_ATTENDED", "CLAUDE_PID", "CLAUDE_CODE_CHILD_NOTES_DIR",
        "CLAUDE_EFFORT", "CLAUDE_CODE_EXECPATH", "AI_AGENT",
    ]

    /// The app's environment with HOME pinned, a usable PATH, and nothing inherited from a
    /// test host (`DYLD_*`, `XC*`), which would otherwise load XCTest into the child, or from
    /// a Claude Code session that launched the app.
    static func environment(
        home: URL,
        executable: URL?,
        base: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        let cleaned = base.filter { key, _ in
            !key.hasPrefix("DYLD_") && !key.hasPrefix("XC") && !claudeSessionVariables.contains(key)
        }
        return ExecutableLocator.buildEnvironment(
            base: cleaned,
            homePath: home.path,
            resolvedExecutable: executable?.path
        )
    }
}

extension BoundedProcessResult {
    var combinedOutput: String {
        let text = (String(data: stdout, encoding: .utf8) ?? "") + (String(data: stderr, encoding: .utf8) ?? "")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Finds a harness executable without relying on the GUI app's PATH (plan §1.5).
struct HarnessExecutableLocator: Sendable {
    let home: URL
    let runner: NativeCommandRunning
    var isExecutable: @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }

    func locate(_ name: String) -> URL? {
        if let fromShell = loginShellLookup(name) { return fromShell }
        let candidates = [
            home.appendingPathComponent(".local/bin/\(name)").path,
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
        ]
        return candidates.first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    /// `zsh -lc 'command -v <name>'`. Rc files may print noise, so only the last line counts,
    /// and only when it is an absolute path to an executable.
    private func loginShellLookup(_ name: String) -> URL? {
        guard name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
              let result = try? runner.run(
                  executable: URL(fileURLWithPath: "/bin/zsh"),
                  arguments: ["-lc", "command -v \(name)"],
                  home: home,
                  timeout: 10
              ),
              result.terminationStatus == 0,
              !result.timedOut
        else { return nil }
        let lastLine = (String(data: result.stdout, encoding: .utf8) ?? "")
            .split(whereSeparator: \.isNewline)
            .last
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard lastLine.hasPrefix("/"), isExecutable(lastLine) else { return nil }
        return URL(fileURLWithPath: lastLine)
    }
}
