import SwiftUI

struct GoalsView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    @State private var goals: [StudyGoal] = []
    @State private var progressByGoal: [String: GoalProgress] = [:]
    @State private var showEditor = false

    private var accent: Color { AppTheme.accent(colorScheme) }

    private var activeGoals: [StudyGoal] {
        goals.filter { $0.status == .active }
    }

    private var pausedGoals: [StudyGoal] {
        goals.filter { $0.status == .paused }
    }

    private var completedGoals: [StudyGoal] {
        goals.filter { $0.status == .completed }
    }

    private var todayDone: Int {
        progressByGoal.values.reduce(0) { $0 + $1.todayDone }
    }

    private var todayTotal: Int {
        progressByGoal.values.reduce(0) { $0 + $1.todayTotal }
    }

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollView {
                VStack(spacing: 18) {
                    introCard

                    if goals.isEmpty {
                        EmptyStateView(
                            icon: "target",
                            title: "还没有学习目标",
                            message: "创建目标，把薄弱知识点拆成每天能完成的小任务。",
                            actionTitle: "新建目标",
                            action: { showEditor = true }
                        )
                        .staggeredEntrance(index: 0)
                    } else {
                        if !activeGoals.isEmpty {
                            sectionHeader("进行中", count: activeGoals.count)

                            ForEach(Array(activeGoals.enumerated()), id: \.element.id) { index, goal in
                                NavigationLink {
                                    GoalDetailView(goalId: goal.id, initialGoal: goal)
                                } label: {
                                    GoalCardView(
                                        goal: goal,
                                        progress: progressByGoal[goal.id],
                                        dimmed: false
                                    )
                                }
                                .buttonStyle(.plain)
                                .staggeredEntrance(index: index)
                            }
                        }

                        if !pausedGoals.isEmpty {
                            sectionHeader("已暂停", count: pausedGoals.count)

                            ForEach(Array(pausedGoals.enumerated()), id: \.element.id) { index, goal in
                                NavigationLink {
                                    GoalDetailView(goalId: goal.id, initialGoal: goal)
                                } label: {
                                    GoalCardView(
                                        goal: goal,
                                        progress: progressByGoal[goal.id],
                                        dimmed: true
                                    )
                                }
                                .buttonStyle(.plain)
                                .staggeredEntrance(index: activeGoals.count + index)
                            }
                        }

                        if !completedGoals.isEmpty {
                            sectionHeader("已完成", count: completedGoals.count)

                            ForEach(Array(completedGoals.enumerated()), id: \.element.id) { index, goal in
                                NavigationLink {
                                    GoalDetailView(goalId: goal.id, initialGoal: goal)
                                } label: {
                                    GoalCardView(
                                        goal: goal,
                                        progress: progressByGoal[goal.id],
                                        dimmed: true
                                    )
                                }
                                .buttonStyle(.plain)
                                .staggeredEntrance(index: activeGoals.count + pausedGoals.count + index)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
            }
        }
        .navigationTitle("学习目标")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showEditor = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("新建目标")
            }
        }
        .sheet(isPresented: $showEditor) {
            GoalEditorView(existing: nil) {
                refresh()
            }
        }
        .onAppear {
            refresh()
        }
        .onChange(of: database.dataVersion) { _, _ in
            refresh()
        }
    }

    private var introCard: some View {
        GlassCard(radius: 26, padding: 18, level: .hero, glow: AppTheme.accent(colorScheme)) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "target")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(accent)

                    Text("学习目标")
                        .font(.title2.bold())

                    Spacer()
                }

                Text("把薄弱知识点拆成每天可完成的小任务，按计划复习、重做、看知识卡。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    statPill("进行中", "\(activeGoals.count)")
                    statPill("今日完成", "\(todayDone)/\(todayTotal)")
                }
            }
        }
        .staggeredEntrance(index: 0)
    }

    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack {
            Text(title)
                .font(.headline)

            Spacer()

            Text("\(count)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                )
        }
        .padding(.top, 2)
    }

    private func statPill(_ title: String, _ value: String) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(value)
                .font(.caption.weight(.bold))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
        )
    }

    private func refresh() {
        let fetched = database.fetchGoals()

        goals = fetched.sorted { lhs, rhs in
            let leftRank = rank(lhs.status)
            let rightRank = rank(rhs.status)

            if leftRank != rightRank {
                return leftRank < rightRank
            }

            return lhs.targetDate < rhs.targetDate
        }

        var map: [String: GoalProgress] = [:]
        for goal in fetched {
            map[goal.id] = database.goalProgress(goal: goal)
        }
        progressByGoal = map
    }

    private func rank(_ status: GoalStatus) -> Int {
        switch status {
        case .active: return 0
        case .paused: return 1
        case .completed: return 2
        }
    }
}

