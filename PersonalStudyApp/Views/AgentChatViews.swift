import SwiftUI

struct AgentBriefingCard: View {
    @EnvironmentObject private var database: AppDatabase
    @AppStorage(AgentSettingsKeys.briefing) private var briefingEnabled = true

    @State private var profile: AgentProfile?
    @State private var showReview = false
    @State private var showChat = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if briefingEnabled {
            card
        } else {
            EmptyView()
        }
    }

    private var dueCount: Int {
        database.todayStats().dueCount
    }

    private var overdueSummary: OverdueSummary {
        CatchUpService.overdueSummary(database: database)
    }

    private var weakestPoint: KnowledgePointStat? {
        database.knowledgePointStats(subject: nil)
            .max(by: { $0.weaknessScore < $1.weaknessScore })
    }

    private var card: some View {
        GlassCard(radius: 26, padding: 22, level: .hero) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(AppTheme.accent(colorScheme))
                    Text("Sage 今日简报")
                        .font(.headline)
                    Spacer()
                    Text(timeText())
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let p = profile, !p.summaryText.isEmpty {
                    Text(p.summaryText)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("我在帮你看着进度，先开始一小段复习吧。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Divider().opacity(0.4)

                VStack(alignment: .leading, spacing: 6) {
                    bullet(
                        icon: "clock.arrow.circlepath",
                        text: overdueSummary.briefingText,
                        warn: overdueSummary.overdue > 0
                    )
                    if overdueSummary.cardsDue > 0 {
                        bullet(
                            icon: "rectangle.stack.fill",
                            text: "还有 \(overdueSummary.cardsDue) 张知识卡到期，一起翻一遍。"
                        )
                    }

                    if let w = weakestPoint {
                        bullet(
                            icon: "exclamationmark.triangle.fill",
                            text: "最危险的是「\(w.name)」，薄弱分 \(String(format: "%.1f", w.weaknessScore))。",
                            warn: w.weaknessScore > 0.6
                        )
                    }

                    if let p = profile {
                        if p.reviewedToday > 0 {
                            bullet(
                                icon: "checkmark.circle.fill",
                                text: dueCount > 0
                                    ? "昨天复习了 \(p.reviewedToday) 道，还有 \(dueCount) 道等着，继续。"
                                    : "昨天复习了 \(p.reviewedToday) 道，今天已经清空。"
                            )
                        } else {
                            bullet(
                                icon: "leaf.fill",
                                text: dueCount > 0
                                    ? "昨天没怎么复习，今天有 \(dueCount) 道堆着要还。"
                                    : "昨天没怎么复习，今天先从一道热身吧。"
                            )
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        showReview = true
                    } label: {
                        Text("开始它安排的复习")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(AppTheme.accent(colorScheme).opacity(0.9))
                            )
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(PressableButtonStyle())

                    Button {
                        showChat = true
                    } label: {
                        Text("跟助手说句话")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color(.secondarySystemBackground))
                            )
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(PressableButtonStyle())
                }
                .font(.subheadline.weight(.semibold))
            }
        }
        .sheet(isPresented: $showReview) {
            DailyReviewView()
                .environmentObject(database)
        }
        .sheet(isPresented: $showChat) {
            AgentChatView()
                .environmentObject(database)
        }
        .onAppear {
            profile = AgentCenter.shared.refreshProfile(database: database)
            AgentReminderService.refresh(database: database)
        }
    }

    @ViewBuilder
    private func bullet(icon: String, text: String, warn: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(warn ? Color.red : AppTheme.accent(colorScheme))
                .padding(.top, 2)
            Text(text)
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func timeText() -> String {
        let hour = Calendar.current.component(.hour, from: Date())
        if hour < 5 { return "夜深了" }
        if hour < 9 { return "早上好" }
        if hour < 12 { return "上午好" }
        if hour < 14 { return "中午好" }
        if hour < 18 { return "下午好" }
        return "晚上好"
    }
}

