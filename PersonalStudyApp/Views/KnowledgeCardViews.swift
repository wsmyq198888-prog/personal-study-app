import SwiftUI

// MARK: - 知识卡列表页

struct KnowledgeCardsView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedSubject: Subject?
    @State private var searchText: String = ""
    @State private var cards: [KnowledgeCard] = []
    @State private var isEditorPresented = false
    @State private var showExport = false

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        subjectFilterBar

                        if cards.isEmpty {
                            emptyView
                                .padding(.top, 36)
                        } else {
                            LazyVStack(spacing: 12) {
                                ForEach(cards.indices, id: \.self) { index in
                                    let card = cards[index]
                                    NavigationLink {
                                        KnowledgeCardDetailView(cardId: card.id, initialCard: card)
                                    } label: {
                                        KnowledgeCardRowView(card: card)
                                    }
                                    .buttonStyle(PressableButtonStyle())
                                    .staggeredEntrance(index: index)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
                .scrollDismissesKeyboard(.immediately)
            }
            .navigationTitle("知识卡")
            .searchable(text: $searchText,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "搜索标题、正文或知识点")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showExport = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("导出 PDF")

                    Button {
                        isEditorPresented = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .accessibilityLabel("新建知识卡")
                }
            }
            .sheet(isPresented: $showExport) {
                ExportCenterView(initialTab: .cards)
                    .environmentObject(database)
            }
            .sheet(isPresented: $isEditorPresented) {
                KnowledgeCardEditorView { reload() }
                    .environmentObject(database)
            }
            .onAppear { reload() }
            .onChange(of: database.dataVersion) { _, _ in reload() }
            .onChange(of: selectedSubject) { _, _ in reload() }
            .onChange(of: searchText) { _, _ in reload() }
        }
    }

    private var subjectFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(title: "全部",
                           icon: "square.grid.2x2",
                           color: AppTheme.accent(colorScheme),
                           isSelected: selectedSubject == nil) {
                    withAnimation(AppTheme.standardSpring) {
                        selectedSubject = nil
                    }
                }

                ForEach(Subject.allCases, id: \.self) { subject in
                    FilterChip(title: subject.rawValue,
                               icon: AppTheme.subjectIcon(subject),
                               color: AppTheme.subjectColor(subject, colorScheme),
                               isSelected: selectedSubject == subject) {
                        withAnimation(AppTheme.standardSpring) {
                            selectedSubject = subject
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
        }
    }

    private var emptyView: some View {
        EmptyStateView(icon: "rectangle.stack",
                       title: isEmptyByFilter ? "还没有知识卡" : "没有找到知识卡",
                       message: isEmptyByFilter ? "把重要概念整理成卡片，翻一翻就能记住。" : "换个关键词或科目再试试。",
                       actionTitle: "新建知识卡",
                       action: { isEditorPresented = true })
            .frame(maxWidth: .infinity)
    }

    private var isEmptyByFilter: Bool {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedSubject == nil
    }

    private func reload() {
        let result = database.fetchKnowledgeCards(subject: selectedSubject, searchText: searchText)
        cards = result
    }
}

// MARK: - 列表行

private struct KnowledgeCardRowView: View {
    let card: KnowledgeCard
    @Environment(\.colorScheme) private var colorScheme

    private var tint: Color {
        AppTheme.subjectColor(card.subject, colorScheme)
    }

    private var displayTitle: String {
        let trimmed = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名知识卡" : trimmed
    }

