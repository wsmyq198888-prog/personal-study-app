import SwiftUI

struct ExamsView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    @State private var plans: [ExamPlan] = []
    @State private var progressMap: [String: ExamProgress] = [:]
    @State private var showNewExam = false

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                ScrollView {
                    LazyVStack(spacing: 16) {
                        if plans.isEmpty {
                            EmptyStateView(
                                icon: "calendar.badge.plus",
                                title: "还没有考试计划",
                                message: "新建考试后会自动生成每日复习清单。",
                                actionTitle: "新建考试"
                            ) {
                                showNewExam = true
                            }
                            .padding(.top, 56)
                            .padding(.horizontal, 16)
                        } else {
                            ForEach(plans) { plan in
                                NavigationLink {
                                    ExamDetailView(examId: plan.id, initialPlan: plan)
                                } label: {
                                    ExamCardView(
                                        plan: plan,
                                        progress: progressMap[plan.id]
                                    )
                                }
                                .buttonStyle(PressableButtonStyle())
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("考试计划")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showNewExam = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("新建考试")
                }
            }
            .sheet(isPresented: $showNewExam) {
                ExamEditorView(existing: nil) {
                    reload()
                    showNewExam = false
                }
            }
            .onAppear {
                reload()
            }
            .onChange(of: database.dataVersion) { _, _ in
                reload()
            }
        }
    }

    private func reload() {
        let fetched = database.fetchExamPlans()
        plans = fetched

        var map: [String: ExamProgress] = [:]
        for plan in fetched {
            map[plan.id] = database.examProgress(plan: plan)
        }
        progressMap = map
    }
}

private struct ExamCardView: View {
    let plan: ExamPlan
    let progress: ExamProgress?

    @Environment(\.colorScheme) private var colorScheme

    private var accent: Color {
        AppTheme.subjectColor(plan.subject, colorScheme)
    }

    private var daysLeft: Int {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let target = calendar.startOfDay(for: plan.examDate)
        return calendar.dateComponents([.day], from: today, to: target).day ?? 0
    }

    private var countdownText: String {
        if daysLeft < 0 {
            return "已过期"
        } else if daysLeft == 0 {
            return "今天"
        } else if daysLeft == 1 {
            return "明天"
        } else {
            return "还有 \(daysLeft) 天"
        }
    }

    private var countdownColor: Color {
        if daysLeft < 0 {
            return .red
        } else if daysLeft <= 1 {
            return .orange
        } else {
            return accent
        }
    }

    private var examDateText: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter.string(from: plan.examDate)
    }

    private var scopeText: String {
        guard !plan.scopeChapters.isEmpty else { return "未设置范围" }
        let prefix = plan.scopeChapters.prefix(3).joined(separator: "、")
        return plan.scopeChapters.count > 3 ? prefix + " 等" : prefix
    }

    private var progressFraction: Double {
        guard let progress, progress.total > 0 else { return 0 }
        return min(1, max(0, Double(progress.done) / Double(progress.total)))
    }

    private var progressText: String {
        guard let progress, progress.total > 0 else { return "未生成" }
        return "\(progress.done)/\(progress.total)"
    }

    private var sprintBadge: some View {
        Label("冲刺", systemImage: "flame.fill")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.orange.opacity(0.15)))
    }

    var body: some View {
        GlassCard(radius: 20, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    SubjectIconContainer(subject: plan.subject, size: 44)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(plan.title)
                                .font(.headline)
                                .lineLimit(1)

                            if plan.sprintMode {
                                sprintBadge
                            }
                        }

                        SubjectBadge(subject: plan.subject)
                    }

                    Spacer(minLength: 8)

                    Text(countdownText)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(countdownColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(countdownColor.opacity(0.14)))
                }

                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                        .font(.caption2)
                    Text(examDateText)
                        .font(.caption)
                }
                .foregroundStyle(.secondary)

                Text("范围：" + scopeText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("清单完成")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Spacer()

                        Text(progressText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    ProgressView(value: progressFraction)
                        .tint(accent)
                }
            }
        }
    }
}

struct ExamDetailView: View {
    private let examId: String

    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    @State private var plan: ExamPlan
    @State private var checklist: [ExamChecklistItem] = []
    @State private var progress: ExamProgress?
    @State private var activeAlert: ActiveAlert?
    @State private var showEditSheet = false
    @State private var showExport = false

