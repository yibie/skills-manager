import AppKit
import SwiftUI

// MARK: - 控制台视觉基调（温润纸墨 · Warm Paper & Ink）
// 暖石膏宣纸画布（Canvas）→ 浮起纯白卡片（Surface）→ 柔和暖灰内槽（Well），
// 全局收口单一低饱和松石青强调色（#2B5F54 / #5BB8A3），消除默认电光蓝噪点。
enum ConsoleTheme {
    /// 页面暖纸画布底色：light #F4F2ED / dark #161513
    static let pageBackground = adaptive(light: 0xF4F2ED, dark: 0x161513)
    /// 卡片表面：light #FFFFFF / dark #22211E
    static let cardBackground = adaptive(light: 0xFFFFFF, dark: 0x22211E)
    /// 内嵌柔和凹槽 / 静默徽章底色：light #EFECE6 / dark #2B2925
    static let wellBackground = adaptive(light: 0xEFECE6, dark: 0x2B2925)
    /// 卡片发丝描边：light 暖墨 8.5% / dark 暖白 9%
    static let cardBorder = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(hex: 0xF5F0E6).withAlphaComponent(0.09)
            : NSColor(hex: 0x1C1917).withAlphaComponent(0.085)
    })
    /// 悬停态松青微描边
    static let cardHoverBorder = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(hex: 0x5BB8A3).withAlphaComponent(0.30)
            : NSColor(hex: 0x2B5F54).withAlphaComponent(0.28)
    })
    /// 极轻环境投影
    static let cardShadow = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor.black.withAlphaComponent(0.34)
            : NSColor(hex: 0x1C1917).withAlphaComponent(0.06)
    })
    /// 唯一强调色（低饱和松石青）：light #2B5F54 / dark #5BB8A3
    static let accent = adaptive(light: 0x2B5F54, dark: 0x5BB8A3)
    /// 强调色浅底（徽章、铭牌、微光晕）
    static let accentSoft = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(hex: 0x5BB8A3).withAlphaComponent(0.14)
            : NSColor(hex: 0x2B5F54).withAlphaComponent(0.10)
    })
    /// 状态：正常 = 强调色
    static let statusOk = accent
    /// 状态：未挂载/关闭：light #CBC7BE / dark #4E4B45
    static let statusOff = adaptive(light: 0xCBC7BE, dark: 0x4E4B45)
    /// 状态：与磁盘不一致（柔琥珀）：light #B45309 / dark #E5A038
    static let statusWarn = adaptive(light: 0xB45309, dark: 0xE5A038)
    static let statusWarnSoft = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(hex: 0xE5A038).withAlphaComponent(0.14)
            : NSColor(hex: 0xB45309).withAlphaComponent(0.10)
    })
    /// 收藏星标暖古金（替代高饱和纯黄）
    static let starGold = adaptive(light: 0xA16207, dark: 0xEAB308)
    static let starGoldSoft = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.isDark
            ? NSColor(hex: 0xEAB308).withAlphaComponent(0.14)
            : NSColor(hex: 0xB47812).withAlphaComponent(0.11)
    })
    /// 柔和朱砂破坏色（替代刺眼纯红）
    static let destructive = adaptive(light: 0xB42318, dark: 0xE06C65)

    // MARK: 度量
    static let cardPadding: CGFloat = 15
    static let cardRadius: CGFloat = 11
    static let mountRowHeight: CGFloat = 26
    static let gridSpacing: CGFloat = 16

    /// 自适应颜色：浅色/深色各一个 hex。
    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(hex: appearance.isDark ? dark : light)
        })
    }
}

private extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

private extension NSColor {
    convenience init(hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

// MARK: - 宣纸微纹暖画布

struct PaperCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            ConsoleTheme.pageBackground
            RadialGradient(
                colors: [
                    ConsoleTheme.accent.opacity(colorScheme == .dark ? 0.07 : 0.055),
                    .clear,
                ],
                center: UnitPoint(x: 0.88, y: 0.04),
                startRadius: 20,
                endRadius: 520
            )
            // 极淡确定性纸纤维微粒（一次光栅化缓存，零持续动画开销）
            Canvas(opaque: false, rendersAsynchronously: true) { context, size in
                let step: CGFloat = 24
                let speckColor = colorScheme == .dark
                    ? Color.white.opacity(0.022)
                    : Color.black.opacity(0.024)
                let cols = Int(size.width / step) + 1
                let rows = Int(size.height / step) + 1
                for row in 0..<rows {
                    for col in 0..<cols {
                        let hash = ((row &* 73856093) ^ (col &* 19349663)) & 0xFF
                        if hash < 84 {
                            let dx = CGFloat(hash % 17)
                            let dy = CGFloat((hash / 7) % 19)
                            let x = CGFloat(col) * step + dx
                            let y = CGFloat(row) * step + dy
                            let dot = CGRect(x: x, y: y, width: 1.1, height: 1.1)
                            context.fill(Path(ellipseIn: dot), with: .color(speckColor))
                        }
                    }
                }
            }
            .allowsHitTesting(false)
        }
        .ignoresSafeArea()
    }
}

