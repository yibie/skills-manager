import Foundation

struct AgentDefinition: Sendable {
    let id: String           // e.g. "cursor", "gemini-cli"
    let displayName: String  // e.g. "Cursor", "Gemini CLI"
    let icon: String         // SF Symbol name
    /// Absolute path to the agent's global skills directory.
    let globalSkillsDir: URL
    /// Path used to detect the agent. Relative paths are resolved from HOME.
    let detectPath: String
    let cliCommands: [String]
    let appBundleNames: [String]

    init(
        id: String,
        displayName: String,
        icon: String,
        globalSkillsDir: URL,
        detectPath: String,
        cliCommands: [String] = [],
        appBundleNames: [String] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.icon = icon
        self.globalSkillsDir = globalSkillsDir
        self.detectPath = detectPath
        self.cliCommands = cliCommands
        self.appBundleNames = appBundleNames
    }
}

enum SkillDestinationLocation: Equatable, Sendable {
    case projectRelative(String)
    case homeRelative(String)

    func resolve(projectURL: URL, homeURL: URL) -> URL {
        switch self {
        case let .projectRelative(path):
            projectURL.appendingPathComponent(path).standardizedFileURL
        case let .homeRelative(path):
            homeURL.appendingPathComponent(path).standardizedFileURL
        }
    }
}

struct SkillDestinationDefinition: Equatable, Sendable {
    let id: String
    let location: SkillDestinationLocation
    let readerSurfaceIDs: Set<String>
    let stableEligible: Bool
}

struct GlobalSkillReaderDefinition: Equatable, Hashable, Sendable {
    let id: String
    let displayName: String
}

struct GlobalSkillDestinationDefinition: Equatable, Sendable {
    let id: String
    let location: SkillDestinationLocation

    func resolve(homeURL: URL) -> URL {
        location.resolve(projectURL: homeURL, homeURL: homeURL)
    }
}

enum ReaderScopeLocation: Equatable, Sendable {
    case homeRelative(String)
    case absolute(String)
    case unavailable(String)

    func resolve(homeURL: URL) -> URL? {
        switch self {
        case let .homeRelative(path):
            homeURL.appendingPathComponent(path).standardizedFileURL
        case let .absolute(path):
            URL(fileURLWithPath: path).standardizedFileURL
        case .unavailable:
            nil
        }
    }
}

struct ReaderScopeDefinition: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case personal
        case enterprise
        case user
        case admin
        case system
    }

    let id: String
    let kind: Kind
    let location: ReaderScopeLocation
}

struct ProjectReaderSurfaceDefinition: Equatable, Sendable {
    let id: String
    let readerID: String
    let executableName: String
    let versionArguments: [String]
    let scopes: [ReaderScopeDefinition]
}

enum AgentRegistry {
    private static let installTargetIDs: Set<String> = [
        "claude-code",
        "codex",
        "cursor",
        "pi",
        "gemini-cli",
        "github-copilot",
        "roo",
        "continue",
        "augment",
        "command-code",
        "iflow-cli",
        "kilo",
        "kiro-cli",
        "mcpjam",
        "mux",
        "neovate",
        "opencode",
        "openhands",
        "qwen-code",
    ]

    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let xdgConfig = xdgConfigDirectory(
        environment: ProcessInfo.processInfo.environment,
        home: home
    )

    static func xdgConfigDirectory(environment: [String: String], home: URL) -> URL {
        guard let xdg = environment["XDG_CONFIG_HOME"], xdg.hasPrefix("/") else {
            return home.appendingPathComponent(".config")
        }
        return URL(fileURLWithPath: xdg)
    }

    /// The canonical "universal" directory all agents share.
    static var canonicalGlobalSkillsDir: URL {
        xdgConfig.appendingPathComponent("agents/skills")
    }

    /// Skills Manager's own store. It is also the Claude Code marketplace root.
    static func skillsManagerHome(home: URL = home) -> URL {
        home.appendingPathComponent(".skills-manager", isDirectory: true)
    }

    /// The library: a second skill root beside canonical. New installs land here.
    static func libraryRoot(home: URL = home) -> URL {
        skillsManagerHome(home: home).appendingPathComponent("library", isDirectory: true)
    }

    static func librarySkillsDir(home: URL = home) -> URL {
        libraryRoot(home: home).appendingPathComponent("skills", isDirectory: true)
    }