struct GoalDetailView: View {
    let goalId: String

    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var goal: StudyGoal?
    @State private var tasks: [GoalTask] = []
    @State private var progress: GoalProgress?
    @State private var activeAlert: GoalAlert?
    @State private var showEditor = false
    @State private var highlightTaskId: String?
    @State private var route: GoalTaskRoute?
    @State private var generatedDay: Date?
    @State private var hapticTrigger = 0

    init(goalId: String, initialGoal: StudyGoal) {
        self.goalId = goalId
        _goal = State(initialValue: initialGoal)
    }

    private var accent: Color {
        AppTheme.accent(colorScheme)
    }

    private var today: Date {
        Calendar.current.startOfDay(for: Date())
    }

    private var allTodayDone: Bool {
        !tasks.isEmpty && tasks.allSatisfy { $0.done }
    }

    private var alertBinding: Binding<Bool> {
        Binding(
            get: { activeAlert != nil },
            set: { newValue in
                if !newValue {
                    activeAlert = nil
                }
            }
        )
    }

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        if let goal {
                            headerCard(for: goal)

                            if goal.status == .active {
                                todaySessionCard(for: goal, proxy: proxy)
                            } else if goal.status == .paused {
                                pausedCard(for: goal)
                            } else {
                                completedCard(for: goal)
                            }

                            controlsCard(for: goal, proxy: proxy)
                        } else {
                            EmptyStateView(
                                icon: "target",
                                title: "目标不存在",
                                message: "该目标可能已被删除。",
                                actionTitle: "返回",
                                action: { dismiss() }
                            )
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 20)
                }
            }
        }
        .navigationTitle("目标详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("编辑目标") {
                        showEditor = true
                    }
                    .disabled(goal == nil)

                    Button("删除目标", role: .destructive) {
                        activeAlert = .delete
                    }
                    .disabled(goal == nil)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .navigationDestination(item: $route) { route in
            destination(for: route)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: hapticTrigger)
        .alert(activeAlert?.title ?? "提示", isPresented: alertBinding) {
            if let alert = activeAlert {
                switch alert {
                case .delete:
                    Button("取消", role: .cancel) {
                        activeAlert = nil
                    }
                    Button("删除", role: .destructive) {
                        deleteGoal()
                    }

                case .regenerate:
                    Button("取消", role: .cancel) {
                        activeAlert = nil
                    }
                    Button("重新生成", role: .destructive) {
                        regenerate()
                    }

                case .error:
                    Button("好", role: .cancel) {
                        activeAlert = nil
                    }
                }
            }
        } message: {
            Text(activeAlert?.message ?? "")
        }
        .sheet(isPresented: $showEditor) {
            if let goal {
                GoalEditorView(existing: goal) {
                    load(allowGenerate: false)
                }
            }
        }
        .onAppear {
            load(allowGenerate: true)
        }
        .onChange(of: database.dataVersion) { _, _ in
            load(allowGenerate: false)
        }
    }

    private func headerCard(for goal: StudyGoal) -> some View {
        GlassCard(radius: 24, padding: 18, level: .hero, glow: AppTheme.accent(colorScheme)) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    SubjectIconContainer(subject: goal.subject, size: 46)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(goal.title)
                            .font(.title3.bold())
                            .lineLimit(2)

                        HStack(spacing: 8) {
                            SubjectBadge(subject: goal.subject)
                            statusBadge(for: goal)
                        }
                    }

                    Spacer(minLength: 8)

                    ProgressRing(
                        progress: rateProgress(progress?.achievementRate ?? 0),
                        size: 62,
                        lineWidth: 7,
                        color: accent
                    )
                }

                Text(scopeDescription(for: goal))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    statBlock("今日", "\(progress?.todayDone ?? 0)/\(progress?.todayTotal ?? 0)")
                    statBlock("连续", "\(progress?.streakDays ?? 0) 天")
                    statBlock("累计", "\(progress?.totalDone ?? 0)/\(progress?.totalTasks ?? 0)")
                }

                HStack(spacing: 8) {
                    Label("目标日期：\(formattedDate(goal.targetDate))", systemImage: "calendar")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Spacer()

                    Text(countdownText(goal.targetDate))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(accent)
                }

                HStack(spacing: 8) {
                    Text("达成率 \(ratePercentText(progress?.achievementRate ?? 0))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Spacer()

                    Text("每日题量 \(goal.dailyCount)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func todaySessionCard(for goal: StudyGoal, proxy: ScrollViewProxy) -> some View {
        GlassCard(radius: 24, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("今日会话")
                        .font(.headline)

                    Spacer()

                    Text(formattedDate(today))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if tasks.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("今日还没有任务")
                            .font(.subheadline.weight(.semibold))

                        Text("可以点击下方「重新生成」，按当前目标范围生成今日清单。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
                    )
                } else {
                    VStack(spacing: 10) {
                        ForEach(tasks) { task in
                            GoalTaskRow(
                                task: task,
                                subject: goal.subject,
                                highlighted: highlightTaskId == task.id,
                                onToggle: {
                                    toggleTask(task)
                                },
                                onTap: {
                                    handleTaskTap(task)
                                }
                            )
                            .id(task.id)
                        }
                    }
                }

                if allTodayDone {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.seal.fill")
                                .foregroundStyle(.green)

                            Text("今日清单已全部完成")
                                .font(.subheadline.weight(.bold))
                        }

                        Text("今日完成 \(progress?.todayDone ?? tasks.count) 项 · 连续 \(progress?.streakDays ?? 0) 天")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Text("达成率已更新为 \(ratePercentText(progress?.achievementRate ?? 0))，继续保持！")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.green.opacity(colorScheme == .dark ? 0.16 : 0.10))
                    )
                }
            }
        }
    }

    private func pausedCard(for goal: StudyGoal) -> some View {
        GlassCard(radius: 24, padding: 16, level: .thin) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "pause.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.orange)

                    Text("目标已暂停")
                        .font(.headline)
                }

                Text("暂停期间不会生成新的今日会话。恢复后会按当前范围继续生成每日任务。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                actionButton("恢复目标", icon: "play.fill", color: accent) {
                    updateStatus(.active)
                }
            }
        }
    }

    private func completedCard(for goal: StudyGoal) -> some View {
        GlassCard(radius: 24, padding: 16, level: .thin) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title2)
                        .foregroundStyle(.green)

                    Text("目标已完成")
                        .font(.headline)

                    Spacer()

                    Text(ratePercentText(progress?.achievementRate ?? 0))
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.green)
                }

                Text("累计完成 \(progress?.totalDone ?? 0)/\(progress?.totalTasks ?? 0) 项")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Text("连续 \(progress?.streakDays ?? 0) 天 · 已掌握 \(progress?.masteredInScope ?? 0)/\(progress?.scopeMistakeTotal ?? 0)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text("这个目标的计划已经完成，可以回顾错题与知识卡，继续巩固薄弱点。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func controlsCard(for goal: StudyGoal, proxy: ScrollViewProxy) -> some View {
        GlassCard(radius: 22, padding: 16, level: .thin) {
            VStack(alignment: .leading, spacing: 12) {
                Text("目标操作")
                    .font(.headline)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    if goal.status == .active {
                        actionButton("开始/继续", icon: "play.fill", color: accent) {
                            startOrContinue(proxy: proxy)
                        }

                        actionButton("重新生成", icon: "arrow.clockwise", color: .orange) {
                            activeAlert = .regenerate
                        }

                        actionButton("暂停目标", icon: "pause.fill", color: .orange) {
                            updateStatus(.paused)
                        }

                        actionButton("标记完成", icon: "checkmark.seal.fill", color: .green) {
                            updateStatus(.completed)
                        }
                    }

                    if goal.status == .paused {
                        actionButton("恢复目标", icon: "play.fill", color: accent) {
                            updateStatus(.active)
                        }
                    }

                    actionButton("编辑目标", icon: "square.and.pencil", color: .blue) {
                        showEditor = true
                    }

                    actionButton("删除目标", icon: "trash", color: .red) {
                        activeAlert = .delete
                    }
                }
            }
        }
    }

    private func statBlock(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(value)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
        )
    }

    private func statusBadge(for goal: StudyGoal) -> some View {
        let color = statusColor(for: goal.status)

        return Text(goal.status.rawValue)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(color.opacity(colorScheme == .dark ? 0.20 : 0.14))
            )
            .foregroundStyle(color)
    }

    private func statusColor(for status: GoalStatus) -> Color {
        switch status {
        case .active: return accent
        case .paused: return .orange
        case .completed: return .green
        }
    }

    private func scopeDescription(for goal: StudyGoal) -> String {
        let chapter = goal.chapter.trimmingCharacters(in: .whitespacesAndNewlines)

        if !chapter.isEmpty {
            return "章节：\(chapter)"
        }

        if !goal.knowledgePoints.isEmpty {
            return "知识点：\(goal.knowledgePoints.prefix(4).joined(separator: "、"))"
        }

        return "未设置复习范围"
    }

    private func actionButton(
        _ title: String,
        icon: String,
        color: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .foregroundStyle(color)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(color.opacity(colorScheme == .dark ? 0.16 : 0.10))
                )
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func toggleTask(_ task: GoalTask) {
        do {
            try database.toggleGoalTask(id: task.id, done: !task.done)
            hapticTrigger += 1

            withAnimation(.spring(response: 0.35, dampingFraction: 0.72)) {
                load(allowGenerate: false)
            }
        } catch {
            activeAlert = .error("更新任务失败：\(chineseErrorMessage(error))")
        }
    }

    private func startOrContinue(proxy: ScrollViewProxy) {
        guard let firstUndone = tasks.first(where: { !$0.done }) else {
            activeAlert = .error(tasks.isEmpty ? "今日暂无可执行任务，请重新生成今日清单。" : "今日任务已全部完成。")
            return
        }

        hapticTrigger += 1

        withAnimation(.spring(response: 0.5, dampingFraction: 0.82)) {
            proxy.scrollTo(firstUndone.id, anchor: .center)
            highlightTaskId = firstUndone.id
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if highlightTaskId == firstUndone.id {
                withAnimation(.easeOut(duration: 0.3)) {
                    highlightTaskId = nil
                }
            }
        }
    }

    private func updateStatus(_ status: GoalStatus) {
        guard let goal else { return }

        let updated = StudyGoal(
            id: goal.id,
            title: goal.title,
            subjectRaw: goal.subjectRaw,
            chapter: goal.chapter,
            knowledgePointsJSON: goal.knowledgePointsJSON,
            targetDate: goal.targetDate,
            dailyCount: goal.dailyCount,
            statusRaw: status.rawValue,
            createdAt: goal.createdAt,
            updatedAt: Date()
        )

        do {
            try database.updateGoal(updated)
            hapticTrigger += 1

            if status == .active {
                generatedDay = nil
            }

            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                load(allowGenerate: status == .active)
            }
        } catch {
            activeAlert = .error("更新目标失败：\(chineseErrorMessage(error))")
        }
    }

    private func deleteGoal() {
        guard let goal else { return }

        do {
            try database.deleteGoal(id: goal.id)
            dismiss()
        } catch {
            activeAlert = .error("删除目标失败：\(chineseErrorMessage(error))")
        }
    }

    private func regenerate() {
        guard let goal, goal.status == .active else {
            activeAlert = .error("只有进行中的目标可以重新生成今日清单。")
            return
        }

        do {
            _ = try database.generateGoalSession(
                goal: goal,
                date: today,
                replaceUndone: true
            )
            hapticTrigger += 1

            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                load(allowGenerate: false)
            }
        } catch {
            activeAlert = .error("重新生成今日清单失败：\(chineseErrorMessage(error))")
        }
    }

    private func handleTaskTap(_ task: GoalTask) {
        switch task.kind {
        case "复习错题":
            if database.fetchMistake(id: task.refId) != nil {
                route = .mistake(task.refId)
            } else {
                activeAlert = .error("该错题已删除或不存在。")
            }

        case "知识卡":
            if database.fetchKnowledgeCard(id: task.refId) != nil {
                route = .card(task.refId)
            } else {
                activeAlert = .error("该知识卡已删除或不存在。")
            }

        case "举一反三":
            if database.fetchMistake(id: task.refId) != nil {
                route = .similar(task.refId)
            } else {
                activeAlert = .error("该错题已删除或不存在。")
            }

        case "专项重做":
            route = .knowledgePoints

        default:
            activeAlert = .error("暂不支持该任务类型：\(task.kind)")
        }
    }

    @ViewBuilder
    private func destination(for route: GoalTaskRoute) -> some View {
        switch route {
        case .mistake(let id):
            if let mistake = database.fetchMistake(id: id) {
                MistakeDetailView(mistakeId: id, initialMistake: mistake)
            } else {
                missingView("该错题可能已被删除。")
            }

        case .card(let id):
            if let card = database.fetchKnowledgeCard(id: id) {
                KnowledgeCardDetailView(cardId: card.id, initialCard: card)
            } else {
                missingView("该知识卡可能已被删除。")
            }

        case .similar(let id):
            if let mistake = database.fetchMistake(id: id) {
                SimilarQuestionsView(mistake: mistake)
            } else {
                missingView("该错题可能已被删除。")
            }

        case .knowledgePoints:
            KnowledgePointsView()
        }
    }

    private func missingView(_ message: String) -> some View {
        ZStack {
            AuroraBackground()

            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)

                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Text("可能已被删除。")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(24)
        }
    }

    private func load(allowGenerate: Bool) {
        guard let fetched = database.fetchGoals().first(where: { $0.id == goalId }) else {
            goal = nil
            tasks = []
            progress = nil
            return
        }

        goal = fetched

        if allowGenerate,
           fetched.status == .active,
           generatedDay != today {
            do {
                _ = try database.generateGoalSession(
                    goal: fetched,
                    date: today,
                    replaceUndone: false
                )
                generatedDay = today
            } catch {
                activeAlert = .error("生成今日任务失败：\(chineseErrorMessage(error))")
            }
        }

        tasks = database.goalTasks(goalId: goalId, date: today)
        progress = database.goalProgress(goal: fetched)
    }
}

