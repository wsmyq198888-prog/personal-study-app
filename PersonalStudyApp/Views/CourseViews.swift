import SwiftUI
import UIKit
import Foundation

struct CourseCenterView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL

    @State private var selectedSubjectRaw: String?
    @State private var stats: [KnowledgePointStat] = []
    @State private var recommendations: [CourseRecommendation] = []
    @State private var courseLinks: [CourseLink] = []
    @State private var materials: [Material] = []

    @State private var alertItem: CourseAlert?
    @State private var activeSheet: CourseSheet?
    @State private var copiedKeyword: String?
    @State private var generatingKey: String?
    @State private var streamCharCount: Int = 0
    @State private var generationTask: Task<Void, Never>?

    private var selectedSubject: Subject? {
        selectedSubjectRaw.flatMap { Subject(rawValue: $0) }
    }

    private var weakStats: [KnowledgePointStat] {
        Array(
            stats
                .filter { $0.notMasteredCount > 0 }
                .sorted { $0.weaknessScore > $1.weaknessScore }
                .prefix(6)
        )
    }

    private var savedCourseMaterials: [Material] {
        materials.filter { material in
            let url = material.urlString.trimmingCharacters(in: .whitespacesAndNewlines)
            let type = material.sourceType
            return !url.isEmpty && (type.contains("网课") || type.contains("链接"))
        }
    }

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    headerCard
                    subjectChips
                    weakSection
                    recommendationSection
                    linksSection
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
            }
        }
        .navigationTitle("网课中心")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            reload()
        }
        .onChange(of: database.dataVersion) { _, _ in
            reload()
        }
        .onChange(of: selectedSubjectRaw) { _, _ in
            reload()
        }
        .onDisappear {
            generationTask?.cancel()
        }
        .alert(item: $alertItem) { item in
            if item.showSettingsButton {
                return Alert(
                    title: Text(item.title),
                    message: Text(item.message),
                    primaryButton: .default(Text("去设置配置")) {
                        activeSheet = .settings
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            } else {
                return Alert(
                    title: Text(item.title),
                    message: Text(item.message),
                    dismissButton: .default(Text("知道了"))
                )
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .editor(let config):
                NavigationStack {
                    CourseLinkEditorView(
                        existing: config.existing,
                        prefillSubject: config.prefillSubject,
                        prefillKnowledgePoint: config.prefillKnowledgePoint,
                        onSaved: {
                            reload()
                        }
                    )
                    .environmentObject(database)
                }
            case .settings:
                NavigationStack {
                    SettingsView()
                        .environmentObject(database)
                }
            }
        }
    }

    private var headerCard: some View {
        GlassCard(radius: 20, padding: 16, level: .regular, glow: AppTheme.accent(colorScheme)) {
            VStack(alignment: .leading, spacing: 8) {
                Label("网课学习中心", systemImage: "play.rectangle.on.rectangle.fill")
                    .font(.headline)

                Text("AI 只给主题与搜索关键词，不编造课程链接和价格；找到的网课链接自己存进来关联知识点。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var subjectChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(
                    title: "全部",
                    icon: "square.grid.2x2.fill",
                    color: AppTheme.accent(colorScheme),
                    isSelected: selectedSubjectRaw == nil
                ) {
                    selectedSubjectRaw = nil
                }

                ForEach(Subject.allCases, id: \.rawValue) { subject in
                    FilterChip(
                        title: subject.rawValue,
                        icon: "book.closed.fill",
                        color: AppTheme.subjectColor(subject, colorScheme),
                        isSelected: selectedSubjectRaw == subject.rawValue
                    ) {
                        selectedSubjectRaw = subject.rawValue
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var weakSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("按薄弱点推荐", icon: "flame.fill")

            if weakStats.isEmpty {
                emptyWeakCard
            } else {
                ForEach(Array(weakStats.enumerated()), id: \.offset) { item in
                    weakRow(item.element, index: item.offset)
                }
            }
        }
    }

    private var recommendationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("推荐清单", icon: "list.bullet.rectangle.portrait")

            if recommendations.isEmpty {
                emptyRecommendationCard
            } else {
                ForEach(groupedRecommendations(recommendations)) { group in
                    recommendationGroupView(group)
                }
            }
        }
    }

    private var linksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .foregroundStyle(AppTheme.accent(colorScheme))
                Text("我的网课链接")
                    .font(.headline)
                Spacer()
                Button {
                    presentAddLink()
                } label: {
                    Label("添加链接", systemImage: "plus")
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if courseLinks.isEmpty && savedCourseMaterials.isEmpty {
                GlassCard(radius: 16, padding: 14, level: .thin) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("还没有保存网课链接", systemImage: "link.badge.plus")
                            .font(.subheadline.weight(.semibold))
                        Text("点击「添加链接」手动保存，或从推荐项中点击「存链接」关联知识点。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                ForEach(courseLinks) { link in
                    courseLinkRow(link)
                }

                ForEach(savedCourseMaterials) { material in
                    materialRow(material)
                }
            }
        }
    }

    private func weakRow(_ stat: KnowledgePointStat, index: Int) -> some View {
        let key = "\(stat.subjectRaw)|\(stat.name)"

        return GlassCard(radius: 16, padding: 12, level: .thin) {
            HStack(alignment: .center, spacing: 12) {
                SubjectIconContainer(subject: stat.subject, size: 38)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(stat.name)
                            .font(.subheadline.weight(.semibold))
                        SubjectBadge(subject: stat.subject)
                    }

                    Text("未掌握 \(stat.notMasteredCount) 题 · 主要错因 \(stat.topErrorReasonRaw ?? "暂无")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if generatingKey == key {
                    VStack(spacing: 4) {
                        ProgressView()
                            .controlSize(.small)
                        Text("\(streamCharCount) 字")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Button("取消") {
                            cancelGeneration()
                        }
                        .font(.caption2)
                        .buttonStyle(.borderless)
                    }
                } else {
                    Button {
                        generateRecommendations(for: stat)
                    } label: {
                        Label("生成推荐", systemImage: "sparkles")
                    }
                    .font(.caption)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(generatingKey != nil)
                }
            }
        }
        .staggeredEntrance(index: index)
    }

    private func recommendationGroupView(_ group: RecommendationGroup) -> some View {
        GlassCard(radius: 18, padding: 14, level: .regular) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    if let subject = group.subject {
                        SubjectBadge(subject: subject)
                    }
                    Text(group.knowledgePoint)
                        .font(.headline)
                    Spacer()
                    Text("\(group.items.count) 个主题")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: 10) {
                    ForEach(group.items) { rec in
                        recommendationRow(rec)
                    }
                }
            }
        }
        .staggeredEntrance(index: group.items.first?.orderIndex ?? 0)
    }

    private func recommendationRow(_ rec: CourseRecommendation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Text("\(rec.orderIndex + 1)")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(AppTheme.accent(colorScheme)))

                VStack(alignment: .leading, spacing: 6) {
                    Text(rec.topic)
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if !rec.keywords.isEmpty {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 82), spacing: 6)],
                            alignment: .leading,
                            spacing: 6
                        ) {
                            ForEach(rec.keywords, id: \.self) { keyword in
                                keywordChip(keyword)
                            }
                        }
                    }

                    if !rec.reason.isEmpty {
                        Text(rec.reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            HStack(spacing: 14) {
                Button {
                    toggleRecommendation(rec)
                } label: {
                    Label(
                        rec.done ? "已完成" : "标记完成",
                        systemImage: rec.done ? "checkmark.circle.fill" : "circle"
                    )
                }
                .font(.caption)
                .foregroundStyle(rec.done ? Color.green : Color.secondary)
                .buttonStyle(.plain)

                Button {
                    presentLinkEditor(for: rec)
                } label: {
                    Label("存链接", systemImage: "plus.rectangle.on.folder")
                }
                .font(.caption)
                .buttonStyle(.plain)

                Spacer()

                Button(role: .destructive) {
                    deleteRecommendation(rec)
                } label: {
                    Image(systemName: "trash")
                }
                .font(.caption)
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.03),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private func keywordChip(_ keyword: String) -> some View {
        let copied = copiedKeyword == keyword

        return Button {
            copyKeyword(keyword)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                Text(keyword)
                    .lineLimit(1)
            }
            .font(.caption2)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Capsule(style: .continuous)
                    .fill(AppTheme.accent(colorScheme).opacity(copied ? 0.22 : 0.12))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(AppTheme.accent(colorScheme).opacity(0.22), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    private func courseLinkRow(_ link: CourseLink) -> some View {
        let subject = link.subject

        return GlassCard(radius: 16, padding: 12, level: .thin) {
            HStack(spacing: 10) {
                Button {
                    openLink(link.urlString)
                } label: {
                    HStack(spacing: 12) {
                        SubjectIconContainer(subject: subject, size: 36)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(link.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(2)

                            Text(link.urlString)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            HStack(spacing: 6) {
                                SubjectBadge(subject: subject)

                                if !link.knowledgePoints.isEmpty {
                                    Text(link.knowledgePoints.prefix(3).joined(separator: " · "))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }

                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    toggleWatched(link)
                } label: {
                    Image(systemName: link.watched ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(link.watched ? Color.green : Color.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(link.watched ? "标记未看完" : "标记已看完")

                Menu {
                    Button {
                        presentEditLink(link)
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }

                    Button {
                        toggleWatched(link)
                    } label: {
                        Label(
                            link.watched ? "标记未看完" : "标记已看完",
                            systemImage: link.watched ? "eye.slash" : "eye"
                        )
                    }

                    Button(role: .destructive) {
                        deleteLink(link)
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                }
            }
        }
    }

    private func materialRow(_ material: Material) -> some View {
        let subject = material.subject
        let sourceType = material.sourceType

        return GlassCard(radius: 16, padding: 12, level: .thin) {
            Button {
                openLink(material.urlString)
            } label: {
                HStack(spacing: 12) {
                    SubjectIconContainer(subject: subject, size: 36)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(material.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)

                        Text(material.urlString)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            SubjectBadge(subject: subject)
                            Text(sourceType)
                                .font(.caption2)
                                .foregroundStyle(.secondary)

                            if !material.chapter.isEmpty {
                                Text(material.chapter)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }

                    Spacer(minLength: 0)

                    Image(systemName: "arrow.up.right.square")
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var emptyWeakCard: some View {
        GlassCard(radius: 16, padding: 14, level: .thin) {
            HStack(spacing: 10) {
                Image(systemName: "tray")
                    .foregroundStyle(.secondary)
                Text("暂无薄弱知识点。先去错题本整理错题，系统会按掌握情况给出推荐。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var emptyRecommendationCard: some View {
        GlassCard(radius: 16, padding: 14, level: .thin) {
            VStack(alignment: .leading, spacing: 8) {
                Label("还没有推荐", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                Text("选择上方薄弱知识点后点击「生成推荐」。AI 只给主题和搜索关键词，具体课程链接需自己保存。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(AppTheme.accent(colorScheme))
            Text(title)
                .font(.headline)
            Spacer()
        }
    }

    private func groupedRecommendations(_ recs: [CourseRecommendation]) -> [RecommendationGroup] {
        let grouped = Dictionary(grouping: recs) { "\($0.subjectRaw)|\($0.knowledgePoint)" }

        return grouped.map { key, value in
            let sorted = value.sorted { $0.orderIndex < $1.orderIndex }
            let raw = sorted.first?.subjectRaw ?? ""

            return RecommendationGroup(
                id: key,
                subject: Subject(rawValue: raw),
                knowledgePoint: sorted.first?.knowledgePoint ?? "",
                items: sorted
            )
        }
        .sorted { lhs, rhs in
            let l = lhs.subject?.rawValue ?? ""
            let r = rhs.subject?.rawValue ?? ""
            if l != r { return l < r }
            return lhs.knowledgePoint < rhs.knowledgePoint
        }
    }

    private func reload() {
        stats = database.knowledgePointStats(subject: selectedSubject)
        courseLinks = database.fetchCourseLinks(subject: selectedSubject)
        recommendations = database.fetchCourseRecommendations(subject: selectedSubject)
        materials = database.fetchMaterials(subject: selectedSubject, searchText: "")
    }

    private func openLink(_ urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            alertItem = CourseAlert(
                title: "链接无效",
                message: "该链接不是有效的 http 或 https 地址。",
                showSettingsButton: false
            )
            return
        }

        openURL(url)
    }

    private func copyKeyword(_ keyword: String) {
        UIPasteboard.general.string = keyword
        copiedKeyword = keyword

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            if copiedKeyword == keyword {
                copiedKeyword = nil
            }
        }
    }

    private func generateRecommendations(for stat: KnowledgePointStat) {
        let config = AIConfig.load()

        guard config.isConfigured else {
            alertItem = CourseAlert(
                title: "先配置 AI 接口",
                message: "请先在设置中填写 AI 接口信息，再生成网课推荐。",
                showSettingsButton: true
            )
            return
        }

        generationTask?.cancel()

        let key = "\(stat.subjectRaw)|\(stat.name)"
        generatingKey = key
        streamCharCount = 0

        let systemPrompt = """
        你是高中生学习规划助手。只输出 JSON 数组，不要输出解释、Markdown 代码围栏或多余文字。禁止编造具体课程名、链接、价格、老师名。只给学习主题、搜索关键词（可以是「B站搜索：xxx」式关键词）和选择理由。
        """

        let userPrompt = """
        科目：\(stat.subject.rawValue)
        知识点：\(stat.name)
        未掌握错题数：\(stat.notMasteredCount)
        主要错因：\(stat.topErrorReasonRaw ?? "暂无")
        请给出 3~5 个按学习顺序排列的网课搜索主题，严格输出 JSON 数组：
        [{"topic":"主题","keywords":["搜索关键词1","搜索关键词2"],"reason":"为什么先学这个主题"}]
        不要出现具体课程名、链接、价格、老师名。
        """

        let messages = [
            AIChatMessage(role: .system, text: systemPrompt, imageData: nil),
            AIChatMessage(role: .user, text: userPrompt, imageData: nil)
        ]

        generationTask = Task { @MainActor in
            var buffer = ""

            do {
                let stream = AIService.streamChat(
                    config: config,
                    messages: messages,
                    purpose: "网课推荐",
                    contextId: key,
                    useCache: true,
                    database: database
                )

                for try await event in stream {
                    if Task.isCancelled { break }

                    switch event {
                    case .delta(let text):
                        buffer += text
                        streamCharCount = buffer.count
                    case .finished(_, _):
                        break
                    }
                }

                if Task.isCancelled {
                    generatingKey = nil
                    generationTask = nil
                    return
                }

                let drafts = try parseRecommendationDrafts(buffer)

                if drafts.isEmpty {
                    throw RecommendationParseError.empty
                }

                let now = Calendar.current.startOfDay(for: Date())

                let items = drafts.enumerated().map { index, draft in
                    CourseRecommendation(
                        id: UUID().uuidString,
                        subjectRaw: stat.subjectRaw,
                        knowledgePoint: stat.name,
                        topic: draft.topic,
                        keywordsJSON: encodeStringArray(draft.keywords),
                        reason: draft.reason,
                        orderIndex: index,
                        done: false,
                        createdAt: now
                    )
                }

                try database.replaceCourseRecommendations(
                    subject: stat.subject,
                    knowledgePoint: stat.name,
                    items: items
                )

                database.bumpDataVersion()
                reload()

                generatingKey = nil
                streamCharCount = 0
                generationTask = nil
            } catch {
                if Task.isCancelled {
                    generatingKey = nil
                    generationTask = nil
                    return
                }

                generatingKey = nil
                generationTask = nil

                let message: String
                if let parseError = error as? RecommendationParseError {
                    message = parseError.errorDescription ?? "推荐内容解析失败。"
                } else {
                    message = "生成或保存推荐失败：\(chineseErrorMessage(error))"
                }

                alertItem = CourseAlert(
                    title: "生成失败",
                    message: "\(message) 请重试。",
                    showSettingsButton: false
                )
            }
        }
    }

    private func cancelGeneration() {
        generationTask?.cancel()
        generationTask = nil
        generatingKey = nil
        streamCharCount = 0
    }

    private func toggleRecommendation(_ rec: CourseRecommendation) {
        do {
            try database.toggleCourseRecommendationDone(id: rec.id)
            database.bumpDataVersion()
            reload()
        } catch {
            alertItem = CourseAlert(
                title: "操作失败",
                message: "更新推荐状态失败：\(chineseErrorMessage(error))",
                showSettingsButton: false
            )
        }
    }

    private func deleteRecommendation(_ rec: CourseRecommendation) {
        do {
            try database.deleteCourseRecommendation(id: rec.id)
            database.bumpDataVersion()
            reload()
        } catch {
            alertItem = CourseAlert(
                title: "操作失败",
                message: "删除推荐失败：\(chineseErrorMessage(error))",
                showSettingsButton: false
            )
        }
    }

    private func toggleWatched(_ link: CourseLink) {
        do {
            try database.toggleCourseLinkWatched(id: link.id)
            database.bumpDataVersion()
            reload()
        } catch {
            alertItem = CourseAlert(
                title: "操作失败",
                message: "更新看完状态失败：\(chineseErrorMessage(error))",
                showSettingsButton: false
            )
        }
    }

    private func deleteLink(_ link: CourseLink) {
        do {
            try database.deleteCourseLink(id: link.id)
            database.bumpDataVersion()
            reload()
        } catch {
            alertItem = CourseAlert(
                title: "操作失败",
                message: "删除网课链接失败：\(chineseErrorMessage(error))",
                showSettingsButton: false
            )
        }
    }

    private func presentAddLink() {
        activeSheet = .editor(
            CourseLinkEditorConfig(
                existing: nil,
                prefillSubject: selectedSubject,
                prefillKnowledgePoint: nil
            )
        )
    }

    private func presentLinkEditor(for rec: CourseRecommendation) {
        activeSheet = .editor(
            CourseLinkEditorConfig(
                existing: nil,
                prefillSubject: Subject(rawValue: rec.subjectRaw) ?? selectedSubject,
                prefillKnowledgePoint: rec.knowledgePoint
            )
        )
    }

    private func presentEditLink(_ link: CourseLink) {
        activeSheet = .editor(
            CourseLinkEditorConfig(
                existing: link,
                prefillSubject: link.subject,
                prefillKnowledgePoint: link.knowledgePoints.first
            )
        )
    }
}

struct CourseLinkEditorView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss

    private let existing: CourseLink?
    private let onSaved: () -> Void

    @State private var title: String
    @State private var urlString: String
    @State private var subjectRaw: String
    @State private var knowledgePointsText: String
    @State private var note: String

    @State private var errorMessage: String?
    @State private var showError = false

    init(
        existing: CourseLink?,
        prefillSubject: Subject?,
        prefillKnowledgePoint: String?,
        onSaved: @escaping () -> Void
    ) {
        self.existing = existing
        self.onSaved = onSaved

        let initialSubject = existing?.subject ?? prefillSubject ?? .math

        _title = State(initialValue: existing?.title ?? "")
        _urlString = State(initialValue: existing?.urlString ?? "")
        _subjectRaw = State(initialValue: initialSubject.rawValue)

        let initialPoints: [String]
        if let existing {
            initialPoints = existing.knowledgePoints
        } else if let prefillKnowledgePoint, !prefillKnowledgePoint.isEmpty {
            initialPoints = [prefillKnowledgePoint]
        } else {
            initialPoints = []
        }

        _knowledgePointsText = State(initialValue: initialPoints.joined(separator: "，"))
        _note = State(initialValue: existing?.note ?? "")
    }

    var body: some View {
        ZStack {
            AuroraBackground()

            Form {
                Section("基本信息") {
                    TextField("标题", text: $title)

                    TextField("链接（http/https）", text: $urlString)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Picker("科目", selection: $subjectRaw) {
                        ForEach(Subject.allCases, id: \.rawValue) { subject in
                            Text(subject.rawValue)
                                .tag(subject.rawValue)
                        }
                    }

                    TextField("知识点（逗号分隔）", text: $knowledgePointsText)

                    TextField("备注", text: $note, axis: .vertical)
                        .lineLimit(2...4)
                }
            }
            .scrollContentBackground(.hidden)
        }
        .scrollDismissesKeyboard(.interactively)
        .dismissKeyboardOnBlankTap()
        .navigationTitle(existing == nil ? "添加网课链接" : "编辑网课链接")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") {
                    dismiss()
                }
            }

            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    save()
                }
            }
        }
        .alert("提示", isPresented: $showError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func save() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedTitle.isEmpty else {
            showErrorMessage("请输入标题。")
            return
        }

        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let url = URL(string: trimmedURL),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              url.host != nil else {
            showErrorMessage("请输入有效的 http 或 https 链接。")
            return
        }

        let points = parseKnowledgePoints(knowledgePointsText)
        let pointsJSON = encodeStringArray(points)
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let subject = Subject(rawValue: subjectRaw) ?? .math

        do {
            if let existing {
                let updated = CourseLink(
                    id: existing.id,
                    title: trimmedTitle,
                    urlString: trimmedURL,
                    subjectRaw: subject.rawValue,
                    knowledgePointsJSON: pointsJSON,
                    watched: existing.watched,
                    note: trimmedNote,
                    createdAt: existing.createdAt
                )

                try database.updateCourseLink(updated)
            } else {
                let link = CourseLink(
                    id: UUID().uuidString,
                    title: trimmedTitle,
                    urlString: trimmedURL,
                    subjectRaw: subject.rawValue,
                    knowledgePointsJSON: pointsJSON,
                    watched: false,
                    note: trimmedNote,
                    createdAt: Calendar.current.startOfDay(for: Date())
                )

                try database.saveCourseLink(link)
            }

            database.bumpDataVersion()
            onSaved()
            dismiss()
        } catch {
            showErrorMessage("保存失败：\(chineseErrorMessage(error))")
        }
    }

    private func showErrorMessage(_ message: String) {
        errorMessage = message
        showError = true
    }
}

private struct CourseLinkEditorConfig: Identifiable {
    let id = UUID()
    let existing: CourseLink?
    let prefillSubject: Subject?
    let prefillKnowledgePoint: String?
}

private enum CourseSheet: Identifiable {
    case editor(CourseLinkEditorConfig)
    case settings

    var id: String {
        switch self {
        case .editor(let config):
            return "editor-\(config.id.uuidString)"
        case .settings:
            return "settings"
        }
    }
}

private struct CourseAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let showSettingsButton: Bool
}

private struct RecommendationGroup: Identifiable {
    let id: String
    let subject: Subject?
    let knowledgePoint: String
    let items: [CourseRecommendation]
}

private struct AIRecommendationDraft: Decodable {
    let topic: String
    let keywords: [String]
    let reason: String

    private enum CodingKeys: String, CodingKey { case topic, keywords, reason }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        topic = (try? c.decode(String.self, forKey: .topic)) ?? ""
        keywords = (try? c.decode(FlexStringArray.self, forKey: .keywords))?.values ?? []
        reason = (try? c.decode(String.self, forKey: .reason)) ?? ""
    }
}

private enum RecommendationParseError: LocalizedError {
    case invalidJSON
    case empty

    var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "AI 返回的内容不是有效的 JSON 数组。"
        case .empty:
            return "AI 没有返回可用的推荐主题。"
        }
    }
}

private func parseRecommendationDrafts(_ text: String) throws -> [AIRecommendationDraft] {
    // 统一走 AgentJSON 健壮解析（剥代码块/配平提取/尾逗号修复）
    guard let drafts = AgentJSON.decodeArray([AIRecommendationDraft].self, from: text) else {
        throw RecommendationParseError.invalidJSON
    }
    // 业务校验：主题为空的推荐丢弃；全空视为无可用推荐
    let valid = drafts.filter { AgentJSON.isNonEmpty($0.topic) }
    guard !valid.isEmpty else {
        throw RecommendationParseError.empty
    }
    return valid
}

private func encodeStringArray(_ values: [String]) -> String {
    guard let data = try? JSONEncoder().encode(values),
          let string = String(data: data, encoding: .utf8) else {
        return "[]"
    }

    return string
}

private func parseKnowledgePoints(_ text: String) -> [String] {
    let separators = CharacterSet(charactersIn: ",，、;；\n")

    return text
        .components(separatedBy: separators)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
}