    /// Collection directories. Never scanned for Skills: members are links into the library.
    static func collectionsRoot(home: URL = home) -> URL {
        skillsManagerHome(home: home).appendingPathComponent("collections", isDirectory: true)
    }

    /// Name of the Claude Code marketplace that `skillsManagerHome` registers.
    static let skillsManagerMarketplaceName = "skills-manager"

    /// Physical migration roots only. Their Reader inventories live in the versioned
    /// compatibility evidence so product write targets cannot become compatibility claims.
    static let codexLegacyGlobalDestination = GlobalSkillDestinationDefinition(
        id: "codex-legacy-user-skills",
        location: .homeRelative(".codex/skills")
    )
    static let codexCanonicalGlobalDestination = GlobalSkillDestinationDefinition(
        id: "agents-user-skills",
        location: .homeRelative(".agents/skills")
    )

    /// Physical destinations are product definitions. Compatibility evidence only decides
    /// which Reader × Destination edges may expose them in Stable UI.
    static let skillDestinations: [SkillDestinationDefinition] = [
        .init(
            id: "claude-project-skills",
            location: .projectRelative(".claude/skills"),
            readerSurfaceIDs: ["claude-code-cli"],
            stableEligible: true
        ),
        .init(
            id: "agents-project-skills",
            location: .projectRelative(".agents/skills"),
            readerSurfaceIDs: ["codex-cli"],
            stableEligible: true
        ),
        .init(
            id: "github-project-skills",
            location: .projectRelative(".github/skills"),
            readerSurfaceIDs: [],
            stableEligible: true
        ),
        .init(
            id: "gemini-project-skills",
            location: .projectRelative(".gemini/skills"),
            readerSurfaceIDs: [],
            stableEligible: true
        ),
        .init(
            id: "opencode-project-skills",
            location: .projectRelative(".opencode/skills"),
            readerSurfaceIDs: [],
            stableEligible: true
        ),
        .init(
            id: "qwen-project-skills",
            location: .projectRelative(".qwen/skills"),
            readerSurfaceIDs: [],
            stableEligible: true
        ),
        .init(
            id: "cursor-project-skills",
            location: .projectRelative(".cursor/skills"),
            readerSurfaceIDs: [],
            stableEligible: true
        ),
        .init(
            id: "codex-legacy-user-skills",
            location: .homeRelative(".codex/skills"),
            readerSurfaceIDs: ["codex-cli"],
            stableEligible: false
        ),
        .init(
            id: "agents-user-skills",
            location: .homeRelative(".agents/skills"),
            readerSurfaceIDs: ["codex-cli"],
            stableEligible: false
        ),
    ]

    static let projectReaderSurfaces: [ProjectReaderSurfaceDefinition] = [
        .init(
            id: "claude-code-cli",
            readerID: "claude-code",
            executableName: "claude",
            versionArguments: ["--version"],
            scopes: [
                .init(id: "claude-personal", kind: .personal, location: .homeRelative(".claude/skills")),
                .init(
                    id: "claude-enterprise",
                    kind: .enterprise,
                    location: .unavailable(
                        String(localized: "Claude documents enterprise Skills through managed settings, not a portable directory.")
                    )
                ),
            ]
        ),
        .init(
            id: "codex-cli",
            readerID: "codex",
            executableName: "codex",
            versionArguments: ["--version"],
            scopes: [
                .init(id: "codex-user", kind: .user, location: .homeRelative(".agents/skills")),
                .init(id: "codex-admin", kind: .admin, location: .absolute("/etc/codex/skills")),
                .init(
                    id: "codex-system",
                    kind: .system,
                    location: .unavailable(
                        String(localized: "Codex documents the system scope as bundled and does not expose a filesystem directory.")
                    )
                ),
            ]
        ),
    ]

