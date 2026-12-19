import SwiftUI

struct ContentView: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var database: AppDatabase
    @State private var selectedTab = 0
    @State private var dueBadge = 0
    @State private var librarySubject: Subject? = nil
    @State private var mistakeFilter: MistakeFilter = .all

    var body: some View {
        TabView(selection: $selectedTab) {
            TodayView(
                onOpenLibrary: { subject in
                    librarySubject = subject
                    selectedTab = 2
                },
                onOpenMistakes: { filter in
                    mistakeFilter = filter
                    selectedTab = 3
                }
            )
            .tabItem {
                Label("今天", systemImage: "house.fill")
            }
            .badge(dueBadge)
            .tag(0)

            AskAIView()
                .tabItem {
                    Label("问AI", systemImage: "sparkles")
                }
                .tag(1)

            LibraryView(selectedSubject: $librarySubject)
                .tabItem {
                    Label("资料", systemImage: "books.vertical")
                }
                .tag(2)

            MistakesView(filter: $mistakeFilter)
                .tabItem {
                    Label("错题", systemImage: "checklist")
                }
                .tag(3)
        }
        .tint(AppTheme.accent(colorScheme))
        .sensoryFeedback(.selection, trigger: selectedTab)
        .onAppear { dueBadge = database.todayStats().dueCount }
        .onChange(of: database.dataVersion) { _, _ in
            dueBadge = database.todayStats().dueCount
        }
        .onReceive(NotificationCenter.default.publisher(for: .openTodayTab)) { _ in
            selectedTab = 0
            dueBadge = database.todayStats().dueCount
        }
    }
}

struct TodayView: View {
    let onOpenLibrary: (Subject) -> Void
    let onOpenMistakes: (MistakeFilter) -> Void

    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    @AppStorage(ReviewSettingsKeys.dailyLimit) private var dailyLimit = 10
    @AppStorage(ReviewSettingsKeys.dailyMinutes) private var dailyMinutes = 30

    @State private var stats = TodayStats()
    @State private var materialCounts: [String: Int] = [:]
    @State private var mistakeCounts: [String: Int] = [:]
    @State private var dueBySubject: [String: Int] = [:]
    @State private var streak = 0
    @State private var nextReviewDate: Date? = nil
    @State private var recentMistakes: [Mistake] = []
    @State private var showDailyReview = false
    @State private var hasSavedSession = false
    @State private var cardCount = 0
    @State private var weakPoints: [KnowledgePointStat] = []
    @State private var overdue = OverdueSummary()
    @State private var goalSummaryText = "设定目标生成每日会话"
    @State private var examSummaryText = "倒排考前复习清单"

