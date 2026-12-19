import SwiftUI

private enum IntakePhase {
    case asking
    case analyzing
    case done
}

struct AgentMistakeIntakeView: View {
    let mistakeId: String
    let onDone: () -> Void

    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var center = AgentCenter.shared

    @State private var note: String = ""
    @State private var phase: IntakePhase = .asking
    @State private var failed: Bool = false
    @State private var hasSeenRunning: Bool = false

    private let quickOptions: [String] = [
        "概念没懂", "算错了", "看错题了", "没思路", "记不清了"
    ]

    private var currentJob: AgentJob? {
        center.jobs.first { $0.targetId == mistakeId && $0.kind == "mistake" }
    }

    var body: some View {
        ZStack {
            AuroraBackground().ignoresSafeArea()

            ScrollView {
                VStack(spacing: 16) {
                    questionCard

                    switch phase {
                    case .asking:
                        inputCard
                        actionButtons
                    case .analyzing:
                        analyzingCard
                    case .done:
                        resultCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
            }
        }
        .navigationTitle("错题复盘")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: center.jobs.map(\.statusText).joined()) { _, _ in
            updatePhaseFromJobs()
        }
    }

    private var questionCard: some View {
        GlassCard(radius: 20, padding: 18, level: .regular) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.title3)
                    .foregroundStyle(AppTheme.accent(colorScheme))
                VStack(alignment: .leading, spacing: 8) {
                    Text("这题你当时怎么想的？卡在哪一步？")
                        .font(.headline)
                    Text("图片里的手写过程我会一起看，你补一句就行，不想说也能直接分析。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var inputCard: some View {
        GlassCard(radius: 20, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 12) {
                Text("补充一句（可选）")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                TextField("比如：化简时忘了分母不能为零…", text: $note, axis: .vertical)
                    .lineLimit(3...6)
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(.secondarySystemBackground))
                    )

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(quickOptions, id: \.self) { option in
                            chipButton(option)
                        }
                    }
                }
            }
        }
    }

    private func chipButton(_ option: String) -> some View {
        let selected = note.contains(option)
        return Button {
            appendChip(option)
        } label: {
            Text(option)
                .font(.footnote)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(
                        selected
                        ? AppTheme.accent(colorScheme).opacity(0.18)
                        : Color(.tertiarySystemBackground)
                    )
                )
                .overlay(
                    Capsule().stroke(
                        selected
                        ? AppTheme.accent(colorScheme).opacity(0.4)
                        : Color(.separator),
                        lineWidth: 0.5
                    )
                )
                .foregroundStyle(selected ? AppTheme.accent(colorScheme) : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            Button {
                startAnalysis()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                    Text("让 Agent 分析")
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AppTheme.accent(colorScheme))
                )
                .foregroundStyle(.white)
            }
            .buttonStyle(PressableButtonStyle())

            Button {
                skip()
            } label: {
                Text("先跳过")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
        }
    }

    private var analyzingCard: some View {
        GlassCard(radius: 20, padding: 18, level: .regular) {
            VStack(spacing: 14) {
                ProgressView()
                    .scaleEffect(1.2)

                Text("Agent 正在分析这道题…")
                    .font(.headline)

                if let job = currentJob {
                    Text(job.statusText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    Text("已排队，稍等片刻")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Button(role: .destructive) {
                    cancelAnalysis()
                } label: {
                    Text("取消")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var resultCard: some View {
        GlassCard(radius: 20, padding: 18, level: .hero) {
            VStack(spacing: 14) {
                Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                    .font(.largeTitle)
                    .foregroundStyle(failed ? Color.orange : Color.green)

                Text(failed ? "分析没能完成" : "分析完成")
                    .font(.headline)

                if let job = currentJob {
                    Text(job.statusText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                if !center.lastMessage.isEmpty {
                    Text(center.lastMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 2)
                }

                Button {
                    finishAndClose()
                } label: {
                    Text("知道了")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(AppTheme.accent(colorScheme))
                        )
                        .foregroundStyle(.white)
                }
                .buttonStyle(PressableButtonStyle())
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func appendChip(_ option: String) {
        if note.isEmpty {
            note = option
        } else if !note.contains(option) {
            note += "，" + option
        }
    }

    private func startAnalysis() {
        hasSeenRunning = false
        failed = false
        phase = .analyzing
        center.enqueueMistakeAnalysis(database: database, mistakeId: mistakeId, userNote: note)
        updatePhaseFromJobs()
    }

    private func cancelAnalysis() {
        if let job = currentJob {
            center.cancelJob(job.id, database: database)
        }
        dismiss()
    }

    private func skip() {
        onDone()
        dismiss()
    }

    private func finishAndClose() {
        onDone()
        dismiss()
    }

    private func updatePhaseFromJobs() {
        guard phase == .analyzing else { return }
        guard let job = currentJob else { return }

        let text = job.statusText.lowercased()

        if job.isFailed || text.contains("failed") || text.contains("失败") {
            failed = true
            phase = .done
            return
        }
        if text.contains("done") || text.contains("完成") || text.contains("success") {
            failed = false
            phase = .done
            return
        }
        if job.isRunning {
            hasSeenRunning = true
            phase = .analyzing
            return
        }
        if hasSeenRunning {
            failed = false
            phase = .done
        }
    }
}

struct AgentStatusCard: View {
    @EnvironmentObject private var database: AppDatabase
    @ObservedObject private var center = AgentCenter.shared
    @ObservedObject private var bankCenter = AgentBankCenter.shared
    @State private var pendingCount: Int = 0

    private var visibleJobs: [AgentJob] {
        center.jobs.filter { $0.isRunning || $0.isFailed }
            + bankCenter.jobs.filter { $0.isRunning || $0.isFailed }
    }

    private var hasContent: Bool {
        !center.lastMessage.isEmpty || !bankCenter.lastMessage.isEmpty || !visibleJobs.isEmpty || pendingCount > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasContent {
                GlassCard(radius: 20, padding: 16, level: .regular) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(.secondary)
                            Text("学习助手")
                                .font(.headline)
                        }

                        if !bankCenter.lastMessage.isEmpty {
                            Text(bankCenter.lastMessage)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if !center.lastMessage.isEmpty {
                            Text(center.lastMessage)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if !visibleJobs.isEmpty {
                            VStack(spacing: 8) {
                                ForEach(visibleJobs) { job in
                                    jobRow(job)
                                }
                            }
                        }

                        if pendingCount > 0 {
                            HStack(spacing: 8) {
                                Image(systemName: "questionmark.bubble.fill")
                                    .foregroundStyle(.orange)
                                Text("有 \(pendingCount) 道题等你确认")
                                    .font(.subheadline)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onAppear {
            refreshPending()
        }
        .onChange(of: center.jobs.map(\.statusText).joined()) { _, _ in
            refreshPending()
        }
    }

    private func jobRow(_ job: AgentJob) -> some View {
        HStack(spacing: 10) {
            Image(systemName: job.isFailed ? "exclamationmark.triangle.fill" : "hourglass")
                .font(.footnote)
                .foregroundStyle(job.isFailed ? Color.orange : Color.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(job.title)
                    .font(.subheadline)
                    .lineLimit(1)
                Text(job.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)

            if job.isFailed {
                Button {
                    if job.kind.hasPrefix("bank") {
                        bankCenter.retryJob(database: database, job: job)
                    } else {
                        center.retryJob(database: database, job: job)
                    }
                } label: {
                    Text("重试")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
                .buttonStyle(.plain)
            }
            if job.isRunning && !job.isFailed {
                Button {
                    if job.kind.hasPrefix("bank") {
                        bankCenter.cancelJob(job.id, database: database)
                    } else {
                        center.cancelJob(job.id, database: database)
                    }
                } label: {
                    Text("取消")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func refreshPending() {
        pendingCount = center.pendingAskCount(database: database)
    }
}

struct AgentProfileCard: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme
    @State private var profile: AgentProfile?

    var body: some View {
        Group {
            if let profile, !profile.summaryText.isEmpty {
                GlassCard(radius: 20, padding: 16, level: .regular) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "person.crop.circle.badge.checkmark")
                                .foregroundStyle(AppTheme.accent(colorScheme))
                            Text("助手记着你的情况")
                                .font(.headline)
                        }
                        Text(profile.summaryText)
                            .font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !profile.weakPoints.isEmpty {
                            Text("薄弱点：" + profile.weakPoints.joined(separator: "、"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if !profile.errorReasonTop.isEmpty {
                            Text("常犯错因：" + profile.errorReasonTop.joined(separator: "、"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text(profile.rhythmText)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .onAppear {
            if UserDefaults.standard.agentEnabled {
                profile = AgentCenter.shared.refreshProfile(database: database)
            }
        }
    }
}