    static let all: [AgentDefinition] = [
        .init(id: "claude-code",    displayName: "Claude Code",     icon: "terminal",         globalSkillsDir: home.appendingPathComponent(".claude/skills"),             detectPath: ".claude", cliCommands: ["claude"]),
        // Universal agents — use canonical dir as their global skills dir too
        .init(id: "amp",            displayName: "Amp",             icon: "bolt",             globalSkillsDir: xdgConfig.appendingPathComponent("agents/skills"),          detectPath: ".config/amp"),
        .init(id: "cline",          displayName: "Cline",           icon: "terminal",         globalSkillsDir: home.appendingPathComponent(".agents/skills"),               detectPath: ".cline"),
        // Keep the 2.0 destination until both Phase 0 Stable gates pass. Task 9's explicit
        // migration service targets `codexCanonicalGlobalDestination`; this default flips
        // only after the still-blocked Claude Canary is committed as passing evidence.
        .init(id: "codex",          displayName: "Codex",           icon: "chevron.left.forwardslash.chevron.right", globalSkillsDir: home.appendingPathComponent(".codex/skills"),  detectPath: ".codex", cliCommands: ["codex"], appBundleNames: ["Codex.app"]),
        .init(id: "cursor",         displayName: "Cursor",          icon: "cursorarrow",      globalSkillsDir: home.appendingPathComponent(".cursor/skills"),               detectPath: ".cursor", appBundleNames: ["Cursor.app"]),
        .init(id: "deepagents",     displayName: "Deep Agents",     icon: "brain",            globalSkillsDir: home.appendingPathComponent(".deepagents/agent/skills"),     detectPath: ".deepagents"),
        .init(id: "firebender",     displayName: "Firebender",      icon: "flame",            globalSkillsDir: home.appendingPathComponent(".firebender/skills"),           detectPath: ".firebender"),
        .init(id: "gemini-cli",     displayName: "Gemini CLI",      icon: "g.circle",         globalSkillsDir: home.appendingPathComponent(".gemini/skills"),               detectPath: ".gemini", cliCommands: ["gemini"]),
        .init(id: "github-copilot", displayName: "GitHub Copilot",  icon: "network",          globalSkillsDir: home.appendingPathComponent(".copilot/skills"),              detectPath: ".copilot"),
        .init(id: "kimi-cli",       displayName: "Kimi Code CLI",   icon: "k.circle",         globalSkillsDir: xdgConfig.appendingPathComponent("agents/skills"),          detectPath: ".kimi"),
        .init(id: "replit",         displayName: "Replit",          icon: "r.circle",         globalSkillsDir: xdgConfig.appendingPathComponent("agents/skills"),          detectPath: ".replit"),
        .init(id: "warp",           displayName: "Warp",            icon: "terminal.fill",    globalSkillsDir: home.appendingPathComponent(".agents/skills"),               detectPath: ".warp", appBundleNames: ["Warp.app"]),
        // Agent-specific dirs
        .init(id: "antigravity",    displayName: "Antigravity",     icon: "arrow.up.circle",  globalSkillsDir: home.appendingPathComponent(".gemini/antigravity/skills"),   detectPath: ".gemini/antigravity"),
        .init(id: "augment",        displayName: "Augment",         icon: "plus.circle",      globalSkillsDir: home.appendingPathComponent(".augment/skills"),              detectPath: ".augment"),
        .init(id: "bob",            displayName: "IBM Bob",         icon: "person.circle",    globalSkillsDir: home.appendingPathComponent(".bob/skills"),                  detectPath: ".bob"),
        .init(id: "codebuddy",      displayName: "CodeBuddy",       icon: "person.2",         globalSkillsDir: home.appendingPathComponent(".codebuddy/skills"),            detectPath: ".codebuddy"),
        .init(id: "command-code",   displayName: "Command Code",    icon: "command",          globalSkillsDir: home.appendingPathComponent(".commandcode/skills"),          detectPath: ".commandcode"),
        .init(id: "continue",       displayName: "Continue",        icon: "arrow.right.circle", globalSkillsDir: home.appendingPathComponent(".continue/skills"),          detectPath: ".continue"),
        .init(id: "cortex",         displayName: "Cortex Code",     icon: "cpu",              globalSkillsDir: home.appendingPathComponent(".snowflake/cortex/skills"),     detectPath: ".snowflake/cortex"),
        .init(id: "crush",          displayName: "Crush",           icon: "hammer",           globalSkillsDir: home.appendingPathComponent(".config/crush/skills"),         detectPath: ".config/crush"),
        .init(id: "droid",          displayName: "Droid",           icon: "desktopcomputer",  globalSkillsDir: home.appendingPathComponent(".factory/skills"),              detectPath: ".factory"),
        .init(id: "goose",          displayName: "Goose",           icon: "bird",             globalSkillsDir: xdgConfig.appendingPathComponent("goose/skills"),            detectPath: ".config/goose"),
        .init(id: "iflow-cli",      displayName: "iFlow CLI",       icon: "arrow.triangle.branch", globalSkillsDir: home.appendingPathComponent(".iflow/skills"),          detectPath: ".iflow"),
        .init(id: "junie",          displayName: "Junie",           icon: "j.circle",         globalSkillsDir: home.appendingPathComponent(".junie/skills"),                detectPath: ".junie"),
        .init(id: "kilo",           displayName: "Kilo Code",       icon: "k.circle.fill",    globalSkillsDir: home.appendingPathComponent(".kilocode/skills"),             detectPath: ".kilocode"),
        .init(id: "kiro-cli",       displayName: "Kiro CLI",        icon: "wand.and.stars",   globalSkillsDir: home.appendingPathComponent(".kiro/skills"),                 detectPath: ".kiro"),
        .init(id: "kode",           displayName: "Kode",            icon: "chevron.left.forwardslash.chevron.right", globalSkillsDir: home.appendingPathComponent(".kode/skills"), detectPath: ".kode"),
        .init(id: "mcpjam",         displayName: "MCPJam",          icon: "puzzlepiece.fill",      globalSkillsDir: home.appendingPathComponent(".mcpjam/skills"),               detectPath: ".mcpjam"),
        .init(id: "mistral-vibe",   displayName: "Mistral Vibe",    icon: "waveform",         globalSkillsDir: home.appendingPathComponent(".vibe/skills"),                 detectPath: ".vibe"),
        .init(id: "mux",            displayName: "Mux",             icon: "m.circle",         globalSkillsDir: home.appendingPathComponent(".mux/skills"),                  detectPath: ".mux"),
        .init(id: "neovate",        displayName: "Neovate",         icon: "n.circle",         globalSkillsDir: home.appendingPathComponent(".neovate/skills"),              detectPath: ".neovate"),
        .init(id: "opencode",       displayName: "OpenCode",        icon: "chevron.left.forwardslash.chevron.right", globalSkillsDir: xdgConfig.appendingPathComponent("opencode/skills"), detectPath: xdgConfig.appendingPathComponent("opencode").path, cliCommands: ["opencode"]),
        .init(id: "openhands",      displayName: "OpenHands",       icon: "hand.raised.fill",       globalSkillsDir: home.appendingPathComponent(".openhands/skills"),            detectPath: ".openhands"),
        .init(id: "pi",             displayName: "Pi",              icon: "p.circle",         globalSkillsDir: home.appendingPathComponent(".pi/agent/skills"),             detectPath: ".pi/agent"),
        .init(id: "pochi",          displayName: "Pochi",           icon: "pawprint",         globalSkillsDir: home.appendingPathComponent(".pochi/skills"),                detectPath: ".pochi"),
        .init(id: "qoder",          displayName: "Qoder",           icon: "q.circle",         globalSkillsDir: home.appendingPathComponent(".qoder/skills"),                detectPath: ".qoder"),
        .init(id: "qwen-code",      displayName: "Qwen Code",       icon: "q.circle.fill",    globalSkillsDir: home.appendingPathComponent(".qwen/skills"),                 detectPath: ".qwen", cliCommands: ["qwen"]),
        .init(id: "roo",            displayName: "Roo Code",        icon: "r.square",         globalSkillsDir: home.appendingPathComponent(".roo/skills"),                  detectPath: ".roo"),
        .init(id: "trae",           displayName: "Trae",            icon: "t.circle",         globalSkillsDir: home.appendingPathComponent(".trae/skills"),                 detectPath: ".trae"),
        .init(id: "trae-cn",        displayName: "Trae CN",         icon: "t.circle.fill",    globalSkillsDir: home.appendingPathComponent(".trae-cn/skills"),              detectPath: ".trae-cn"),
        .init(id: "windsurf",       displayName: "Windsurf",        icon: "wind",             globalSkillsDir: home.appendingPathComponent(".codeium/windsurf/skills"),     detectPath: ".codeium/windsurf"),
        .init(id: "zencoder",       displayName: "Zencoder",        icon: "z.circle",         globalSkillsDir: home.appendingPathComponent(".zencoder/skills"),             detectPath: ".zencoder"),
        .init(id: "adal",           displayName: "AdaL",            icon: "a.circle",         globalSkillsDir: home.appendingPathComponent(".adal/skills"),                 detectPath: ".adal"),
        .init(id: "openclaw",       displayName: "OpenClaw",        icon: "hammer",           globalSkillsDir: home.appendingPathComponent(".openclaw/workspace-main/skills"), detectPath: ".openclaw"),
    ]