    init(examId: String, initialPlan: ExamPlan) {
        self.examId = examId
        _plan = State(initialValue: initialPlan)
    }

    private enum ActiveAlert: Identifiable {
        case message(String)
        case regenerate
        case delete
        case sprint

        var id: String {
            switch self {
            case .message(let text):
                return "message-\(text)"
            case .regenerate:
                return "regenerate"
            case .delete:
                return "delete"
            case .sprint:
                return "sprint"
            }
        }
    }

    private struct ChecklistDateGroup: Identifiable {
        let date: Date
        let items: [ExamChecklistItem]

        var id: Date { date }
    }

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollView {
                VStack(spacing: 16) {
                    headerCard

                    if let progress, progress.total > 0, progress.done >= progress.total {
                        summaryCard
                    }

                    checklistSection
                    actionCard
                }
                .padding(16)
            }
        }
        .navigationTitle(plan.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showExport = true
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .accessibilityLabel("导出 PDF")

                Button {
                    showEditSheet = true
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("编辑考试")
            }
        }
        .sheet(isPresented: $showExport) {
            ExportCenterView(initialTab: .exam)
                .environmentObject(database)
        }
        .sheet(isPresented: $showEditSheet) {
            ExamEditorView(existing: plan) {
                showEditSheet = false
                reload()
            }
        }
        .alert(item: $activeAlert) { alert in
            switch alert {
            case .message(let text):
                return Alert(
                    title: Text("提示"),
                    message: Text(text),
                    dismissButton: .default(Text("好"))
                )

            case .regenerate:
                return Alert(
                    title: Text("重新生成清单"),
                    message: Text("将重新生成未完成项，已勾选的清单会保留。"),
                    primaryButton: .destructive(Text("重新生成")) {
                        generateChecklist(replaceUndone: true)
                    },
                    secondaryButton: .cancel(Text("取消"))
                )

            case .delete:
                return Alert(
                    title: Text("删除考试"),
                    message: Text("删除后不可恢复，确定删除这场考试吗？"),
                    primaryButton: .destructive(Text("删除")) {
                        deleteExam()
                    },
                    secondaryButton: .cancel(Text("取消"))
                )

            case .sprint:
                return Alert(
                    title: Text("冲刺模式已切换"),
                    message: Text("是否按新的冲刺模式重新生成清单？已勾选项会保留。"),
                    primaryButton: .default(Text("重新生成")) {
                        generateChecklist(replaceUndone: true)
                    },
                    secondaryButton: .cancel(Text("稍后"))
                )
            }
        }
        .onAppear {
            reload()
        }
        .onChange(of: database.dataVersion) { _, _ in
            reload()
        }
    }

    private var headerCard: some View {
        let accent = AppTheme.subjectColor(plan.subject, colorScheme)

        return GlassCard(radius: 24, padding: 20, level: .hero, glow: AppTheme.accent(colorScheme)) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    SubjectIconContainer(subject: plan.subject, size: 48)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(plan.title)
                            .font(.title3.weight(.bold))
                            .lineLimit(2)

                        SubjectBadge(subject: plan.subject)

                        if plan.sprintMode {
                            sprintBadge
                        }
                    }

                    Spacer(minLength: 8)

                    ProgressRing(
                        progress: progressFraction,
                        size: 88,
                        lineWidth: 10,
                        color: accent
                    )
                }

                HStack(alignment: .lastTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(countdownMain)
                            .font(.system(size: 44, weight: .bold, design: .rounded))
                            .foregroundStyle(countdownColor(accent: accent))

                        Text(countdownUnit)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        Text("每天任务量")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("\(plan.dailyCount) 项")
                            .font(.headline.monospacedDigit())
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("考试日期")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(fullDateText(plan.examDate))
                        .font(.subheadline)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("范围章节")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(plan.scopeChapters.isEmpty ? "未设置范围" : plan.scopeChapters.joined(separator: "、"))
                        .font(.footnote)
                        .lineLimit(3)
                }

                Toggle("冲刺模式", isOn: sprintBinding)
                    .tint(accent)

                Text("切换冲刺模式后，建议重新生成清单。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var summaryCard: some View {
        GlassCard(radius: 18, padding: 14, level: .thin, glow: AppTheme.accent(colorScheme)) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.title2)
                    .foregroundStyle(.green)

                VStack(alignment: .leading, spacing: 3) {
                    Text("清单全部完成")
                        .font(.headline)
                    Text("保持节奏，重点回顾错题和知识卡。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
        }
    }

    private var checklistSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("复习清单")
                    .font(.headline)

                Spacer()

                if let progress {
                    Text("\(progress.done)/\(progress.total) 已完成")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if checklist.isEmpty {
                GlassCard(radius: 16, padding: 16, level: .thin) {
                    HStack(spacing: 12) {
                        Image(systemName: "checklist")
                            .font(.title3)
                            .foregroundStyle(.secondary)

                        Text("还没有清单，点击下方生成。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)

                        Spacer()
                    }
                }
            } else {
                ForEach(groupedChecklist) { group in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(dateLabel(for: group.date))
                                .font(.subheadline.weight(.semibold))

                            Spacer()

                            Text("\(group.items.count) 项")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 4)

                        ForEach(group.items) { item in
                            checklistRow(item)
                        }
                    }
                }
            }
        }
    }

    private var actionCard: some View {
        let accent = AppTheme.accent(colorScheme)

        return GlassCard(radius: 20, padding: 14, level: .regular) {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Button {
                        if checklist.isEmpty {
                            generateChecklist(replaceUndone: true)
                        } else {
                            activeAlert = .regenerate
                        }
                    } label: {
                        Label(checklist.isEmpty ? "生成清单" : "重新生成", systemImage: "wand.and.stars")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)

                    Button {
                        showEditSheet = true
                    } label: {
                        Label("编辑", systemImage: "pencil")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(accent)
                }

                HStack(spacing: 10) {
                    Button {
                        requestReminder()
                    } label: {
                        Label("考前提醒", systemImage: "bell.badge")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(accent)

                    Button(role: .destructive) {
                        activeAlert = .delete
                    } label: {
                        Label("删除", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                }
            }
        }
    }

    private var sprintBinding: Binding<Bool> {
        Binding(
            get: { plan.sprintMode },
            set: { newValue in
                var updated = plan
                updated.sprintMode = newValue
                updated.updatedAt = Date()

                if persistPlan(updated) {
                    activeAlert = .sprint
                }
            }
        )
    }

    private var groupedChecklist: [ChecklistDateGroup] {
        let grouped = Dictionary(grouping: checklist) {
            Calendar.current.startOfDay(for: $0.date)
        }

        return grouped.map { date, items in
            ChecklistDateGroup(
                date: date,
                items: items.sorted { $0.sortOrder < $1.sortOrder }
            )
        }
        .sorted { $0.date < $1.date }
    }

    private var progressFraction: Double {
        guard let progress, progress.total > 0 else { return 0 }
        return min(1, max(0, Double(progress.done) / Double(progress.total)))
    }

    private var daysLeft: Int {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let target = calendar.startOfDay(for: plan.examDate)
        return calendar.dateComponents([.day], from: today, to: target).day ?? 0
    }

    private var countdownMain: String {
        if daysLeft < 0 {
            return "已过期"
        } else if daysLeft == 0 {
            return "今天"
        } else {
            return "\(daysLeft)"
        }
    }

    private var countdownUnit: String {
        if daysLeft < 0 {
            return "考试日期已过"
        } else if daysLeft == 0 {
            return "就是考试日"
        } else {
            return "天后考试"
        }
    }

    private var sprintBadge: some View {
        Label("冲刺", systemImage: "flame.fill")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.orange.opacity(0.15)))
    }

    private func countdownColor(accent: Color) -> Color {
        if daysLeft < 0 {
            return .red
        } else if daysLeft <= 1 {
            return .orange
        } else {
            return accent
        }
    }

    private func fullDateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 HH:mm"
        return formatter.string(from: date)
    }

    private func dateLabel(for date: Date) -> String {
        let calendar = Calendar.current
        let target = calendar.startOfDay(for: date)
        let examDay = calendar.startOfDay(for: plan.examDate)
        let today = calendar.startOfDay(for: Date())

        if target == examDay {
            return "考试日"
        }
        if target == today {
            return "今天"
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today), target == tomorrow {
            return "明天"
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日"
        return formatter.string(from: date)
    }

    private func checklistRow(_ item: ExamChecklistItem) -> some View {
        GlassCard(radius: 16, padding: 12, level: .thin) {
            HStack(alignment: .top, spacing: 12) {
                Button {
                    toggle(item)
                } label: {
                    Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(item.done ? Color.green : Color.secondary)
                }
                .buttonStyle(.plain)

                NavigationLink {
                    destination(for: item)
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: kindIcon(item.kind))
                            .font(.subheadline)
                            .foregroundStyle(kindColor(item.kind))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(kindColor(item.kind).opacity(0.12)))

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(item.kind)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(kindColor(item.kind))

                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                            }

                            if !item.subtitle.isEmpty {
                                Text(item.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }

                        Spacer(minLength: 0)

                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(Color.secondary.opacity(0.5))
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func destination(for item: ExamChecklistItem) -> some View {
        switch item.kind {
        case "错题":
            if let mistake = database.fetchMistake(id: item.refId) {
                MistakeDetailView(mistakeId: item.refId, initialMistake: mistake)
            } else {
                ExamMissingItemView(message: "未找到这道错题，可能已被删除。")
            }

        case "知识卡":
            if let card = database.fetchKnowledgeCard(id: item.refId) {
                KnowledgeCardDetailView(cardId: item.refId, initialCard: card)
            } else {
                ExamMissingItemView(message: "未找到这张知识卡，可能已被删除。")
            }

        case "资料":
            if let material = material(id: item.refId) {
                MaterialDetailView(materialId: item.refId, initialMaterial: material)
            } else {
                ExamMissingItemView(message: "未找到这份资料，可能已被删除。")
            }

        case "知识点":
            KnowledgePointsView()

        default:
            ExamMissingItemView(message: "未知清单类型。")
        }
    }

    private func material(id: String) -> Material? {
        let materials = database.fetchMaterials(subject: plan.subject, searchText: "")
        return materials.first { $0.id == id }
    }

    private func kindIcon(_ kind: String) -> String {
        switch kind {
        case "错题":
            return "xmark.circle"
        case "知识点":
            return "lightbulb"
        case "知识卡":
            return "rectangle.on.rectangle"
        case "资料":
            return "doc.text"
        default:
            return "circle"
        }
    }

    private func kindColor(_ kind: String) -> Color {
        switch kind {
        case "错题":
            return .red
        case "知识点":
            return .blue
        case "知识卡":
            return .purple
        case "资料":
            return .teal
        default:
            return .gray
        }
    }

    @discardableResult
    private func persistPlan(_ updated: ExamPlan) -> Bool {
        do {
            try database.updateExamPlan(updated)
            plan = updated
            database.bumpDataVersion()
            return true
        } catch {
            activeAlert = .message("保存失败：\(error.localizedDescription)")
            return false
        }
    }

    private func reload() {
        if let latest = database.fetchExamPlans().first(where: { $0.id == examId }) {
            plan = latest
        }

        checklist = database.examChecklist(examId: examId)
        progress = database.examProgress(plan: plan)
    }

    private func toggle(_ item: ExamChecklistItem) {
        do {
            try database.toggleExamItem(id: item.id, done: !item.done)
            database.bumpDataVersion()
            reload()
        } catch {
            activeAlert = .message("更新清单失败：\(error.localizedDescription)")
        }
    }

    private func generateChecklist(replaceUndone: Bool) {
        do {
            _ = try database.generateExamChecklist(plan: plan, replaceUndone: replaceUndone)
            database.bumpDataVersion()
            reload()
        } catch {
            activeAlert = .message("生成清单失败：\(error.localizedDescription)")
        }
    }

    private func deleteExam() {
        do {
            try database.deleteExamPlan(id: examId)
            database.bumpDataVersion()
            dismiss()
        } catch {
            activeAlert = .message("删除失败：\(error.localizedDescription)")
        }
    }

    private func requestReminder() {
        let due = max(0, (progress?.total ?? 0) - (progress?.done ?? 0))

        Task {
            let granted = await ReminderService.requestAuthorization()

            if granted {
                ReminderService.schedule(hour: 20, minute: 0, dueCount: due)
                await MainActor.run {
                    activeAlert = .message("已开启每天 20:00 的考前提醒，当前待完成 \(due) 项。")
                }
            } else {
                await MainActor.run {
                    activeAlert = .message("通知权限未开启。请到系统设置中允许通知后再试。")
                }
            }
        }
    }
}

struct ExamEditorView: View {
    private let existing: ExamPlan?
    private let onSaved: () -> Void

    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var subject: Subject
    @State private var examDate: Date
    @State private var scopeChaptersText: String
    @State private var dailyCount: Int
    @State private var sprintMode: Bool
    @State private var note: String

    @State private var errorMessage: String?

    init(existing: ExamPlan?, onSaved: @escaping () -> Void) {
        self.existing = existing
        self.onSaved = onSaved

        _title = State(initialValue: existing?.title ?? "")
        _subject = State(initialValue: existing?.subject ?? .math)
        _examDate = State(
            initialValue: existing?.examDate
                ?? Calendar.current.date(byAdding: .day, value: 7, to: Date())
                ?? Date()
        )
        _scopeChaptersText = State(initialValue: existing?.scopeChapters.joined(separator: "，") ?? "")
        _dailyCount = State(initialValue: existing?.dailyCount ?? 10)
        _sprintMode = State(initialValue: existing?.sprintMode ?? false)
        _note = State(initialValue: existing?.note ?? "")
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                Form {
                    Section("基本信息") {
                        TextField("标题，例如：期中数学", text: $title)

                        Picker("科目", selection: $subject) {
                            ForEach(Subject.allCases, id: \.self) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }

                        DatePicker(
                            "考试日期",
                            selection: $examDate,
                            displayedComponents: [.date, .hourAndMinute]
                        )
                    }

                    Section("复习安排") {
                        TextField(
                            "范围章节，用逗号分隔，可选",
                            text: $scopeChaptersText,
                            axis: .vertical
                        )
                        .lineLimit(2...4)

                        Stepper(
                            "每天任务量：\(dailyCount)",
                            value: $dailyCount,
                            in: 1...60
                        )

                        Toggle("冲刺模式", isOn: $sprintMode)
                    }

                    Section("备注") {
                        TextField(
                            "备注，可选",
                            text: $note,
                            axis: .vertical
                        )
                        .lineLimit(3...6)
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Color.clear)
            }
            .scrollDismissesKeyboard(.interactively)
            .dismissKeyboardOnBlankTap()
            .navigationTitle(existing == nil ? "新建考试" : "编辑考试")
            .navigationBarTitleDisplayMode(.inline)
            .tint(AppTheme.accent(colorScheme))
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
                    .bold()
                }
            }
            .alert("提示", isPresented: errorBinding) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { newValue in
                if !newValue {
                    errorMessage = nil
                }
            }
        )
    }

    private func save() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmedTitle.isEmpty ? "\(subject.rawValue)考试" : trimmedTitle

        let chapters = scopeChaptersText
            .split(whereSeparator: {
                $0 == "," || $0 == "，" || $0 == "、" || $0 == " " || $0 == "\n"
            })
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let chaptersJSON = chaptersJSON(from: chapters)
        let now = Date()

        do {
            if var updated = existing {
                updated.title = finalTitle
                updated.examDate = examDate
                updated.subjectRaw = subject.rawValue
                updated.note = note
                updated.scopeChaptersJSON = chaptersJSON
                updated.dailyCount = dailyCount
                updated.sprintMode = sprintMode
                updated.updatedAt = now

                try database.updateExamPlan(updated)
                database.bumpDataVersion()
            } else {
                let newPlan = ExamPlan(
                    id: UUID().uuidString,
                    title: finalTitle,
                    examDate: examDate,
                    subjectRaw: subject.rawValue,
                    note: note,
                    scopeChaptersJSON: chaptersJSON,
                    dailyCount: dailyCount,
                    sprintMode: sprintMode,
                    createdAt: now,
                    updatedAt: now
                )

                try database.saveExamPlan(newPlan)
                database.bumpDataVersion()

                _ = try database.generateExamChecklist(plan: newPlan, replaceUndone: true)
                database.bumpDataVersion()
            }

            onSaved()
            dismiss()
        } catch {
            errorMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    private func chaptersJSON(from chapters: [String]) -> String {
        guard let data = try? JSONEncoder().encode(chapters),
              let text = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return text
    }
}

private struct ExamMissingItemView: View {
    let message: String

    var body: some View {
        ZStack {
            AuroraBackground()

            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: "questionmark.folder")
                        .font(.system(size: 44))
                        .foregroundStyle(.secondary)

                    Text("内容不存在")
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
        .navigationTitle("提示")
    }
}