struct GoalEditorView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private let existing: StudyGoal?
    private let onSaved: () -> Void

    @State private var title: String
    @State private var subject: Subject
    @State private var chapter: String
    @State private var knowledgePointsText: String
    @State private var targetDate: Date
    @State private var dailyCount: Int
    @State private var weakStats: [KnowledgePointStat] = []
    @State private var showError = false
    @State private var errorMessage = ""

    init(existing: StudyGoal?, onSaved: @escaping () -> Void) {
        self.existing = existing
        self.onSaved = onSaved

        let today = Calendar.current.startOfDay(for: Date())
        let initialTarget = existing.map {
            max(Calendar.current.startOfDay(for: $0.targetDate), today)
        } ?? today

        _title = State(initialValue: existing?.title ?? "")
        _subject = State(initialValue: existing?.subject ?? .math)
        _chapter = State(initialValue: existing?.chapter ?? "")
        _knowledgePointsText = State(initialValue: existing?.knowledgePoints.joined(separator: "，") ?? "")
        _targetDate = State(initialValue: initialTarget)
        _dailyCount = State(initialValue: existing?.dailyCount ?? 10)
    }

    private var accent: Color {
        AppTheme.subjectColor(subject, colorScheme)
    }

    private var selectedKnowledgePoints: [String] {
        parsedKnowledgePoints()
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                Form {
                    Section {
                        TextField("标题", text: $title)

                        Picker("科目", selection: $subject) {
                            ForEach(Subject.allCases, id: \.self) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }
                    } header: {
                        Text("基本信息")
                    }
                    .listRowBackground(Color.clear)

                    Section {
                        TextField("章节（可选）", text: $chapter)

                        TextField("知识点（用逗号分隔）", text: $knowledgePointsText, axis: .vertical)
                            .lineLimit(2...4)

                        if weakStats.isEmpty {
                            Text("暂无薄弱知识点数据")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("薄弱知识点")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(weakStats) { stat in
                                            FilterChip(
                                                title: stat.name,
                                                icon: "plus.circle",
                                                color: accent,
                                                isSelected: selectedKnowledgePoints.contains(stat.name)
                                            ) {
                                                toggleKnowledgePoint(stat.name)
                                            }
                                        }
                                    }
                                    .padding(.vertical, 1)
                                }
                            }
                        }
                    } header: {
                        Text("复习范围")
                    }
                    .listRowBackground(Color.clear)

                    Section {
                        DatePicker(
                            "目标日期",
                            selection: $targetDate,
                            in: Calendar.current.startOfDay(for: Date())...Date.distantFuture,
                            displayedComponents: .date
                        )

                        Stepper("每日题量：\(dailyCount)", value: $dailyCount, in: 1...50)
                    } header: {
                        Text("计划")
                    }
                    .listRowBackground(Color.clear)
                }
                .scrollContentBackground(.hidden)
                .background(Color.clear)
            }
            .scrollDismissesKeyboard(.interactively)
            .dismissKeyboardOnBlankTap()
            .navigationTitle(existing == nil ? "新建目标" : "编辑目标")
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
                    .fontWeight(.semibold)
                }
            }
            .alert("无法保存", isPresented: $showError) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage)
            }
            .onAppear {
                loadWeakStats(for: subject)
            }
            .onChange(of: subject) { _, newValue in
                loadWeakStats(for: newValue)
            }
        }
    }

    private func loadWeakStats(for subject: Subject) {
        let stats = database.knowledgePointStats(subject: subject)
        weakStats = stats
            .sorted { $0.weaknessScore > $1.weaknessScore }
            .prefix(12)
            .map { $0 }
    }

    private func toggleKnowledgePoint(_ name: String) {
        var points = parsedKnowledgePoints()

        if let index = points.firstIndex(of: name) {
            points.remove(at: index)
        } else {
            points.append(name)
        }

        knowledgePointsText = points.joined(separator: "，")
    }

    private func parsedKnowledgePoints() -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;；\n")
        let parts = knowledgePointsText.components(separatedBy: separators)

        var seen = Set<String>()
        var result: [String] = []

        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)

            guard !trimmed.isEmpty else { continue }
            guard !seen.contains(trimmed) else { continue }

            seen.insert(trimmed)
            result.append(trimmed)
        }

        return result
    }

    private func save() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedChapter = chapter.trimmingCharacters(in: .whitespacesAndNewlines)
        let points = parsedKnowledgePoints()

        guard !(trimmedTitle.isEmpty && trimmedChapter.isEmpty && points.isEmpty) else {
            errorMessage = "请至少填写标题、章节或知识点。"
            showError = true
            return
        }

        var finalTitle = trimmedTitle

        if finalTitle.isEmpty {
            if !trimmedChapter.isEmpty {
                finalTitle = "\(subject.rawValue)·\(trimmedChapter)"
            } else if let first = points.first {
                finalTitle = "\(subject.rawValue)·\(first)"
                if points.count > 1 {
                    finalTitle += "等"
                }
            }
        }

        let now = Date()
        let target = Calendar.current.startOfDay(for: targetDate)

        let goal = StudyGoal(
            id: existing?.id ?? UUID().uuidString,
            title: finalTitle,
            subjectRaw: subject.rawValue,
            chapter: trimmedChapter,
            knowledgePointsJSON: jsonString(from: points),
            targetDate: target,
            dailyCount: dailyCount,
            statusRaw: existing?.statusRaw ?? GoalStatus.active.rawValue,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )

        do {
            if existing != nil {
                try database.updateGoal(goal)
            } else {
                try database.saveGoal(goal)
            }

            onSaved()
            dismiss()
        } catch {
            errorMessage = "保存失败：\(chineseErrorMessage(error))"
            showError = true
        }
    }

    private func jsonString(from values: [String]) -> String {
        guard let data = try? JSONEncoder().encode(values),
              let string = String(data: data, encoding: .utf8) else {
            return "[]"
        }

        return string
    }
}

