import Foundation

enum MountStatus: String, Sendable {
    case unmounted   // 意图未挂载且磁盘无 link
    case mounted     // 意图挂载且磁盘全部就位
    case diverged    // 其余:意图与磁盘不一致(或部分挂载)
}

struct MountReport: Equatable, Sendable {
    struct Skipped: Equatable, Sendable {
        let skillID: String
        let reason: String
    }
    var changed: [String] = []
    var skipped: [Skipped] = []

    var summaryText: String {
        var parts: [String] = []
        if !changed.isEmpty {
            parts.append(String.localizedStringWithFormat(String(localized: "Succeeded: %lld"), Int64(changed.count)))
        }
        if !skipped.isEmpty {
            let reasons = skipped.map { "\($0.skillID) (\($0.reason))" }.joined(separator: ", ")
            parts.append(String.localizedStringWithFormat(String(localized: "Skipped: %lld (%@)"), Int64(skipped.count), reasons))
        }
        return parts.isEmpty ? String(localized: "No changes") : parts.joined(separator: ", ")
    }
}

struct MountProbe: Equatable, Sendable {
    var linkedCount: Int = 0
    var report = MountReport()
}

/// 分组挂载服务:把技能 symlink 进 agent 目录(挂载)或移除 link(卸载)。
/// canonical(~/.config/agents/skills/)是库的本体,永远不删。
/// 实体技能(.local)挂载前先迁移进 canonical,原处留 link,原 agent 不受影响。
enum ActivationService {
    static let missingLibraryMemberReason = String(localized: "Library member missing")
    static let missingCanonicalContentReason = String(localized: "canonical content missing")
    static let missingAgentLinkReason = String(localized: "agent link missing")
    static let wrongSymlinkDestinationReason = String(localized: "wrong symlink destination")
    static let conflictingRealFileReason = String(localized: "real file or directory exists")
    static let sharedCollectionReferenceReason = String(localized: "referenced by another Collection at the same target directory")
    static let projectBindingReferenceReason = String(localized: "referenced by a Project Binding")

    /// 状态灯纯函数:意图 + 磁盘事实 → 卡片/开关状态。
    static func status(intentMounted: Bool, linkedCount: Int, memberCount: Int) -> MountStatus {
        // 空组没有可装载内容,也没有可偏差的状态,不允许落入永远无法变绿的 diverged
        guard memberCount > 0 else { return .unmounted }
        if intentMounted && linkedCount == memberCount { return .mounted }
        if !intentMounted && linkedCount == 0 { return .unmounted }
        return .diverged
    }

    /// Read-only disk probe for reconstructing actionable collection diagnostics.
    static func probeMount(
        memberSkills: [Skill],
        missingMemberIDs: [String],
        agentSkillsDir: URL,
        canonicalDir: URL = AgentRegistry.canonicalGlobalSkillsDir,
        fm: FileManager = .default
    ) -> MountProbe {
        var probe = MountProbe()
        for id in missingMemberIDs {
            probe.report.skipped.append(.init(skillID: id, reason: missingLibraryMemberReason))
        }

        for skill in memberSkills {
            let link = agentSkillsDir.appendingPathComponent(SymlinkInstaller.sanitize(skill.name))
            let canonical = canonicalPath(for: skill, canonicalDir: canonicalDir)
            let canonicalHasContent = hasCanonicalContent(at: canonical, fm: fm)
            if !canonicalHasContent {
                probe.report.skipped.append(.init(skillID: skill.persistenceID, reason: missingCanonicalContentReason))
            }

            if let raw = try? fm.destinationOfSymbolicLink(atPath: link.path) {
                if linkDestination(raw, from: link, pointsTo: canonical), canonicalHasContent {
                    probe.linkedCount += 1
                    probe.report.changed.append(skill.persistenceID)
                } else if !linkDestination(raw, from: link, pointsTo: canonical) {
                    probe.report.skipped.append(.init(skillID: skill.persistenceID, reason: wrongSymlinkDestinationReason))
                }
            } else if fm.fileExists(atPath: link.path) {
                probe.report.skipped.append(.init(skillID: skill.persistenceID, reason: conflictingRealFileReason))
            } else {
                probe.report.skipped.append(.init(skillID: skill.persistenceID, reason: missingAgentLinkReason))
            }
        }

        return probe
    }

    /// 挂载:确保每个技能有 canonical 副本,再在 agentSkillsDir 建 link。
    /// 逐技能错误(冲突、IO 失败等)记入 skipped,不阻塞整组;仅 agentSkillsDir 创建失败抛出。
    static func mount(
        skills: [Skill],
        agentSkillsDir: URL,
        canonicalDir: URL = AgentRegistry.canonicalGlobalSkillsDir,
        fm: FileManager = .default
    ) throws -> MountReport {
        var report = MountReport()
        try fm.createDirectory(at: agentSkillsDir, withIntermediateDirectories: true)
        for skill in skills {
            do {
                let canonical = try ensureCanonical(skill: skill, canonicalDir: canonicalDir, fm: fm)
                let link = agentSkillsDir.appendingPathComponent(SymlinkInstaller.sanitize(skill.name))
                try createLink(from: canonical, at: link, fm: fm)
                report.changed.append(skill.id)
            } catch {
                report.skipped.append(.init(skillID: skill.id, reason: error.localizedDescription))
            }
        }
        return report
    }

