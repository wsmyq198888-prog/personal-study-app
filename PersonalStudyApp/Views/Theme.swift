import SwiftUI

// MARK: - Color Hex

extension Color {
    init(hex: UInt) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

// MARK: - App Theme

enum AppTheme {
    static let spring = Animation.spring(response: 0.35, dampingFraction: 0.85)

    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(hex: 0x7C9BFF) : Color(hex: 0x3F6BE0)
    }

    static func subjectColor(_ subject: Subject, _ scheme: ColorScheme) -> Color {
        let isDark = scheme == .dark
        switch subject {
        case .chinese:
            return Color(hex: isDark ? 0xE08D76 : 0xB96A55)
        case .math:
            return Color(hex: isDark ? 0x7E9BEE : 0x4A6FD4)
        case .english:
            return Color(hex: isDark ? 0x5BDBD0 : 0x2E8F86)
        case .physics:
            return Color(hex: isDark ? 0xA78EEA : 0x7A5BC7)
        case .chemistry:
            return Color(hex: isDark ? 0xE3AE63 : 0xBE8638)
        case .biology:
            return Color(hex: isDark ? 0x7BBE77 : 0x4E8C4F)
        }
    }

    static func subjectIcon(_ subject: Subject) -> String {
        switch subject {
        case .chinese:
            return "text.book.closed"
        case .math:
            return "function"
        case .english:
            return "character.bubble"
        case .physics:
            return "atom"
        case .chemistry:
            return "flask"
        case .biology:
            return "leaf"
        }
    }
}

// MARK: - Aurora Background

struct AuroraBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let blob = max(w, h) * 0.9
            let boost: Double = colorScheme == .dark ? 1.15 : 1.0

            ZStack {
                Color(uiColor: .systemGroupedBackground)

                Group {
                    glowBlob(color: Color(hex: 0x7FB6FF), opacity: 0.15 * boost, size: blob)
                        .position(x: w * 0.10, y: h * 0.06)
                    glowBlob(color: Color(hex: 0xFFC9A3), opacity: 0.13 * boost, size: blob)
                        .position(x: w * 0.98, y: h * 0.16)
                    glowBlob(color: Color(hex: 0x9FE6C8), opacity: 0.14 * boost, size: blob)
                        .position(x: w * 0.04, y: h * 0.88)
                    glowBlob(color: Color(hex: 0xC3B2F2), opacity: 0.16 * boost, size: blob)
                        .position(x: w * 0.94, y: h * 0.94)
                }
                .blur(radius: 70)
            }
            .ignoresSafeArea()
        }
        .ignoresSafeArea()
    }

    private func glowBlob(color: Color, opacity: Double, size: CGFloat) -> some View {
        Circle()
            .fill(
                RadialGradient(
                    gradient: Gradient(colors: [color.opacity(opacity), color.opacity(0)]),
                    center: .center,
                    startRadius: 0,
                    endRadius: size / 2
                )
            )
            .frame(width: size, height: size)
    }
}

// MARK: - Glass Card

struct GlassCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme

    var radius: CGFloat = 16
    var glow: Color? = nil
    private let content: Content

    init(radius: CGFloat = 16, glow: Color? = nil, @ViewBuilder content: () -> Content) {
        self.radius = radius
        self.glow = glow
        self.content = content()
    }

    var body: some View {
        content
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(.regularMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.35 : 0.5),
                                Color.white.opacity(0.05)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
            )
            .compositingGroup()
            .shadow(color: (glow ?? Color.clear).opacity(0.10), radius: 18, x: 0, y: 8)
            .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
    }
}

// MARK: - Subject Badge

struct SubjectBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    let subject: Subject

    var body: some View {
        let color = AppTheme.subjectColor(subject, colorScheme)
        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(subject.rawValue)
                .font(.caption2.weight(.medium))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(color.opacity(0.12))
        )
    }
}

// MARK: - Mastery Badge

struct MasteryBadge: View {
    let status: MasteryStatus

    private var tone: Color {
        switch status {
        case .notMastered:
            return .orange
        case .reviewing:
            return .blue
        case .mastered:
            return .green
        }
    }

    private var iconName: String {
        switch status {
        case .notMastered:
            return "exclamationmark.circle"
        case .reviewing:
            return "arrow.triangle.2.circlepath"
        case .mastered:
            return "checkmark.circle.fill"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: iconName)
                .font(.system(size: 10, weight: .semibold))
            Text(status.rawValue)
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(tone)
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(
            Capsule(style: .continuous)
                .fill(tone.opacity(0.12))
        )
    }
}

// MARK: - Empty State

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 44))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(32)
    }
}

// MARK: - Pressable Button Style

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.9 : 1.0)
            .animation(AppTheme.spring, value: configuration.isPressed)
    }
}