private struct GoalCardView: View {
    let goal: StudyGoal
    let progress: GoalProgress?
    let dimmed: Bool

    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color {
        AppTheme.subjectColor(goal.subject, colorScheme)
    }

    private var todayProgress: Double {
        let done = progress?.todayDone ?? 0
        let total = progress?.todayTotal ?? 0

        guard total > 0 else { return 0 }
        return min(max(Double(done) / Double(total), 0), 1)
    }

    var body: some View {
        GlassCard(
            radius: 22,
            padding: 16,
            level: dimmed ? .thin : .regular,
            glow: dimmed ? nil : accent
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    SubjectIconContainer(subject: goal.subject, size: 44)

                    VStack(alignment: .leading, spacing: 5) {
                        Text(goal.title)
                            .font(.headline)
                            .lineLimit(2)

                        HStack(spacing: 6) {
                            SubjectBadge(subject: goal.subject)
                            statusBadge
                        }
                    }

                    Spacer(minLength: 8)

                    ProgressRing(
                        progress: rateProgress(progress?.achievementRate ?? 0),
                        size: 52,
                        lineWidth: 6,
                        color: accent
                    )
                }

                scopeText

                HStack(spacing: 10) {
                    Label(countdownText(goal.targetDate), systemImage: "calendar")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Spacer()

                    Label("连续 \(progress?.streakDays ?? 0) 天", systemImage: "flame.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("今日进度")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Spacer()

                        Text("\(progress?.todayDone ?? 0)/\(progress?.todayTotal ?? 0)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    ProgressView(value: todayProgress)
                        .tint(accent)
                }
            }
        }
        .opacity(dimmed ? 0.72 : 1)
    }