    private var previewText: String {
        let raw: String = card.front.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? card.back : card.front
        return raw
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        GlassCard(radius: 18, padding: 14, level: .regular, glow: tint.opacity(0.20)) {
            HStack(alignment: .top, spacing: 12) {
                SubjectIconContainer(subject: card.subject, size: 42)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        Text(displayTitle)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        MasteryBadge(status: card.mastery, subject: card.subject)
                    }

                    if !previewText.isEmpty {
                        Text(previewText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !card.knowledgePoints.isEmpty {
                        KnowledgePointChipsView(points: card.knowledgePoints, tint: tint)
                    }

                    HStack(spacing: 6) {
                        Text(card.subject.rawValue)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(tint)
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(kcUpdatedLabel(card.updatedAt))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }
}

// MARK: - 知识点小标签

private struct KnowledgePointChipsView: View {
    let points: [String]
    let tint: Color

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(points.prefix(3).enumerated()), id: \.offset) { _, point in
                Text(point)
                    .font(.caption2)
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule(style: .continuous).fill(tint.opacity(0.14)))
            }

            if points.count > 3 {
                Text("+\(points.count - 3)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
            }

            Spacer(minLength: 0)
        }
    }
}

// MARK: - 知识卡详情（翻卡自测）

struct KnowledgeCardDetailView: View {
    private let cardId: String
    @State private var card: KnowledgeCard

    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var isFlipped = false
    @State private var hasRevealed = false
    @State private var isEditorPresented = false
    @State private var isDeleteAlertPresented = false
    @State private var errorMessage: String?
    @State private var assessmentMessage: String?
    // S05 本页只评一次：连点不重复落库（退出重进可再评）
    @State private var hasAssessed = false
    @State private var reviewToken = UUID().uuidString

    init(cardId: String, initialCard: KnowledgeCard) {
        self.cardId = cardId
        _card = State(initialValue: initialCard)
    }

    var body: some View {
        ZStack {
            AuroraBackground()
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 16) {
                    flipCard
                    infoCard

                    if hasRevealed {
                        assessmentCard
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }

                    actionRow
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 40)
            }
        }
        .navigationTitle(displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .alert("操作失败", isPresented: errorBinding) {
            Button("好", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "请稍后重试。")
        }
        .alert("删除知识卡", isPresented: $isDeleteAlertPresented) {
            Button("取消", role: .cancel) { }
            Button("删除", role: .destructive) { deleteCard() }
        } message: {
            Text("删除后无法恢复，确定要删除这张知识卡吗？")
        }
        .sheet(isPresented: $isEditorPresented) {
            KnowledgeCardEditorView(existing: card) { reloadCard() }
                .environmentObject(database)
        }
        .onAppear { reloadCard() }
        .onChange(of: database.dataVersion) { _, _ in reloadCard() }
    }

    // MARK: 翻卡

    private var flipCard: some View {
        ZStack {
            frontFace
                .opacity(isFlipped ? 0 : 1)

            backFace
                .opacity(isFlipped ? 1 : 0)
                .rotation3DEffect(.degrees(180),
                                  axis: (x: 0, y: 1, z: 0),
                                  anchor: .center,
                                  perspective: 0)
        }
        .rotation3DEffect(.degrees(isFlipped ? 180 : 0),
                          axis: (x: 0, y: 1, z: 0),
                          anchor: .center,
                          perspective: 0.5)
        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .onTapGesture {
            withAnimation(AppTheme.flipSpring) {
                isFlipped.toggle()
                if isFlipped {
                    hasRevealed = true
                }
            }
        }
        .accessibilityAddTraits(.isButton)
    }

    private var frontFace: some View {
        GlassCard(radius: 24,
                  padding: 20,
                  level: .hero,
                  glow: AppTheme.subjectColor(card.subject, colorScheme).opacity(0.35)) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    SubjectBadge(subject: card.subject)
                    Spacer(minLength: 0)
                    MasteryBadge(status: card.mastery, subject: card.subject)
                }