    private var todayString: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return formatter.string(from: Date())
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if let error = database.setupError, !error.isEmpty {
                            GlassCard(radius: 16, padding: 16, level: .thin) {
                                Text(error)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }

                        Text(todayString)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        AgentBriefingCard()
                        AgentStatusCard()

                        if overdue.overdue > 0 {
                            GlassCard(radius: 18, padding: 14, level: .regular) {
                                HStack(spacing: 10) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("有 \(overdue.overdue) 道复习已逾期")
                                            .font(.headline)
                                        Text("加上今天到期的共 \(overdue.overdue + overdue.dueToday) 道。先清逾期，再学新的。")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("\(overdue.overdue)")
                                        .font(.title3.weight(.bold))
                                        .foregroundStyle(.orange)
                                        .monospacedDigit()
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }

                        if BackupReminder.needsReminder(hasData: stats.materialTotal + stats.mistakeTotal + cardCount > 0) {
                            NavigationLink {
                                SettingsView()
                            } label: {
                                GlassCard(radius: 18, padding: 14, level: .regular) {
                                    HStack(spacing: 10) {
                                        Image(systemName: "externaldrive.badge.exclamationmark")
                                            .foregroundStyle(.orange)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("该备份了")
                                                .font(.headline).foregroundStyle(.primary)
                                            Text(BackupReminder.reminderText)
                                                .font(.caption).foregroundStyle(.secondary)
                                                .multilineTextAlignment(.leading)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        NavigationLink {
                            BlindTestView()
                        } label: {
                            GlassCard(radius: 18, padding: 14, level: .regular) {
                                HStack(spacing: 10) {
                                    Image(systemName: "checklist.checked")
                                        .foregroundStyle(AppTheme.accent(colorScheme))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("盲测工具").font(.headline).foregroundStyle(.primary)
                                        Text("真实错题先测30道：识别/分类/错因/解析四项记对错")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)

                        NavigationLink {
                            AgentBankView()
                        } label: {
                            GlassCard(radius: 18, padding: 14, level: .regular) {
                                HStack(spacing: 10) {
                                    Image(systemName: "tray.full.fill")
                                        .foregroundStyle(AppTheme.accent(colorScheme))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Agent 题库 + 知识库").font(.headline).foregroundStyle(.primary)
                                        Text("错题、教辅例题、卷子题全汇总，知识按单元小结整理")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)

                        GlassCard(
                            radius: 28,
                            padding: 20,
                            level: .hero,
                            glow: AppTheme.accent(colorScheme)
                        ) {
                            VStack(alignment: .leading, spacing: 14) {
                                Text("今日复习")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)

                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text("\(stats.dueCount)")
                                        .font(.system(size: 56, weight: .bold, design: .rounded))
                                        .monospacedDigit()

                                    Text("项待复习（错题+知识点）")
                                        .font(.title3.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }

                                if overdue.overdue > 0 {
                                    Text("其中 \(overdue.overdue) 道已逾期，今天到期 \(overdue.dueToday) 道")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.orange)
                                }

                                Text("今日已复习 \(stats.reviewedTodayCount) 道 · 连续复习 \(streak) 天")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)

                                if stats.dueCount == 0 && stats.mistakeTotal == 0 {
                                    Text("还没有错题，录入后这里会按间隔排好复习。")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                } else if stats.dueCount == 0 {
                                    Text(nextReviewText)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                } else if stats.dueCount > max(1, dailyLimit) {
                                    Text("今天先复习 \(max(1, dailyLimit)) 项（按科目均衡、约 \(max(5, dailyMinutes)) 分钟上限），其余顺延，可在设置里调整。")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }

                                Button {
                                    showDailyReview = true
                                } label: {
                                    Text(hasSavedSession ? "继续今日复习" : "开始今日复习")
                                        .font(.headline)
                                        .foregroundStyle(.white)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 54)
                                        .background(AppTheme.accent(colorScheme))
                                        .clipShape(RoundedRectangle(cornerRadius: 16))
                                }
                                .buttonStyle(PressableButtonStyle())
                                // S05 有未完会话时即使到期数为 0 也能继续（最后一项已评、强退未进总结页）
                                .disabled(stats.dueCount == 0 && !hasSavedSession)
                                .opacity(stats.dueCount == 0 && !hasSavedSession ? 0.45 : 1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        HStack(spacing: 10) {
                            statCard(title: "错题总数", value: stats.mistakeTotal)

                            Button {
                                onOpenMistakes(.notMastered)
                            } label: {
                                statCard(title: "未掌握", value: stats.notMasteredCount)
                            }
                            .buttonStyle(.plain)

                            statCard(title: "资料", value: stats.materialTotal)
                        }

                        HStack(spacing: 10) {
                            NavigationLink {
                                KnowledgeCardsView()
                            } label: {
                                GlassCard(radius: 18, padding: 14, level: .regular) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Image(systemName: "rectangle.stack")
                                            .font(.title3)
                                            .foregroundStyle(AppTheme.accent(colorScheme))
                                        Text("知识卡")
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text(cardCount > 0 ? "\(cardCount) 张 · 翻卡自测" : "把要点做成卡片")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                KnowledgePointsView()
                            } label: {
                                GlassCard(radius: 18, padding: 14, level: .regular) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Image(systemName: "target")
                                            .font(.title3)
                                            .foregroundStyle(AppTheme.accent(colorScheme))
                                        Text("薄弱点")
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text(weakPoints.first.map { "最弱：\($0.name)" } ?? "知识点自动汇总")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                        }

                        HStack(spacing: 10) {
                            NavigationLink {
                                GoalsView()
                            } label: {
                                GlassCard(radius: 18, padding: 14, level: .regular) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Image(systemName: "flag.checkered")
                                            .font(.title3)
                                            .foregroundStyle(AppTheme.accent(colorScheme))
                                        Text("学习目标")
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text(goalSummaryText)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                ExamsView()
                            } label: {
                                GlassCard(radius: 18, padding: 14, level: .regular) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Image(systemName: "calendar.badge.clock")
                                            .font(.title3)
                                            .foregroundStyle(AppTheme.accent(colorScheme))
                                        Text("考前清单")
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text(examSummaryText)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)

                            NavigationLink {
                                CourseCenterView()
                            } label: {
                                GlassCard(radius: 18, padding: 14, level: .regular) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Image(systemName: "play.rectangle.on.rectangle")
                                            .font(.title3)
                                            .foregroundStyle(AppTheme.accent(colorScheme))
                                        Text("网课")
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text("按薄弱点推荐主题")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .buttonStyle(.plain)
                        }

                        if stats.dueCount > 0 {
                            Text("待复习分布")
                                .font(.title3.weight(.semibold))
                                .padding(.top, 2)

                            GlassCard(radius: 20, padding: 16, level: .regular) {
                                VStack(spacing: 10) {
                                    ForEach(Subject.allCases, id: \.rawValue) { subject in
                                        let count = dueBySubject[subject.rawValue] ?? 0
                                        HStack(spacing: 10) {
                                            Circle()
                                                .fill(AppTheme.subjectColor(subject, colorScheme))
                                                .frame(width: 9, height: 9)
                                            Text(subject.rawValue)
                                                .font(.subheadline)
                                            Spacer()
                                            Text(count > 0 ? "\(count) 道" : "—")
                                                .font(.subheadline.monospacedDigit())
                                                .foregroundStyle(count > 0 ? .primary : .secondary)
                                        }
                                        .opacity(count > 0 ? 1 : 0.45)
                                    }
                                }
                            }
                        }

                        if !recentMistakes.isEmpty {
                            Text("最近错题")
                                .font(.title3.weight(.semibold))
                                .padding(.top, 2)

                            VStack(spacing: 10) {
                                ForEach(recentMistakes) { mistake in
                                    NavigationLink {
                                        MistakeDetailView(mistakeId: mistake.id, initialMistake: mistake)
                                    } label: {
                                        GlassCard(radius: 16, padding: 14, level: .thin) {
                                            HStack(spacing: 10) {
                                                SubjectIconContainer(subject: mistake.subject, size: 36)
                                                VStack(alignment: .leading, spacing: 3) {
                                                    Text(recentMistakeTitle(mistake))
                                                        .font(.subheadline.weight(.medium))
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(1)
                                                    Text("\(mistake.subject.rawValue) · \(mistake.masteryRaw) · 下次 \(monthDayText(mistake.nextReviewDate))")
                                                        .font(.caption)
                                                        .foregroundStyle(.secondary)
                                                }
                                                Spacer(minLength: 0)
                                                Image(systemName: "chevron.right")
                                                    .font(.caption.weight(.semibold))
                                                    .foregroundStyle(.tertiary)
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        Text("六科快捷")
                            .font(.title3.weight(.semibold))
                            .padding(.top, 2)

                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 12),
                                GridItem(.flexible(), spacing: 12)
                            ],
                            spacing: 12
                        ) {
                            ForEach(Array(Subject.allCases.enumerated()), id: \.element.rawValue) { item in
                                subjectCard(item.element, index: item.offset)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 96)
                }
            }
            .navigationTitle("今天")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        AISettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("AI 接口设置")
                }
            }
            .onAppear {
                reload()
            }
            .onChange(of: database.dataVersion) { _, _ in
                reload()
            }
            .fullScreenCover(isPresented: $showDailyReview) {
                DailyReviewView()
                    .environmentObject(database)
            }
        }
    }

    private var nextReviewText: String {
        if let nextReviewDate {
            return "今天已完成，下次复习在 \(monthDayText(nextReviewDate))。"
        }
        return "今天已完成，暂无排队的复习。"
    }

    private func monthDayText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        return formatter.string(from: date)
    }

    private func recentMistakeTitle(_ mistake: Mistake) -> String {
        let text = mistake.questionText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            return String(text.prefix(40))
        }
        if !mistake.chapter.isEmpty {
            return mistake.chapter
        }
        return "\(mistake.subject.rawValue)错题"
    }

    private func statCard(title: String, value: Int) -> some View {
        GlassCard(radius: 16, padding: 12, level: .thin) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(value)")
                    .font(.system(.title3, design: .rounded, weight: .semibold))
                    .monospacedDigit()

                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
    }

    private func subjectCard(_ subject: Subject, index: Int) -> some View {
        let color = AppTheme.subjectColor(subject, colorScheme)
        let materials = materialCounts[subject.rawValue] ?? 0
        let mistakes = mistakeCounts[subject.rawValue] ?? 0

        return Button {
            onOpenLibrary(subject)
        } label: {
            GlassCard(radius: 20, padding: 16, level: .regular, glow: color) {
                HStack(alignment: .center, spacing: 12) {
                    SubjectIconContainer(subject: subject, size: 44)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(subject.rawValue)
                            .font(.headline)

                        Text("\(materials) 份资料 · \(mistakes) 道错题")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay(alignment: .top) {
                Capsule()
                    .fill(color)
                    .frame(height: 3)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
        }
        .buttonStyle(.plain)
        .staggeredEntrance(index: index)
    }

    private func reload() {
        stats = database.todayStats()
        overdue = CatchUpService.overdueSummary(database: database)
        materialCounts = database.subjectMaterialCounts()
        mistakeCounts = database.subjectMistakeCounts()
        dueBySubject = database.dueCountsBySubject()
        streak = database.streakDays()
        nextReviewDate = database.nextUpcomingReviewDate()
        recentMistakes = database.recentMistakes(limit: 3)
        if let summary = database.activeGoalSummary() {
            goalSummaryText = "\(summary.goal.title) · 今日 \(summary.progress.todayDone)/\(summary.progress.todayTotal)"
        } else {
            goalSummaryText = "设定目标生成每日会话"
        }
        if let exam = database.upcomingExam() {
            let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()), to: Calendar.current.startOfDay(for: exam.examDate)).day ?? 0
            examSummaryText = days <= 0 ? "\(exam.title) · 就是今天" : "\(exam.title) · 还有 \(days) 天"
        } else {
            examSummaryText = "倒排考前复习清单"
        }
        cardCount = database.fetchKnowledgeCards(subject: nil, searchText: "").count
        weakPoints = Array(database.knowledgePointStats(subject: nil).filter { $0.notMasteredCount > 0 }.prefix(3))

        let defaults = UserDefaults.standard
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let ids = defaults.stringArray(forKey: "review.session.ids") ?? []
        let savedIndex = defaults.integer(forKey: "review.session.index")
        hasSavedSession = defaults.string(forKey: "review.session.date") == formatter.string(from: Date())
            && !ids.isEmpty && savedIndex < ids.count
    }
}

struct LibraryView: View {
    @Binding var selectedSubject: Subject?
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    @State private var searchText: String = ""
    @State private var materials: [Material] = []
    @State private var counts: [String: Int] = [:]
    @State private var pageCounts: [String: Int] = [:]
    @State private var importSource: MaterialImportSource?
    @State private var pendingFileURL: URL?
    @State private var showSemanticSearch = false
    // 阶段3·资料浏览筛选：书名/章节/来源（科目宫格与搜索已有）
    @State private var bookFilter: String?
    @State private var chapterFilter: String?
    @State private var sourceFilter: String?
    @State private var pageHits: [AppDatabase.PageSearchHit] = []
    @State private var bookOptions: [String] = []
    @State private var chapterOptions: [String] = []
    @State private var sourceOptions: [String] = []

    private var hasBrowseFilter: Bool {
        bookFilter != nil || chapterFilter != nil || sourceFilter != nil
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        LazyVGrid(
                            columns: [
                                GridItem(.flexible(), spacing: 12),
                                GridItem(.flexible(), spacing: 12)
                            ],
                            spacing: 12
                        ) {
                            ForEach(Array(Subject.allCases.enumerated()), id: \.offset) { index, subject in
                                subjectCell(subject)
                                    .staggeredEntrance(index: index)
                            }
                        }

                        browseFilterRow

                        HStack(alignment: .firstTextBaseline) {
                            Text(
                                isSearching
                                ? "搜索结果"
                                : (selectedSubject.map { "\($0.rawValue)资料" } ?? "最近资料")
                            )
                            .font(.title3.weight(.semibold))

                            Spacer()

                            if selectedSubject != nil {
                                Button("查看全部") {
                                    withAnimation(AppTheme.standardSpring) {
                                        selectedSubject = nil
                                    }
                                }
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AppTheme.accent(colorScheme))
                            }
                        }

                        if isSearching && !pageHits.isEmpty {
                            Text("原文命中 \(pageHits.count) 页（点开直达原页）")
                                .font(.subheadline.weight(.semibold))
                            ForEach(pageHits) { hit in
                                NavigationLink {
                                    MaterialDetailView(materialId: hit.material.id,
                                                       initialMaterial: hit.material,
                                                       initialPageIndex: hit.pageIndex)
                                } label: {
                                    pageHitRow(hit)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if materials.isEmpty {
                            EmptyStateView(
                                icon: isSearching ? "magnifyingglass" : "books.vertical",
                                title: (isSearching || hasBrowseFilter) ? "没找到符合条件的资料" : "还没有资料",
                                message: (isSearching || hasBrowseFilter)
                                    ? "换个关键词，或清掉书名/章节/来源筛选试试"
                                    : "点右上角 + 扫描、从相册或文件导入教辅，识别文字可校对搜索。",
                                actionTitle: isSearching ? nil : "扫描导入",
                                action: isSearching ? nil : { importSource = .scan }
                            )
                        } else {
                            ForEach(Array(materials.enumerated()), id: \.element.id) { index, material in
                                NavigationLink {
                                    MaterialDetailView(materialId: material.id, initialMaterial: material)
                                } label: {
                                    materialRow(material)
                                }
                                .buttonStyle(.plain)
                                .staggeredEntrance(index: index)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 96)
                }
            }
            .navigationTitle("资料")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showSemanticSearch = true
                    } label: {
                        Image(systemName: "sparkle.magnifyingglass")
                    }
                    .accessibilityLabel("语义检索")

                    Menu {
                        Button { importSource = .scan } label: { Label("扫描文档", systemImage: "doc.viewfinder") }
                        Button { importSource = .photos } label: { Label("从相册导入", systemImage: "photo.on.rectangle") }
                        Button { importSource = .file } label: { Label("从文件导入 PDF/图片", systemImage: "folder") }
                        Button { importSource = .link } label: { Label("保存网课链接", systemImage: "link") }
                    } label: {
                        Image(systemName: "plus.circle.fill").font(.title3)
                    }
                }
            }
            .sheet(isPresented: $showSemanticSearch) {
                SemanticSearchView()
                    .environmentObject(database)
            }
            .sheet(item: $importSource) { source in
                MaterialImportView(source: source, defaultSubject: selectedSubject, presetFileURL: pendingFileURL) {
                    pendingFileURL = nil
                    reload()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .pendingImportFile)) { note in
                if let url = note.object as? URL {
                    pendingFileURL = url
                    importSource = .file
                }
            }
            .searchable(text: $searchText, prompt: "搜索标题、章节或页文字")
            .onAppear {
                reload()
            }
            .onChange(of: database.dataVersion) { _, _ in
                reload()
            }
            .onChange(of: selectedSubject) { _, _ in
                reload()
            }
            .onChange(of: searchText) { _, _ in
                reload()
            }
        }
    }

    private var browseFilterRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    browseFilterMenu(title: "书名", options: bookOptions, selection: $bookFilter)
                    browseFilterMenu(title: "章节", options: chapterOptions, selection: $chapterFilter)
                    browseFilterMenu(title: "来源", options: sourceOptions, selection: $sourceFilter)
                    if hasBrowseFilter {
                        Button("清除筛选") {
                            bookFilter = nil
                            chapterFilter = nil
                            sourceFilter = nil
                            reload()
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(AppTheme.accent(colorScheme))
                    }
                }
            }
            if hasBrowseFilter {
                Text("筛选中：\([bookFilter, chapterFilter, sourceFilter].compactMap { $0 }.joined(separator: " · "))，共 \(materials.count) 份")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func browseFilterMenu(title: String, options: [String],
                                  selection: Binding<String?>) -> some View {
        Menu {
            Button {
                selection.wrappedValue = nil
                reload()
            } label: {
                if selection.wrappedValue == nil {
                    Label("全部\(title)", systemImage: "checkmark")
                } else {
                    Text("全部\(title)")
                }
            }
            Divider()
            ForEach(options, id: \.self) { option in
                Button {
                    selection.wrappedValue = option
                    reload()
                } label: {
                    if selection.wrappedValue == option {
                        Label(option, systemImage: "checkmark")
                    } else {
                        Text(option)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(selection.wrappedValue.map { "\(title)：\($0)" } ?? title)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(selection.wrappedValue == nil ? Color.primary : Color.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                selection.wrappedValue == nil
                    ? AnyShapeStyle(.ultraThinMaterial)
                    : AnyShapeStyle(AppTheme.accent(colorScheme)),
                in: Capsule()
            )
        }
        .disabled(options.isEmpty)
        .opacity(options.isEmpty ? 0.45 : 1)
    }

    private func subjectCell(_ subject: Subject) -> some View {
        let isSelected = selectedSubject == subject

        return Button {
            withAnimation(AppTheme.standardSpring) {
                selectedSubject = isSelected ? nil : subject
            }
        } label: {
            GlassCard(
                radius: 20,
                padding: 16,
                level: .regular,
                glow: AppTheme.subjectColor(subject, colorScheme)
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Capsule()
                            .fill(AppTheme.subjectColor(subject, colorScheme))
                            .frame(width: 28, height: 3)
                        Spacer()
                    }

                    HStack(alignment: .center) {
                        SubjectIconContainer(subject: subject, size: 44)
                        Spacer(minLength: 8)
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(AppTheme.subjectColor(subject, colorScheme))
                        }
                    }

                    Text(subject.rawValue)
                        .font(.headline)
                        .lineLimit(1)

                    Text("\(counts[subject.rawValue] ?? 0) 份资料")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(
                        isSelected ? AppTheme.subjectColor(subject, colorScheme) : Color.clear,
                        lineWidth: 2
                    )
            }
        }
        .buttonStyle(.plain)
    }

    private func pageHitRow(_ hit: AppDatabase.PageSearchHit) -> some View {
        GlassCard(radius: 16, padding: 14, level: .thin,
                  glow: AppTheme.subjectColor(hit.material.subject, colorScheme)) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    SubjectBadge(subject: hit.material.subject)
                    Text(blankText(hit.material.title, fallback: "未命名资料"))
                        .font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text("第 \(hit.pageIndex + 1) 页")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                highlightedSnippet(hit.bodyText)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
    }

    /// S22 高亮片段：高亮段与原文逐字一致（BankBuildCore.snippetSegments）
    private func highlightedSnippet(_ body: String) -> Text {
        BankBuildCore.snippetSegments(text: body, query: searchText.trimmingCharacters(in: .whitespacesAndNewlines))
            .reduce(Text("")) { acc, seg in
                acc + (seg.highlighted
                    ? Text(seg.text).bold().foregroundColor(AppTheme.accent(colorScheme))
                    : Text(seg.text))
            }
    }

    private func materialRow(_ material: Material) -> some View {
        GlassCard(
            radius: 16,
            padding: 14,
            level: .thin,
            glow: AppTheme.subjectColor(material.subject, colorScheme)
        ) {
            HStack(spacing: 12) {
                SubjectIconContainer(subject: material.subject, size: 40)

                VStack(alignment: .leading, spacing: 4) {
                    Text(blankText(material.title, fallback: "未命名资料"))
                        .font(.headline)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        SubjectBadge(subject: material.subject)

                        Text(materialMeta(material))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Text("\(pageCounts[material.id] ?? 0) 页")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func materialMeta(_ material: Material) -> String {
        let base: [String] = [material.grade, material.chapter, material.sourceType]
        let tagLabels: [String] = material.tags.map { "#\($0)" }
        let parts: [String] = base + tagLabels
        return parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "·")
    }

    private func reload() {
        let fetchedMaterials = database.fetchMaterials(
            subject: selectedSubject,
            searchText: searchText
        ).filter { material in
            (bookFilter == nil || material.title == bookFilter) &&
            (chapterFilter == nil || material.chapter == chapterFilter) &&
            (sourceFilter == nil || material.sourceType == sourceFilter)
        }

        materials = fetchedMaterials
        pageHits = isSearching
            ? database.searchPageHits(subject: selectedSubject, query: searchText)
            : []
        counts = database.subjectMaterialCounts()

        // 筛选选项来自全部资料（不受当前科目/搜索影响），去重排序
        let all = database.fetchMaterials(subject: nil, searchText: "")
        func distinct(_ values: [String]) -> [String] {
            Array(Set(values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty })).sorted()
        }
        bookOptions = distinct(all.map(\.title))
        chapterOptions = distinct(all.map(\.chapter))
        sourceOptions = distinct(all.map(\.sourceType))

        var newPageCounts: [String: Int] = [:]
        for material in fetchedMaterials {
            newPageCounts[material.id] = database.pageCount(materialId: material.id)
        }
        pageCounts = newPageCounts
    }
}

struct MistakesView: View {
    @Binding var filter: MistakeFilter
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    @State private var mistakes: [Mistake] = []
    @State private var searchText = ""
    @State private var reasonFilter: ErrorReason? = nil
    @State private var masteryFilter: MasteryStatus? = nil
    // 阶段2·多维筛选：知识点/题型/难度/来源/日期/核验状态
    @State private var knowledgeFilter: String? = nil
    @State private var knowledgeOptions: [String] = []
    @State private var typeFilter: String? = nil
    @State private var difficultyFilter: Int? = nil
    @State private var sourceFilter: String? = nil
    @State private var dateFilter: String? = nil
    @State private var verifyFilter: VerifyStatus? = nil
    @State private var showUnmatchedOnly = false
    // S09：分类状态/变式/错因待确认维度 + 筛选计数
    @State private var classifyFilter: String? = nil
    @State private var variantFilter: String? = nil
    @State private var errorPendingOnly = false
    @State private var totalCount = 0
    @State private var showReclassify = false
    @State private var showEditor = false
    @State private var showExamSplit = false
    @State private var showExport = false
    @State private var showSemanticSearch = false

    var body: some View {
        AnyView(withChanges(withSheets(mistakesRoot)))
    }

    private var mistakesRoot: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        AnyView(mistakeFilterSections)
                        AnyView(mistakeListSection)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 96)
                }
            }
            .navigationTitle("错题")
            .navigationBarTitleDisplayMode(.large)
            .searchable(text: $searchText, prompt: "搜索题目、章节、标签、知识点")
            .toolbar { mistakesToolbar }
        }
    }

    private func withSheets<V: View>(_ view: V) -> AnyView {
        AnyView(
            view
                .sheet(isPresented: $showExamSplit) { ExamSplitView() }
                .sheet(isPresented: $showExport) {
                    ExportCenterView(initialTab: .mistakes).environmentObject(database)
                }
                .sheet(isPresented: $showSemanticSearch) {
                    SemanticSearchView().environmentObject(database)
                }
                .sheet(isPresented: $showEditor) {
                    MistakeEditorView(defaultSubject: defaultSubject) { reload() }
                }
                .sheet(isPresented: $showReclassify) {
                    ReclassifyPreviewView().environmentObject(database)
                }
        )
    }

    private func withChanges<V: View>(_ view: V) -> AnyView {
        AnyView(
            view
                .onAppear { reload() }
                .onChange(of: database.dataVersion) { _, _ in reload() }
                .onChange(of: filter) { _, _ in reload() }
                .onChange(of: searchText) { _, _ in reload() }
                .onChange(of: reasonFilter) { _, _ in reload() }
                .onChange(of: masteryFilter) { _, _ in reload() }
                .onChange(of: knowledgeFilter) { _, _ in reload() }
                .onChange(of: typeFilter) { _, _ in reload() }
                .onChange(of: difficultyFilter) { _, _ in reload() }
                .onChange(of: sourceFilter) { _, _ in reload() }
                .onChange(of: dateFilter) { _, _ in reload() }
                .onChange(of: verifyFilter) { _, _ in reload() }
                .onChange(of: showUnmatchedOnly) { _, _ in reload() }
                .onChange(of: classifyFilter) { _, _ in reload() }
                .onChange(of: variantFilter) { _, _ in reload() }
                .onChange(of: errorPendingOnly) { _, _ in reload() }
                .sensoryFeedback(.selection, trigger: filter)
        )
    }

    @ViewBuilder
    private var mistakeFilterSections: some View {
        AnyView(filterChips)
        AnyView(reasonChips)
        AnyView(masteryChips)
        AnyView(trustChips)
        AnyView(classifyVariantChips)
        AnyView(filterSummaryRow)
        AnyView(typeDifficultyChips)
        AnyView(sourceDateChips)
        if !knowledgeOptions.isEmpty {
            AnyView(knowledgeChips)
        }
    }

    @ViewBuilder
    private var mistakeListSection: some View {
        if mistakes.isEmpty {
            EmptyStateView(
                icon: "checklist",
                title: isFiltering ? "没有符合条件的错题" : "还没有错题",
                message: emptyMessage,
                actionTitle: "录入错题",
                action: { showEditor = true }
            )
            .padding(.top, 32)
        } else {
            ForEach(Array(mistakes.enumerated()), id: \.element.id) { (index: Int, mistake: Mistake) in
                NavigationLink {
                    MistakeDetailView(mistakeId: mistake.id, initialMistake: mistake)
                } label: {
                    if index == 0 {
                        AnyView(heroMistakeCard(mistake))
                    } else {
                        AnyView(compactMistakeCard(mistake))
                    }
                }
                .buttonStyle(.plain)
                .staggeredEntrance(index: index)
            }
        }
    }

    @ToolbarContentBuilder
    private var mistakesToolbar: some ToolbarContent {

                ToolbarItemGroup(placement: .topBarTrailing) {
                    NavigationLink {
                        KnowledgePointsView()
                    } label: {
                        Image(systemName: "target")
                    }
                    .accessibilityLabel("知识点与薄弱点")

                    Button {
                        showExamSplit = true
                    } label: {
                        Image(systemName: "doc.text.magnifyingglass")
                    }
                    .accessibilityLabel("试卷自动切题")

                    Button {
                        showSemanticSearch = true
                    } label: {
                        Image(systemName: "sparkle.magnifyingglass")
                    }
                    .accessibilityLabel("语义检索")

                    Button {
                        showExport = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("导出 PDF")

                    Button {
                        showEditor = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                    .accessibilityLabel("录入错题")
                }
                }

    private var isFiltering: Bool {
        filter != .all || reasonFilter != nil || masteryFilter != nil
            || knowledgeFilter != nil || typeFilter != nil || difficultyFilter != nil
            || sourceFilter != nil || dateFilter != nil || verifyFilter != nil
            || showUnmatchedOnly || classifyFilter != nil || variantFilter != nil
            || errorPendingOnly
            || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var defaultSubject: Subject? {
        if case .subject(let subject) = filter { return subject }
        return nil
    }

    private var filterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(
                    title: "全部",
                    icon: "square.grid.2x2",
                    color: AppTheme.accent(colorScheme),
                    isSelected: filter == .all,
                    action: { setFilter(.all) }
                )

                ForEach(Subject.allCases, id: \.rawValue) { (subject: Subject) in
                    FilterChip(
                        title: subject.rawValue,
                        icon: AppTheme.subjectIcon(subject),
                        color: AppTheme.subjectColor(subject, colorScheme),
                        isSelected: filter == .subject(subject),
                        action: { setFilter(.subject(subject)) }
                    )
                }

                FilterChip(
                    title: "未掌握",
                    icon: "exclamationmark.circle",
                    color: .orange,
                    isSelected: filter == .notMastered,
                    action: { setFilter(.notMastered) }
                )

                FilterChip(
                    title: "待复习",
                    icon: "clock.arrow.circlepath",
                    color: AppTheme.accent(colorScheme),
                    isSelected: filter == .due,
                    action: { setFilter(.due) }
                )
            }
        }
    }

    private var reasonChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(
                    title: "全部错因",
                    icon: "list.bullet",
                    color: AppTheme.accent(colorScheme),
                    isSelected: reasonFilter == nil,
                    action: { reasonFilter = nil }
                )
                ForEach(ErrorReason.allCases, id: \.rawValue) { (reason: ErrorReason) in
                    FilterChip(
                        title: reason.rawValue,
                        icon: "tag",
                        color: .orange,
                        isSelected: reasonFilter == reason,
                        action: { reasonFilter = reasonFilter == reason ? nil : reason }
                    )
                }
            }
        }
    }

