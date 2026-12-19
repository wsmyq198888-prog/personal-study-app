// PersonalStudyApp/Views/ExportViews.swift
import SwiftUI
import UIKit

// MARK: - 系统分享面板

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - 取消令牌（引用类型，保证异步读取到最新值）

private final class ExportCancelToken: @unchecked Sendable {
    var isCancelled = false
}

// MARK: - 选项行

private struct SettingRow<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            content
        }
    }
}

// MARK: - 导出中心

struct ExportCenterView: View {

    enum Tab: String, CaseIterable, Identifiable {
        case mistakes
        case cards
        case exam

        var id: String { rawValue }

        var title: String {
            switch self {
            case .mistakes: return "错题本"
            case .cards: return "知识卡"
            case .exam: return "考前清单"
            }
        }
    }

    enum TimeRange: String, CaseIterable, Identifiable {
        case all = "全部"
        case last7 = "近7天"
        case last30 = "近30天"
        case last90 = "近90天"

        var id: String { rawValue }
        var title: String { rawValue }

        var days: Int? {
            switch self {
            case .all: return nil
            case .last7: return 7
            case .last30: return 30
            case .last90: return 90
            }
        }
    }

    enum ImageMode: String, CaseIterable, Identifiable {
        case original = "原图"
        case clean = "干净版"
        case none = "不带图"

        var id: String { rawValue }
        var title: String { rawValue }
    }

    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var tab: Tab
    @State private var subject: Subject? = nil
    @State private var reason: ErrorReason? = nil
    @State private var timeRange: TimeRange = .all
    @State private var includeAnswer = true
    @State private var includeReflection = false
    @State private var imageMode: ImageMode = .original

    @State private var cardSubject: Subject? = nil
    @State private var includeCardBack = true

    @State private var selectedExamId: String? = nil
    @State private var onlyUndone = false

    @State private var isGenerating = false
    @State private var progress: Double = 0
    @State private var shareURL: URL? = nil
    @State private var showShare = false
    @State private var alertMessage: String? = nil
    @State private var cancelToken = ExportCancelToken()

    init(initialTab: Tab = .mistakes) {
        _tab = State(initialValue: initialTab)
    }

    // MARK: - 日期格式

