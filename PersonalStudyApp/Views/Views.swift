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
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            LibraryView()
                .tabItem { Label("资料库", systemImage: "books.vertical") }
                .tag(0)
            MistakesView()
                .tabItem { Label("错题本", systemImage: "checklist") }
                .tag(1)
            ReviewView()
                .tabItem { Label("复习", systemImage: "repeat.circle") }
                .tag(2)
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(3)
        }
        .tint(AppTheme.accent(colorScheme))
        .sensoryFeedback(.selection, trigger: selectedTab)
    }
}

// MARK: - LibraryView

struct LibraryView: View {
    @Query(sort: \StudyMaterial.createdAt, order: .reverse) private var materials: [StudyMaterial]
    @State private var selectedSubject: Subject? = nil
    @State private var searchText = ""
    @State private var showImport = false
    @State private var importMode: ImportMode = .camera
    @State private var editingMaterial: StudyMaterial? = nil
    @State private var deletingMaterial: StudyMaterial? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    private var filtered: [StudyMaterial] {
        var result = materials
        if let s = selectedSubject {
            result = result.filter { $0.subject == s }
        }
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !keyword.isEmpty {
            result = result.filter { material in
                if material.title.localizedCaseInsensitiveContains(keyword)
                    || material.chapter.localizedCaseInsensitiveContains(keyword)
                    || material.grade.localizedCaseInsensitiveContains(keyword)
                    || material.subjectRaw.localizedCaseInsensitiveContains(keyword) {
                    return true
                }
                return material.pages.contains { page in
                    page.correctedText.localizedCaseInsensitiveContains(keyword)
                        || page.ocrText.localizedCaseInsensitiveContains(keyword)
                        || page.latexText.localizedCaseInsensitiveContains(keyword)
                }
            }
        }
        return result
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()
                ScrollView {
                    LazyVStack(spacing: 14) {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(Array(Subject.allCases.enumerated()), id: \.element.rawValue) { index, subject in
                                subjectCell(subject, index: index)
                            }
                        }
                        sectionHeader
                        if filtered.isEmpty {
                            if isSearching {
                                EmptyStateView(icon: "magnifyingglass",
                                               title: "没搜到相关资料",
                                               message: "换个关键词试试，标题、章节和每页文字都能搜。")
                                    .padding(.top, 24)
                            } else {
                                EmptyStateView(icon: "books.vertical",
                                               title: "还没有资料",
                                               message: "拍照或导入教辅后，会按学科归档到这里。",
                                               actionTitle: "导入第一份资料") {
                                    importMode = .camera
                                    showImport = true
                                }
                                .padding(.top, 24)
                            }
                        } else {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { i, m in
                                NavigationLink {
                                    MaterialDetailView(material: m)
                                } label: {
                                    recentRow(m)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button {
                                        editingMaterial = m
                                    } label: {
                                        Label("编辑资料", systemImage: "pencil")
                                    }
                                    Button(role: .destructive) {
                                        deletingMaterial = m
                                    } label: {
                                        Label("删除资料", systemImage: "trash")
                                    }
                                }
                                .staggeredEntrance(index: min(i + 6, 12))
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 96)
                }
                .sensoryFeedback(.selection, trigger: selectedSubject)
            }
            .navigationTitle("资料库")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $searchText, prompt: "搜索标题、章节或页文字")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            importMode = .camera
                            showImport = true
                        } label: {
                            Label("拍照扫描", systemImage: "doc.viewfinder")
                        }
                        Button {
                            importMode = .photos
                            showImport = true
                        } label: {
                            Label("相册多选导入", systemImage: "photo.on.rectangle")
                        }
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                    .accessibilityLabel("新增资料")
                }
            }
            .sheet(isPresented: $showImport) {
                ImportMaterialView(initialMode: importMode)
            }
            .sheet(isPresented: Binding(
                get: { editingMaterial != nil },
                set: { if !$0 { editingMaterial = nil } }
            )) {
                if let material = editingMaterial {
                    EditMaterialView(material: material)
                }
            }
            .confirmationDialog(
                "删除这份资料？",
                isPresented: Binding(
                    get: { deletingMaterial != nil },
                    set: { if !$0 { deletingMaterial = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除", role: .destructive) {
                    if let material = deletingMaterial {
                        deleteMaterial(material, context: modelContext)
                    }
                    deletingMaterial = nil
                }
                Button("取消", role: .cancel) { deletingMaterial = nil }
            } message: {
                Text("页和图片一并删除")
            }
        }
    }

    private func subjectCell(_ subject: Subject, index: Int) -> some View {
        let color = AppTheme.subjectColor(subject, colorScheme)
        let count = materials.filter { $0.subject == subject }.count
        let isSelected = selectedSubject == subject

        return Button {
            withAnimation(AppTheme.standardSpring) {
                selectedSubject = isSelected ? nil : subject
            }
        } label: {
            GlassCard(radius: 20, padding: 16, level: .regular, glow: color) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 0) {
                        SubjectIconContainer(subject: subject, size: 44)
                        Spacer(minLength: 0)
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(color)
                                .transition(.opacity.combined(with: .scale))
                        }
                    }
                    Text(subject.rawValue)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(count)")
                            .font(.title3.weight(.semibold))
                            .fontDesign(.rounded)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text("份资料")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay(alignment: .top) {
                Capsule()
                    .fill(color)
                    .frame(height: 3)
                    .padding(.horizontal, 16)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(color.opacity(isSelected ? 0.55 : 0), lineWidth: 1.5)
            }
        }
        .buttonStyle(PressableButtonStyle())
        .contentShape(Rectangle())
        .staggeredEntrance(index: index)
        .animation(AppTheme.standardSpring, value: isSelected)
    }

    private var sectionHeader: some View {
        HStack(spacing: 8) {
            Text(isSearching ? "搜索结果" : (selectedSubject.map { "\($0.rawValue)资料" } ?? "最近资料"))
                .font(.title3.weight(.semibold))
            Spacer(minLength: 0)
            if selectedSubject != nil {
                Button("查看全部") {
                    withAnimation(AppTheme.standardSpring) {
                        selectedSubject = nil
                    }
                }
                .font(.footnote)
                .foregroundStyle(AppTheme.accent(colorScheme))
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 6)
    }

    private func recentRow(_ m: StudyMaterial) -> some View {
        let color = AppTheme.subjectColor(m.subject, colorScheme)
        return GlassCard(radius: 16, padding: 14, level: .thin, glow: color) {
            HStack(spacing: 12) {
                if let first = m.pages.sorted(by: { $0.pageIndex < $1.pageIndex }).first {
                    MaterialThumbnail(fileName: first.imageFileName, width: 40, height: 52)
                } else {
                    SubjectIconContainer(subject: m.subject, size: 40)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(m.title.isEmpty ? "未命名资料" : m.title)
                        .font(.headline)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        SubjectBadge(subject: m.subject)
                        if let sub = subtitle(for: m) {
                            Text(sub)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
                Text("\(m.pages.count) 页")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func subtitle(for m: StudyMaterial) -> String? {
        let parts = [m.grade, m.chapter].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "·")
    }
}

// MARK: - MistakesView

struct MistakesView: View {
    private enum Filter: Equatable {
        case all
        case subject(Subject)
        case notMastered
        case due
    }

    @Query(sort: \Mistake.createdAt, order: .reverse) private var mistakes: [Mistake]
    @Environment(\.colorScheme) private var scheme
    @State private var filter: Filter = .all

    private var endOfToday: Date {
        Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: .now)) ?? .now
    }

    private var filteredMistakes: [Mistake] {
        let base = mistakes
        switch filter {
        case .all:
            return base
        case .subject(let subject):
            return base.filter { $0.subject == subject }
        case .notMastered:
            return base.filter { $0.mastery == .notMastered }
        case .due:
            return base.filter { $0.nextReviewDate <= endOfToday }
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()
                ScrollView {
                    LazyVStack(spacing: 12) {
                        filterChips

                        if filteredMistakes.isEmpty {
                            emptyView
                        } else {
                            ForEach(Array(filteredMistakes.enumerated()), id: \.element.id) { index, mistake in
                                if index == 0 {
                                    heroCard(for: mistake)
                                        .staggeredEntrance(index: index)
                                } else {
                                    compactCard(for: mistake)
                                        .staggeredEntrance(index: index)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 96)
                }
            }
            .navigationTitle("错题本")
            .navigationBarTitleDisplayMode(.large)
            .sensoryFeedback(.selection, trigger: filter)
        }
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(
                    title: "全部",
                    icon: "square.grid.2x2",
                    color: AppTheme.accent(scheme),
                    isSelected: filter == .all
                ) {
                    withAnimation(AppTheme.standardSpring) { filter = .all }
                }

                ForEach(Subject.allCases, id: \.self) { subject in
                    FilterChip(
                        title: subject.rawValue,
                        icon: AppTheme.subjectIcon(subject),
                        color: AppTheme.subjectColor(subject, scheme),
                        isSelected: filter == .subject(subject)
                    ) {
                        withAnimation(AppTheme.standardSpring) { filter = .subject(subject) }
                    }
                }

                FilterChip(
                    title: "未掌握",
                    icon: "exclamationmark.circle",
                    color: AppTheme.accent(scheme),
                    isSelected: filter == .notMastered
                ) {
                    withAnimation(AppTheme.standardSpring) { filter = .notMastered }
                }

                FilterChip(
                    title: "待复习",
                    icon: "clock.arrow.circlepath",
                    color: AppTheme.accent(scheme),
                    isSelected: filter == .due
                ) {
                    withAnimation(AppTheme.standardSpring) { filter = .due }
                }
            }
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
    }

    private func heroCard(for mistake: Mistake) -> some View {
        let color = AppTheme.subjectColor(mistake.subject, scheme)
        return GlassCard(radius: 24, padding: 20, level: .hero, glow: color) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("最新错题")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(color.opacity(0.08), in: Capsule())

                    Spacer(minLength: 0)

                    MasteryBadge(status: mistake.mastery, subject: mistake.subject)
                }

                Text(questionDisplayText(mistake.questionText))
                    .font(.title3.weight(.semibold))
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if !isBlank(mistake.errorReasonRaw) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.bubble")
                        Text(mistake.errorReasonRaw)
                            .lineLimit(2)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }

                if !mistake.knowledgePoints.isEmpty {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "lightbulb")
                        Text(joinedDetail(mistake.knowledgePoints))
                            .lineLimit(1)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    SubjectBadge(subject: mistake.subject)

                    Spacer(minLength: 0)

                    Text("错\(mistake.wrongCount)次·复习\(mistake.reviewCount)次")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }
        }
        .overlay(alignment: .top) {
            Capsule()
                .fill(color)
                .frame(height: 3)
                .padding(.horizontal, 16)
                .padding(.top, 6)
        }
    }

    private func compactCard(for mistake: Mistake) -> some View {
        let color = AppTheme.subjectColor(mistake.subject, scheme)
        return GlassCard(radius: 16, padding: 14, level: .thin, glow: color) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    SubjectBadge(subject: mistake.subject)

                    Spacer(minLength: 0)

                    MasteryBadge(status: mistake.mastery, subject: mistake.subject)
                }

                Text(questionDisplayText(mistake.questionText))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if !isBlank(mistake.errorReasonRaw) {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.bubble")
                        Text(mistake.errorReasonRaw)
                            .lineLimit(1)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var emptyView: some View {
        EmptyStateView(
            icon: "checklist",
            title: emptyTitle,
            message: emptyMessage
        )
        .padding(.top, 40)
    }

    private var emptyTitle: String {
        if case .all = filter { return "暂无错题" }
        return "没有符合条件的错题"
    }

    private var emptyMessage: String {
        switch filter {
        case .all:
            return "记录下第一道错题，开始你的复习计划。"
        case .subject(let subject):
            return "\(subject.rawValue)暂时没有错题，继续保持。"
        case .notMastered:
            return "没有未掌握的错题，状态不错。"
        case .due:
            return "今天没有待复习的错题，休息一下吧。"
        }
    }
}

