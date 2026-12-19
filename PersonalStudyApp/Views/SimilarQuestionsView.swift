import SwiftUI
import UIKit
import Foundation

private struct GeneratedQuestion: Identifiable, Equatable {
    let id = UUID()
    var question: String
    var answer: String
    var explanation: String
    var verified: Bool
    var showAnswer: Bool = false
    var rating: ReviewResult? = nil
    var saved: Bool = false

    init(question: String, answer: String, explanation: String, verified: Bool = false) {
        self.question = question
        self.answer = answer
        self.explanation = explanation
        self.verified = verified
    }
}

struct SimilarQuestionsView: View {

    // MARK: - Input

    let mistake: Mistake
    let knowledgePoint: String?

    // MARK: - Environment

    @EnvironmentObject private var database: AppDatabase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    // MARK: - State

    @State private var count: Int = 2
    @State private var difficulty: String = "同等"
    @State private var questions: [GeneratedQuestion] = []
    @State private var isGenerating: Bool = false
    @State private var progressText: String = ""
    @State private var errorMessage: String? = nil
    @State private var generationTask: Task<Void, Never>? = nil

    private let difficultyOptions = ["同等", "稍难"]

    private static let systemPrompt = """
    你是一位资深的高中出题老师，只能出高中范围内的同类变式题。所有数学公式必须使用 LaTeX，行内公式用 $...$ 包裹。你只输出 JSON，不要输出任何其他文字、解释或 markdown 代码块标记。
    \(FourStagePrompt.recognition)
    \(FourStagePrompt.explanation)
    \(FourStagePrompt.validation)
    变式题必须考查与原题相同的主考点，答案先独立验算再输出；原题条件不足时不要编造变式，输出 {"questions":[]}。
    """

    // MARK: - Init

