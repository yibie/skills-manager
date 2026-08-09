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