// MARK: - ReviewView

struct ReviewView: View {
    @Environment(\.colorScheme) private var scheme
    @Query private var mistakes: [Mistake]
    @Query private var reviewLogs: [ReviewLog]

    private var accent: Color { AppTheme.accent(scheme) }

    private var endOfToday: Date {
        let start = Calendar.current.startOfDay(for: .now)
        return Calendar.current.date(byAdding: .day, value: 1, to: start) ?? .distantFuture
    }

    private var dueMistakes: [Mistake] {
        mistakes.filter { $0.nextReviewDate <= endOfToday }
            .sorted { $0.nextReviewDate < $1.nextReviewDate }
    }

    private var todayReviewedCount: Int {
        Set(reviewLogs.filter { Calendar.current.isDateInToday($0.reviewedAt) }.map(\.mistakeID)).count
    }

    private var progress: Double {
        let total = todayReviewedCount + dueMistakes.count
        return total == 0 ? 0 : Double(todayReviewedCount) / Double(total)
    }

    private var notMasteredCount: Int { mistakes.filter { $0.mastery == .notMastered }.count }
    private var reviewingCount: Int { mistakes.filter { $0.mastery == .reviewing }.count }
    private var masteredCount: Int { mistakes.filter { $0.mastery == .mastered }.count }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()
                    .ignoresSafeArea()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        GlassCard(radius: 28, padding: 20, level: .hero, glow: accent) {
                            VStack(alignment: .leading, spacing: 16) {
                                HStack(spacing: 16) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text("今日复习")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)

                                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                                            Text("\(dueMistakes.count)")
                                                .font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit())
                                                .contentTransition(.numericText())
                                            Text("道待复习")
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                        }

                                        Text("今日已复习 \(todayReviewedCount) 道")
                                            .font(.footnote)
                                            .foregroundStyle(.secondary)
                                            .monospacedDigit()
                                    }

                                    Spacer(minLength: 0)

                                    ZStack {
                                        ProgressRing(progress: progress, size: 104, lineWidth: 10, color: accent)
                                        VStack(spacing: 0) {
                                            HStack(alignment: .firstTextBaseline, spacing: 1) {
                                                Text("\(Int(min(progress, 1) * 100))")
                                                    .font(.title3.weight(.semibold).monospacedDigit())
                                                    .fontDesign(.rounded)
                                                Text("%")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                }

                                VStack(spacing: 8) {
                                    Button {
                                    } label: {
                                        Text("开始复习")
                                            .font(.headline)
                                            .foregroundStyle(.white)
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 54)
                                            .background(accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                    }
                                    .buttonStyle(PressableButtonStyle())
                                    .disabled(true)
                                    .opacity(0.45)

                                    Text("复习做题将在下一块启用")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .center)
                                }
                            }
                        }
                        .staggeredEntrance(index: 0)

                        HStack(spacing: 10) {
                            statCard("未掌握", count: notMasteredCount, color: .red)
                            statCard("复习中", count: reviewingCount, color: .orange)
                            statCard("已掌握", count: masteredCount, color: .green)
                        }
                        .staggeredEntrance(index: 1)

                        if !dueMistakes.isEmpty {
                            Text("今日到期")
                                .font(.title3.weight(.semibold))
                                .padding(.top, 2)

                            ForEach(Array(dueMistakes.enumerated()), id: \.element.persistentModelID) { index, mistake in
                                GlassCard(radius: 16, padding: 12, level: .thin, glow: nil) {
                                    HStack(spacing: 12) {
                                        SubjectBadge(subject: mistake.subject)
                                        Text(questionDisplayText(mistake.questionText))
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                }
                                .staggeredEntrance(index: index + 2)
                            }
                        } else {
                            EmptyStateView(
                                icon: "checkmark.seal",
                                title: "今天没有待复习的题",
                                message: "录入错题后，这里会按间隔复习排好。"
                            )
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 96)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("今日复习")
            .navigationBarTitleDisplayMode(.large)
        }
    }

    private func statCard(_ title: String, count: Int, color: Color) -> some View {
        GlassCard(radius: 16, padding: 12, level: .thin, glow: nil) {
            VStack(spacing: 4) {
                Text("\(count)")
                    .font(.title3.weight(.semibold).monospacedDigit())
                    .fontDesign(.rounded)
                    .foregroundStyle(color)
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
    }
}