struct AgentChatView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var messages: [ChatMessage] = []
    @State private var input = ""
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var pendingReply: String?
    @State private var pendingActions: [AgentPlannedAction] = []
    @State private var actionResults: [String] = []
    @State private var showUndo = false
    @State private var showSettingsHint = false
    @FocusState private var inputFocused: Bool

    struct ChatMessage: Identifiable {
        let id = UUID()
        let isUser: Bool
        var text: String
    }

    private let quickPrompts = [
        "帮我把物理错题整理一下",
        "明天考试帮我排计划",
        "总结一下我的学习情况",
        "把每日复习调到15道"
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                messageList
                if let errorText {
                    errorBanner(errorText)
                }
                if showUndo {
                    undoBar
                }
                if messages.count <= 1 && !isLoading {
                    quickChips
                }
                inputBar
            }
            .background(AuroraBackground())
            .navigationTitle("Sage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                if messages.isEmpty {
                    messages.append(ChatMessage(
                        isUser: false,
                        text: "我是 Sage。整理错题、排计划、出卡片，跟我说一声就行。"
                    ))
                }
            }
        }
    }

    // MARK: - List

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(messages) { m in
                        bubble(m)
                            .id(m.id)
                    }
                    if isLoading {
                        loadingRow
                    }
                    if let pendingReply {
                        pendingSection(pendingReply)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 12)
            }
            .onChange(of: messages.count) { _, _ in
                if let last = messages.last {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
            .onChange(of: pendingActions.count) { _, _ in
                if !pendingActions.isEmpty {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("pending-anchor", anchor: .bottom)
                    }
                }
            }
        }
    }

    private var loadingRow: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text("Sage 正在想…")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func bubble(_ m: ChatMessage) -> some View {
        HStack {
            if m.isUser { Spacer(minLength: 40) }
            Text(m.text)
                .font(.callout)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(m.isUser
                              ? AppTheme.accent(colorScheme).opacity(0.92)
                              : Color(.secondarySystemBackground))
                )
                .foregroundStyle(m.isUser ? Color.white : Color.primary)
                .fixedSize(horizontal: false, vertical: true)
            if !m.isUser { Spacer(minLength: 40) }
        }
    }

    // MARK: - Pending

    @ViewBuilder
    private func pendingSection(_ reply: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(reply)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            if !pendingActions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("将要做")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ForEach(pendingActions) { a in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "circle.fill")
                                .font(.system(size: 5))
                                .padding(.top, 6)
                                .foregroundStyle(AppTheme.accent(colorScheme))
                            Text(a.describe)
                                .font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        executePending()
                    } label: {
                        Text("确认执行")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(AppTheme.accent(colorScheme))
                            )
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(isLoading)

                    Button {
                        pendingActions = []
                        pendingReply = nil
                    } label: {
                        Text("取消")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color(.tertiarySystemBackground))
                            )
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(PressableButtonStyle())
                }
                .font(.footnote.weight(.semibold))
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemBackground).opacity(0.7))
        )
        .id("pending-anchor")
    }

    // MARK: - Undo

    private var undoBar: some View {
        HStack {
            Spacer()
            Button {
                let r = AgentActionService.undoLast(database: database)
                messages.append(ChatMessage(isUser: false, text: r))
                showUndo = false
            } label: {
                Label("撤销上一步", systemImage: "arrow.uturn.backward")
                    .font(.footnote.weight(.semibold))
            }
            .buttonStyle(PressableButtonStyle())
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                Capsule().fill(Color(.secondarySystemBackground))
            )
            .padding(.trailing, 16)
        }
        .padding(.bottom, 6)
    }

    // MARK: - Quick chips

    private var quickChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(quickPrompts, id: \.self) { p in
                    Button {
                        input = p
                        send()
                    } label: {
                        Text(p)
                            .font(.footnote)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                Capsule().fill(Color(.secondarySystemBackground))
                            )
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 8)
    }

    // MARK: - Input bar

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("跟 Sage 说点什么…", text: $input, axis: .vertical)
                .lineLimit(1...4)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
                .focused($inputFocused)
                .submitLabel(.send)

            Button {
                send()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(
                        canSend ? AppTheme.accent(colorScheme) : Color.gray.opacity(0.4)
                    )
            }
            .disabled(!canSend)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private var canSend: Bool {
        !isLoading && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Error banner

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Actions

    private func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isLoading else { return }

        messages.append(ChatMessage(isUser: true, text: text))
        input = ""
        errorText = nil
        pendingActions = []
        pendingReply = nil
        isLoading = true
        inputFocused = false

        Task {
            do {
                let result = try await AgentActionService.plan(database: database, userText: text)
                self.isLoading = false
                if result.actions.isEmpty {
                    self.messages.append(ChatMessage(
                        isUser: false,
                        text: result.reply.isEmpty ? "我先记下了。" : result.reply
                    ))
                    self.pendingReply = nil
                    self.pendingActions = []
                } else {
                    self.pendingReply = result.reply.isEmpty ? "我准备做这些事，确认一下？" : result.reply
                    self.pendingActions = result.actions
                }
            } catch {
                self.isLoading = false
                if let le = error as? LocalizedError, let d = le.errorDescription {
                    self.errorText = d
                } else {
                    self.errorText = "出错了：\(chineseErrorMessage(error))"
                }
                if error is AgentActionService.PlanError {
                    self.showSettingsHint = true
                }
            }
        }
    }

    private func executePending() {
        guard !pendingActions.isEmpty, !isLoading else { return }
        isLoading = true
        var results: [String] = []
        var canUndo = false
        for a in pendingActions {
            let r = AgentActionService.execute(database: database, action: a)
            results.append("✅ \(a.describe)\n\(r)")
            if a.type != "summarize" { canUndo = true }
        }
        messages.append(ChatMessage(isUser: false, text: results.joined(separator: "\n")))
        pendingActions = []
        pendingReply = nil
        isLoading = false
        showUndo = canUndo
    }
}
