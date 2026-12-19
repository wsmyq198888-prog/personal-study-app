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
    @State private var verifyFilter: VerifyStatus? = nil
    @State private var sourceFilter: QuestionSourceKind? = nil
    @State private var explanationCounts: (done: Int, pending: Int) = (0, 0)
    @State private var pendingCounts: (mistakes: Int, bank: Int, knowledge: Int, unmatched: Int) = (0, 0, 0, 0)
    @State private var remainingSummaries: [(materialId: String, title: String, remaining: Int, detail: String)] = []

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
                        if segment == .questions { sourceChips }
                        verifyChips
                        searchField

                        if !bankCenter.jobs.isEmpty {
                            VStack(spacing: 10) {
                                ForEach(Array(bankCenter.jobs.prefix(3)), id: \.id) { job in
                                    jobCard(job)
                                }
                            }
                        }

                        if !remainingSummaries.isEmpty {
                            remainingPagesCard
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
            .onChange(of: verifyFilter) { _, _ in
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
                    statBadge("待核验", pendingCounts.bank + pendingCounts.knowledge)
                    statBadge("待归类", pendingCounts.unmatched)
                    statBadge("详解完成", explanationCounts.done)
                    statBadge("详解待生成", explanationCounts.pending)
                }
                if pendingCounts.bank + pendingCounts.knowledge > 0 {
                    Text("AI 入库内容默认待核验，确认前不算进掌握度；点下面「待核验」逐条确认或校正。")
                        .font(.caption2)
                        .foregroundStyle(.orange)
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

    private var verifyChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                subjectChip("全部核验", selected: verifyFilter == nil) {
                    verifyFilter = nil
                }
                ForEach(VerifyStatus.allCases, id: \.rawValue) { status in
                    subjectChip(status.rawValue, selected: verifyFilter == status) {
                        verifyFilter = verifyFilter == status ? nil : status
                    }
                }
            }
            .padding(.horizontal, 1)
        }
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

    /// S20/S21 失败/待处理页清单（重启后仍可见），一键只处理剩余页
    private var remainingPagesCard: some View {
        GlassCard(radius: 18, padding: 14, level: .regular) {
            VStack(alignment: .leading, spacing: 10) {
                Label("还有没处理完的页", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                ForEach(remainingSummaries, id: \.materialId) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("《\(item.title)》剩余 \(item.remaining) 页")
                                .font(.caption.weight(.semibold)).lineLimit(1)
                            Spacer(minLength: 8)
                            Button("处理剩余\(item.remaining)页") {
                                bankCenter.enqueueBuildMaterial(database: database, materialId: item.materialId)
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderless)
                        }
                        Text(item.detail)
                            .font(.caption2).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text("已完成的页不会重复处理，也不会重复入库。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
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
                        Button("暂停") {
                            bankCenter.pauseJob(job.id, database: database)
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                        Button("取消") {
                            bankCenter.cancelJob(job.id, database: database)
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                    }
                    if bankCenter.pausedJobIds.contains(job.id) && !job.isRunning {
                        Button("继续") {
                            bankCenter.retryJob(database: database, job: job)
                        }
                        .font(.caption.weight(.semibold))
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
                    ForEach(filteredQuestions, id: \.id) { question in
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

    /// S24 四类来源筛选（旧数据 material 归教辅题）
    private var filteredQuestions: [BankQuestion] {
        guard let sourceFilter else { return questions }
        return questions.filter { QuestionSourceKind.normalized($0.sourceKind) == sourceFilter }
    }

    private var sourceChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                subjectChip("全部来源", selected: sourceFilter == nil) { sourceFilter = nil }
                ForEach(QuestionSourceKind.allCases, id: \.self) { kind in
                    subjectChip(kind.label, selected: sourceFilter == kind) { sourceFilter = kind }
                }
            }
            .padding(.horizontal, 1)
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

                    VerifyBadge(status: question.verifyStatusEnum)
                    Text(QuestionSourceKind.normalized(question.sourceKind).label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if ExplanationCore.state(explanation: question.explanationText, answer: question.correctAnswer) == .pending {
                        Text("详解待生成")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                    if !question.questionType.isEmpty {
                        Text(question.questionType)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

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

                    VerifyBadge(status: entry.verifyStatusEnum)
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
            return "来源：\(question.sourceMaterialTitle) 第\(question.sourcePageIndex + 1)页"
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
        questions = database.fetchBankQuestions(subject: selectedSubject, searchText: searchText, verifyStatus: verifyFilter)
        knowledge = database.fetchKnowledgeBase(subject: selectedSubject, searchText: searchText, verifyStatus: verifyFilter)
        stats = bankCenter.bankStats(database: database)
        unbuiltCount = bankCenter.unbuiltMaterialCount(database: database)
        pendingCounts = KnowledgeTree.pendingCounts(database: database)
        remainingSummaries = bankCenter.remainingPageSummaries(database: database)
        explanationCounts = bankCenter.explanationStats(database: database)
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
    // 阶段2·一键校正全字段
    @State private var draftSubject: Subject = .math
    @State private var draftType = ""
    @State private var draftDifficulty = 3
    @State private var draftErrorReason = ""
    @State private var draftKnowledgeText = ""
    @State private var draftPrimaryNodeId = ""
    @State private var draftSecondaryNodeIds: [String] = []
    @State private var draftPitfalls = ""
    @State private var showSecondaryPicker = false

    init(question: BankQuestion) {
        _question = State(initialValue: question)
    }

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard
                    if editing {
                        classificationCard
                    }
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
        .sheet(isPresented: $showSecondaryPicker) {
            SecondaryNodePickerView(subject: draftSubject, secondaryNodeIds: $draftSecondaryNodeIds)
                .environmentObject(database)
        }
    }

    private var classificationCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("分类校正（保存后标已纠错并记纠偏）")
                Picker("科目", selection: $draftSubject) {
                    ForEach(Subject.allCases, id: \.self) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                Picker("题型", selection: $draftType) {
                    Text("未定").tag("")
                    ForEach(QuestionTypeOptions.all, id: \.self) { item in
                        Text(item).tag(item)
                    }
                }
                Stepper("难度 \(draftDifficulty) 星", value: $draftDifficulty, in: 1...5)
                Picker("错因", selection: $draftErrorReason) {
                    Text("未定").tag("")
                    ForEach(ErrorReason.allCases, id: \.rawValue) { item in
                        Text(item.rawValue).tag(item.rawValue)
                    }
                }
                TextField("知识点（逗号分隔）", text: $draftKnowledgeText)
                    .textFieldStyle(.roundedBorder)
                PrimaryNodePicker(subject: draftSubject, primaryNodeId: $draftPrimaryNodeId)
                Button {
                    showSecondaryPicker = true
                } label: {
                    HStack {
                        Text("次考点（最多3个）")
                        Spacer()
                        Text(draftSecondaryNodeIds.isEmpty ? "未选" : "已选 \(draftSecondaryNodeIds.count) 个")
                            .foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("易错点提示").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $draftPitfalls)
                        .frame(minHeight: 50)
                        .scrollContentBackground(.hidden)
                }
            }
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

                HStack(spacing: 8) {
                    VerifyBadge(status: question.verifyStatusEnum)
                    if !question.questionType.isEmpty {
                        Text(question.questionType).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if question.verifyStatusEnum == .pending {
                        Button("确认无误") {
                            ContentTrustActions.confirmBankQuestion(database: database, questionId: question.id)
                            question.verifyStatus = VerifyStatus.confirmed.rawValue
                            message = "已确认，计入掌握度统计。"
                        }
                        .font(.caption)
                        .buttonStyle(.borderedProminent)
                    }
                    Button("一键校正") {
                        loadDrafts()
                        editing = true
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                }
                Text(KnowledgeTree.pathText(database: database, nodeId: question.primaryNodeId))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !question.pitfallsText.isEmpty {
                    Text("易错点：\(question.pitfallsText)")
                        .font(.caption)
                        .foregroundStyle(.orange)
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
        draftSubject = question.subject
        draftType = question.questionType
        draftDifficulty = min(5, max(1, question.difficulty))
        draftErrorReason = question.errorReasonRaw
        draftKnowledgeText = question.knowledgePoints.joined(separator: "，")
        draftPrimaryNodeId = question.primaryNodeId
        draftSecondaryNodeIds = question.secondaryNodeIds
        draftPitfalls = question.pitfallsText
    }

    private func save() {
        let old = question
        question.questionText = draftQuestionText
        question.correctAnswer = draftAnswer
        question.explanationText = draftExplanation
        question.methodsText = draftMethods
        question.subjectRaw = draftSubject.rawValue
        question.questionType = draftType
        question.difficulty = draftDifficulty
        question.errorReasonRaw = draftErrorReason
        question.knowledgePoints = draftKnowledgeText
            .components(separatedBy: CharacterSet(charactersIn: ",，、;； "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        question.primaryNodeId = draftPrimaryNodeId
        question.secondaryNodeIds = draftSecondaryNodeIds.filter { $0 != draftPrimaryNodeId }
        question.classifyState = draftPrimaryNodeId.isEmpty ? "待归类" : "已归类"
        question.pitfallsText = draftPitfalls
        question.updatedAt = Date()

        // 阶段2：校正记纠偏 + 标已纠错
        let pairs: [(field: String, old: String, new: String)] = [
            ("科目", old.subjectRaw, question.subjectRaw),
            ("知识点", old.knowledgePoints.joined(separator: "、"), question.knowledgePoints.joined(separator: "、")),
            ("错因", old.errorReasonRaw, question.errorReasonRaw),
            ("题型", old.questionType, question.questionType),
            ("难度", "\(old.difficulty)", "\(question.difficulty)"),
            ("主考点", old.primaryNodeId, question.primaryNodeId),
            ("题干", old.questionText, question.questionText),
            ("答案", old.correctAnswer, question.correctAnswer),
            ("解析", old.explanationText, question.explanationText)
        ].filter { $0.old != $0.new }
        if !pairs.isEmpty {
            question.verifyStatus = VerifyStatus.corrected.rawValue
        }

        _ = try? database.agentWrite { db in
            try question.update(db)
        }
        for pair in pairs {
            KnowledgeTree.recordCorrection(
                database: database, entityKind: "bank", entityId: question.id,
                field: pair.field, oldValue: pair.old, newValue: pair.new,
                questionSummary: question.questionText, subjectRaw: question.subjectRaw)
        }
        database.bumpDataVersion()

        editing = false
        message = pairs.isEmpty ? "已保存校对内容。" : "已保存校正，标为已纠错并记入纠偏案例。"
    }
}

struct KnowledgeBaseDetailView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    @State private var entry: KnowledgeBaseEntry
    @State private var related: [BankQuestion] = []
    @State private var editing = false
    @State private var draftTitle = ""
    @State private var draftContent = ""
    @State private var draftUnit = ""
    @State private var draftSection = ""
    @State private var draftKnowledgeText = ""
    @State private var draftMappedNodeId = ""
    @State private var message = ""

    init(entry: KnowledgeBaseEntry) {
        _entry = State(initialValue: entry)
    }

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard
                    if editing {
                        editCard
                    }
                    contentCard
                    knowledgeCard
                    sourceCard
                    relatedCard
                    if !message.isEmpty {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle("知识条目")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if editing {
                    HStack {
                        Button("取消") { editing = false }
                        Button("保存") { saveKnowledge() }
                    }
                } else {
                    Button("校正") {
                        loadKnowledgeDrafts()
                        editing = true
                    }
                }
            }
        }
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
                HStack(spacing: 8) {
                    VerifyBadge(status: entry.verifyStatusEnum)
                    Spacer()
                    if entry.verifyStatusEnum == .pending {
                        Button("确认无误") {
                            ContentTrustActions.confirmKnowledge(database: database, entryId: entry.id)
                            entry.verifyStatus = VerifyStatus.confirmed.rawValue
                            message = "已确认。"
                        }
                        .font(.caption)
                        .buttonStyle(.borderedProminent)
                    }
                }
                Text("课标映射：" + KnowledgeTree.pathText(database: database, nodeId: entry.mappedNodeId))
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

    private var editCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 12) {
                Text("校正（保存后标已纠错并记纠偏）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("标题", text: $draftTitle)
                    .textFieldStyle(.roundedBorder)
                TextField("单元", text: $draftUnit)
                    .textFieldStyle(.roundedBorder)
                TextField("小结", text: $draftSection)
                    .textFieldStyle(.roundedBorder)
                TextField("知识点（逗号分隔）", text: $draftKnowledgeText)
                    .textFieldStyle(.roundedBorder)
                PrimaryNodePicker(subject: entry.subject, primaryNodeId: $draftMappedNodeId)
                VStack(alignment: .leading, spacing: 4) {
                    Text("内容").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $draftContent)
                        .frame(minHeight: 120)
                        .scrollContentBackground(.hidden)
                }
            }
        }
    }

    private func loadKnowledgeDrafts() {
        draftTitle = entry.title
        draftContent = entry.content
        draftUnit = entry.unit
        draftSection = entry.section
        draftKnowledgeText = entry.knowledgePoints.joined(separator: "，")
        draftMappedNodeId = entry.mappedNodeId
    }

    private func saveKnowledge() {
        let old = entry
        entry.title = draftTitle
        entry.content = draftContent
        entry.unit = draftUnit
        entry.section = draftSection
        entry.knowledgePoints = draftKnowledgeText
            .components(separatedBy: CharacterSet(charactersIn: ",，、;； "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        entry.mappedNodeId = draftMappedNodeId
        entry.updatedAt = Date()
        let pairs: [(field: String, old: String, new: String)] = [
            ("知识点", old.knowledgePoints.joined(separator: "、"), entry.knowledgePoints.joined(separator: "、")),
            ("主考点", old.mappedNodeId, entry.mappedNodeId),
            ("题干", old.title, entry.title),
            ("解析", old.content, entry.content)
        ].filter { $0.old != $0.new }
        if !pairs.isEmpty {
            entry.verifyStatus = VerifyStatus.corrected.rawValue
        }
        _ = try? database.agentWrite { db in
            try entry.update(db)
        }
        for pair in pairs {
            KnowledgeTree.recordCorrection(
                database: database, entityKind: "knowledge", entityId: entry.id,
                field: pair.field, oldValue: pair.old, newValue: pair.new,
                questionSummary: entry.title, subjectRaw: entry.subjectRaw)
        }
        database.bumpDataVersion()
        editing = false
        message = pairs.isEmpty ? "已保存。" : "已保存校正，标为已纠错并记入纠偏案例。"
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


/// S23 逐页知识地图：每页状态全覆盖，点击知识点行回到对应页（页码展示）。
struct PageMapView: View {
    let materialId: String
    let materialTitle: String
    @EnvironmentObject private var database: AppDatabase
    @State private var records: [AgentPageIndex] = []
    @State private var pageCount = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(coverageText)
                    .font(.subheadline.weight(.semibold))
                if records.isEmpty {
                    Text("这份资料还没整理出逐页知识地图。导入后 Agent 整理完成会自动生成；也可以回资料页重新整理。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(records, id: \.id) { record in
                    GlassCard(radius: 14, padding: 12, level: .thin) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text("第\(record.pageIndex + 1)页")
                                    .font(.subheadline.weight(.semibold))
                                Text(statusLabel(record.mapStatus))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(statusColor(record.mapStatus))
                                Spacer()
                            }
                            if record.knowledgePoints.isEmpty {
                                Text(record.mapStatus == PageMapStatus.missing.rawValue
                                     ? "这一页还没处理，重新整理资料后会补上。"
                                     : "无学习知识点（目录/版权页等）")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(record.knowledgePoints, id: \.self) { point in
                                    Text("· \(point)（第\(record.pageIndex + 1)页）")
                                        .font(.caption)
                                }
                            }
                            if !record.summary.isEmpty {
                                Text(record.summary)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .navigationTitle("逐页知识地图")
        .navigationBarTitleDisplayMode(.inline)
        .task { reload() }
    }

    private var coverageText: String {
        let kept = records.filter { !$0.mapStatus.isEmpty }.map {
            PageMapKept(pageIndex: $0.pageIndex, knowledgePoints: $0.knowledgePoints,
                        summary: $0.summary, examples: $0.examplesText,
                        status: PageMapStatus(rawValue: $0.mapStatus) ?? .missing)
        }
        let indexes = pageCount > 0 ? Array(0..<pageCount) : records.map(\.pageIndex)
        return materialTitle + " · " + PageMapCore.coverageText(validIndexes: indexes, kept: kept)
    }

    private func statusLabel(_ raw: String) -> String {
        switch PageMapStatus(rawValue: raw) {
        case .done: return "有知识点"
        case .empty: return "无知识点"
        case .missing: return "未处理"
        case nil: return "旧数据未标注"
        }
    }

    private func statusColor(_ raw: String) -> Color {
        switch PageMapStatus(rawValue: raw) {
        case .done: return .green
        case .empty: return .secondary
        case .missing, nil: return .orange
        }
    }

    private func reload() {
        pageCount = database.fetchPages(materialId: materialId).count
        records = database.fetchPageMap(materialId: materialId)
    }
}
