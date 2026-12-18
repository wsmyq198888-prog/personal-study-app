import SwiftUI
import SwiftData
import UniformTypeIdentifiers

// MARK: - 文件内私有辅助

private func isBlank(_ text: String) -> Bool {
    text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

private func questionDisplayText(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? "（未填写题目）" : trimmed
}

private func joinedDetail(_ parts: [String]) -> String {
    parts
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: " · ")
}

// MARK: - ContentView

struct ContentView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        TabView {
            LibraryView()
                .tabItem {
                    Label("资料库", systemImage: "books.vertical.fill")
                }

            MistakesView()
                .tabItem {
                    Label("错题本", systemImage: "note.text")
                }

            ReviewView()
                .tabItem {
                    Label("复习", systemImage: "calendar.badge.clock")
                }

            SettingsView()
                .tabItem {
                    Label("设置", systemImage: "gearshape.fill")
                }
        }
        .tint(AppTheme.accent(colorScheme))
    }
}

// MARK: - LibraryView

struct LibraryView: View {
    @Environment(\.colorScheme) private var colorScheme

    @Query(sort: \StudyMaterial.createdAt, order: .reverse)
    private var materials: [StudyMaterial]

    @State private var selectedSubject: Subject? = nil

    private var filteredMaterials: [StudyMaterial] {
        guard let subject = selectedSubject else { return materials }
        return materials.filter { $0.subjectRaw == subject.rawValue }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()
                    .ignoresSafeArea()

                ScrollView {
                    LazyVStack(spacing: 12) {
                        subjectChips

                        if filteredMaterials.isEmpty {
                            EmptyStateView(
                                icon: "books.vertical",
                                title: "还没有资料",
                                message: "下一块就能拍照把教辅存进来"
                            )
                            .padding(.top, 48)
                        } else {
                            ForEach(filteredMaterials) { material in
                                materialCard(material)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("资料库")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    // MARK: 学科筛选芯片

    private var subjectChips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip(
                    title: "全部",
                    icon: "square.grid.2x2.fill",
                    color: AppTheme.accent(colorScheme),
                    isSelected: selectedSubject == nil
                ) {
                    withAnimation(AppTheme.spring) {
                        selectedSubject = nil
                    }
                }

                ForEach(Subject.allCases, id: \.self) { subject in
                    chip(
                        title: subject.rawValue,
                        icon: AppTheme.subjectIcon(subject),
                        color: AppTheme.subjectColor(subject, colorScheme),
                        isSelected: selectedSubject == subject
                    ) {
                        withAnimation(AppTheme.spring) {
                            selectedSubject = subject
                        }
                    }
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 1)
        }
        .scrollIndicators(.hidden)
        .sensoryFeedback(.selection, trigger: selectedSubject)
    }

    private func chip(
        title: String,
        icon: String,
        color: Color,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))

                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(isSelected ? Color.white : color)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background {
                Capsule(style: .continuous)
                    .fill(isSelected ? color : color.opacity(0.12))
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(color.opacity(isSelected ? 0 : 0.25), lineWidth: 1)
            }
            .contentShape(Capsule(style: .continuous))
            .shadow(color: isSelected ? color.opacity(0.35) : Color.clear, radius: 8, x: 0, y: 4)
        }
        .buttonStyle(PressableButtonStyle())
        .animation(AppTheme.spring, value: isSelected)
    }

    // MARK: 资料卡片

    private func materialCard(_ material: StudyMaterial) -> some View {
        let subjectColor = AppTheme.subjectColor(material.subject, colorScheme)
        let detail = joinedDetail([material.grade, material.chapter])

        return GlassCard(radius: 20, glow: subjectColor.opacity(0.28)) {
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(subjectColor.opacity(0.16))

                    Image(systemName: AppTheme.subjectIcon(material.subject))
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(subjectColor)
                }
                .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 6) {
                    Text(material.title.isEmpty ? "未命名资料" : material.title)
                        .font(.headline)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: 8) {
                        SubjectBadge(subject: material.subject)

                        if !detail.isEmpty {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Text("\(material.pages.count) 页")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }
        }
    }
}