    private static let fileDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy.MM.dd"
        return f
    }()

    private static let monthDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f
    }()

    // MARK: - 数据

    private var errorReasonOptions: [ErrorReason] {
        ["概念不清", "知识遗忘", "计算失误", "审题不仔细", "方法缺失", "其他"]
            .compactMap { ErrorReason(rawValue: $0) }
    }

    private func masteryText(_ status: MasteryStatus) -> String {
        status.rawValue
    }

    private var filteredMistakes: [Mistake] {
        let filter: MistakeFilter
        if let s = subject {
            filter = .subject(s)
        } else {
            filter = .all
        }
        var list = database.fetchMistakes(filter: filter,
                                          searchText: "",
                                          errorReason: reason,
                                          mastery: nil)
        if let days = timeRange.days {
            let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
            list = list.filter { $0.createdAt >= cutoff }
        }
        return list
    }

    private var filteredCards: [KnowledgeCard] {
        database.fetchKnowledgeCards(subject: cardSubject, searchText: "")
    }

    private var checklistItems: [ExamChecklistItem] {
        guard let examId = selectedExamId else { return [] }
        let all = database.examChecklist(examId: examId)
        return onlyUndone ? all.filter { !$0.done } : all
    }

    private var currentCount: Int {
        switch tab {
        case .mistakes: return filteredMistakes.count
        case .cards: return filteredCards.count
        case .exam: return checklistItems.count
        }
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        Picker("导出内容", selection: $tab) {
                            ForEach(Tab.allCases) { item in
                                Text(item.title).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)

                        Group {
                            switch tab {
                            case .mistakes:
                                mistakeOptions
                            case .cards:
                                cardOptions
                            case .exam:
                                examOptions
                            }
                        }

                        generateButton
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 36)
                }
            }
            .navigationTitle("导出中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .sheet(isPresented: $showShare) {
            if let url = shareURL {
                ShareSheet(items: [url])
            }
        }
        .alert("提示", isPresented: alertBinding) {
            Button("好", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
        .onAppear {
            if selectedExamId == nil {
                selectedExamId = database.fetchExamPlans().first?.id
            }
        }
    }

    private var alertBinding: Binding<Bool> {
        Binding(get: { alertMessage != nil },
                set: { newValue in if !newValue { alertMessage = nil } })
    }

    // MARK: - 错题选项

    @ViewBuilder
    private var mistakeOptions: some View {
        GlassCard(radius: 22, padding: 16, level: .regular) {
            VStack(spacing: 12) {
                SettingRow("科目") {
                    Picker("科目", selection: $subject) {
                        Text("全部").tag(Optional<Subject>.none)
                        ForEach(Subject.allCases, id: \.self) { s in
                            Text(s.rawValue).tag(Optional<Subject>(s))
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }

                Divider().opacity(0.35)

                SettingRow("错因") {
                    Picker("错因", selection: $reason) {
                        Text("全部").tag(Optional<ErrorReason>.none)
                        ForEach(errorReasonOptions, id: \.self) { r in
                            Text(r.rawValue).tag(Optional<ErrorReason>(r))
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }

                Divider().opacity(0.35)

                SettingRow("时间范围") {
                    Picker("时间范围", selection: $timeRange) {
                        ForEach(TimeRange.allCases) { r in
                            Text(r.title).tag(r)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }

                Divider().opacity(0.35)

                Toggle("包含答案与解析", isOn: $includeAnswer)
                    .font(.subheadline)
                    .tint(AppTheme.accent(colorScheme))

                Toggle("包含我的错答与反思", isOn: $includeReflection)
                    .font(.subheadline)
                    .tint(AppTheme.accent(colorScheme))

                Divider().opacity(0.35)

                VStack(alignment: .leading, spacing: 8) {
                    Text("题目图片")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Picker("题目图片", selection: $imageMode) {
                        ForEach(ImageMode.allCases) { m in
                            Text(m.title).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                HStack {
                    Text("共 \(filteredMistakes.count) 条记录")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
    }

    // MARK: - 知识卡选项

    @ViewBuilder
    private var cardOptions: some View {
        GlassCard(radius: 22, padding: 16, level: .regular) {
            VStack(spacing: 12) {
                SettingRow("科目") {
                    Picker("科目", selection: $cardSubject) {
                        Text("全部").tag(Optional<Subject>.none)
                        ForEach(Subject.allCases, id: \.self) { s in
                            Text(s.rawValue).tag(Optional<Subject>(s))
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }

                Divider().opacity(0.35)

                Toggle("包含背面答案", isOn: $includeCardBack)
                    .font(.subheadline)
                    .tint(AppTheme.accent(colorScheme))

                HStack {
                    Text("共 \(filteredCards.count) 条记录")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
    }

    // MARK: - 考前清单选项

    @ViewBuilder
    private var examOptions: some View {
        let plans = database.fetchExamPlans()

        GlassCard(radius: 22, padding: 16, level: .regular) {
            if plans.isEmpty {
                EmptyStateView(icon: "calendar.badge.exclamationmark",
                               title: "暂无考试计划",
                               message: "先添加考试计划，再来导出考前清单。",
                               actionTitle: "知道了",
                               action: {})
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 12) {
                    SettingRow("考试") {
                        Picker("考试", selection: $selectedExamId) {
                            Text("请选择").tag(Optional<String>.none)
                            ForEach(plans, id: \.id) { plan in
                                Text(plan.title).tag(Optional(plan.id))
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                    }

                    Divider().opacity(0.35)

                    Toggle("只导出未完成", isOn: $onlyUndone)
                        .font(.subheadline)
                        .tint(AppTheme.accent(colorScheme))

                    HStack {
                        Text("共 \(checklistItems.count) 条记录")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }
        }
    }

    // MARK: - 生成按钮

    private var generateButton: some View {
        VStack(spacing: 12) {
            Button {
                startExport()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "doc.badge.arrow.up")
                    Text("生成 PDF")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .foregroundStyle(.white)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(AppTheme.accent(colorScheme)
                            .opacity(isGenerating || currentCount == 0 ? 0.45 : 1))
                )
            }
            .buttonStyle(.plain)
            .disabled(isGenerating || currentCount == 0)

            if isGenerating {
                VStack(spacing: 8) {
                    ProgressView(value: progress)
                        .tint(AppTheme.accent(colorScheme))

                    HStack {
                        Text("正在生成… \(Int(progress * 100))%")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(role: .destructive) {
                            cancelToken.isCancelled = true
                        } label: {
                            Text("取消")
                                .font(.footnote.weight(.semibold))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(.ultraThinMaterial)
                )
            }
        }
    }

    // MARK: - 生成流程

    private func startExport() {
        guard !isGenerating else { return }

        let spec: PDFDocumentSpec
        do {
            switch tab {
            case .mistakes:
                spec = try makeMistakeSpec()
            case .cards:
                spec = try makeCardSpec()
            case .exam:
                spec = try makeExamSpec()
            }
        } catch let error as PDFExportError {
            alertMessage = error.errorDescription ?? "没有可导出的内容"
            return
        } catch {
            alertMessage = "生成失败：\(error.localizedDescription)"
            return
        }

        cancelToken.isCancelled = false
        isGenerating = true
        progress = 0

        Task {
            do {
                let url = try await PDFExportService.render(
                    spec: spec,
                    progress: { value in
                        Task { @MainActor in
                            self.progress = value
                        }
                    },
                    isCancelled: { [token = cancelToken] in
                        token.isCancelled
                    }
                )
                await MainActor.run {
                    self.progress = 1
                    self.isGenerating = false
                    self.shareURL = url
                    self.showShare = true
                }
            } catch let error as PDFExportError {
                await MainActor.run {
                    self.isGenerating = false
                    self.alertMessage = error.errorDescription ?? "导出失败"
                }
            } catch {
                await MainActor.run {
                    self.isGenerating = false
                    self.alertMessage = "导出失败：\(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - 组装 Spec：错题

    private func makeMistakeSpec() throws -> PDFDocumentSpec {
        let mistakes = filteredMistakes
        guard !mistakes.isEmpty else { throw PDFExportError.empty }

        var sections: [PDFSection] = []
        let grouped = Dictionary(grouping: mistakes, by: { $0.subject })

        for s in Subject.allCases {
            guard let list = grouped[s], !list.isEmpty else { continue }
            let sorted = list.sorted { $0.createdAt > $1.createdAt }

            var items: [PDFItem] = []
            items.reserveCapacity(sorted.count)

            for m in sorted {
                var lines: [(label: String, text: String)] = []

                if includeAnswer {
                    if !m.correctAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        lines.append((label: "正确答案", text: m.correctAnswer))
                    }
                    if !m.explanationText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        lines.append((label: "解析", text: m.explanationText))
                    }
                }
                if includeReflection {
                    if !m.myWrongAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        lines.append((label: "我的错答", text: m.myWrongAnswer))
                    }
                    if !m.reflection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        lines.append((label: "反思", text: m.reflection))
                    }
                }

                var metaParts: [String] = []
                if !m.chapter.isEmpty { metaParts.append(m.chapter) }
                metaParts.append(m.errorReason.rawValue)
                metaParts.append(masteryText(m.mastery))
                if !m.knowledgePoints.isEmpty {
                    metaParts.append(m.knowledgePoints.joined(separator: "、"))
                }
                metaParts.append(Self.shortDateFormatter.string(from: m.createdAt))

                let rawTitle = m.questionText.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = rawTitle.isEmpty ? "（图片题）" : rawTitle

                items.append(PDFItem(title: title,
                                     meta: metaParts.joined(separator: " · "),
                                     bodyLines: lines,
                                     image: loadMistakeImage(m)))
            }

            sections.append(PDFSection(heading: s.rawValue, items: items))
        }

        guard !sections.isEmpty else { throw PDFExportError.empty }

        let subjectName = subject?.rawValue ?? "全部"
        let fileName = "错题本-\(subjectName)-\(Self.fileDateFormatter.string(from: Date()))"
        return PDFDocumentSpec(title: "错题本",
                               subtitle: "共 \(mistakes.count) 题",
                               fileName: fileName,
                               sections: sections)
    }

    private func loadMistakeImage(_ m: Mistake) -> UIImage? {
        switch imageMode {
        case .none:
            return nil
        case .original:
            return m.imagePath.isEmpty ? nil : ImageStore.loadImage(fileName: m.imagePath)
        case .clean:
            if !m.cleanImagePath.isEmpty,
               let clean = ImageStore.loadImage(fileName: m.cleanImagePath) {
                return clean
            }
            return m.imagePath.isEmpty ? nil : ImageStore.loadImage(fileName: m.imagePath)
        }
    }

    // MARK: - 组装 Spec：知识卡

    private func makeCardSpec() throws -> PDFDocumentSpec {
        let cards = filteredCards
        guard !cards.isEmpty else { throw PDFExportError.empty }

        var sections: [PDFSection] = []
        let grouped = Dictionary(grouping: cards, by: { $0.subject })

        for s in Subject.allCases {
            guard let list = grouped[s], !list.isEmpty else { continue }
            let sorted = list.sorted { $0.createdAt > $1.createdAt }

            let items: [PDFItem] = sorted.map { card -> PDFItem in
                var lines: [(label: String, text: String)] = []
                if !card.front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append((label: "正面", text: card.front))
                }
                if includeCardBack,
                   !card.back.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append((label: "背面", text: card.back))
                }

                var metaParts: [String] = [masteryText(card.mastery)]
                if !card.knowledgePoints.isEmpty {
                    metaParts.append(card.knowledgePoints.joined(separator: "、"))
                }
                metaParts.append(Self.shortDateFormatter.string(from: card.createdAt))

                let title = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return PDFItem(title: title.isEmpty ? "未命名知识卡" : title,
                               meta: metaParts.joined(separator: " · "),
                               bodyLines: lines,
                               image: nil)
            }

            sections.append(PDFSection(heading: s.rawValue, items: items))
        }

        guard !sections.isEmpty else { throw PDFExportError.empty }

        let subjectName = cardSubject?.rawValue ?? "全部"
        let fileName = "知识卡-\(subjectName)-\(Self.fileDateFormatter.string(from: Date()))"
        return PDFDocumentSpec(title: "知识卡",
                               subtitle: "共 \(cards.count) 张",
                               fileName: fileName,
                               sections: sections)
    }

    // MARK: - 组装 Spec：考前清单

    private func makeExamSpec() throws -> PDFDocumentSpec {
        let plans = database.fetchExamPlans()
        guard !plans.isEmpty else { throw PDFExportError.empty }

        let plan: ExamPlan
        if let id = selectedExamId, let matched = plans.first(where: { $0.id == id }) {
            plan = matched
        } else {
            plan = plans[0]
        }

        let all = database.examChecklist(examId: plan.id)
        let filtered = onlyUndone ? all.filter { !$0.done } : all
        guard !filtered.isEmpty else { throw PDFExportError.empty }

        let calendar = Calendar.current
        let grouped = Dictionary(grouping: filtered) { calendar.startOfDay(for: $0.date) }
        let days = grouped.keys.sorted()

        var sections: [PDFSection] = []
        for day in days {
            let dayItems = (grouped[day] ?? []).sorted { $0.sortOrder < $1.sortOrder }
            let items: [PDFItem] = dayItems.map { item -> PDFItem in
                let mark = item.done ? "☑" : "☐"
                let kindText = item.kind
                let subtitleText = item.subtitle
                var metaParts: [String] = []
                if !kindText.isEmpty { metaParts.append(kindText) }
                if !subtitleText.isEmpty { metaParts.append(subtitleText) }

                return PDFItem(title: "\(mark) \(item.title)",
                               meta: metaParts.joined(separator: " · "),
                               bodyLines: [],
                               image: nil)
            }
            sections.append(PDFSection(heading: Self.monthDayFormatter.string(from: day),
                                       items: items))
        }

        guard !sections.isEmpty else { throw PDFExportError.empty }

        let fileName = "考前清单-\(plan.title)-\(Self.fileDateFormatter.string(from: Date()))"
        return PDFDocumentSpec(title: "考前清单",
                               subtitle: plan.title,
                               fileName: fileName,
                               sections: sections)
    }
}
