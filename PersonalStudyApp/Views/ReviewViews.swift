// ReviewViews.swift
import SwiftUI
import Foundation

private enum ReviewSessionKeys {
    static let date = "review.session.date"
    static let ids = "review.session.ids"
    static let index = "review.session.index"
    static let correct = "review.session.correct"
    static let hinted = "review.session.hinted"
    static let wrong = "review.session.wrong"
    static let masteredNew = "review.session.masteredNew"
    static let assessedIndex = "review.session.assessedIndex"
    static let planNote = "review.session.planNote"
}

/// 今日任务一项：到期错题或到期知识点卡。
private enum ReviewQueueItem: Identifiable {
    case mistake(Mistake)
    case card(KnowledgeCard)

    var id: String {
        switch self {
        case .mistake(let m): return "m:" + m.id
        case .card(let c): return "c:" + c.id
        }
    }
    var subject: Subject {
        switch self {
        case .mistake(let m): return m.subject
        case .card(let c): return c.subject
        }
    }
    var dueDate: Date {
        switch self {
        case .mistake(let m): return m.nextReviewDate
        case .card(let c): return c.nextReviewDate
        }
    }
    /// 预估分钟：错题重做约 3 分钟，知识点卡回忆约 1 分钟。
    var estimatedMinutes: Int {
        switch self {
        case .mistake: return 3
        case .card: return 1
        }
    }
    var kindLabel: String {
        switch self {
        case .mistake: return "错题"
        case .card: return "知识点"
        }
    }
}

