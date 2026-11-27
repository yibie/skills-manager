import Foundation
import Testing
@testable import SkillsManager

struct LocalizationTests {
    @Test
    func appDefaultsToEnglishAndBundlesSimplifiedChinese() throws {
        let appBundle = Bundle(for: SkillStore.self)
        #expect(appBundle.developmentLocalization == "en")

        let english = try #require(localizationBundle("en", in: appBundle))
        let simplifiedChinese = try #require(localizationBundle("zh-Hans", in: appBundle))

        #expect(english.localizedString(forKey: "Control Center", value: nil, table: nil) == "Control Center")
        #expect(simplifiedChinese.localizedString(forKey: "Control Center", value: nil, table: nil) == "控制台")
        #expect(simplifiedChinese.localizedString(forKey: "Create Collection", value: nil, table: nil) == "新建分组")
        #expect(simplifiedChinese.localizedString(forKey: "Reapply", value: nil, table: nil) == "重新应用")

        for key in projectBindingKeys {
            let englishValue = english.localizedString(
                forKey: key,
                value: "__MISSING__",
                table: nil
            )
            let chineseValue = simplifiedChinese.localizedString(
                forKey: key,
                value: "__MISSING__",
                table: nil
            )
            #expect(englishValue != "__MISSING__", "Missing English key: \(key)")
            #expect(chineseValue != "__MISSING__", "Missing Simplified Chinese key: \(key)")
            #expect(!chineseValue.isEmpty, "Empty Simplified Chinese value: \(key)")
            #expect(
                placeholderSignature(englishValue) == placeholderSignature(chineseValue),
                "Placeholder mismatch for: \(key)"
            )
        }
    }

    private func localizationBundle(_ language: String, in appBundle: Bundle) -> Bundle? {
        guard let path = appBundle.path(forResource: language, ofType: "lproj") else { return nil }
        return Bundle(path: path)
    }

    private var projectBindingKeys: [String] {
        [
            "Project Bindings",
            "Bound Collections",
            "Bind to Project…",
            "Review Project Binding",
            "Review Changes",
            "Stable Destinations",
            "Link state",
            "Reader outcome",
            "Choose Project Again",
            "Try Again",
            "Open Privacy & Security",
            "Unbind…",
            "Manage Git Exclusions…",
            "Stop Managing Git Exclusions…",
            "%lld projects · %lld needs attention · %lld compatibility notes",
            "%lld needs attention · %lld compatibility notes",
            "Destinations: %@",
            "Project: %@",
            "Managed links are present",
            "Project is unavailable",
            "No actionable Reader conflict",
            "Create managed link",
            "Retarget managed link",
            "Remove managed link",
            "Filesystem conflict",
            "Reader outcome: %@",
            "The Project folder is missing.",
            "Skills Manager cannot access this Project.",
            "The Project volume is unavailable.",
            "The Project identity cannot be verified.",
            "A different item now exists at the saved Project path.",
            "No known same-name conflict",
            "Same source at Claude %@ scope",
            "Project Skill is shadowed by a different Claude %@ definition",
            "Same source also exists at Codex %@ scope",
            "Different source coexists at Codex %@ scope",
            "Invocation selection is unverified at Codex %@ scope",
            "%1$@ could not be fully verified: %2$@",
            "A same-name .claude/commands entry exists; the Skill invocation wins",
            "Back",
            "Missing Project",
            "Missing Collection",
            "Current policy",
            "New policy",
            "Repository state",
            "Registered worktrees",
            "Review Git Exclusion Policy",
            "The Project record is missing.",
            "Managed marker needs to be updated",
            "Blocked because this repository has %lld registered worktrees",
            "Git state could not be verified: %@",
            "The Skill no longer exists: %@",
            "An existing symbolic link points elsewhere: %@",
            "%1$@ · validated %2$@",
            "%1$@ · %2$@, not revalidated",
            "%1$@ · %2$@, requires %3$@",
            "%@ · version not verified",
            "%@ · not installed",
            "Project cleanup",
            "%lld stale managed links need cleanup",
            "%lld unresolved managed links need review",
            "%lld stale links · %lld unresolved links",
            "Local exclusion changes",
            "Add: %@",
            "Remove: %@",
            "Add local Git exclusion",
            "Remove local Git exclusion",
            "Add local Git exclusion: %@",
            "Remove local Git exclusion: %@",
            "Path: %@",
            "Project Access Required",
            "Skills Manager cannot access the selected Project.",
            "Choose the Project again, retry after changing its permissions, or open Privacy & Security. No Binding has been saved.",
            "The existing Project Binding could not be revalidated.",
            "The selected folder is not the bound Project. Unbind or Forget the old Binding before creating a new one.",
            "Skills Manager still cannot access the bound Project.",
            "%@ will load these Collections from the Skills Manager library through its own config, instead of links in %@.",
            "%@ will stop loading Collections through its config. Their links in %@ come back.",
            "Keep the old links",
            "Other agents that read the same folder keep their Skills, and this agent keeps loading the linked copy under its bare name.",
            "Enable natively",
            "Disable natively",
            "No Collection to move.",
            "Then: %@",
            "Last: %@",
            "First: turn off %@, which Skills Manager set, so Amp sees the links again.",
            "Stay on links",
            "Import these members into the library, then switch again to move these Collections.",
            "Links removed from %@",
            "Other agents that read this folder lose these Skills",
            "Project readers",
            "%lld project reader outcome(s) change. Review them in the project before confirming.",
            "A link left by Import Skills at a Skill's old home is never removed here: other agents read it.",
            "Links kept",
            "Another Collection on links or a Project Binding still uses: %@.",
            "Note",
            "Switch to Native",
            "Switch to Links",
            "%@: Load Natively",
            "%@: Load Through Links",
            "Import Skills…",
            "Move chosen Skills into the Skills Manager library",
            "Agent Loading",
            "Move an agent between links and loading from the Skills Manager library",
            "%@: Load Natively…",
            "%@: Move Remaining Collections to Native…",
            "%@: Switch Back to Links…",
            "Amp: Hide ~/.config/agents/skills…",
            "Amp: Show ~/.config/agents/skills Again…",
            "Hide ~/.config/agents/skills in Amp?",
            "Show ~/.config/agents/skills in Amp again?",
            "Hide",
            "Show",
            "Sets %@: true in ~/.config/amp/settings.json (backed up first). Amp stops loading every Skill in ~/.config/agents/skills, including Skills of other tools and Collections still on links.",
            "Removes %@, which Skills Manager set, from ~/.config/amp/settings.json.",
            "%@ project config",
            "Loads the Collection from the Skills Manager library. No links.",
            "Import Skills",
            "Each Skill you choose moves into ~/.skills-manager/library/skills. A link stays at its current path, so every agent that reads it today keeps seeing it.",
            "Filter",
            "Select All Ready",
            "Choose Folder…",
            "%lld selected",
            "Ready",
            "Warning",
            "Agents that read a Skill's old folder keep loading it through the link, even when you turn a Collection off. Removing that link by hand hides it there, but also breaks any other link that still names the old path.",
            "Move %@ to %@",
            "Link %@ to the library copy",
            "Update membership in: %@. Collections loaded natively are rebuilt.",
            "Keep its star and notes",
            "%lld project link record(s) follow the Skill; the links themselves are not touched.",
            "Imported",
            "Skipped",
            "Failed, moved back",
            "Import…",
            "Back",
            "Import %lld Skill(s)",
            "Done",
            "Import to Library",
            "Move this Skill into the Skills Manager library and leave a link at its current path",
            "Import These Skills…",
            "Enable %@ in %@ project config",
            "Remove %@ from %@ project config",
            "Creates %@",
            "Edits %@",
            "Holds absolute paths from this Mac: %@",
            "Git tracks this file. A commit shares these paths with everyone who clones the project.",
            "%@ project config is not applied yet. Reapply to write it.",
            "Blocked",
        ]
    }

    private func placeholderSignature(_ value: String) -> [String] {
        let pattern = #"%(?:[0-9]+\$)?(?:lld|@)"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(
            in: value,
            range: NSRange(value.startIndex..., in: value)
        ).compactMap { match in
            Range(match.range, in: value).map { String(value[$0]) }
        }.map { token in
            token.replacingOccurrences(
                of: #"%[0-9]+\$"#,
                with: "%",
                options: .regularExpression
            )
        }
    }
}
