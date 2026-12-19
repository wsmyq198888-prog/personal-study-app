import SwiftUI
import UIKit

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
    static let pressSpring = Animation.spring(response: 0.3, dampingFraction: 0.7)
    static let microSpring = Animation.spring(response: 0.18, dampingFraction: 0.86)
    static let standardSpring = Animation.spring(response: 0.28, dampingFraction: 0.82)
    static let modalSpring = Animation.spring(response: 0.35, dampingFraction: 0.78)
    static let entranceSpring = Animation.spring(response: 0.5, dampingFraction: 0.8)
    static let flipSpring = Animation.spring(response: 0.55, dampingFraction: 0.82)
    static let bouncySpring = Animation.spring(response: 0.35, dampingFraction: 0.65)
    static let spring = standardSpring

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
            return "book.closed"
        case .math:
            return "function"
        case .english:
            return "textformat.abc"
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
            let boost: Double = colorScheme == .dark ? 0.55 : 1.0 // v1.1 防泛白：深色柔光压暗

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

// MARK: - Glass Card（v1.1 材质分层）

enum GlassLevel {
    case thin, regular, hero
}

struct GlassCard<Content: View>: View {
    private let radius: CGFloat
    private let padding: CGFloat
    private let level: GlassLevel
    private let glow: Color?
    private let content: Content

    @Environment(\.colorScheme) private var colorScheme

    init(
        radius: CGFloat = 16,
        padding: CGFloat = 16,
        level: GlassLevel = .regular,
        glow: Color? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.radius = radius
        self.padding = padding
        self.level = level
        self.glow = glow
        self.content = content()
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    private var accent: Color {
        AppTheme.accent(colorScheme)
    }

    private var shadowOpacity: Double {
        switch level {
        case .thin: return 0.08
        case .regular: return 0.12
        case .hero: return 0.20
        }
    }

    private var shadowRadius: CGFloat {
        switch level {
        case .thin: return 12
        case .regular: return 18
        case .hero: return 30
        }
    }

    private var shadowY: CGFloat {
        switch level {
        case .thin: return 5
        case .regular: return 8
        case .hero: return 14
        }
    }

    private var darkOverlayOpacity: Double {
        switch level {
        case .thin: return 0.15
        case .regular: return 0.20
        case .hero: return 0.25
        }
    }

    var body: some View {
        content
            .padding(padding)
            .background {
                ZStack {
                    Group {
                        switch level {
                        case .thin:
                            shape.fill(.thinMaterial)
                        case .regular:
                            shape.fill(.regularMaterial)
                        case .hero:
                            shape.fill(.ultraThinMaterial)
                        }
                    }
                    if level == .hero {
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    (glow ?? accent).opacity(0.16),
                                    Color(hex: 0xC3B2F2).opacity(0.10)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                    if let glow = glow {
                        shape.fill(
                            RadialGradient(
                                colors: [
                                    glow.opacity(colorScheme == .dark ? 0.24 : 0.16),
                                    .clear
                                ],
                                center: .bottomTrailing,
                                startRadius: 0,
                                endRadius: 110
                            )
                        )
                    }
                    if colorScheme == .dark {
                        shape.fill(Color.black.opacity(darkOverlayOpacity))
                    }
                }
                .clipShape(shape)
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.35 : 0.7),
                            Color.white.opacity(0)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
            }
            .compositingGroup()
            .shadow(
                color: (glow ?? accent).opacity(shadowOpacity),
                radius: shadowRadius,
                x: 0,
                y: shadowY
            )
            .shadow(color: Color.black.opacity(0.05), radius: 2, x: 0, y: 1)
            .background {
                if level == .hero {
                    Circle()
                        .fill((glow ?? accent).opacity(colorScheme == .dark ? 0.30 : 0.22))
                        .frame(width: 220, height: 220)
                        .blur(radius: 45)
                        .offset(y: 24)
                        .allowsHitTesting(false)
                }
            }
    }
}

// MARK: - 组件

struct SubjectIconContainer: View {
    let subject: Subject
    var size: CGFloat = 44
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(AppTheme.subjectColor(subject, scheme).opacity(0.14))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: AppTheme.subjectIcon(subject))
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(AppTheme.subjectColor(subject, scheme))
            }
    }
}

struct SubjectBadge: View {
    let subject: Subject
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(AppTheme.subjectColor(subject, scheme))
                .frame(width: 8, height: 8)
            Text(subject.rawValue)
                .font(.caption2.weight(.medium))
                .foregroundStyle(AppTheme.subjectColor(subject, scheme))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(AppTheme.subjectColor(subject, scheme).opacity(0.08)))
    }
}

struct MasteryBadge: View {
    let status: MasteryStatus
    var subject: Subject? = nil
    @Environment(\.colorScheme) private var scheme