    init(mistake: Mistake, knowledgePoint: String? = nil) {
        self.mistake = mistake
        self.knowledgePoint = knowledgePoint
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            ZStack {
                AuroraBackground()
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        headerCard
                        controlsCard

                        if let message = errorMessage {
                            errorCard(message)
                        }

                        if !progressText.isEmpty {
                            progressRow
                        }

                        if questions.isEmpty && !isGenerating {
                            emptyHint
                        }

                        ForEach(Array(questions.enumerated()), id: \.element.id) { pair in
                            questionCard(index: pair.offset)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 40)
                }
                .scrollIndicators(.hidden)
            }
            .navigationTitle("举一反三")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        generationTask?.cancel()
                        generationTask = nil
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("关闭")
                }
            }
            .tint(AppTheme.accent(colorScheme))
        }
    }

    // MARK: - Header

    private var resolvedKnowledgePoints: [String] {
        if let kp = knowledgePoint?.trimmingCharacters(in: .whitespacesAndNewlines), !kp.isEmpty {
            return [kp]
        }
        return mistake.knowledgePoints
    }

    private var headerCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(mistake.subject.rawValue)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(AppTheme.accent(colorScheme).opacity(0.18)))
                        .foregroundStyle(AppTheme.accent(colorScheme))

                    Text("举一反三 · 同类变式")
                        .font(.headline)

                    Spacer(minLength: 0)
                }

                if let grade = nonEmpty(mistake.grade) {
                    infoRow(title: "年级", value: grade)
                }

                if let chapter = nonEmpty(mistake.chapter) {
                    infoRow(title: "章节", value: chapter)
                }

                let kps = resolvedKnowledgePoints
                infoRow(title: "知识点", value: kps.isEmpty ? "未标注" : kps.joined(separator: "、"))

                infoRow(title: "错因", value: mistake.errorReason.rawValue)

                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text("AI 生成，未经教辅验证")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }
        }
    }

    private func infoRow(title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("\(title)：")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Controls

    private var controlsCard: some View {
        GlassCard(radius: 18, padding: 16, level: .regular) {
            VStack(alignment: .leading, spacing: 14) {
                Text("题数")
                    .font(.subheadline.weight(.semibold))

                Picker("题数", selection: $count) {
                    ForEach([1, 2, 3], id: \.self) { value in
                        Text("\(value) 道").tag(value)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(isGenerating)

                Text("难度")
                    .font(.subheadline.weight(.semibold))

                Picker("难度", selection: $difficulty) {
                    ForEach(difficultyOptions, id: \.self) { option in
                        Text(option).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(isGenerating)

                if isGenerating {
                    Button {
                        cancelGeneration()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "stop.circle.fill")
                            Text("取消生成").font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.red.opacity(0.85))
                        )
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(PressableButtonStyle())
                } else {
                    Button {
                        startGeneration(forceRefresh: !questions.isEmpty)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: questions.isEmpty ? "wand.and.stars" : "arrow.triangle.2.circlepath")
                            Text(questions.isEmpty ? "生成同类题" : "重新生成").font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [AppTheme.accent(colorScheme), AppTheme.accent(colorScheme).opacity(0.72)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                        )
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(PressableButtonStyle())
                }

                Text(questions.isEmpty ? "基于原题的科目、章节、知识点与错因生成同类变式题，并独立验算答案。" : "重新生成会忽略缓存，重新出一套题。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var progressRow: some View {
        HStack(spacing: 8) {
            if isGenerating {
                ProgressView()
                    .controlSize(.small)
            }
            Text(progressText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    private func errorCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.caption)
            Text(message)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.red)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.red.opacity(0.10))
        )
    }

    private var emptyHint: some View {
        GlassCard(radius: 18, padding: 20, level: .thin) {
            VStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.title2)
                    .foregroundStyle(AppTheme.accent(colorScheme))
                Text("还没有生成同类题")
                    .font(.subheadline.weight(.semibold))
                Text("选择题数与难度后点击「生成同类题」")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Question Card

    private func questionCard(index: Int) -> some View {
        let question = questions[index]
        return GlassCard(
            radius: 18,
            padding: 16,
            level: .regular,
            glow: question.verified ? Color.green.opacity(0.22) : Color.orange.opacity(0.16)
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 8) {
                    Text("第 \(index + 1) 题")
                        .font(.headline)

                    Spacer(minLength: 0)

                    Text("AI 生成")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.secondary.opacity(0.14)))
                        .foregroundStyle(.secondary)
                }

                verificationBadge(verified: question.verified)

                LatexTextView(text: question.question, fontSize: 17)

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        questions[index].showAnswer.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(question.showAnswer ? "收起答案" : "看答案")
                        Image(systemName: question.showAnswer ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.accent(colorScheme))
                }
                .buttonStyle(.plain)

                if question.showAnswer {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("答案")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        LatexTextView(text: question.answer.isEmpty ? "（暂无答案）" : question.answer, fontSize: 16)

                        Text("解析")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        LatexTextView(text: question.explanation.isEmpty ? "（暂无解析）" : question.explanation, fontSize: 15)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.secondary.opacity(0.08))
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("自评")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ratingRow(index: index)
                }

                saveButton(index: index)
            }
        }
    }

    private func verificationBadge(verified: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: verified ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.caption2)
            Text(verified ? "已独立验算一致" : "未验证·待审核，保存后不进正式复习")
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule().fill((verified ? Color.green : Color.orange).opacity(0.16))
        )
        .foregroundStyle(verified ? Color.green : Color.orange)
    }

    private func ratingRow(index: Int) -> some View {
        HStack(spacing: 8) {
            ForEach(ReviewResult.allCases, id: \.self) { result in
                let selected = questions[index].rating == result
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        questions[index].rating = selected ? nil : result
                    }
                } label: {
                    Text(result.rawValue)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(selected ? AppTheme.accent(colorScheme).opacity(0.9) : Color.secondary.opacity(0.12))
                        )
                        .foregroundStyle(selected ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func saveButton(index: Int) -> some View {
        let saved = questions[index].saved
        return Button {
            saveAsMistake(index: index)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: saved ? "checkmark.circle.fill" : "tray.and.arrow.down.fill")
                Text(saved ? "已存入错题本" : "存为错题")
                    .font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(saved ? Color.secondary.opacity(0.15) : AppTheme.accent(colorScheme).opacity(0.16))
            )
            .foregroundStyle(saved ? Color.secondary : AppTheme.accent(colorScheme))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(saved)
    }

    // MARK: - Generation Entry

    @MainActor
    private func startGeneration(forceRefresh: Bool) {
        guard !isGenerating else { return }
        errorMessage = nil
        progressText = "正在生成…已收到 0 字"
        isGenerating = true

        generationTask?.cancel()
        generationTask = Task { @MainActor in
            await runGeneration(forceRefresh: forceRefresh)
        }
    }

    @MainActor
    private func cancelGeneration() {
        generationTask?.cancel()
        generationTask = nil
        isGenerating = false
        progressText = "已取消"
    }

    @MainActor
    private func finishCancelled() {
        isGenerating = false
        progressText = "已取消"
    }

    // MARK: - Generation Flow

    @MainActor
    private func runGeneration(forceRefresh: Bool) async {
        let config = AIConfig.load()
        guard config.isConfigured else {
            errorMessage = "AI 未配置，请先在设置里填写 B.AI 密钥"
            progressText = ""
            isGenerating = false
            return
        }

        let requestedCount = max(1, min(3, count))
        let difficultyText = difficulty
        let kps = resolvedKnowledgePoints
        let knowledgeText = kps.isEmpty ? "未标注" : kps.joined(separator: "、")
        let hasQuestionText = !mistake.questionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        var userText = """
        【原题信息】
        科目：\(mistake.subject.rawValue)
        年级：\(mistake.grade.isEmpty ? "未知" : mistake.grade)
        章节：\(mistake.chapter.isEmpty ? "未知" : mistake.chapter)
        知识点：\(knowledgeText)
        错因：\(mistake.errorReason.rawValue)
        """

        if hasQuestionText {
            userText += "\n原题：\(mistake.questionText)"
        } else {
            userText += "\n原题：题目内容在随附图片中，请参考图片出题。"
        }
        if let wrong = nonEmpty(mistake.myWrongAnswer) {
            userText += "\n我的错误答案：\(wrong)"
        }
        if let correct = nonEmpty(mistake.correctAnswer) {
            userText += "\n正确答案：\(correct)"
        }
        if let explanation = nonEmpty(mistake.explanationText) {
            userText += "\n解析：\(explanation)"
        }

        userText += """

        请基于以上信息生成 \(requestedCount) 道难度为「\(difficultyText)」的同类变式题：更换数字、情境或问法，但考查同一知识点，并针对学生的错因设置陷阱或强化训练。
        严格只输出 JSON，不要输出任何解释或代码块标记：
        {"questions":[{"question":"题干含选项","answer":"最终答案","explanation":"解析步骤，含易错点提示"}]}
        """

        var messages: [AIChatMessage] = [
            AIChatMessage(role: .system, text: Self.systemPrompt),
            AIChatMessage(role: .user, text: userText)
        ]

        if !hasQuestionText, let imageData = Self.compressedImageData(fileName: mistake.imagePath) {
            messages.append(AIChatMessage(role: .user, text: "以下是原题图片，请据此出题。", imageData: imageData))
        }

        let contextId = "\(mistake.id)-\(requestedCount)-\(difficultyText)"
        var fullText = ""

        do {
            let stream = AIService.streamChat(
                config: config,
                messages: messages,
                purpose: "similar-generate",
                contextId: contextId,
                useCache: !forceRefresh,
                database: database
            )
            for try await event in stream {
                if Task.isCancelled {
                    finishCancelled()
                    return
                }
                switch event {
                case .delta(let chunk):
                    fullText += chunk
                    progressText = "正在生成…已收到 \(fullText.count) 字"
                case .finished(_, _):
                    break
                }
            }
        } catch {
            if Task.isCancelled {
                finishCancelled()
                return
            }
            errorMessage = "生成失败：\(chineseErrorMessage(error))，请重试"
            progressText = ""
            isGenerating = false
            return
        }

        if Task.isCancelled {
            finishCancelled()
            return
        }

        guard let parsed = Self.parseGeneratedQuestions(from: fullText), !parsed.isEmpty else {
            errorMessage = "AI 返回内容解析失败，请点击「重新生成」再试一次"
            progressText = ""
            isGenerating = false
            return
        }

        // S08：与原题仅格式不同/批内重复的变式直接剔除，不冒充新题
        let originalKey = VariantAnswerCheck.normalizedQuestion(mistake.questionText)
        var seenKeys: Set<String> = originalKey.isEmpty ? [] : [originalKey]
        let deduped = parsed.filter { item in
            let key = VariantAnswerCheck.normalizedQuestion(item.question)
            guard !key.isEmpty, !seenKeys.contains(key) else { return false }
            seenKeys.insert(key)
            return true
        }
        guard !deduped.isEmpty else {
            errorMessage = "生成的题和原题太像，已剔除，请点「重新生成」再试一次"
            progressText = ""
            isGenerating = false
            return
        }
        questions = Array(deduped.prefix(requestedCount))
        for idx in questions.indices {
            questions[idx].verified = false
        }

        let total = questions.count
        for idx in 0..<total {
            if Task.isCancelled {
                finishCancelled()
                return
            }

            let current = questions[idx]
            progressText = "验算第 \(idx + 1)/\(total) 题…"
            let verifiedAnswer = await verifyAnswer(question: current.question, config: config)

            if Task.isCancelled {
                finishCancelled()
                return
            }

            if let verifiedAnswer, Self.answersMatch(verifiedAnswer, current.answer) {
                questions[idx].verified = true
                continue
            }

            progressText = "第 \(idx + 1) 题验算不一致，正在重新生成…"
            if let replacement = await generateReplacement(avoid: current, difficulty: difficultyText, config: config) {
                if Task.isCancelled {
                    finishCancelled()
                    return
                }
                let secondAnswer = await verifyAnswer(question: replacement.question, config: config)
                if Task.isCancelled {
                    finishCancelled()
                    return
                }
                var newQuestion = replacement
                newQuestion.verified = (secondAnswer != nil) && Self.answersMatch(secondAnswer!, replacement.answer)
                newQuestion.showAnswer = questions[idx].showAnswer
                newQuestion.rating = questions[idx].rating
                newQuestion.saved = false
                questions[idx] = newQuestion
            } else {
                questions[idx].verified = false
            }
        }

        if Task.isCancelled {
            finishCancelled()
            return
        }

        progressText = "已完成，共 \(questions.count) 道题"
        isGenerating = false
        generationTask = nil
    }

    @MainActor
    private func generateReplacement(avoid: GeneratedQuestion, difficulty: String, config: AIConfig) async -> GeneratedQuestion? {
        let kps = resolvedKnowledgePoints
        let knowledgeText = kps.isEmpty ? "未标注" : kps.joined(separator: "、")

        let userText = """
        请再出 1 道高中同类变式题，难度「\(difficulty)」，科目 \(mistake.subject.rawValue)，章节 \(mistake.chapter)，考查知识点：\(knowledgeText)，针对学生的错因「\(mistake.errorReason.rawValue)」设置陷阱或强化训练。
        换一道题，不要与下面这道题相同（更换数字、情境和问法）：
        \(avoid.question)

        严格只输出 JSON，不要输出任何解释或代码块标记：
        {"questions":[{"question":"题干含选项","answer":"最终答案","explanation":"解析步骤，含易错点提示"}]}
        """

        let messages: [AIChatMessage] = [
            AIChatMessage(role: .system, text: Self.systemPrompt),
            AIChatMessage(role: .user, text: userText)
        ]

        var fullText = ""
        do {
            let stream = AIService.streamChat(
                config: config,
                messages: messages,
                purpose: "similar-generate-retry",
                contextId: "\(mistake.id)-retry-\(difficulty)",
                useCache: false,
                database: database
            )
            for try await event in stream {
                if Task.isCancelled { return nil }
                if case .delta(let chunk) = event {
                    fullText += chunk
                }
            }
        } catch {
            return nil
        }

        if Task.isCancelled { return nil }
        guard let parsed = Self.parseGeneratedQuestions(from: fullText) else { return nil }
        let avoidKey = VariantAnswerCheck.normalizedQuestion(avoid.question)
        let originalKey = VariantAnswerCheck.normalizedQuestion(mistake.questionText)
        return parsed.first {
            let key = VariantAnswerCheck.normalizedQuestion($0.question)
            return !key.isEmpty && key != avoidKey && key != originalKey
        }
    }

    // MARK: - Verification

    @MainActor
    private func verifyAnswer(question: String, config: AIConfig) async -> String? {
        let messages: [AIChatMessage] = [
            AIChatMessage(role: .system, text: "独立解题，只输出 JSON {\"answer\":\"最终答案\"}"),
            AIChatMessage(role: .user, text: question)
        ]
        let contextId = String(question.prefix(40))

        var buffer = ""
        do {
            let stream = AIService.streamChat(
                config: config,
                messages: messages,
                purpose: "similar-verify",
                contextId: contextId,
                useCache: true,
                database: database
            )
            for try await event in stream {
                if Task.isCancelled { return nil }
                if case .delta(let chunk) = event {
                    buffer += chunk
                }
            }
        } catch {
            return nil
        }

        if Task.isCancelled { return nil }
        return Self.parseAnswer(from: buffer)
    }

    // MARK: - Saving

    @MainActor
    private func saveAsMistake(index: Int) {
        guard index < questions.count, !questions[index].saved else { return }
        let item = questions[index]
        let rating = item.rating

        var newMistake = Mistake()
        newMistake.subjectRaw = mistake.subjectRaw
        newMistake.grade = mistake.grade
        newMistake.chapter = mistake.chapter
        newMistake.questionText = item.question
        newMistake.correctAnswer = item.answer
        newMistake.explanationText = item.explanation
        newMistake.errorReasonRaw = mistake.errorReasonRaw

        let kps = resolvedKnowledgePoints
        newMistake.knowledgePoints = kps

        newMistake.tagsJSON = "[\"举一反三\"]"

        var reflection = "AI 生成同类题"
        if let rating {
            reflection += "，自评：\(rating.rawValue)"
        }
        reflection += item.verified ? "，已独立验算" : "，未经验证"
        newMistake.reflection = reflection

        switch rating {
        case .wrong:
            newMistake.masteryRaw = MasteryStatus.notMastered.rawValue
        case .hinted, .independent:
            newMistake.masteryRaw = MasteryStatus.reviewing.rawValue
        case .none:
            newMistake.masteryRaw = MasteryStatus.notMastered.rawValue
        }

        newMistake.intervalDays = 1
        // S08：关联母题；未验证变式待审核，不进正式复习（确认后放行今天入队）
        newMistake.parentMistakeId = mistake.id
        newMistake.variantState = item.verified ? "已验证" : "未验证"
        newMistake.nextReviewDate = item.verified
            ? Calendar.current.startOfDay(for: Date())
            : (Calendar.current.date(byAdding: .day, value: 30, to: Date()) ?? Date())
        newMistake.wrongCount = (rating == .wrong) ? 1 : 0
        // 阶段2：变式题 AI 生成默认待核验（独立做对转已确认），继承原题考点
        newMistake.questionType = mistake.questionType
        newMistake.difficulty = mistake.difficulty
        newMistake.primaryNodeId = mistake.primaryNodeId
        newMistake.secondaryNodeIdsJSON = mistake.secondaryNodeIdsJSON
        newMistake.classifyState = mistake.classifyState
        newMistake.pitfallsText = mistake.pitfallsText
        // 未验证变式即使自评独立做对也保持待核验，不冒充已验证
        newMistake.verifyStatus = (item.verified && rating == .independent)
            ? VerifyStatus.confirmed.rawValue : VerifyStatus.pending.rawValue
        newMistake.classifyConfidence = mistake.classifyConfidence
        newMistake.errorReasonState = mistake.errorReasonState

        do {
            try database.saveMistake(newMistake)
            database.bumpDataVersion()
            questions[index].saved = true
        } catch {
            errorMessage = "保存失败：\(chineseErrorMessage(error))"
        }
    }

    // MARK: - Helpers

    private static func compressedImageData(fileName: String) -> Data? {
        guard !fileName.isEmpty, let image = ImageStore.loadImage(fileName: fileName) else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0 else {
            return image.jpegData(compressionQuality: 0.8)
        }

        let maxSide: CGFloat = 1600
        let longest = max(size.width, size.height)
        if longest <= maxSide {
            return image.jpegData(compressionQuality: 0.8)
        }

        let scale = maxSide / longest
        let newSize = CGSize(width: max(1, (size.width * scale).rounded()),
                             height: max(1, (size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
        return resized.jpegData(compressionQuality: 0.8)
    }

    private static func parseGeneratedQuestions(from text: String) -> [GeneratedQuestion]? {
        // 统一走 AgentJSON 健壮解析
        guard let root = AgentJSON.dictionary(from: text) else { return nil }

        var raw: [[String: Any]] = []
        if let array = root["questions"] as? [[String: Any]] {
            raw = array
        } else if root["question"] != nil {
            raw = [root]
        }

        guard !raw.isEmpty else { return nil }

        var result: [GeneratedQuestion] = []
        for item in raw {
            let question = (item["question"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let answer = (item["answer"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let explanation = (item["explanation"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            // 业务校验：题干和答案缺一不可，空答案变式题不入库
            guard !question.isEmpty, !answer.isEmpty else { continue }
            result.append(GeneratedQuestion(question: question, answer: answer, explanation: explanation, verified: false))
        }

        return result.isEmpty ? nil : result
    }

    private static func parseAnswer(from text: String) -> String? {
        guard let root = AgentJSON.dictionary(from: text),
              let answer = root["answer"] as? String else {
            return nil
        }
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func answersMatch(_ lhs: String, _ rhs: String) -> Bool {
        VariantAnswerCheck.answersMatch(lhs, rhs)
    }
}