    private var masteryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(
                    title: "全部状态",
                    icon: "circle.grid.2x2",
                    color: AppTheme.accent(colorScheme),
                    isSelected: masteryFilter == nil,
                    action: { masteryFilter = nil }
                )
                ForEach(MasteryStatus.allCases, id: \.rawValue) { (status: MasteryStatus) in
                    FilterChip(
                        title: status.rawValue,
                        icon: status == .mastered ? "checkmark.seal" : "arrow.triangle.2.circlepath",
                        color: status == .mastered ? .green : AppTheme.accent(colorScheme),
                        isSelected: masteryFilter == status,
                        action: { masteryFilter = masteryFilter == status ? nil : status }
                    )
                }
            }
        }
    }

    private var trustChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: "全部核验", icon: "seal", color: AppTheme.accent(colorScheme),
                           isSelected: verifyFilter == nil && !showUnmatchedOnly,
                           action: { verifyFilter = nil; showUnmatchedOnly = false })
                ForEach(VerifyStatus.allCases, id: \.rawValue) { (status: VerifyStatus) in
                    FilterChip(title: status.rawValue, icon: "checkmark.seal", color: .orange,
                               isSelected: verifyFilter == status,
                               action: { verifyFilter = verifyFilter == status ? nil : status })
                }
                FilterChip(title: "待归类", icon: "tray", color: .purple,
                           isSelected: showUnmatchedOnly,
                           action: { showUnmatchedOnly.toggle() })
                FilterChip(title: "预览重分类", icon: "wand.and.stars", color: .purple,
                           isSelected: false,
                           action: { showReclassify = true })
            }
        }
    }

    private var classifyVariantChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: "全部分类", icon: "folder", color: AppTheme.accent(colorScheme),
                           isSelected: classifyFilter == nil,
                           action: { classifyFilter = nil })
                ForEach(["已归类", "未确定", "待归类"] as [String], id: \.self) { (state: String) in
                    FilterChip(title: state, icon: "folder.badge.questionmark", color: .purple,
                               isSelected: classifyFilter == state,
                               action: { classifyFilter = classifyFilter == state ? nil : state })
                }
                FilterChip(title: "变式题", icon: "arrow.triangle.branch", color: .teal,
                           isSelected: variantFilter == "变式题",
                           action: { variantFilter = variantFilter == "变式题" ? nil : "变式题" })
                FilterChip(title: "未验证变式", icon: "exclamationmark.shield", color: .orange,
                           isSelected: variantFilter == "未验证变式",
                           action: { variantFilter = variantFilter == "未验证变式" ? nil : "未验证变式" })
                FilterChip(title: "错因待确认", icon: "questionmark.circle", color: .orange,
                           isSelected: errorPendingOnly,
                           action: { errorPendingOnly.toggle() })
            }
        }
    }

    private var filterSummaryRow: some View {
        HStack(spacing: 8) {
            Text(isFiltering ? "筛选结果 \(mistakes.count) 道（当前科目/搜索范围 \(totalCount) 道）" : "共 \(totalCount) 道")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            if isFiltering {
                Button("清除全部筛选") { clearAllFilters() }
                    .font(.caption.weight(.semibold))
            }
        }
    }

    private func clearAllFilters() {
        filter = .all
        searchText = ""
        reasonFilter = nil
        masteryFilter = nil
        knowledgeFilter = nil
        typeFilter = nil
        difficultyFilter = nil
        sourceFilter = nil
        dateFilter = nil
        verifyFilter = nil
        showUnmatchedOnly = false
        classifyFilter = nil
        variantFilter = nil
        errorPendingOnly = false
    }

    private var typeDifficultyChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: "全部题型", icon: "list.bullet", color: AppTheme.accent(colorScheme),
                           isSelected: typeFilter == nil,
                           action: { typeFilter = nil })
                ForEach(QuestionTypeOptions.all, id: \.self) { (type: String) in
                    FilterChip(title: type, icon: "doc.text", color: AppTheme.accent(colorScheme),
                               isSelected: typeFilter == type,
                               action: { typeFilter = typeFilter == type ? nil : type })
                }
                ForEach(Array(1...5), id: \.self) { (value: Int) in
                    FilterChip(title: "难度\(value)", icon: "star", color: .orange,
                               isSelected: difficultyFilter == value,
                               action: { difficultyFilter = difficultyFilter == value ? nil : value })
                }
                FilterChip(title: "难度未标注", icon: "star.slash", color: .gray,
                           isSelected: difficultyFilter == 0,
                           action: { difficultyFilter = difficultyFilter == 0 ? nil : 0 })
            }
        }
    }

    private var sourceDateChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(["全部来源", "资料/试卷", "手动录入", "变式题"] as [String], id: \.self) { (source: String) in
                    FilterChip(title: source, icon: "tray.full", color: AppTheme.accent(colorScheme),
                               isSelected: source == "全部来源" ? sourceFilter == nil : sourceFilter == source,
                               action: { sourceFilter = source == "全部来源" ? nil : source })
                }
                ForEach(["全部日期", "今天", "近7天", "近30天"] as [String], id: \.self) { (range: String) in
                    FilterChip(title: range, icon: "calendar", color: AppTheme.accent(colorScheme),
                               isSelected: range == "全部日期" ? dateFilter == nil : dateFilter == range,
                               action: { dateFilter = range == "全部日期" ? nil : range })
                }
            }
        }
    }

    private var knowledgeChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: "全部知识点", icon: "target", color: AppTheme.accent(colorScheme),
                           isSelected: knowledgeFilter == nil,
                           action: { knowledgeFilter = nil })
                ForEach(knowledgeOptions, id: \.self) { (point: String) in
                    FilterChip(title: point, icon: "target", color: .green,
                               isSelected: knowledgeFilter == point,
                               action: { knowledgeFilter = knowledgeFilter == point ? nil : point })
                }
            }
        }
    }

    private func heroMistakeCard(_ mistake: Mistake) -> some View {
        GlassCard(
            radius: 24,
            padding: 20,
            level: .hero,
            glow: AppTheme.subjectColor(mistake.subject, colorScheme)
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(dueLabel(mistake))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.subjectColor(mistake.subject, colorScheme))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule()
                                .fill(AppTheme.subjectColor(mistake.subject, colorScheme).opacity(0.14))
                        )

                    Spacer(minLength: 8)

                    VerifyBadge(status: mistake.verifyStatusEnum)
                    MasteryBadge(status: mistake.mastery, subject: mistake.subject)
                }

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(questionTextOrPlaceholder(mistake.questionText))
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)

                        Text(metaLine(mistake))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    thumbnail(mistake, size: 64)
                }

                HStack(spacing: 8) {
                    SubjectBadge(subject: mistake.subject)

                    Text("错\(mistake.wrongCount)次 · 复习\(mistake.reviewCount)次")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 0)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func compactMistakeCard(_ mistake: Mistake) -> some View {
        GlassCard(
            radius: 16,
            padding: 14,
            level: .thin,
            glow: AppTheme.subjectColor(mistake.subject, colorScheme)
        ) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        SubjectBadge(subject: mistake.subject)
                        MasteryBadge(status: mistake.mastery, subject: mistake.subject)
                        VerifyBadge(status: mistake.verifyStatusEnum)
                        Spacer(minLength: 0)
                        Text(dueLabel(mistake))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Text(questionTextOrPlaceholder(mistake.questionText))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(metaLine(mistake))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                thumbnail(mistake, size: 52)
            }
        }
    }

    @ViewBuilder
    private func thumbnail(_ mistake: Mistake, size: CGFloat) -> some View {
        if !mistake.imagePath.isEmpty, let image = ImageStore.loadImage(fileName: mistake.imagePath) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func metaLine(_ mistake: Mistake) -> String {
        var parts: [String] = []
        if !mistake.chapter.isEmpty { parts.append(mistake.chapter) }
        parts.append(mistake.errorReasonRaw)
        let tags = mistake.tags.map { "#\($0)" }
        parts.append(contentsOf: tags)
        let knowledge = joinedKnowledge(mistake.knowledgePoints)
        if !knowledge.isEmpty { parts.append(knowledge) }
        return parts.joined(separator: " · ")
    }

    private func dueLabel(_ mistake: Mistake) -> String {
        let calendar = Calendar.current
        if mistake.mastery == .mastered && mistake.nextReviewDate >= calendar.startOfDay(for: Date()) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "已掌握·M月d日巩固"
            return formatter.string(from: mistake.nextReviewDate)
        }
        if calendar.isDateInToday(mistake.nextReviewDate) || mistake.nextReviewDate < calendar.startOfDay(for: Date()) {
            return "今天待复习"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日复习"
        return formatter.string(from: mistake.nextReviewDate)
    }

    private var emptyMessage: String {
        if isFiltering {
            return "换个筛选或搜索词试试，也可以直接录入一道新错题。"
        }
        return "把做错的题拍下来录入，标好错因，智能复习会按难度排期：难题多见、易题拉长。"
    }

    private func setFilter(_ newFilter: MistakeFilter) {
        withAnimation(AppTheme.standardSpring) {
            filter = newFilter
        }
    }

    private func reload() {
        let base = database.fetchMistakes(
            filter: filter,
            searchText: searchText,
            errorReason: reasonFilter,
            mastery: masteryFilter
        )
        // 知识点选项来自当前科目/搜索范围（科目 → 知识点 → 错因 层级筛选）
        var seen = Set<String>()
        var options: [String] = []
        for mistake in base {
            for point in mistake.knowledgePoints where !seen.contains(point) {
                seen.insert(point)
                options.append(point)
            }
        }
        knowledgeOptions = Array(options.prefix(30))

        totalCount = base.count
        // S09：统一走 MistakeFilterCriteria 口径（自然日/分类/变式/来源含变式）
        let criteria = MistakeFilterCriteria(
            knowledge: knowledgeFilter,
            questionType: typeFilter,
            difficulty: difficultyFilter,
            verifyStatus: verifyFilter?.rawValue,
            classifyState: classifyFilter ?? (showUnmatchedOnly ? "待归类" : nil),
            variantOnly: variantFilter == "变式题",
            unverifiedVariantOnly: variantFilter == "未验证变式",
            errorReasonPendingOnly: errorPendingOnly,
            source: sourceFilter,
            dateRange: dateFilter
        )
        mistakes = base.filter { criteria.matches($0) }
    }
}

private func blankText(_ text: String, fallback: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : text
}

private func questionTextOrPlaceholder(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "（未填写题目）" : text
}

private func joinedKnowledge(_ points: [String]) -> String {
    points
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: " · ")
}