    /// Returns agents detected by an imported/config path, CLI, or app bundle.
    static func installedAgents() -> [AgentDefinition] {
        let importedPaths = storedImportedAgentFolders()
        return all.filter {
            isInstalled(
                $0,
                importedPaths: importedPaths,
                fileExists: { FileManager.default.fileExists(atPath: $0) },
                executableExists: { ExecutableLocator.resolve(command: $0) != nil }
            )
        }
    }

    static func installedInstallTargets() -> [AgentDefinition] {
        installedInstallTargets(importedPaths: storedImportedAgentFolders())
    }

    static func missingInstallTargets() -> [AgentDefinition] {
        missingInstallTargets(importedPaths: storedImportedAgentFolders())
    }

    static func storedImportedAgentFolders(defaults: UserDefaults = .standard) -> [String: String] {
        defaults.dictionary(forKey: AppSettings.importedAgentFoldersKey) as? [String: String] ?? [:]
    }

    static func importManagedFolder(agentID: String, folderURL: URL, defaults: UserDefaults = .standard) {
        var folders = storedImportedAgentFolders(defaults: defaults)
        folders[agentID] = folderURL.path
        defaults.set(folders, forKey: AppSettings.importedAgentFoldersKey)
    }

    static func clearManagedFolder(agentID: String, defaults: UserDefaults = .standard) {
        var folders = storedImportedAgentFolders(defaults: defaults)
        folders.removeValue(forKey: agentID)
        defaults.set(folders, forKey: AppSettings.importedAgentFoldersKey)
    }