// MARK: - MistakesView

struct MistakesView: View {
    @Environment(\.colorScheme) private var colorScheme

    @Query(sort: \Mistake.createdAt, order: .reverse)
    private var mistakes: [Mistake]

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()
                    .ignoresSafeArea()

                ScrollView {
                    LazyVStack(spacing: 12) {
                        if mistakes.isEmpty {
                            EmptyStateView(
                                icon: "note.text",
                                title: "错题本是空的",
                                message: "下一块就能拍照录入错题"
                            )
                            .padding(.top, 48)
                        } else {
                            ForEach(mistakes) { mistake in
                                mistakeCard(mistake)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("错题本")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    private func mistakeCard(_ mistake: Mistake) -> some View {
        let subjectColor = AppTheme.subjectColor(mistake.subject, colorScheme)

        return GlassCard(radius: 20, glow: subjectColor.opacity(0.25)) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    SubjectBadge(subject: mistake.subject)
                    MasteryBadge(status: mistake.mastery)
                    Spacer(minLength: 0)
                }

                Text(questionDisplayText(mistake.questionText))
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 5) {
                    if !isBlank(mistake.errorReasonRaw) {
                        detailRow(
                            icon: "exclamationmark.triangle.fill",
                            text: mistake.errorReasonRaw.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                    }

                    if !isBlank(mistake.knowledgePoints) {
                        detailRow(
                            icon: "lightbulb.fill",
                            text: mistake.knowledgePoints.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                    }
                }
            }
        }
    }

    private func detailRow(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .padding(.top, 2)

            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - ReviewView

struct ReviewView: View {
    @Environment(\.colorScheme) private var colorScheme

    @Query
    private var mistakes: [Mistake]

    private var endOfToday: Date {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        return calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
    }

    private var dueMistakes: [Mistake] {
        mistakes
            .filter { $0.nextReviewDate <= endOfToday }
            .sorted { $0.nextReviewDate < $1.nextReviewDate }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()
                    .ignoresSafeArea()

                ScrollView {
                    LazyVStack(spacing: 12) {
                        summaryCard

                        if dueMistakes.isEmpty {
                            EmptyStateView(
                                icon: "checkmark.seal",
                                title: "今天没有待复习的题",
                                message: "录入错题后，这里会按间隔复习排好"
                            )
                            .padding(.top, 24)
                        } else {
                            ForEach(dueMistakes) { mistake in
                                reviewRow(mistake)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .padding(.bottom, 24)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("今日复习")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    // MARK: 主角汇总卡

    private var summaryCard: some View {
        GlassCard(radius: 28, glow: AppTheme.accent(colorScheme)) {
            VStack(spacing: 16) {
                VStack(spacing: 2) {
                    Text("\(dueMistakes.count)")
                        .font(.system(size: 64, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.accent(colorScheme))

                    Text("道题待复习")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 0) {
                    statItem(title: "未掌握", value: masteryCount("未掌握"), color: .red)
                    divider
                    statItem(title: "复习中", value: masteryCount("复习中"), color: .orange)
                    divider
                    statItem(title: "已掌握", value: masteryCount("已掌握"), color: .green)
                }
            }
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(width: 1, height: 26)
    }

    private func masteryCount(_ raw: String) -> Int {
        mistakes.filter { $0.masteryRaw == raw }.count
    }

    private func statItem(title: String, value: Int, color: Color) -> some View {
        VStack(spacing: 4) {
            Text("\(value)")
                .font(.headline.weight(.bold))
                .monospacedDigit()
                .foregroundStyle(color)

            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: 待复习条目

    private func reviewRow(_ mistake: Mistake) -> some View {
        let subjectColor = AppTheme.subjectColor(mistake.subject, colorScheme)

        return GlassCard(radius: 18, glow: subjectColor.opacity(0.22)) {
            HStack(spacing: 10) {
                SubjectBadge(subject: mistake.subject)

                Text(questionDisplayText(mistake.questionText))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: 0)
            }
        }
    }
}