    private var icon: String {
        switch status {
        case .notMastered: "circle"
        case .reviewing: "circle.lefthalf.filled"
        case .mastered: "checkmark.circle.fill"
        }
    }
    private var label: String { status.rawValue }
    private var tint: Color {
        switch status {
        case .notMastered: .secondary
        case .reviewing: AppTheme.accent(scheme)
        case .mastered: subject.map { AppTheme.subjectColor($0, scheme) } ?? .green
        }
    }
    private var fill: Color {
        switch status {
        case .notMastered: Color(uiColor: .tertiarySystemFill)
        case .reviewing: AppTheme.accent(scheme).opacity(0.12)
        case .mastered: tint.opacity(0.14)
        }
    }
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold))
            Text(label).font(.caption2.weight(.semibold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Capsule().fill(fill))
    }
}

struct FilterChip: View {
    let title: String
    var icon: String? = nil
    let color: Color
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                }
                Text(title).font(.footnote.weight(.semibold))
            }
            .foregroundStyle(isSelected ? color : Color.secondary)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background {
                if isSelected {
                    Capsule().fill(color.opacity(0.14))
                } else {
                    Capsule().fill(.thinMaterial)
                }
            }
            .overlay {
                Capsule().strokeBorder(
                    isSelected ? color.opacity(0.35) : Color(uiColor: .separator).opacity(0.5),
                    lineWidth: 0.5
                )
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle())
        .animation(AppTheme.bouncySpring, value: isSelected)
    }
}

struct ProgressRing: View {
    let progress: Double
    var size: CGFloat = 110
    var lineWidth: CGFloat = 10
    let color: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animatedProgress: Double = 0

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color(uiColor: .quaternarySystemFill), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(max(animatedProgress, 0), 1))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .onAppear { animate(to: progress) }
        .onChange(of: progress) { _, newValue in animate(to: newValue) }
    }

    private func animate(to value: Double) {
        let target = min(max(value, 0), 1)
        if reduceMotion {
            withAnimation(.easeOut(duration: 0.15)) { animatedProgress = target }
        } else {
            withAnimation(AppTheme.modalSpring) { animatedProgress = target }
        }
    }
}

struct EmptyStateView: View {
    let icon: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 12) {
            Circle()
                .fill(AppTheme.accent(scheme).opacity(0.10))
                .frame(width: 96, height: 96)
                .overlay { Circle().strokeBorder(AppTheme.accent(scheme).opacity(0.14), lineWidth: 1) }
                .overlay {
                    Image(systemName: icon)
                        .font(.system(size: 34))
                        .foregroundStyle(AppTheme.accent(scheme).opacity(0.75))
                }
            Text(title)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.headline)
                        .foregroundStyle(AppTheme.accent(scheme))
                        .padding(.horizontal, 20)
                        .frame(height: 48)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(AppTheme.accent(scheme).opacity(0.12))
                        )
                }
                .buttonStyle(PressableButtonStyle())
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity)
    }
}

struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .animation(AppTheme.pressSpring, value: configuration.isPressed)
            .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { _, isPressed in isPressed }
    }
}

struct StaggeredEntrance: ViewModifier {
    let index: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    func body(content: Content) -> some View {
        content
            .opacity(appeared ? 1 : 0)
            .offset(y: reduceMotion ? 0 : (appeared ? 0 : 12))
            .scaleEffect(reduceMotion ? 1 : (appeared ? 1 : 0.98))
            .onAppear {
                guard !appeared else { return }
                if reduceMotion {
                    withAnimation(.easeOut(duration: 0.15)) { appeared = true }
                } else {
                    withAnimation(AppTheme.entranceSpring.delay(0.04 * Double(min(index, 8)))) {
                        appeared = true
                    }
                }
            }
    }
}

extension View {
    func staggeredEntrance(index: Int) -> some View {
        modifier(StaggeredEntrance(index: index))
    }
}

// MARK: - Keyboard Dismiss On Blank Tap

/// 点击空白处收起键盘：手势挂在窗口上且不取消触摸传递，
/// 按钮点击照常触发；点在输入框本身上时不收起，保证点输入框立刻弹键盘。
private final class KeyboardDismissTapView: UIView, UIGestureRecognizerDelegate {
    private var tapRecognizer: UITapGestureRecognizer?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window {
            if tapRecognizer == nil {
                let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
                tap.cancelsTouchesInView = false
                tap.delegate = self
                window.addGestureRecognizer(tap)
                tapRecognizer = tap
            }
        } else if let tapRecognizer {
            tapRecognizer.view?.removeGestureRecognizer(tapRecognizer)
            self.tapRecognizer = nil
        }
    }

    @objc private func handleTap() {
        window?.endEditing(true)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view {
            if current is UITextField || current is UITextView {
                return false
            }
            view = current.superview
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

private struct KeyboardDismissTapInstaller: UIViewRepresentable {
    func makeUIView(context: Context) -> KeyboardDismissTapView {
        let view = KeyboardDismissTapView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ uiView: KeyboardDismissTapView, context: Context) {}
}

extension View {
    /// 点空白处立刻收起键盘（不吞按钮点击，点输入框本身不收起）。
    func dismissKeyboardOnBlankTap() -> some View {
        background(KeyboardDismissTapInstaller())
    }
}
