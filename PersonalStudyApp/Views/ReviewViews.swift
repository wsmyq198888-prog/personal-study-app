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
}

struct DailyReviewView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(ReviewSettingsKeys.dailyLimit) private var dailyLimit = 10

    @State private var queue: [Mistake] = []
    @State private var index: Int = 0
    @State private var correctCount: Int = 0
    @State private var hintedCount: Int = 0
    @State private var wrongCount: Int = 0
    @State private var masteredNewCount: Int = 0
    @State private var phase: Phase = .loading
    @State private var remainingDue: Int = 0
    @State private var tomorrowDueCount: Int = 0
    @State private var assessedIndex: Int = -1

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
                tomorrowDueCount = database.tomorrowDueCount()
            }
        }
    }

    private var reviewingView: some View {
        VStack(spacing: 14) {
            VStack(spacing: 10) {
                HStack {
                    Text("第 \(index + 1) / \(queue.count) 题")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Spacer()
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
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            if index < queue.count {
                let mistake = queue[index]

                HStack(spacing: 6) {
                    Circle()
                        .fill(AppTheme.subjectColor(mistake.subject, colorScheme))
                        .frame(width: 8, height: 8)

                    Text(mistake.subject.rawValue)
                        .font(.footnote.weight(.medium))

                    Spacer()
                }
                .padding(.horizontal, 16)

                MistakeRedoView(
                    mistake: mistake,
                    embedded: true,
                    finishTitle: index == queue.count - 1 ? "完成复习" : "下一题",
                    onAssessed: { result, updated in
                        guard index < queue.count, assessedIndex != index else { return }
                        assessedIndex = index

                        let original = queue[index]

                        switch result {
                        case .independent:
                            correctCount += 1
                        case .hinted:
                            hintedCount += 1
                        case .wrong:
                            wrongCount += 1
                        }

                        if updated.mastery == .mastered && original.mastery != .mastered {
                            masteredNewCount += 1
                        }

                        queue[index] = updated
                        saveSession()
                    },
                    onFinished: {
                        advance()
                    }
                )
                .id(mistake.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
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

                        Text("保持节奏，错题会越来越少。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }

                GlassCard(radius: 20, padding: 18, level: .regular) {
                    VStack(spacing: 12) {
                        statRow(title: "独立做对", value: correctCount)
                        statRow(title: "提示后做对", value: hintedCount)
                        statRow(title: "做错", value: wrongCount)
                        statRow(title: "新掌握", value: masteredNewCount)

                        Divider()

                        statRow(title: "明天到期", value: tomorrowDueCount)
                    }
                }

                if remainingDue > 0 {
                    GlassCard(radius: 20, padding: 18, level: .regular) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("还有 \(remainingDue) 道到期错题顺延，可继续复习下一组。")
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

                    Text("今天没有到期错题")
                        .font(.title2.bold())

                    Text("可以休息一下，或去整理新的知识点。")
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

        var restored: [Mistake] = []
        for id in ids {
            guard let mistake = database.fetchMistake(id: id) else {
                startNewSession()
                return
            }
            restored.append(mistake)
        }

        queue = restored
        index = savedIndex
        correctCount = defaults.integer(forKey: ReviewSessionKeys.correct)
        hintedCount = defaults.integer(forKey: ReviewSessionKeys.hinted)
        wrongCount = defaults.integer(forKey: ReviewSessionKeys.wrong)
        masteredNewCount = defaults.integer(forKey: ReviewSessionKeys.masteredNew)

        assessedIndex = defaults.object(forKey: ReviewSessionKeys.assessedIndex) as? Int ?? -1
        if assessedIndex >= index {
            index = assessedIndex + 1
            if index >= queue.count {
                finishSession()
                return
            }
            saveSession()
        }
        let idsSet = Set(queue.map(\.id))
        remainingDue = database.dueMistakes().filter { !idsSet.contains($0.id) }.count
        phase = .reviewing
    }

    private func startNewSession() {
        let due = database.dueMistakes()

        guard !due.isEmpty else {
            queue = []
            index = 0
            correctCount = 0
            hintedCount = 0
            wrongCount = 0
            masteredNewCount = 0
            assessedIndex = -1
            phase = .empty
            remainingDue = 0
            clearSavedSession()
            return
        }

        let limit = max(1, dailyLimit)
        queue = Array(due.prefix(limit))
        remainingDue = due.count - queue.count
        index = 0
        correctCount = 0
        hintedCount = 0
        wrongCount = 0
        masteredNewCount = 0
        assessedIndex = -1
        phase = .reviewing
        saveSession()
    }

    private func advance() {
        index += 1

        if index >= queue.count {
            finishSession()
        } else {
            saveSession()
        }
    }

    private func finishSession() {
        DiagnosticLog.record(database: database, stage: "每日复习完成",
                             message: "本轮 \(queue.count) 道，独立做对 \(correctCount)，提示后 \(hintedCount)，做错 \(wrongCount)")
        phase = .summary
        remainingDue = database.dueMistakes().count
        tomorrowDueCount = database.tomorrowDueCount()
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
    }
}
