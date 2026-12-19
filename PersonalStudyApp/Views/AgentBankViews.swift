import SwiftUI

private struct KnowledgeGroupKey: Hashable, Comparable {
    let unit: String
    let section: String

    static func < (lhs: KnowledgeGroupKey, rhs: KnowledgeGroupKey) -> Bool {
        if lhs.unit == rhs.unit {
            return lhs.section < rhs.section
        }
        return lhs.unit < rhs.unit
    }
}

struct AgentBankView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var bankCenter = AgentBankCenter.shared

    @State private var segment: Segment = .questions
    @State private var selectedSubject: Subject?
    @State private var searchText = ""
    @State private var questions: [BankQuestion] = []
    @State private var knowledge: [KnowledgeBaseEntry] = []
    @State private var stats: (questions: Int, knowledge: Int, due: Int) = (0, 0, 0)
    @State private var showPractice = false
    @State private var unbuiltCount = 0

    enum Segment: String, CaseIterable {
        case questions = "题库"
        case knowledge = "知识库"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        subjectChips
                        searchField

                        if !bankCenter.jobs.isEmpty {
                            VStack(spacing: 10) {
                                ForEach(Array(bankCenter.jobs.prefix(3)), id: \.id) { job in
                                    jobCard(job)
                                }
                            }
                        }

                        Picker("", selection: $segment) {
                            ForEach(Segment.allCases, id: \.self) { value in
                                Text(value.rawValue).tag(value)
                            }
                        }
                        .pickerStyle(.segmented)

                        content
                    }
                    .padding(16)
                }
            }
            .navigationTitle("AI 题库")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showPractice = true
                    } label: {
                        Label("组卷练习", systemImage: "square.and.pencil")
                    }
                }
            }
            .sheet(isPresented: $showPractice) {
                NavigationStack {
                    BankPracticeView()
                        .environmentObject(database)
                }
            }
            .task {
                reload()
            }
            .onChange(of: selectedSubject) { _, _ in
                reload()
            }
            .onChange(of: searchText) { _, _ in
                reload()
            }
            .onChange(of: segment) { _, _ in
                reload()
            }
            .onChange(of: bankCenter.dataRevision) { _, _ in
                reload()
            }
            .onChange(of: database.dataVersion) { _, _ in
                reload()
            }
        }
    }

    private var header: some View {
        GlassCard(
            radius: 24,
            padding: 16,
            level: .hero,
            glow: AppTheme.accent(colorScheme).opacity(0.22)
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("AI 题库")
                        .font(.title2.bold())

                    Spacer()

                    Text("\(stats.due) 道到期")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.accent(colorScheme))
                }

                HStack(spacing: 10) {
                    statBadge("题库", stats.questions)
                    statBadge("知识库", stats.knowledge)
                    statBadge("到期", stats.due)
                }

                HStack(spacing: 10) {
                    Button {
                        bankCenter.enqueueBuildAll(database: database)
                    } label: {
                        Label("让 Agent 建题库+知识库", systemImage: "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(PressableButtonStyle())

                    Button {
                        showPractice = true
                    } label: {
                        Label("组卷练习", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(PressableButtonStyle())
                }

                if !bankCenter.lastMessage.isEmpty {
                    Text(bankCenter.lastMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }

                if unbuiltCount > 0 && !bankCenter.jobs.contains(where: { $0.isRunning }) {
                    HStack(spacing: 8) {
                        Image(systemName: "tray.and.arrow.down.fill")
                            .foregroundStyle(.orange)
                        Text("有 \(unbuiltCount) 份资料还没进题库+知识库，点上面按钮一键从已有资料建库。之后新导入的资料整理完会自动进库。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func statBadge(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(.headline)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var subjectChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                subjectChip("全部", selected: selectedSubject == nil) {
                    selectedSubject = nil
                }

                ForEach(Subject.allCases, id: \.self) { subject in
                    subjectChip(subject.rawValue, selected: selectedSubject == subject) {
                        selectedSubject = subject
                    }
                }
            }
            .padding(.horizontal, 1)
        }
    }

    private func subjectChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    selected
                    ? AppTheme.accent(colorScheme).opacity(0.22)
                    : Color.secondary.opacity(0.08),
                    in: Capsule()
                )
                .overlay {
                    Capsule()
                        .stroke(
                            selected
                            ? AppTheme.accent(colorScheme).opacity(0.55)
                            : Color.clear,
                            lineWidth: 1
                        )
                }
        }
        .buttonStyle(.plain)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)

            TextField("搜索题目、答案、知识点…", text: $searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func jobCard(_ job: AgentJob) -> some View {
        GlassCard(radius: 18, padding: 14, level: .regular) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: job.isFailed ? "exclamationmark.triangle.fill" : job.isRunning ? "gearshape.fill" : "checkmark.circle.fill")
                        .foregroundStyle(job.isFailed ? Color.red : job.isRunning ? AppTheme.accent(colorScheme) : Color.green)

                    Text(job.title)
                        .font(.subheadline.weight(.semibold))

                    Spacer()

                    if job.isRunning {
                        Button("取消") {
                            bankCenter.cancelJob(job.id, database: database)
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                    }
                    if job.isFailed {
                        Button("重试") {
                            bankCenter.retryJob(database: database, job: job)
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                    }
                }

                Text(job.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if !bankCenter.lastMessage.isEmpty {
                    Text(bankCenter.lastMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if segment == .questions {
            if questions.isEmpty {
                emptyState(
                    title: "题库还没有内容",
                    systemImage: "tray",
                    message: unbuiltCount > 0
                        ? "你已有 \(unbuiltCount) 份资料还没提取。点下方按钮一键从已有资料建库；之后新导入的资料整理完会自动进库，不用再手动点。"
                        : "先在资料页导入教辅，或录入错题，整理完成后会自动进题库；也可以点下方按钮从已有资料建库。"
                )
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(questions, id: \.id) { question in
                        NavigationLink {
                            BankQuestionDetailView(question: question)
                        } label: {
                            questionRow(question)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        } else {
            if knowledge.isEmpty {
                emptyState(
                    title: "知识库还没有内容",
                    systemImage: "books.vertical",
                    message: unbuiltCount > 0
                        ? "你已有 \(unbuiltCount) 份资料还没提取。点下方按钮一键建库，知识会按单元、小结分科整理；之后新导入的资料整理完会自动进库。"
                        : "先在资料页导入教辅，整理完成后会自动按单元、小结进知识库；也可以点下方按钮从已有资料建库。"
                )
            } else {
                knowledgeList
            }
        }
    }

    private var knowledgeList: some View {
        let groups = Dictionary(grouping: knowledge) { entry in
            KnowledgeGroupKey(unit: entry.unit, section: entry.section)
        }
        let keys = groups.keys.sorted()

        return LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(keys, id: \.self) { key in
                VStack(alignment: .leading, spacing: 8) {
                    Text(key.unit.isEmpty ? "未分单元" : key.unit)
                        .font(.headline)

                    if !key.section.isEmpty {
                        Text(key.section)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(groups[key] ?? [], id: \.id) { entry in
                        NavigationLink {
                            KnowledgeBaseDetailView(entry: entry)
                        } label: {
                            knowledgeRow(entry)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func questionRow(_ question: BankQuestion) -> some View {
        GlassCard(radius: 16, padding: 14, level: .thin) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(question.subject.rawValue)
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            AppTheme.accent(colorScheme).opacity(0.12),
                            in: Capsule()
                        )

                    Spacer()

                    difficultyStars(question.difficulty)
                }

                Text(question.questionText)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(3)

                if !question.knowledgePoints.isEmpty {
                    Text(question.knowledgePoints.prefix(3).joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack {
                    Text(sourceText(for: question))
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Spacer()

                    Text("复习 \(question.reviewCount) 次")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func knowledgeRow(_ entry: KnowledgeBaseEntry) -> some View {
        GlassCard(radius: 16, padding: 14, level: .thin) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(entry.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)

                    Spacer()

                    Text(entry.subject.rawValue)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if !entry.content.isEmpty {
                    Text(entry.content)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }

                if !entry.knowledgePoints.isEmpty {
                    Text(entry.knowledgePoints.prefix(3).joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private func difficultyStars(_ difficulty: Int) -> some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { value in
                Image(systemName: value <= difficulty ? "star.fill" : "star")
                    .font(.caption2)
                    .foregroundStyle(value <= difficulty ? Color.orange : Color.secondary.opacity(0.35))
            }
        }
    }

    private func sourceText(for question: BankQuestion) -> String {
        if question.sourceKind == "mistake" {
            return "来源：错题"
        }
        if !question.sourceMaterialTitle.isEmpty {
            return "来源：\(question.sourceMaterialTitle) 第\(question.sourcePageIndex)页"
        }
        return "来源：教辅"
    }

    private func emptyState(title: String, systemImage: String, message: String) -> some View {
        GlassCard(radius: 20, padding: 20, level: .regular) {
            VStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 34))
                    .foregroundStyle(AppTheme.accent(colorScheme))

                Text(title)
                    .font(.headline)

                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button {
                    bankCenter.enqueueBuildAll(database: database)
                } label: {
                    Label("一键从已有资料建库", systemImage: "sparkles")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(bankCenter.jobs.contains(where: { $0.isRunning }))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }
    }

    private func reload() {
        questions = database.fetchBankQuestions(subject: selectedSubject, searchText: searchText)
        knowledge = database.fetchKnowledgeBase(subject: selectedSubject, searchText: searchText)
        stats = bankCenter.bankStats(database: database)
        unbuiltCount = bankCenter.unbuiltMaterialCount(database: database)
    }
}

struct BankQuestionDetailView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    @State private var question: BankQuestion
    @State private var editing = false
    @State private var draftQuestionText = ""
    @State private var draftAnswer = ""
    @State private var draftExplanation = ""
    @State private var draftMethods = ""
    @State private var message = ""

    init(question: BankQuestion) {
        _question = State(initialValue: question)
    }

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard
                    questionCard
                    answerCard
                    explanationCard
                    methodsCard
                    knowledgeCard
                    sourceCard

                    if !message.isEmpty {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle("题目详情")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if editing {
                    HStack {
                        Button("取消") {
                            loadDrafts()
                            editing = false
                        }
                        Button("保存") {
                            save()
                        }
                    }
                } else {
                    Button("校对") {
                        loadDrafts()
                        editing = true
                    }
                }
            }
        }
        .onAppear {
            loadDrafts()
        }
    }

    private var headerCard: some View {
        GlassCard(radius: 20, padding: 16, level: .hero) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(question.subject.rawValue)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            AppTheme.accent(colorScheme).opacity(0.14),
                            in: Capsule()
                        )

                    Spacer()

                    HStack(spacing: 2) {
                        ForEach(1...5, id: \.self) { value in
                            Image(systemName: value <= question.difficulty ? "star.fill" : "star")
                                .font(.caption2)
                                .foregroundStyle(value <= question.difficulty ? Color.orange : Color.secondary.opacity(0.35))
                        }
                    }
                }

                if !question.knowledgePoints.isEmpty {
                    Text(question.knowledgePoints.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Text("复习 \(question.reviewCount) 次")
                    Text("间隔 \(question.intervalDays) 天")
                    Spacer()
                    Text("掌握度：\(question.masteryRaw)")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var questionCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("题目")

                if editing {
                    TextEditor(text: $draftQuestionText)
                        .frame(minHeight: 120)
                        .scrollContentBackground(.hidden)
                } else {
                    LatexTextView(text: question.questionText)
                }
            }
        }
    }

    private var answerCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("答案")

                if editing {
                    TextEditor(text: $draftAnswer)
                        .frame(minHeight: 70)
                        .scrollContentBackground(.hidden)
                } else {
                    Text(question.correctAnswer.isEmpty ? "暂无答案" : question.correctAnswer)
                        .font(.body)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var explanationCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("解析")

                if editing {
                    TextEditor(text: $draftExplanation)
                        .frame(minHeight: 120)
                        .scrollContentBackground(.hidden)
                } else {
                    LatexTextView(text: question.explanationText.isEmpty ? "暂无解析" : question.explanationText)
                }
            }
        }
    }

    private var methodsCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("多解法")

                if editing {
                    TextEditor(text: $draftMethods)
                        .frame(minHeight: 100)
                        .scrollContentBackground(.hidden)
                } else {
                    Text(question.methodsText.isEmpty ? "暂无多解法" : question.methodsText)
                        .font(.body)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private var knowledgeCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("知识点与错因")

                if question.knowledgePoints.isEmpty {
                    Text("暂无知识点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    FlexibleChips(items: question.knowledgePoints)
                }

                if !question.errorReasonRaw.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.circle")
                        Text(question.errorReasonRaw)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var sourceCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("来源")

                if !question.sourceMaterialId.isEmpty {
                    NavigationLink {
                        MaterialDetailView(
                            materialId: question.sourceMaterialId,
                            initialMaterial: Material(id: question.sourceMaterialId, title: question.sourceMaterialTitle, subjectRaw: question.subjectRaw),
                            initialPageIndex: question.sourcePageIndex
                        )
                    } label: {
                        Label("查看来源页 第\(question.sourcePageIndex)页", systemImage: "doc.text.magnifyingglass")
                            .font(.subheadline.weight(.medium))
                    }
                } else if !question.sourceMaterialTitle.isEmpty {
                    Text("\(question.sourceMaterialTitle) 第\(question.sourcePageIndex)页")
                        .font(.subheadline)
                } else {
                    Text(question.sourceKind == "mistake" ? "来源：错题" : "暂无来源页")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private func loadDrafts() {
        draftQuestionText = question.questionText
        draftAnswer = question.correctAnswer
        draftExplanation = question.explanationText
        draftMethods = question.methodsText
    }

    private func save() {
        question.questionText = draftQuestionText
        question.correctAnswer = draftAnswer
        question.explanationText = draftExplanation
        question.methodsText = draftMethods
        question.updatedAt = Date()

        _ = try? database.agentWrite { db in
            try question.update(db)
        }

        editing = false
        message = "已保存校对内容。"
    }
}

struct KnowledgeBaseDetailView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    let entry: KnowledgeBaseEntry
    @State private var related: [BankQuestion] = []

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard
                    contentCard
                    knowledgeCard
                    sourceCard
                    relatedCard
                }
                .padding(16)
            }
        }
        .navigationTitle("知识条目")
        .task {
            related = database.relatedBankQuestions(
                knowledgePoints: entry.knowledgePoints,
                limit: 10
            )
        }
    }

    private var headerCard: some View {
        GlassCard(radius: 20, padding: 16, level: .hero) {
            VStack(alignment: .leading, spacing: 8) {
                Text(entry.title)
                    .font(.title3.bold())

                HStack {
                    Text(entry.subject.rawValue)
                    if !entry.unit.isEmpty {
                        Text("单元：\(entry.unit)")
                    }
                    if !entry.section.isEmpty {
                        Text("小结：\(entry.section)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var contentCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 10) {
                Text("内容")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Text(entry.content.isEmpty ? "暂无内容" : entry.content)
                    .font(.body)
                    .textSelection(.enabled)
            }
        }
    }

    private var knowledgeCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 10) {
                Text("知识点")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                if entry.knowledgePoints.isEmpty {
                    Text("暂无知识点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    FlexibleChips(items: entry.knowledgePoints)
                }
            }
        }
    }

    private var sourceCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 10) {
                Text("来源")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                if !entry.sourceMaterialId.isEmpty {
                    NavigationLink {
                        MaterialDetailView(
                            materialId: entry.sourceMaterialId,
                            initialMaterial: Material(id: entry.sourceMaterialId, title: entry.sourceMaterialTitle, subjectRaw: entry.subjectRaw),
                            initialPageIndex: entry.sourcePageIndex
                        )
                    } label: {
                        Label("查看来源页 第\(entry.sourcePageIndex)页", systemImage: "doc.text.magnifyingglass")
                            .font(.subheadline.weight(.medium))
                    }
                } else {
                    Text("暂无来源页")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var relatedCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 10) {
                Text("关联题库题")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                if related.isEmpty {
                    Text("暂无关联题目")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 8) {
                        ForEach(related, id: \.id) { question in
                            NavigationLink {
                                BankQuestionDetailView(question: question)
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "doc.text")
                                        .foregroundStyle(AppTheme.accent(colorScheme))

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(question.questionText)
                                            .font(.subheadline)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)

                                        Text(question.knowledgePoints.prefix(3).joined(separator: " · "))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer()
                                }
                                .padding(10)
                                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

struct BankPracticeView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedSubject: Subject?
    @State private var questionCount = 10
    @State private var started = false
    @State private var loading = false
    @State private var questions: [BankQuestion] = []
    @State private var currentIndex = 0
    @State private var revealed = false
    @State private var independent = 0
    @State private var hinted = 0
    @State private var wrong = 0
    @State private var finished = false

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !started {
                        setupView
                    } else if finished {
                        summaryView
                    } else {
                        practiceView
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle("组卷练习")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") {
                    dismiss()
                }
            }
        }
    }

    private var setupView: some View {
        GlassCard(radius: 20, padding: 18, level: .hero) {
            VStack(alignment: .leading, spacing: 14) {
                Text("组卷练习")
                    .font(.title3.bold())

                Text("从到期题与随机题中抽取，逐题自评。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text("科目")
                    .font(.headline)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        subjectChip("全部", selected: selectedSubject == nil) {
                            selectedSubject = nil
                        }

                        ForEach(Subject.allCases, id: \.self) { subject in
                            subjectChip(subject.rawValue, selected: selectedSubject == subject) {
                                selectedSubject = subject
                            }
                        }
                    }
                }

                Text("题数")
                    .font(.headline)

                Picker("题数", selection: $questionCount) {
                    ForEach([5, 10, 20], id: \.self) { count in
                        Text("\(count) 题").tag(count)
                    }
                }
                .pickerStyle(.segmented)

                Button {
                    startPractice()
                } label: {
                    Label("开始组卷", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(loading)

                if loading {
                    ProgressView("正在抽题…")
                        .font(.caption)
                }
            }
        }
    }

    @ViewBuilder
    private var practiceView: some View {
        if let question = currentQuestion {
            GlassCard(radius: 20, padding: 18, level: .hero) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("第 \(currentIndex + 1) / \(questions.count) 题")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        Spacer()

                        Text(question.subject.rawValue)
                            .font(.caption2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                AppTheme.accent(colorScheme).opacity(0.12),
                                in: Capsule()
                            )
                    }

                    ProgressView(
                        value: Double(currentIndex + 1),
                        total: Double(max(1, questions.count))
                    )

                    LatexTextView(text: question.questionText)

                    if !question.knowledgePoints.isEmpty {
                        FlexibleChips(items: question.knowledgePoints)
                    }

                    if !revealed {
                        Button {
                            revealed = true
                        } label: {
                            Label("查看答案解析", systemImage: "eye")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(PressableButtonStyle())
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            answerBlock(title: "答案", text: question.correctAnswer.isEmpty ? "暂无答案" : question.correctAnswer)
                            answerBlock(title: "解析", text: question.explanationText.isEmpty ? "暂无解析" : question.explanationText)
                            answerBlock(title: "多解法", text: question.methodsText.isEmpty ? "暂无多解法" : question.methodsText)

                            Text("请自评")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)

                            HStack(spacing: 8) {
                                reviewButton("独立做对", color: .green) {
                                    rate(.independent)
                                }

                                reviewButton("提示后做对", color: .orange) {
                                    rate(.hinted)
                                }

                                reviewButton("做错", color: .red) {
                                    rate(.wrong)
                                }
                            }
                        }
                    }
                }
            }
        } else {
            GlassCard(radius: 18, padding: 16, level: .regular) {
                Text("暂无可练习题目。请先建立题库。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var summaryView: some View {
        GlassCard(radius: 20, padding: 18, level: .hero) {
            VStack(alignment: .leading, spacing: 14) {
                Text("练习完成")
                    .font(.title3.bold())

                Text("共完成 \(questions.count) 题")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    summaryPill("独立做对", value: independent, color: .green)
                    summaryPill("提示后", value: hinted, color: .orange)
                    summaryPill("做错", value: wrong, color: .red)
                }

                Button {
                    resetPractice()
                } label: {
                    Label("再来一组", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(PressableButtonStyle())

                Button {
                    dismiss()
                } label: {
                    Text("关闭")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    private var currentQuestion: BankQuestion? {
        guard currentIndex >= 0, currentIndex < questions.count else { return nil }
        return questions[currentIndex]
    }

    private func subjectChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    selected
                    ? AppTheme.accent(colorScheme).opacity(0.22)
                    : Color.secondary.opacity(0.08),
                    in: Capsule()
                )
                .overlay {
                    Capsule()
                        .stroke(
                            selected
                            ? AppTheme.accent(colorScheme).opacity(0.55)
                            : Color.clear,
                            lineWidth: 1
                        )
                }
        }
        .buttonStyle(.plain)
    }

    private func answerBlock(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.subheadline)
                .textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func reviewButton(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func summaryPill(_ title: String, value: Int, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(.headline)
                .foregroundStyle(color)
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func startPractice() {
        loading = true
        let due = fetchDue(limit: max(questionCount * 2, questionCount))
        var combined = due

        if combined.count < questionCount {
            let existing = Set(combined.map { $0.id })
            let extra = fetchRandom(limit: max(questionCount * 3, questionCount), excluding: existing)
            combined.append(contentsOf: extra)
        }

        questions = Array(combined.shuffled().prefix(questionCount))
        currentIndex = 0
        revealed = false
        independent = 0
        hinted = 0
        wrong = 0
        finished = questions.isEmpty
        started = true
        loading = false
    }

    private func resetPractice() {
        started = false
        loading = false
        questions = []
        currentIndex = 0
        revealed = false
        independent = 0
        hinted = 0
        wrong = 0
        finished = false
    }

    private func rate(_ result: BankReviewChoice) {
        guard let question = currentQuestion else { return }

        switch result {
        case .independent:
            independent += 1
        case .hinted:
            hinted += 1
        case .wrong:
            wrong += 1
        }

        database.applyBankReview(questionId: question.id, result: result)

        if currentIndex + 1 >= questions.count {
            finished = true
        } else {
            currentIndex += 1
            revealed = false
        }
    }

    private func fetchDue(limit: Int) -> [BankQuestion] {
        (try? database.agentRead { db -> [BankQuestion] in
            if let selectedSubject {
                return try BankQuestion.fetchAll(
                    db,
                    sql: "SELECT * FROM question_bank WHERE subjectRaw = ? AND (nextReviewDate IS NULL OR nextReviewDate <= ?) ORDER BY RANDOM() LIMIT ?",
                    arguments: [selectedSubject.rawValue, Date(), limit]
                )
            } else {
                return try BankQuestion.fetchAll(
                    db,
                    sql: "SELECT * FROM question_bank WHERE nextReviewDate IS NULL OR nextReviewDate <= ? ORDER BY RANDOM() LIMIT ?",
                    arguments: [Date(), limit]
                )
            }
        }) ?? []
    }

    private func fetchRandom(limit: Int, excluding: Set<String>) -> [BankQuestion] {
        let all = (try? database.agentRead { db -> [BankQuestion] in
            if let selectedSubject {
                return try BankQuestion.fetchAll(
                    db,
                    sql: "SELECT * FROM question_bank WHERE subjectRaw = ? ORDER BY RANDOM() LIMIT ?",
                    arguments: [selectedSubject.rawValue, limit]
                )
            } else {
                return try BankQuestion.fetchAll(
                    db,
                    sql: "SELECT * FROM question_bank ORDER BY RANDOM() LIMIT ?",
                    arguments: [limit]
                )
            }
        }) ?? []

        return all.filter { !excluding.contains($0.id) }
    }
}

private struct FlexibleChips: View {
    let items: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items.chunked(into: 3), id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(row, id: \.self) { item in
                        Text(item)
                            .font(.caption2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Color.secondary.opacity(0.1),
                                in: Capsule()
                            )
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0 else { return [] }
        return stride(from: 0, to: count, by: size).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
