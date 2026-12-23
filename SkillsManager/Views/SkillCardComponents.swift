import SwiftUI

struct SkillMetaBadge: View {
    let text: String
    var tint: Color = .secondary
    var maxWidth: CGFloat?

    var body: some View {
        Text(text)
            .font(.caption)
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(tint)
            .frame(maxWidth: maxWidth, alignment: .center)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.09), in: Capsule())
            .overlay(
                Capsule()
                    .stroke(tint.opacity(0.18), lineWidth: 0.75)
            )
            .help(text)
    }
}

struct SkillCard<Badges: View, Actions: View>: View {
    let title: String
    let description: String
    @ViewBuilder let badges: Badges
    @ViewBuilder let actions: Actions

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .fontWeight(.semibold)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Badges wrap to a second line instead of squeezing each other into "Sam…brary".
            FlowLayout(hSpacing: 6, vSpacing: 4) {
                badges
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !description.isEmpty {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            actions
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovered ? ConsoleTheme.cardBackground : ConsoleTheme.cardBackground.opacity(0.86))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isHovered ? ConsoleTheme.cardHoverBorder : ConsoleTheme.cardBorder, lineWidth: 1)
        }
        .shadow(
            color: ConsoleTheme.cardShadow.opacity(isHovered ? 1.1 : 0.45),
            radius: isHovered ? 5 : 2,
            x: 0,
            y: isHovered ? 2 : 1
        )
        .clipShape(.rect(cornerRadius: 10))
        .contentShape(.rect(cornerRadius: 10))
        .onHover { hovering in
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(.easeOut(duration: 0.14)) { isHovered = hovering }
            }
        }
    }
}
