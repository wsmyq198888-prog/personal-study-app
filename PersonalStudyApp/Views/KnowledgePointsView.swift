import SwiftUI
import Foundation

struct KnowledgePointsView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedSubject: Subject?
    @State private var stats: [KnowledgePointStat] = []
    @State private var overview: MasteryOverview?

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        subjectFilter
                        overviewCard

                        if stats.isEmpty {
                            EmptyStateView(
                                icon: "lightbulb",
                                title: "暂无知识点",
                                message: "错题填写知识点，或创建知识卡后，这里会自动汇总。",
                                actionTitle: nil,
                                action: nil
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.top, 40)
                        } else {
                            weakSection
                            allPointsSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .navigationTitle("知识点")
            .navigationBarTitleDisplayMode(.large)
        }
        .onAppear {
            reload()
        }
        .onChange(of: database.dataVersion) { _, _ in
            reload()
        }
        .onChange(of: selectedSubject?.rawValue) { _, _ in
            reload()
        }
    }

    @ViewBuilder
    private var overviewCard: some View {
        if let overview {
            GlassCard(radius: 18, padding: 16, level: .regular) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("掌握度总览（S12）").font(.headline)
                    Text("已确认 \(overview.confirmedTotal) 道 · 已掌握 \(overview.mastered)（\(Int((overview.masteryRate * 100).rounded()))%）· 复习中 \(overview.reviewing) · 未掌握 \(overview.notMastered)")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text("待核验 \(overview.pendingVerify) · 未验证变式 \(overview.unverifiedVariant)（均不计入掌握率）· 知识卡 \(overview.cardTotal) 张（已掌握 \(overview.cardMastered)、到期 \(overview.cardDue)）")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("近7天复习 \(overview.reviewTotal7d) 次：独立做对 \(overview.reviewIndependent7d) · 提示后 \(overview.reviewHinted7d) · 做错 \(overview.reviewWrong7d)")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(overview.subjects.filter { $0.confirmedTotal > 0 || $0.cardTotal > 0 }) { subject in
                        HStack(spacing: 8) {
                            Text(subject.subjectRaw).font(.caption.weight(.semibold))
                            Text("掌握 \(subject.mastered)/\(subject.confirmedTotal)（\(Int((subject.masteryRate * 100).rounded()))%）")
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                            Spacer()
                            Text("卡到期 \(subject.cardDue)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var subjectFilter: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                FilterChip(
                    title: "全部",
                    icon: "square.grid.2x2",
                    color: AppTheme.accent(colorScheme),
                    isSelected: selectedSubject == nil
                ) {
                    selectedSubject = nil
                }

                ForEach(Subject.allCases, id: \.rawValue) { subject in
                    FilterChip(
                        title: subject.rawValue,
                        icon: AppTheme.subjectIcon(subject),
                        color: AppTheme.subjectColor(subject, colorScheme),
                        isSelected: selectedSubject?.rawValue == subject.rawValue
                    ) {
                        selectedSubject = subject
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var weakSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("薄弱点排行")

            if topWeaknesses.isEmpty {
                KPInlineEmptyView(
                    icon: "checkmark.seal",
                    title: "暂无薄弱点",
                    message: "当前筛选下没有未掌握的知识点。"
                )
            } else {
                ForEach(Array(topWeaknesses.enumerated()), id: \.offset) { index, stat in
                    NavigationLink {
                        KnowledgePointDetailView(stat: stat)
                    } label: {
                        weaknessRow(stat: stat, rank: index + 1)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var allPointsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("全部知识点", count: sortedStats.count)

            if sortedStats.isEmpty {
                KPInlineEmptyView(
                    icon: "list.bullet.rectangle",
                    title: "暂无知识点",
                    message: "给错题填写知识点，或创建知识卡后，这里会自动汇总。"
                )
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(sortedStats) { stat in
                        NavigationLink {
                            KnowledgePointDetailView(stat: stat)
                        } label: {
                            allPointRow(stat)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var topWeaknesses: [KnowledgePointStat] {
        let filtered = stats.filter { $0.notMasteredCount > 0 }
        let sorted = filtered.sorted { lhs, rhs in
            if lhs.weaknessScore != rhs.weaknessScore {
                return lhs.weaknessScore > rhs.weaknessScore
            }
            if lhs.notMasteredCount != rhs.notMasteredCount {
                return lhs.notMasteredCount > rhs.notMasteredCount
            }
            return lhs.name < rhs.name
        }
        return Array(sorted.prefix(5))
    }

    private var sortedStats: [KnowledgePointStat] {
        stats.sorted { lhs, rhs in
            if lhs.weaknessScore != rhs.weaknessScore {
                return lhs.weaknessScore > rhs.weaknessScore
            }
            return lhs.name < rhs.name
        }
    }

    private func weaknessRow(stat: KnowledgePointStat, rank: Int) -> some View {
        GlassCard(radius: 16, padding: 14, level: .thin) {
            HStack(alignment: .top, spacing: 12) {
                rankBadge(rank: rank, subject: stat.subject)

                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(stat.name)
                            .font(.headline)
                            .lineLimit(2)

                        Spacer(minLength: 8)

                        SubjectBadge(subject: stat.subject)
                    }

                    HStack(spacing: 10) {
                        Text("未掌握 \(stat.notMasteredCount)/\(stat.confirmedCount) 道 · 掌握率 \(Int((stat.masteryRate * 100).rounded()))%")
                        Text("主要错因：\(kpErrorReasonText(stat.topErrorReasonRaw) ?? "暂无")")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    Text("最近做错：\(stat.lastWrongDate.map { kpFormatDate($0) } ?? "暂无")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func allPointRow(_ stat: KnowledgePointStat) -> some View {
        GlassCard(radius: 14, padding: 12, level: .thin) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(stat.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)

                    Spacer(minLength: 8)

                    SubjectBadge(subject: stat.subject)
                }

                HStack(spacing: 12) {
                    Label("\(stat.confirmedCount) 已确认错题", systemImage: "doc.text")
                    Text("未掌握 \(stat.notMasteredCount)")
                    Text("掌握率 \(Int((stat.masteryRate * 100).rounded()))%")
                    Text("知识卡 \(stat.cardCount)（到期 \(stat.cardDueCount)）")
                    if stat.pendingVerifyCount > 0 { Text("待核验 \(stat.pendingVerifyCount)") }
                    if stat.unverifiedVariantCount > 0 { Text("未验证变式 \(stat.unverifiedVariantCount)") }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if let date = stat.lastWrongDate {
                    Text("最近做错 \(kpFormatDate(date))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("暂无做错记录")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func rankBadge(rank: Int, subject: Subject) -> some View {
        let color = AppTheme.subjectColor(subject, colorScheme)

        return ZStack {
            Circle()
                .fill(color.opacity(rank <= 3 ? 0.20 : 0.10))

            Circle()
                .strokeBorder(color.opacity(rank <= 3 ? 0.50 : 0.20), lineWidth: 1)

            Text("\(rank)")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(rank <= 3 ? color : Color.primary.opacity(0.55))
        }
        .frame(width: 34, height: 34)
    }

    private func sectionHeader(_ title: String, count: Int? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.title3.weight(.semibold))

            if let count {
                Text("\(count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.thinMaterial, in: Capsule())
            }

            Spacer()
        }
    }

    private func reload() {
        stats = database.knowledgePointStats(subject: selectedSubject)
        overview = database.masteryOverview()
    }
}

struct KnowledgePointDetailView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    @State private var stat: KnowledgePointStat
    @State private var mistakes: [Mistake] = []
    @State private var cards: [KnowledgeCard] = []

    @State private var showRedo = false
    @State private var showSimilar = false
    @State private var redoMistakes: [Mistake] = []
    @State private var redoIndex = 0
    @State private var redoResults: [String: ReviewResult] = [:]

    init(stat: KnowledgePointStat) {
        self._stat = State(initialValue: stat)
    }

    var body: some View {
        ZStack {
            AuroraBackground()
                .ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    headerCard
                    redoSection
                    similarSection
                    mistakesSection
                    cardsSection
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .navigationTitle(stat.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            reloadData()
        }
        .onChange(of: database.dataVersion) { _, _ in
            reloadData()
        }
        .sheet(isPresented: $showSimilar) {
            if let seed = mistakes.first {
                SimilarQuestionsView(mistake: seed, knowledgePoint: stat.name)
            }
        }
        .fullScreenCover(isPresented: $showRedo, onDismiss: {
            database.bumpDataVersion()
            reloadData()
        }) {
            redoCover
        }
    }

    @ViewBuilder
    private var similarSection: some View {
        if !mistakes.isEmpty {
            Button {
                showSimilar = true
            } label: {
                Label("举一反三 · 生成同类题", systemImage: "wand.and.stars")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.accent(colorScheme))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(AppTheme.accent(colorScheme).opacity(0.12))
                    )
            }
            .buttonStyle(PressableButtonStyle())
        }
    }

    private var headerCard: some View {
        GlassCard(
            radius: 22,
            padding: 18,
            level: .hero,
            glow: AppTheme.subjectColor(stat.subject, colorScheme).opacity(0.25)
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    SubjectIconContainer(subject: stat.subject, size: 48)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(stat.name)
                            .font(.title2.weight(.bold))
                            .lineLimit(2)

                        HStack(spacing: 8) {
                            SubjectBadge(subject: stat.subject)

                            if let reason = kpErrorReasonText(stat.topErrorReasonRaw) {
                                Text("主要错因 \(reason)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Spacer(minLength: 0)
                }

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12)
                    ],
                    spacing: 12
                ) {
                    statItem(title: "已确认错题", value: "\(stat.confirmedCount)", icon: "doc.text")
                    statItem(title: "未掌握", value: "\(stat.notMasteredCount)", icon: "exclamationmark.triangle")
                    statItem(title: "累计做错", value: "\(stat.totalWrongCount)", icon: "chart.bar.xaxis")
                    statItem(title: "知识卡（到期\(stat.cardDueCount)）", value: "\(stat.cardCount)", icon: "rectangle.on.rectangle")
                }

                Divider()
                    .opacity(0.5)

                VStack(alignment: .leading, spacing: 6) {
                    Label("最近做错：\(lastWrongText)", systemImage: "clock")

                    if let reason = kpErrorReasonText(stat.topErrorReasonRaw) {
                        Label("主要错因：\(reason)", systemImage: "flag")
                    } else {
                        Label("主要错因：暂无", systemImage: "flag")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func statItem(title: String, value: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(AppTheme.subjectColor(stat.subject, colorScheme))
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                    .font(.headline)
                    .monospacedDigit()

                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var redoSection: some View {
        GlassCard(
            radius: 18,
            padding: 16,
            level: .regular,
            glow: AppTheme.subjectColor(stat.subject, colorScheme).opacity(0.16)
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Button(action: startRedo) {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.clockwise.circle.fill")
                        Text("专项重做")
                        Spacer()

                        if !redoSortedMistakes.isEmpty {
                            Text("\(redoSortedMistakes.count) 题")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(.thinMaterial, in: Capsule())
                        }
                    }
                    .font(.headline)
                    .foregroundStyle(redoSortedMistakes.isEmpty ? Color.primary.opacity(0.45) : AppTheme.accent(colorScheme))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 14)
                    .background(
                        AppTheme.subjectColor(stat.subject, colorScheme)
                            .opacity(redoSortedMistakes.isEmpty ? 0.08 : 0.18),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                AppTheme.subjectColor(stat.subject, colorScheme)
                                    .opacity(redoSortedMistakes.isEmpty ? 0.15 : 0.35),
                                lineWidth: 1
                            )
                    }
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(redoSortedMistakes.isEmpty)

                if redoSortedMistakes.isEmpty {
                    Text("暂无关联错题，专项重做不可用。给错题填写该知识点后再试。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("共 \(redoSortedMistakes.count) 道关联错题，优先未掌握，并按下次复习日期排序。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var mistakesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("关联错题", count: mistakes.count)

            if mistakes.isEmpty {
                KPInlineEmptyView(
                    icon: "doc.text",
                    title: "暂无关联错题",
                    message: "给错题填写该知识点后会显示在这里。"
                )
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(displayedMistakes) { mistake in
                        NavigationLink {
                            MistakeDetailView(mistakeId: mistake.id, initialMistake: mistake)
                        } label: {
                            mistakeRow(mistake)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func mistakeRow(_ mistake: Mistake) -> some View {
        GlassCard(radius: 14, padding: 12, level: .thin) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    Text(mistakePreview(mistake))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Spacer(minLength: 8)

                    MasteryBadge(status: mistake.mastery, subject: mistake.subject)
                }

                HStack(spacing: 8) {
                    Label(mistake.errorReason.rawValue, systemImage: "flag")
                    Spacer()
                    Text("下次复习 \(kpFormatDate(mistake.nextReviewDate))")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var cardsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("关联知识卡", count: cards.count)

            if cards.isEmpty {
                KPInlineEmptyView(
                    icon: "rectangle.on.rectangle",
                    title: "暂无关联知识卡",
                    message: "创建知识卡并关联该知识点后会显示在这里。"
                )
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(displayedCards) { card in
                        NavigationLink {
                            KnowledgeCardDetailView(cardId: card.id, initialCard: card)
                        } label: {
                            cardRow(card)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func cardRow(_ card: KnowledgeCard) -> some View {
        GlassCard(radius: 14, padding: 12, level: .thin) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 10) {
                    Text(card.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)

                    Spacer(minLength: 8)

                    MasteryBadge(status: card.mastery, subject: card.subject)
                }

                Text(card.front.isEmpty ? "（暂无正面内容）" : card.front)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                HStack(spacing: 8) {
                    SubjectBadge(subject: card.subject)
                    Spacer()
                    Text("下次复习 \(kpFormatDate(card.nextReviewDate))")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var redoCover: some View {
        ZStack {
            AuroraBackground()
                .ignoresSafeArea()

            if redoIndex < redoMistakes.count {
                VStack(spacing: 0) {
                    redoTopBar

                    MistakeRedoView(
                        mistake: redoMistakes[redoIndex],
                        embedded: true,
                        finishTitle: redoIndex == redoMistakes.count - 1 ? "完成全部" : "下一题",
                        onAssessed: { result, mistake in
                            redoResults[mistake.id] = result
                        },
                        onFinished: {
                            guard redoIndex < redoMistakes.count else { return }
                            withAnimation(AppTheme.standardSpring) {
                                redoIndex += 1
                            }
                        }
                    )
                    .id(redoMistakes[redoIndex].id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                redoSummaryView
            }
        }
    }

    private var redoTopBar: some View {
        HStack {
            Button {
                showRedo = false
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .buttonStyle(PressableButtonStyle())

            Spacer()

            VStack(spacing: 2) {
                Text("专项重做")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text("第 \(redoIndex + 1)/共 \(redoMistakes.count) 题")
                    .font(.headline)
                    .monospacedDigit()
            }

            Spacer()

            Color.clear
                .frame(width: 36, height: 36)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    private var redoSummaryView: some View {
        VStack(spacing: 20) {
            Spacer()

            SubjectIconContainer(subject: stat.subject, size: 64)

            VStack(spacing: 6) {
                Text("专项重做完成")
                    .font(.title2.weight(.bold))

                Text("共完成 \(redoMistakes.count) 题")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                summaryCount(result: .independent, title: "独立做对", icon: "checkmark.circle.fill", color: .green)
                summaryCount(result: .hinted, title: "提示后做对", icon: "hand.raised.circle.fill", color: .orange)
                summaryCount(result: .wrong, title: "做错", icon: "xmark.circle.fill", color: .red)
            }
            .padding(.horizontal, 16)

            Spacer()

            Button {
                showRedo = false
            } label: {
                Text("关闭")
                    .font(.headline)
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        AppTheme.accent(colorScheme),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
            }
            .buttonStyle(PressableButtonStyle())
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func summaryCount(result: ReviewResult, title: String, icon: String, color: Color) -> some View {
        let count = resultCount(result)

        return VStack(spacing: 6) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(color)

            Text("\(count)")
                .font(.title3.weight(.bold))
                .monospacedDigit()

            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func resultCount(_ result: ReviewResult) -> Int {
        redoResults.values.filter { $0.rawValue == result.rawValue }.count
    }

    private func startRedo() {
        let sorted = redoSortedMistakes
        guard !sorted.isEmpty else { return }

        redoMistakes = sorted
        redoIndex = 0
        redoResults = [:]
        showRedo = true
    }

    private var redoSortedMistakes: [Mistake] {
        // S10：未验证变式不进专项重做（正式复习），确认后自动放行
        mistakes.filter { $0.variantState != "未验证" }.sorted { lhs, rhs in
            let leftPriority = kpMasteryPriority(lhs.mastery)
            let rightPriority = kpMasteryPriority(rhs.mastery)

            if leftPriority != rightPriority {
                return leftPriority < rightPriority
            }

            if lhs.nextReviewDate != rhs.nextReviewDate {
                return lhs.nextReviewDate < rhs.nextReviewDate
            }

            return lhs.id < rhs.id
        }
    }

    private var displayedMistakes: [Mistake] {
        mistakes.sorted { lhs, rhs in
            if lhs.nextReviewDate != rhs.nextReviewDate {
                return lhs.nextReviewDate < rhs.nextReviewDate
            }
            return lhs.id < rhs.id
        }
    }

    private var displayedCards: [KnowledgeCard] {
        cards.sorted { lhs, rhs in
            if lhs.nextReviewDate != rhs.nextReviewDate {
                return lhs.nextReviewDate < rhs.nextReviewDate
            }
            return lhs.title < rhs.title
        }
    }

    private var lastWrongText: String {
        stat.lastWrongDate.map { kpFormatDate($0) } ?? "暂无"
    }

    private func mistakePreview(_ mistake: Mistake) -> String {
        let text = mistake.questionText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            return text
        }

        let latex = mistake.questionLatex.trimmingCharacters(in: .whitespacesAndNewlines)
        if !latex.isEmpty {
            return latex
        }

        return "（暂无题目预览）"
    }

    private func sectionHeader(_ title: String, count: Int? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.title3.weight(.semibold))

            if let count {
                Text("\(count)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.thinMaterial, in: Capsule())
            }

            Spacer()
        }
    }

    private func reloadData() {
        let name = stat.name
        let subject = stat.subject

        mistakes = database.mistakesForKnowledgePoint(name: name, subject: subject)
        cards = database.cardsForKnowledgePoint(name: name, subject: subject)

        if let updated = database.knowledgePointStats(subject: subject).first(where: {
            $0.name == name && $0.subjectRaw == subject.rawValue
        }) {
            stat = updated
        }
    }
}

private struct KPInlineEmptyView: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))

                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private enum KPFormatters {
    static let dateTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy/M/d HH:mm"
        return formatter
    }()
}

private func kpFormatDate(_ date: Date) -> String {
    KPFormatters.dateTime.string(from: date)
}

private func kpErrorReasonText(_ raw: String?) -> String? {
    guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return nil
    }
    return ErrorReason(rawValue: raw)?.rawValue ?? raw
}

private func kpMasteryPriority(_ status: MasteryStatus) -> Int {
    switch status {
    case .notMastered:
        return 0
    case .reviewing:
        return 1
    case .mastered:
        return 2
    }
}