    /// 卸载:删 agentSkillsDir 里指向 canonical 的 link;实体目录不动;canonical 保留。
    static func unmount(
        skills: [Skill],
        agentSkillsDir: URL,
        canonicalDir: URL = AgentRegistry.canonicalGlobalSkillsDir,
        fm: FileManager = .default
    ) -> MountReport {
        var report = MountReport()
        for skill in skills {
            let link = agentSkillsDir.appendingPathComponent(SymlinkInstaller.sanitize(skill.name))
            let canonical = canonicalPath(for: skill, canonicalDir: canonicalDir)
            if LibraryBackLinks.isBackLink(link) {
                // Left by an import at the Skill's old home, which other agents read. It stays,
                // and is not a failure: Mount never created it. The import preview says so.
                continue
            } else if isLink(link, pointingTo: canonical, fm: fm) {
                try? fm.removeItem(at: link)
                report.changed.append(skill.id)
            } else if (try? fm.attributesOfItem(atPath: link.path)) != nil {
                report.skipped.append(.init(skillID: skill.id, reason: String(localized: "Real file or directory was not removed")))
            }
        }
        return report
    }

    // MARK: - 内部

    enum ActivationError: LocalizedError {
        case conflict(URL)
        var errorDescription: String? {
            switch self {
            case .conflict(let url): String(localized: "A file or directory already exists at \(url.path).")
            }
        }
    }

    static func canonicalPath(for skill: Skill, canonicalDir: URL) -> URL {
        skill.canonicalPath ?? canonicalDir.appendingPathComponent(SymlinkInstaller.sanitize(skill.name))
    }

    /// 确保技能在 canonical 有实体副本:.local 专属目录迁移(原处留 link);
    /// 散文件或只读来源(plugin 等)写内容副本。已有 canonical 直接返回。
    private static func ensureCanonical(skill: Skill, canonicalDir: URL, fm: FileManager) throws -> URL {
        let dest = canonicalDir.appendingPathComponent(SymlinkInstaller.sanitize(skill.name))
        if let existing = skill.canonicalPath,
           (try? fm.attributesOfItem(atPath: existing.path)) != nil {
            return existing
        }
        if (try? fm.attributesOfItem(atPath: dest.path)) != nil {
            guard SymlinkInstaller.isManagedCanonicalDirectory(dest, fm: fm) else {
                throw ActivationError.conflict(dest)
            }
            return dest
        }

        try fm.createDirectory(at: canonicalDir, withIntermediateDirectories: true)
        // 只有专属技能目录(SKILL.md 的直接父目录 == directoryPath)才允许迁移;
        // 散文件(如 ~/.claude/skills/commit.md,directoryPath 是共享根)只能拷贝,
        // 否则会把用户整个共享 skills 目录搬走。
        var shouldMigrate = false
        if case .local = skill.source {
            shouldMigrate = skill.isDedicatedDirectory
                && (try? fm.attributesOfItem(atPath: skill.directoryPath.path)) != nil
        }
        if shouldMigrate {
            // 迁移实体:原位置变 link,原 agent 无感知;中途失败尽力回滚
            do {
                try fm.moveItem(at: skill.directoryPath, to: dest)
                // manifest 是 provenance 信任锚,迁移进库的外部目录不得自带
                try? fm.removeItem(at: dest.appendingPathComponent(SymlinkInstaller.managedManifestName))
                try "1\n".write(
                    to: dest.appendingPathComponent(SymlinkInstaller.managedMarkerName),
                    atomically: true,
                    encoding: .utf8
                )
                // link 留在技能原入口位置(directoryPath 原样使用,不解析符号链接)
                try fm.createSymbolicLink(atPath: skill.directoryPath.path, withDestinationPath: dest.path)
            } catch {
                try? fm.moveItem(at: dest, to: skill.directoryPath)
                throw error
            }
        } else {
            // 散文件或只读来源:写内容副本
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            try skill.markdownContent.write(
                to: dest.appendingPathComponent("SKILL.md"),
                atomically: true,
                encoding: .utf8
            )
            try "1\n".write(
                to: dest.appendingPathComponent(SymlinkInstaller.managedMarkerName),
                atomically: true,
                encoding: .utf8
            )
        }
        return dest
    }

    private static func createLink(from canonical: URL, at link: URL, fm: FileManager) throws {
        if (try? fm.attributesOfItem(atPath: link.path)) != nil {
            guard isLink(link, pointingTo: canonical, fm: fm) else {
                throw ActivationError.conflict(link)
            }
            return // 已挂好,幂等
        }
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: canonical.path)
    }

    private static func isLink(_ link: URL, pointingTo target: URL, fm: FileManager) -> Bool {
        guard let raw = try? fm.destinationOfSymbolicLink(atPath: link.path) else { return false }
        return linkDestination(raw, from: link, pointsTo: target)
    }

    private static func linkDestination(_ raw: String, from link: URL, pointsTo target: URL) -> Bool {
        let destination: URL = raw.hasPrefix("/")
            ? URL(fileURLWithPath: raw)
            : link.deletingLastPathComponent().appendingPathComponent(raw)
        return destination.resolvingSymlinksInPath().standardizedFileURL.path
            == target.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func hasCanonicalContent(at canonical: URL, fm: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        let skillFile = canonical.appendingPathComponent("SKILL.md")
        guard fm.fileExists(atPath: skillFile.path, isDirectory: &isDirectory) else {
            return false
        }
        return !isDirectory.boolValue
    }
}