// MARK: - 纸感卡片（含微阴影纵深与可选悬停微浮起）

private struct PaperCardModifier: ViewModifier {
    let interactive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func body(content: Content) -> some View {
        let lifted = interactive && isHovered
        content
            .padding(ConsoleTheme.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ConsoleTheme.cardBackground)
            .clipShape(RoundedRectangle(cornerRadius: ConsoleTheme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: ConsoleTheme.cardRadius, style: .continuous)
                    .stroke(lifted ? ConsoleTheme.cardHoverBorder : ConsoleTheme.cardBorder, lineWidth: 1)
            )
            .shadow(
                color: ConsoleTheme.cardShadow.opacity(lifted ? 1.45 : 1.0),
                radius: lifted ? 11 : 6,
                x: 0,
                y: lifted ? 5 : 2
            )
            .shadow(
                color: ConsoleTheme.cardShadow.opacity(0.6),
                radius: 1.5,
                x: 0,
                y: 1
            )
            .offset(y: (lifted && !reduceMotion) ? -1.5 : 0)
            .onHover { hovering in
                guard interactive else { return }
                if reduceMotion {
                    isHovered = hovering
                } else {
                    withAnimation(.easeOut(duration: 0.16)) {
                        isHovered = hovering
                    }
                }
            }
    }
}

extension View {
    /// 暖纸画布背景（含柔和松青天光与极淡纸纤维颗粒）。
    func paperCanvas() -> some View {
        background(PaperCanvasBackground())
    }

    /// 纸感浮起卡片：内边距 → 卡片表面 → 连续圆角 → 发丝描边 → 微投影（交互卡片支持悬停微浮起）。
    func paperCard(interactive: Bool = false) -> some View {
        modifier(PaperCardModifier(interactive: interactive))
    }
}

// MARK: - 挂载状态珠（接通单次弹簧涟漪，静止零能耗）

struct MountStatusDot: View {
    let status: MountStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseActive = false

    var body: some View {
        ZStack {
            if status == .mounted {
                Circle()
                    .fill(ConsoleTheme.statusOk.opacity(0.18))
                    .frame(width: 13, height: 13)
                if pulseActive && !reduceMotion {
                    Circle()
                        .stroke(ConsoleTheme.statusOk.opacity(0.65), lineWidth: 1.2)
                        .frame(width: 10, height: 10)
                        .scaleEffect(pulseActive ? 2.1 : 0.8)
                        .opacity(pulseActive ? 0 : 0.8)
                }
            } else if status == .diverged {
                Circle()
                    .stroke(ConsoleTheme.statusWarn.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    .frame(width: 13, height: 13)
            }
            Circle()
                .fill(dotColor)
                .frame(width: 7.5, height: 7.5)
        }
        .frame(width: 14, height: 14)
        .onChange(of: status) { oldValue, newValue in
            guard newValue == .mounted, oldValue != .mounted, !reduceMotion else { return }
            pulseActive = false
            withAnimation(.easeOut(duration: 0.5)) {
                pulseActive = true
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(540))
                pulseActive = false
            }
        }
    }

    private var dotColor: Color {
        switch status {
        case .mounted: ConsoleTheme.statusOk
        case .diverged: ConsoleTheme.statusWarn
        case .unmounted: ConsoleTheme.statusOff
        }
    }
}

// MARK: - 活字铭牌徽标（原生配置 vs 符号链接）

struct RouteStampBadge: View {
    let isNative: Bool

    var body: some View {
        Text(verbatim: isNative ? "NATIVE" : "LINK")
            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
            .tracking(0.5)
            .foregroundStyle(isNative ? ConsoleTheme.accent : Color.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(isNative ? ConsoleTheme.accentSoft : ConsoleTheme.wellBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .stroke(
                        isNative ? ConsoleTheme.accent.opacity(0.28) : ConsoleTheme.cardBorder,
                        lineWidth: 0.75
                    )
            )
            .help(
                isNative
                    ? String(localized: "Loaded natively through this agent's config")
                    : String(localized: "Mounted through symlinks in this agent's skills folder")
            )
    }
}

// MARK: - 藏书票顶缘微色带

struct BookplateTopRule: View {
    var body: some View {
        LinearGradient(
            colors: [
                ConsoleTheme.accent,
                ConsoleTheme.accent.opacity(0.22),
                .clear,
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(height: 2)
    }
}

// MARK: - 丝滑复制微交互按钮（图标切换为松石青对勾）

struct TactileCopyButton: View {
    let label: String
    let valueToCopy: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(valueToCopy, forType: .string)
            if reduceMotion {
                copied = true
            } else {
                withAnimation(.spring(duration: 0.25)) {
                    copied = true
                }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1250))
                if reduceMotion {
                    copied = false
                } else {
                    withAnimation(.easeOut(duration: 0.2)) {
                        copied = false
                    }
                }
            }
        } label: {
            Label(label, systemImage: copied ? "checkmark" : "doc.on.doc")
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(copied ? ConsoleTheme.accent : Color.secondary)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}