struct DailyReviewView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(ReviewSettingsKeys.dailyLimit) private var dailyLimit = 10
    @AppStorage(ReviewSettingsKeys.dailyMinutes) private var dailyMinutes = 30

    @State private var queue: [ReviewQueueItem] = []
    @State private var index: Int = 0
    @State private var correctCount: Int = 0
    @State private var hintedCount: Int = 0
    @State private var wrongCount: Int = 0
    @State private var masteredNewCount: Int = 0
    @State private var phase: Phase = .loading
    @State private var remainingDue: Int = 0
    @State private var tomorrowDueCount: Int = 0
    @State private var assessedIndex: Int = -1
    @State private var planNote: String = ""
    @State private var cardRevealed = false
    @State private var cardAssessed = false
    @State private var cardErrorText = ""
    @State private var streak: Int = 0
    @State private var weakTop: [KnowledgePointStat] = []
    @State private var masterySummary: String = ""

    private enum Phase: Equatable {
        case loading
        case reviewing
        case summary
        case empty
    }

    private static let sessionDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func todayString() -> String {
        sessionDateFormatter.string(from: Date())
    }

    private var progressFraction: Double {
        guard !queue.isEmpty else { return 0 }
        return min(max(Double(correctCount + hintedCount + wrongCount) / Double(queue.count), 0), 1)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()

                Group {
                    switch phase {
                    case .loading:
                        ProgressView("正在准备…")
                            .tint(AppTheme.accent(colorScheme))
                    case .reviewing:
                        reviewingView
                    case .summary:
                        summaryView
                    case .empty:
                        emptyView
                    }
                }
            }
            .navigationTitle("今日复习")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("退出") {
                        dismiss()
                    }
                    .font(.subheadline)
                    .buttonStyle(PressableButtonStyle())
                }
            }
        }
        .onAppear {
            if phase == .loading {
                loadOrStart()
            }
            if phase == .summary {
                refreshSummaryStats()
            }
        }
    }

    private var reviewingView: some View {
        VStack(spacing: 14) {
            VStack(spacing: 10) {
                HStack {
                    Text("第 \(index + 1) / \(queue.count) 项")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Spacer()
                    Text("连续复习 \(streak) 天")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.secondary.opacity(0.16))

                        Capsule()
                            .fill(AppTheme.accent(colorScheme))
                            .frame(width: proxy.size.width * progressFraction)
                    }
                }
                .frame(height: 8)
                .animation(.spring(response: 0.45, dampingFraction: 0.85), value: index)

                if !planNote.isEmpty {
                    Text(planNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            if index < queue.count {
                let item = queue[index]

                HStack(spacing: 6) {
                    Circle()
                        .fill(AppTheme.subjectColor(item.subject, colorScheme))
                        .frame(width: 8, height: 8)

                    Text("\(item.subject.rawValue) · \(item.kindLabel)")
                        .font(.footnote.weight(.medium))

                    Spacer()
                }
                .padding(.horizontal, 16)

                switch item {
                case .mistake(let mistake):
                    MistakeRedoView(
                        mistake: mistake,
                        embedded: true,
                        finishTitle: index == queue.count - 1 ? "完成复习" : "下一项",
                        onAssessed: { result, updated in
                            recordAssessment(result: result,
                                             wasMastered: mistake.mastery == .mastered,
                                             isMastered: updated.mastery == .mastered)
                            queue[index] = .mistake(updated)
                            saveSession()
                        },
                        onFinished: {
                            advance()
                        }
                    )
                    .id(item.id)
                case .card(let card):
                    cardReviewView(card)
                        .id(item.id)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// 知识点卡复习：先回忆，翻面后自评 会/模糊/不会（映射 FSRS good/hard/again）。
    private func cardReviewView(_ card: KnowledgeCard) -> some View {
        ScrollView {
            VStack(spacing: 14) {
                GlassCard(radius: 20, padding: 18, level: .regular) {
                    VStack(alignment: .leading, spacing: 10) {
                        if !card.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(card.title)
                                .font(.headline)
                        }
                        LatexTextView(text: card.front.isEmpty ? card.title : card.front)
                        if !card.knowledgePoints.isEmpty {
                            Text(card.knowledgePoints.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if cardRevealed {
                            Divider()
                            LatexTextView(text: card.back.isEmpty ? "（背面还没填写）" : card.back)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !cardRevealed {
                    primaryButton("想好了，翻面看答案") {
                        withAnimation(AppTheme.standardSpring) { cardRevealed = true }
                    }
                } else if !cardAssessed {
                    let previews = FSRSScheduler.previewLabels(for: card.fsrsState)
                    HStack(spacing: 10) {
                        assessButton("会", preview: previews[.independent], color: .green) {
                            assessCard(card, result: .independent)
                        }
                        assessButton("模糊", preview: previews[.hinted], color: .orange) {
                            assessCard(card, result: .hinted)
                        }
                        assessButton("不会", preview: previews[.wrong], color: .red) {
                            assessCard(card, result: .wrong)
                        }
                    }
                    if !cardErrorText.isEmpty {
                        Text(cardErrorText)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    Text("会 = 独立想起，模糊 = 想起来但吃力，不会 = 没想起。按钮下方是下次复习时间。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    primaryButton(index == queue.count - 1 ? "完成复习" : "下一项") {
                        advance()
                    }
                }
            }
            .padding(16)
        }
    }

    private func assessButton(_ title: String, preview: String?, color: Color,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                if let preview {
                    Text(preview)
                        .font(.caption2)
                        .opacity(0.85)
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(color)
            )
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func assessCard(_ card: KnowledgeCard, result: ReviewResult) {
        guard !cardAssessed else { return }
        do {
            let updated = try database.applyCardReview(cardId: card.id, result: result)
            recordAssessment(result: result,
                             wasMastered: card.mastery == .mastered,
                             isMastered: updated.mastery == .mastered)
            queue[index] = .card(updated)
            cardAssessed = true
            database.bumpDataVersion()
            saveSession()
        } catch {
            // 失败不推进、不计数，明说原因可重试
            cardAssessed = false
            cardErrorText = "保存失败：\(chineseErrorMessage(error))，再点一次自评。"
        }
    }

    private func recordAssessment(result: ReviewResult, wasMastered: Bool, isMastered: Bool) {
        guard index < queue.count, assessedIndex != index else { return }
        assessedIndex = index
        switch result {
        case .independent:
            correctCount += 1
        case .hinted:
            hintedCount += 1
        case .wrong:
            wrongCount += 1
        }
        if isMastered && !wasMastered {
            masteredNewCount += 1
        }
    }

    private var summaryView: some View {
        ScrollView {
            VStack(spacing: 16) {
                GlassCard(radius: 24, padding: 24, level: .hero, glow: AppTheme.accent(colorScheme)) {
                    VStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 52))
                            .foregroundStyle(.green)

                        Text("今日复习完成")
                            .font(.title2.bold())

                        Text("连续复习 \(streak) 天，保持节奏，错题会越来越少。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }

                GlassCard(radius: 20, padding: 18, level: .regular) {
                    VStack(spacing: 12) {
                        statRow(title: "会", value: correctCount)
                        statRow(title: "模糊", value: hintedCount)
                        statRow(title: "不会", value: wrongCount)
                        statRow(title: "新掌握", value: masteredNewCount)

                        Divider()

                        statRow(title: "明天到期", value: tomorrowDueCount)
                    }
                }

                if !masterySummary.isEmpty || !weakTop.isEmpty {
                    GlassCard(radius: 20, padding: 18, level: .regular) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("掌握度与薄弱排行")
                                .font(.headline)
                            if !masterySummary.isEmpty {
                                Text(masterySummary)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            ForEach(Array(weakTop.enumerated()), id: \.element.id) { offset, stat in
                                HStack(spacing: 8) {
                                    Text("\(offset + 1).")
                                        .font(.subheadline.weight(.semibold))
                                        .monospacedDigit()
                                    Text("\(stat.subjectRaw) · \(stat.name)")
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("未掌握 \(stat.notMasteredCount) 题")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if remainingDue > 0 {
                    GlassCard(radius: 20, padding: 18, level: .regular) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("还有 \(remainingDue) 项到期顺延（总量/时长上限），可继续复习下一组，不会堆成负担。")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)

                            primaryButton("继续复习下一组") {
                                startNewSession()
                            }
                        }
                    }
                }

                primaryButton("完成") {
                    dismiss()
                }
            }
            .padding(16)
        }
    }

    private var emptyView: some View {
        ScrollView {
            GlassCard(radius: 24, padding: 24, level: .hero, glow: AppTheme.accent(colorScheme)) {
                VStack(spacing: 14) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 54))
                        .foregroundStyle(.green)

                    Text("今天没有到期复习")
                        .font(.title2.bold())

                    Text("到期错题和到期知识点都清完了，可以休息一下，或去整理新的知识点。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    primaryButton("完成") {
                        dismiss()
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(16)
        }
    }

    private func statRow(title: String, value: Int) -> some View {
        HStack {
            Text(title)
                .foregroundStyle(.secondary)

            Spacer()

            Text("\(value)")
                .font(.headline)
                .monospacedDigit()
        }
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 54)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(AppTheme.accent(colorScheme))
                )
        }
        .buttonStyle(PressableButtonStyle())
    }

    private func loadOrStart() {
        streak = database.streakDays()
        let defaults = UserDefaults.standard
        let savedDate = defaults.string(forKey: ReviewSessionKeys.date)
        let ids = defaults.stringArray(forKey: ReviewSessionKeys.ids) ?? []
        let savedIndex = defaults.integer(forKey: ReviewSessionKeys.index)

        guard savedDate == Self.todayString(),
              !ids.isEmpty,
              savedIndex >= 0,
              savedIndex < ids.count else {
            startNewSession()
            return
        }

        var restored: [ReviewQueueItem] = []
        for rawId in ids {
            // 旧版会话只有错题裸 id，兼容恢复
            if rawId.hasPrefix("c:") {
                guard let card = database.fetchKnowledgeCard(id: String(rawId.dropFirst(2))) else {
                    startNewSession()
                    return
                }
                restored.append(.card(card))
            } else {
                let mistakeId = rawId.hasPrefix("m:") ? String(rawId.dropFirst(2)) : rawId
                guard let mistake = database.fetchMistake(id: mistakeId) else {
                    startNewSession()
                    return
                }
                restored.append(.mistake(mistake))
            }
        }

        queue = restored
        index = savedIndex
        correctCount = defaults.integer(forKey: ReviewSessionKeys.correct)
        hintedCount = defaults.integer(forKey: ReviewSessionKeys.hinted)
        wrongCount = defaults.integer(forKey: ReviewSessionKeys.wrong)
        masteredNewCount = defaults.integer(forKey: ReviewSessionKeys.masteredNew)
        planNote = defaults.string(forKey: ReviewSessionKeys.planNote) ?? ""

        assessedIndex = defaults.object(forKey: ReviewSessionKeys.assessedIndex) as? Int ?? -1
        if assessedIndex >= index {
            index = assessedIndex + 1
            if index >= queue.count {
                finishSession()
                return
            }
            saveSession()
        }
        resetCardState()
        let idsSet = Set(queue.map(\.id))
        remainingDue = allDueItems().filter { !idsSet.contains($0.id) }.count
        phase = .reviewing
    }

    private func allDueItems() -> [ReviewQueueItem] {
        database.dueMistakes().map(ReviewQueueItem.mistake)
            + database.dueKnowledgeCards().map(ReviewQueueItem.card)
    }

    /// 科目均衡排队：按科目分桶轮转取（桶内到期早优先、错题卡片交错），
    /// 总量上限 dailyLimit 与时长上限 dailyMinutes 任一到顶即停，剩余顺延。
    private func balancedQueue(from items: [ReviewQueueItem]) -> [ReviewQueueItem] {
        var buckets: [String: [ReviewQueueItem]] = [:]
        for subject in Subject.allCases {
            let subjectItems = items.filter { $0.subject == subject }
            let mistakes = subjectItems.filter {
                if case .mistake = $0 { return true }
                return false
            }.sorted { $0.dueDate < $1.dueDate }
            let cards = subjectItems.filter {
                if case .card = $0 { return true }
                return false
            }.sorted { $0.dueDate < $1.dueDate }
            var merged: [ReviewQueueItem] = []
            var mi = 0
            var ci = 0
            while mi < mistakes.count || ci < cards.count {
                if mi < mistakes.count {
                    merged.append(mistakes[mi])
                    mi += 1
                }
                if ci < cards.count {
                    merged.append(cards[ci])
                    ci += 1
                }
            }
            buckets[subject.rawValue] = merged
        }

        let limit = max(1, dailyLimit)
        let minutesCap = max(5, dailyMinutes)
        var result: [ReviewQueueItem] = []
        var estimated = 0
        var progressed = true
        while result.count < limit && progressed {
            progressed = false
            for subject in Subject.allCases {
                guard result.count < limit else { break }
                guard var bucket = buckets[subject.rawValue], !bucket.isEmpty else { continue }
                // 时长到顶就顺延（第一项无论如何先做）；桶内找能塞下的项，
                // 避免大项挡住后面的知识点卡
                let pickIndex = result.isEmpty ? 0 : bucket.firstIndex(where: {
                    estimated + $0.estimatedMinutes <= minutesCap
                })
                guard let pickIndex else { continue }
                let next = bucket[pickIndex]
                bucket.remove(at: pickIndex)
                buckets[subject.rawValue] = bucket
                result.append(next)
                estimated += next.estimatedMinutes
                progressed = true
            }
        }
        return result
    }

    private func startNewSession() {
        streak = database.streakDays()
        let due = allDueItems()

        guard !due.isEmpty else {
            queue = []
            index = 0
            correctCount = 0
            hintedCount = 0
            wrongCount = 0
            masteredNewCount = 0
            assessedIndex = -1
            planNote = ""
            phase = .empty
            remainingDue = 0
            clearSavedSession()
            return
        }

        queue = balancedQueue(from: due)
        remainingDue = due.count - queue.count
        let mistakeCount = queue.filter {
            if case .mistake = $0 { return true }
            return false
        }.count
        let cardCount = queue.count - mistakeCount
        let estimated = queue.reduce(0) { $0 + $1.estimatedMinutes }
        let subjects = Set(queue.map(\.subject.rawValue)).count
        planNote = "今日任务 \(queue.count) 项（错题 \(mistakeCount) + 知识点 \(cardCount)，\(subjects) 科均衡，约 \(estimated) 分钟"
            + (remainingDue > 0 ? "；还有 \(remainingDue) 项顺延" : "") + "）"
        index = 0
        correctCount = 0
        hintedCount = 0
        wrongCount = 0
        masteredNewCount = 0
        assessedIndex = -1
        resetCardState()
        phase = .reviewing
        saveSession()
    }

    private func resetCardState() {
        cardRevealed = false
        cardAssessed = false
        cardErrorText = ""
    }

    private func advance() {
        index += 1
        resetCardState()

        if index >= queue.count {
            finishSession()
        } else {
            saveSession()
        }
    }

    private func refreshSummaryStats() {
        tomorrowDueCount = database.tomorrowDueCount()
        streak = database.streakDays()
        let stats = database.todayStats()
        let mastered = max(0, stats.mistakeTotal - stats.notMasteredCount)
        masterySummary = stats.mistakeTotal > 0
            ? "错题共 \(stats.mistakeTotal) 道，未掌握 \(stats.notMasteredCount) 道，其余 \(mastered) 道复习中/已掌握；今日已复习 \(stats.reviewedTodayCount) 项。"
            : "还没有错题记录。"
        weakTop = Array(database.knowledgePointStats(subject: nil)
            .filter { $0.notMasteredCount > 0 }
            .prefix(5))
    }

    private func finishSession() {
        DiagnosticLog.record(database: database, stage: "每日复习完成",
                             message: "本轮 \(queue.count) 项，会 \(correctCount)，模糊 \(hintedCount)，不会 \(wrongCount)")
        phase = .summary
        remainingDue = allDueItems().count
        refreshSummaryStats()
        clearSavedSession()
        ReminderService.refreshIfEnabled(dueCount: database.todayStats().dueCount)
    }

    private func saveSession() {
        let defaults = UserDefaults.standard
        defaults.set(Self.todayString(), forKey: ReviewSessionKeys.date)
        defaults.set(queue.map(\.id), forKey: ReviewSessionKeys.ids)
        defaults.set(index, forKey: ReviewSessionKeys.index)
        defaults.set(correctCount, forKey: ReviewSessionKeys.correct)
        defaults.set(hintedCount, forKey: ReviewSessionKeys.hinted)
        defaults.set(wrongCount, forKey: ReviewSessionKeys.wrong)
        defaults.set(masteredNewCount, forKey: ReviewSessionKeys.masteredNew)
        defaults.set(assessedIndex, forKey: ReviewSessionKeys.assessedIndex)
        defaults.set(planNote, forKey: ReviewSessionKeys.planNote)
    }

    private func clearSavedSession() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: ReviewSessionKeys.date)
        defaults.removeObject(forKey: ReviewSessionKeys.ids)
        defaults.removeObject(forKey: ReviewSessionKeys.index)
        defaults.removeObject(forKey: ReviewSessionKeys.correct)
        defaults.removeObject(forKey: ReviewSessionKeys.hinted)
        defaults.removeObject(forKey: ReviewSessionKeys.wrong)
        defaults.removeObject(forKey: ReviewSessionKeys.masteredNew)
        defaults.removeObject(forKey: ReviewSessionKeys.assessedIndex)
        defaults.removeObject(forKey: ReviewSessionKeys.planNote)
    }
}