                Text(displayTitle)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                LatexTextView(text: frontText, fontSize: 18)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    Image(systemName: "hand.tap")
                    Text("点按翻面")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 230, alignment: .topLeading)
        }
    }

    private var backFace: some View {
        GlassCard(radius: 24,
                  padding: 20,
                  level: .hero,
                  glow: AppTheme.subjectColor(card.subject, colorScheme).opacity(0.28)) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "lightbulb")
                        .font(.caption)
                    Text("背面 · \(card.subject.rawValue)")
                        .font(.caption.weight(.medium))
                    Spacer(minLength: 0)
                    MasteryBadge(status: card.mastery, subject: card.subject)
                }
                .foregroundStyle(.secondary)

                if backText.isEmpty {
                    Text("这张卡还没有填写背面内容。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    LatexTextView(text: backText, fontSize: 17)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    Image(systemName: "hand.tap")
                    Text("点按翻回")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 230, alignment: .topLeading)
        }
    }

    // MARK: 信息卡

    private var infoCard: some View {
        GlassCard(radius: 18, padding: 16, level: .thin) {
            VStack(alignment: .leading, spacing: 14) {
                infoRow(title: "科目", icon: "book.closed") {
                    HStack(spacing: 8) {
                        SubjectIconContainer(subject: card.subject, size: 24)
                        Text(card.subject.rawValue)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                    }
                }

                Divider().opacity(0.4)

                infoRow(title: "掌握状态", icon: "chart.bar") {
                    HStack(spacing: 8) {
                        MasteryBadge(status: card.mastery, subject: card.subject)
                        Text("下次复习 \(kcDayLabel(card.nextReviewDate))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider().opacity(0.4)

                infoRow(title: "知识点", icon: "tag") {
                    if card.knowledgePoints.isEmpty {
                        Text("暂无")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        KnowledgePointChipsView(points: card.knowledgePoints,
                                                tint: AppTheme.subjectColor(card.subject, colorScheme))
                    }
                }

                Divider().opacity(0.4)

                infoRow(title: "来源", icon: "link") {
                    Text(sourceDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func infoRow<Content: View>(title: String,
                                        icon: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 自评

    private var assessmentPreviews: [ReviewResult: String] {
        FSRSScheduler.previewLabels(for: card.fsrsState)
    }

    private var assessmentCard: some View {
        GlassCard(radius: 18,
                  padding: 16,
                  level: .regular,
                  glow: AppTheme.accent(colorScheme).opacity(0.20)) {
            VStack(alignment: .leading, spacing: 12) {
                Text("回忆感觉怎么样？")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)

                Text("根据刚才的回忆情况选择，按钮下方是下次复习时间；难题排得密、易题拉得长。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    assessButton(title: "会",
                                 preview: assessmentPreviews[.independent],
                                 icon: "checkmark.seal.fill",
                                 tint: .green) {
                        assess(.independent)
                    }

                    assessButton(title: "模糊",
                                 preview: assessmentPreviews[.hinted],
                                 icon: "arrow.counterclockwise",
                                 tint: .orange) {
                        assess(.hinted)
                    }

                    assessButton(title: "不会",
                                 preview: assessmentPreviews[.wrong],
                                 icon: "xmark.circle.fill",
                                 tint: .red) {
                        assess(.wrong)
                    }
                }

                if let message = assessmentMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                        Text(message)
                            .font(.caption)
                    }
                    .foregroundStyle(.green)
                    .transition(.opacity)
                }
            }
        }
    }

    private func assessButton(title: String,
                              preview: String?,
                              icon: String,
                              tint: Color,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                HStack(spacing: 4) {
                    Image(systemName: icon)
                        .font(.footnote.weight(.semibold))
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                }
                if let preview {
                    Text(preview)
                        .font(.caption2)
                        .opacity(0.85)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .foregroundStyle(tint)
            .background(Capsule(style: .continuous).fill(tint.opacity(0.14)))
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(tint.opacity(0.35), lineWidth: 1)
            )
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(hasAssessed)
        .opacity(hasAssessed ? 0.45 : 1)
    }

    // MARK: 操作

    private var actionRow: some View {
        HStack(spacing: 12) {
            Button {
                isEditorPresented = true
            } label: {
                Label("编辑", systemImage: "square.and.pencil")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .foregroundStyle(AppTheme.accent(colorScheme))
                    .background(Capsule(style: .continuous).fill(AppTheme.accent(colorScheme).opacity(0.16)))
            }
            .buttonStyle(PressableButtonStyle())

            Button {
                isDeleteAlertPresented = true
            } label: {
                Label("删除", systemImage: "trash")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .foregroundStyle(.red)
                    .background(Capsule(style: .continuous).fill(Color.red.opacity(0.14)))
            }
            .buttonStyle(PressableButtonStyle())
        }
    }

    // MARK: 数据

    private var displayTitle: String {
        let trimmed = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名知识卡" : trimmed
    }

    private var frontText: String {
        let trimmed = card.front.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let title = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "（这张卡还没有填写正面内容）" : title
    }

    private var backText: String {
        card.back.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var sourceDescription: String {
        var parts: [String] = []
        if card.sourceMistakeId != nil {
            parts.append("关联错题")
        }
        if card.sourceMaterialId != nil {
            if card.sourcePageId != nil {
                parts.append("资料页面")
            } else {
                parts.append("学习资料")
            }
        }
        if parts.isEmpty {
            return "手动创建"
        }
        return parts.joined(separator: "、")
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { newValue in
                if !newValue { errorMessage = nil }
            }
        )
    }

    private func reloadCard() {
        if let fresh = database.fetchKnowledgeCard(id: cardId) {
            card = fresh
        }
    }

    private func assess(_ result: ReviewResult) {
        guard !hasAssessed else { return }
        do {
            let updated = try database.applyCardReview(cardId: card.id, result: result, reviewToken: reviewToken)
            hasAssessed = true
            database.bumpDataVersion()
            let hint = FSRSScheduler.difficultyHint(difficulty: updated.fsrsDifficulty)
            withAnimation(AppTheme.standardSpring) {
                card = updated
                hasRevealed = true
                assessmentMessage = "下次复习 \(kcDayLabel(updated.nextReviewDate))（\(FSRSScheduler.intervalLabel(days: updated.intervalDays))）"
                    + (hint.map { "。\($0)" } ?? "")
            }
        } catch {
            errorMessage = "更新失败：\(chineseErrorMessage(error))"
        }
    }

    private func deleteCard() {
        do {
            try database.deleteKnowledgeCard(id: cardId)
            database.bumpDataVersion()
            dismiss()
        } catch {
            errorMessage = "删除失败：\(chineseErrorMessage(error))"
        }
    }
}

// MARK: - 知识卡编辑器

struct KnowledgeCardEditorView: View {
    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private let existingCard: KnowledgeCard?
    private let prefillCard: KnowledgeCard?
    private let onSaved: () -> Void

    @State private var titleText: String
    @State private var subject: Subject
    @State private var pointsText: String
    @State private var frontText: String
    @State private var backText: String
    @State private var errorMessage: String?

    init(existing: KnowledgeCard? = nil,
         prefill: KnowledgeCard? = nil,
         onSaved: @escaping () -> Void) {
        self.existingCard = existing
        self.prefillCard = prefill
        self.onSaved = onSaved

        let source: KnowledgeCard? = existing ?? prefill
        let points: [String] = source?.knowledgePoints ?? []
        let subjectValue: Subject = source?.subject ?? Subject.chinese

        _titleText = State(initialValue: source?.title ?? "")
        _subject = State(initialValue: subjectValue)
        _pointsText = State(initialValue: points.joined(separator: "，"))
        _frontText = State(initialValue: source?.front ?? "")
        _backText = State(initialValue: source?.back ?? "")
    }

    private var isEditing: Bool {
        existingCard != nil
    }

    private var trimmedBack: String {
        backText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { newValue in
                if !newValue { errorMessage = nil }
            }
        )
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        basicCard
                        editorBlock(title: "正面",
                                    placeholder: "问题 / 概念提示，可留空（留空则显示标题）",
                                    text: $frontText,
                                    height: 110)
                        editorBlock(title: "背面",
                                    placeholder: "答案 / 正文内容，支持 $...$ 公式",
                                    text: $backText,
                                    height: 170)
                        previewCard
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 40)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .scrollDismissesKeyboard(.interactively)
            .dismissKeyboardOnBlankTap()
            .navigationTitle(isEditing ? "编辑知识卡" : "新建知识卡")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                }
            }
            .alert("无法保存", isPresented: errorBinding) {
                Button("好", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "请稍后重试。")
            }
        }
    }

    // MARK: 基础信息

    private var basicCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 14) {
                fieldTitle("标题")
                TextField("例如：牛顿第二定律", text: $titleText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(inputBackground)

                HStack(spacing: 8) {
                    fieldTitle("科目")
                    Spacer(minLength: 8)
                    Picker("科目", selection: $subject) {
                        ForEach(Subject.allCases, id: \.self) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(AppTheme.subjectColor(subject, colorScheme))
                }

                fieldTitle("知识点")
                TextField("用逗号或空格分隔，例如：加速度 摩擦力", text: $pointsText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(inputBackground)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fieldTitle(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    private var inputBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(.secondarySystemBackground).opacity(0.55))
    }

    // MARK: 文本块

    private func editorBlock(title: String,
                             placeholder: String,
                             text: Binding<String>,
                             height: CGFloat) -> some View {
        GlassCard(radius: 18, padding: 16, level: .thin) {
            VStack(alignment: .leading, spacing: 10) {
                fieldTitle(title)

                ZStack(alignment: .topLeading) {
                    TextEditor(text: text)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(height: height)
                        .background(inputBackground)

                    if text.wrappedValue.isEmpty {
                        Text(placeholder)
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 14)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 公式预览

    private var previewCard: some View {
        GlassCard(radius: 18,
                  padding: 16,
                  level: .thin,
                  glow: AppTheme.subjectColor(subject, colorScheme).opacity(0.18)) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "eye")
                        .font(.caption)
                    Text("背面预览")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    Text("支持 $...$ 公式")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if trimmedBack.isEmpty {
                    Text("输入背面内容后，这里会实时显示公式效果。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    LatexTextView(text: trimmedBack, fontSize: 15)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 保存

    private func save() {
        let trimmedTitle = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFront = frontText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBackText = backText.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !(trimmedTitle.isEmpty && trimmedBackText.isEmpty) else {
            errorMessage = "标题与背面内容至少填写一项。"
            return
        }

        let now = Date()
        let points: [String] = kcParsePoints(pointsText)
        let pointsJSON = kcEncodePoints(points)

        do {
            if var updated = existingCard {
                updated.subjectRaw = subject.rawValue
                updated.title = trimmedTitle
                updated.front = trimmedFront
                updated.back = trimmedBackText
                updated.knowledgePointsJSON = pointsJSON
                updated.updatedAt = now
                try database.updateKnowledgeCard(updated)
            } else {
                let newCard = KnowledgeCard(
                    id: UUID().uuidString,
                    subjectRaw: subject.rawValue,
                    title: trimmedTitle,
                    front: trimmedFront,
                    back: trimmedBackText,
                    knowledgePointsJSON: pointsJSON,
                    sourceMaterialId: prefillCard?.sourceMaterialId,
                    sourcePageId: prefillCard?.sourcePageId,
                    sourceMistakeId: prefillCard?.sourceMistakeId,
                    masteryRaw: MasteryStatus.notMastered.rawValue,
                    intervalDays: 1,
                    nextReviewDate: now,
                    consecutiveCorrect: 0,
                    createdAt: now,
                    updatedAt: now
                )
                try database.saveKnowledgeCard(newCard)
            }

            database.bumpDataVersion()
            dismiss()
            onSaved()
        } catch {
            errorMessage = "保存失败：\(chineseErrorMessage(error))"
        }
    }
}

// MARK: - 工具函数

private func kcParsePoints(_ text: String) -> [String] {
    let separators = CharacterSet(charactersIn: ",，、;；/| \n\t")
    let parts = text.components(separatedBy: separators)
    var result: [String] = []
    var seen = Set<String>()

    for part in parts {
        let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !seen.contains(trimmed) {
            seen.insert(trimmed)
            result.append(trimmed)
        }
    }
    return result
}

private func kcEncodePoints(_ points: [String]) -> String {
    let cleaned: [String] = points
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }

    guard !cleaned.isEmpty else { return "[]" }

    if let data = try? JSONEncoder().encode(cleaned),
       let json = String(data: data, encoding: .utf8) {
        return json
    }
    return "[]"
}

private func kcUpdatedLabel(_ date: Date) -> String {
    "更新于 " + date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)
        .locale(Locale(identifier: "zh_CN")))
}

private func kcDayLabel(_ date: Date) -> String {
    date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
}