    static func installedInstallTargets(
        importedPaths: [String: String],
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        executableExists: (String) -> Bool = { ExecutableLocator.resolve(command: $0) != nil }
    ) -> [AgentDefinition] {
        all
            .filter { installTargetIDs.contains($0.id) }
            .filter {
                isInstalled(
                    $0,
                    importedPaths: importedPaths,
                    fileExists: fileExists,
                    executableExists: executableExists
                )
            }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    static func missingInstallTargets(
        importedPaths: [String: String],
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        executableExists: (String) -> Bool = { ExecutableLocator.resolve(command: $0) != nil }
    ) -> [AgentDefinition] {
        all
            .filter { installTargetIDs.contains($0.id) }
            .filter {
                !isInstalled(
                    $0,
                    importedPaths: importedPaths,
                    fileExists: fileExists,
                    executableExists: executableExists
                )
            }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }

    static func resolvedDetectPath(for agent: AgentDefinition, importedPaths: [String: String]) -> String {
        if let imported = importedPaths[agent.id], !imported.isEmpty {
            return imported
        }
        if agent.detectPath.hasPrefix("/") {
            return agent.detectPath
        }
        return home.appendingPathComponent(agent.detectPath).path
    }

    static func resolvedSkillsDir(for agent: AgentDefinition, importedPaths: [String: String] = storedImportedAgentFolders()) -> URL {
        guard let imported = importedPaths[agent.id], !imported.isEmpty else {
            return agent.globalSkillsDir
        }
        return URL(fileURLWithPath: imported)
    }

    private static func isInstalled(
        _ agent: AgentDefinition,
        importedPaths: [String: String],
        fileExists: (String) -> Bool,
        executableExists: (String) -> Bool
    ) -> Bool {
        if fileExists(resolvedDetectPath(for: agent, importedPaths: importedPaths)) {
            return true
        }
        if agent.cliCommands.contains(where: executableExists) {
            return true
        }
        return agent.appBundleNames.contains { bundleName in
            fileExists(URL(fileURLWithPath: "/Applications").appendingPathComponent(bundleName).path)
                || fileExists(home.appendingPathComponent("Applications").appendingPathComponent(bundleName).path)
        }
    }

    static func agent(id: String) -> AgentDefinition? {
        all.first { $0.id == id }
    }
}