    private var statusBadge: some View {
        let color = statusColor

        return Text(goal.status.rawValue)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(color.opacity(colorScheme == .dark ? 0.20 : 0.14))
            )
            .foregroundStyle(color)
    }

    private var statusColor: Color {
        switch goal.status {
        case .active: return accent
        case .paused: return .orange
        case .completed: return .green
        }
    }

    @ViewBuilder
    private var scopeText: some View {
        let chapter = goal.chapter.trimmingCharacters(in: .whitespacesAndNewlines)

        if !chapter.isEmpty {
            Text("章节：\(chapter)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else if !goal.knowledgePoints.isEmpty {
            Text("知识点：\(goal.knowledgePoints.prefix(3).joined(separator: "、"))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            Text("未设置复习范围")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct GoalTaskRow: View {
    let task: GoalTask
    let subject: Subject
    let highlighted: Bool
    let onToggle: () -> Void
    let onTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color {
        AppTheme.subjectColor(subject, colorScheme)
    }

    private var kindColor: Color {
        goalTaskColor(kind: task.kind)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onToggle) {
                Image(systemName: task.done ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(task.done ? Color.green : accent)
                    .scaleEffect(task.done ? 1.06 : 1)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.done ? "取消完成" : "标记完成")

            Button(action: onTap) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Image(systemName: goalTaskIcon(kind: task.kind))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(kindColor)

                            Text(task.kind)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill(kindColor.opacity(colorScheme == .dark ? 0.18 : 0.12))
                                )
                                .foregroundStyle(kindColor)

                            Spacer(minLength: 0)
                        }

                        Text(task.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .strikethrough(task.done, color: .secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        if !task.subtitle.isEmpty {
                            Text(task.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(highlighted ? accent : Color.clear, lineWidth: 2)
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: task.done)
        .animation(.easeInOut(duration: 0.2), value: highlighted)
    }
}

private enum GoalTaskRoute: Hashable {
    case mistake(String)
    case card(String)
    case similar(String)
    case knowledgePoints
}

private enum GoalAlert: Identifiable {
    case error(String)
    case delete
    case regenerate

    var id: String {
        switch self {
        case .error(let message):
            return "error-\(message)"
        case .delete:
            return "delete"
        case .regenerate:
            return "regenerate"
        }
    }

    var title: String {
        switch self {
        case .error:
            return "提示"
        case .delete:
            return "删除目标？"
        case .regenerate:
            return "重新生成今日清单？"
        }
    }

    var message: String {
        switch self {
        case .error(let message):
            return message
        case .delete:
            return "删除后目标与任务将不可恢复。"
        case .regenerate:
            return "未完成的任务将被替换。"
        }
    }
}

private func rateProgress(_ value: Double) -> Double {
    let normalized = value > 1.0 ? value / 100.0 : value
    return min(max(normalized, 0), 1)
}

private func rateProgress(_ value: Int) -> Double {
    rateProgress(Double(value))
}

private func rateProgress(_ value: CGFloat) -> Double {
    rateProgress(Double(value))
}

private func rateProgress(_ value: Float) -> Double {
    rateProgress(Double(value))
}

private func ratePercentText(_ value: Double) -> String {
    let percent = Int((rateProgress(value) * 100).rounded())
    return "\(percent)%"
}

private func ratePercentText(_ value: Int) -> String {
    ratePercentText(Double(value))
}

private func ratePercentText(_ value: CGFloat) -> String {
    ratePercentText(Double(value))
}

private func ratePercentText(_ value: Float) -> String {
    ratePercentText(Double(value))
}

private func formattedDate(_ date: Date) -> String {
    date.formatted(.dateTime.year().month().day())
}

private func countdownText(_ date: Date) -> String {
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: Date())
    let target = calendar.startOfDay(for: date)
    let days = calendar.dateComponents([.day], from: today, to: target).day ?? 0

    if days > 0 {
        return "还剩 \(days) 天"
    } else if days == 0 {
        return "今天截止"
    } else {
        return "已逾期 \(abs(days)) 天"
    }
}

private func goalTaskIcon(kind: String) -> String {
    switch kind {
    case "复习错题":
        return "arrow.clockwise.circle"
    case "专项重做":
        return "square.and.pencil"
    case "知识卡":
        return "rectangle.on.rectangle"
    case "举一反三":
        return "sparkles"
    default:
        return "circle"
    }
}

private func goalTaskColor(kind: String) -> Color {
    switch kind {
    case "复习错题":
        return .orange
    case "专项重做":
        return .green
    case "知识卡":
        return .blue
    case "举一反三":
        return .purple
    default:
        return .gray
    }
}
