// S04 单题 AI 标准解析（批次3）：错题详情里对单道题调用 B.AI 生成
// 【标准答案】【解题步骤】【易错点】三段解析，流式展示后持久化。
// 明确不做：批量分析、知识点树、Agent、多解法。无 schema 变更，
// 复用 explanationText / correctAnswer / verifyStatus 既有字段。
import Foundation

enum StandardExplanationService {
    static let purpose = "standard-explanation"
    static let marker = "【AI生成 · 待核验】"

    enum Preflight {
        case ready(questionText: String, imageData: Data?)
        case noContent
        case notConfigured
    }

    private static let answerHeading = "【标准答案】"
    private static let explanationHeading = "【解题步骤】"
    private static let pitfallHeading = "【易错点】"

    private static var systemPrompt: String {
        return """
        你是一名高中六科老师（语文、数学、英语、物理、化学、生物）。你只讲这一道题的标准解析，范围只限高中语文、数学、英语、物理、化学、生物课程内容。只给一种标准解法，不要多解法，不要拓展变式题。如果图片或文字看不清、条件不足，直接在\(answerHeading)里写“这道题我看不清/条件不足”，并说明缺什么，绝不编造题目条件和答案。公式用 LaTeX，并用 $...$ 包裹。输出必须严格三段，段标题原样使用，每个段标题单独一行：
        \(answerHeading)
        只写最终答案（选择题写选项和对应内容）
        \(explanationHeading)
        分步编号讲清关键推理
        \(pitfallHeading)
        写这道题最容易错在哪、怎么避开
        不要输出三段以外的寒暄和总结。
        """
    }

    static func preflight(mistake: Mistake, config: AIConfig) -> Preflight {
        let questionText = mistake.questionText.trimmingCharacters(in: .whitespacesAndNewlines)
        let imageData = loadQuestionImageData(for: mistake)

        // 关键决策：先判断“有没有题目内容”，再判断“有没有配置密钥”。
        // 如果两者都缺失，先提示用户补题目更有用，因为题目是解析的输入；
        // 否则用户刚填完密钥又会立刻被要求补题目，体验更差。
        guard !questionText.isEmpty || imageData != nil else {
            return .noContent
        }

        guard config.isConfigured else {
            return .notConfigured
        }

        return .ready(questionText: questionText, imageData: imageData)
    }

    private static func loadQuestionImageData(for mistake: Mistake) -> Data? {
        let imagePath = mistake.imagePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !imagePath.isEmpty,
           let data = ImageStore.loadData(fileName: imagePath),
           !data.isEmpty {
            return data
        }

        let cleanImagePath = mistake.cleanImagePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanImagePath.isEmpty,
           let data = ImageStore.loadData(fileName: cleanImagePath),
           !data.isEmpty {
            return data
        }

        return nil
    }

    static func messages(subjectRaw: String, questionText: String, hasImage: Bool) -> [AIChatMessage] {
        let subject = subjectRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let question = questionText.trimmingCharacters(in: .whitespacesAndNewlines)
        let subjectText = subject.isEmpty ? "未填写科目" : subject

        var userText = "科目：\(subjectText)\n"

        if question.isEmpty {
            userText += "题目：题目在图片里，请看图作答。\n"
        } else {
            userText += "题目：\n\(question)\n"
        }

        if hasImage {
            userText += "图片是这道题的原题，请以图片为准；如果文字与图片不一致，以图片为准。\n"
        }

        userText += "请严格按照系统要求的三个段落输出。"

        // 选择保留 messages(subjectRaw:questionText:hasImage:) 这个签名，再用 attachImage 单独挂图。
        // 这样 messages 不读文件、不依赖 ImageStore，调用方可以先组装文本，再决定是否附带原图，职责更简单。
        return [
            AIChatMessage(role: .system, text: systemPrompt),
            AIChatMessage(role: .user, text: userText)
        ]
    }

    static func attachImage(_ messages: [AIChatMessage], imageData: Data?) -> [AIChatMessage] {
        guard let imageData = imageData else { return messages }

        var result = messages
        guard let index = result.lastIndex(where: { $0.role == .user }) else {
            return messages
        }

        result[index].imageData = imageData
        return result
    }

    static func extractStandardAnswer(from explanation: String) -> String? {
        let normalized = explanation
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let lines = normalized.components(separatedBy: "\n")
        var collecting = false
        var collected: [String] = []

        for line in lines {
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)

            if !collecting {
                // 只认行首标题，防正文句子里提到“标准答案”被误当答案段
                if trimmedLine.hasPrefix(answerHeading) || trimmedLine.hasPrefix("标准答案"),
                   let sameLineContent = contentAfterHeading(in: trimmedLine, heading: "标准答案") {
                    collecting = true
                    if !sameLineContent.isEmpty {
                        collected.append(sameLineContent)
                    }
                }
            } else {
                if isSectionHeading(trimmedLine, names: ["解题步骤", "解析", "易错点"]) {
                    break
                }
                collected.append(line)
            }
        }

        guard collecting else { return nil }

        let answer = collected
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !answer.isEmpty else { return nil }
        guard !isRefusalAnswer(answer) else { return nil }

        return answer
    }

    private static func contentAfterHeading(in line: String, heading: String) -> String? {
        guard let range = line.range(of: heading) else { return nil }

        var after = String(line[range.upperBound...])
        after = trimLeadingHeadingDecorations(after)

        if let cutRange = firstRange(
            of: ["【解题步骤】", "【解析】", "【易错点】", "解题步骤：", "解题步骤:", "解析：", "解析:", "易错点：", "易错点:"],
            in: after
        ) {
            after = String(after[..<cutRange.lowerBound])
        }

        return after.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func trimLeadingHeadingDecorations(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let decorations: Set<Character> = ["】", "]", "：", ":", "）", ")"]

        while let first = result.first,
              decorations.contains(first) || first == " " || first == "\t" {
            result.removeFirst()
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return result
    }

    private static func firstRange(of needles: [String], in text: String) -> Range<String.Index>? {
        var result: Range<String.Index>?

        for needle in needles {
            if let range = text.range(of: needle) {
                if let current = result {
                    if range.lowerBound < current.lowerBound {
                        result = range
                    }
                } else {
                    result = range
                }
            }
        }

        return result
    }

    private static func isSectionHeading(_ line: String, names: [String]) -> Bool {
        let compact = line
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")

        for name in names {
            if compact == name ||
                compact.hasPrefix("【\(name)】") ||
                compact.hasPrefix("【\(name)") ||
                compact.hasPrefix("\(name)：") ||
                compact.hasPrefix("\(name):") ||
                compact.hasPrefix("\(name)】") {
                return true
            }
        }

        return false
    }

    private static func isRefusalAnswer(_ text: String) -> Bool {
        let keywords = [
            "看不清",
            "条件不足",
            "无法看清",
            "题目不完整",
            "信息不足",
            "无法作答",
            "不能作答",
            "无法判断",
            "缺条件",
            "缺少条件",
            "图片不清"
        ]

        return keywords.contains { text.contains($0) }
    }

    static func costText(usage: AIUsageInfo?, cached: Bool, fallbackModel: String) -> String {
        if cached {
            return "本次走缓存，没花钱"
        }

        guard let usage = usage else {
            return "本次费用未知（接口没返回用量）"
        }

        let usageModel = usage.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = fallbackModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = usageModel.isEmpty ? fallback : usageModel

        if let credits = AIService.estimatedCostCredits(model: model, usage: usage) {
            if usage.estimated {
                return "本次约花 \(credits) 积分（估算）"
            }
            return "本次约花 \(credits) 积分"
        }

        let tokens = usage.promptTokens + usage.completionTokens
        return "本次用了 \(tokens) tokens，这个模型不在价格表里，费用未知"
    }

    static func chineseFailureMessage(_ error: Error) -> String {
        guard let aiError = error as? AIError else {
            return chineseErrorMessage(error)
        }

        switch aiError {
        case .notConfigured:
            return "还没填 AI 密钥，先去设置里填好 API Key 再生成解析"

        case .http(let status, _):
            switch status {
            case 429:
                return "请求太频繁被限流了，等一会儿再点重试"
            case 401, 403:
                return "密钥可能不对或没权限，去设置里检查 API Key"
            case 500...:
                return "AI 服务暂时出问题了，稍后再点重试"
            default:
                return "AI 接口返回错误（状态码 \(status)），稍后再点重试"
            }

        case .network(let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "网络请求失败，原题和旧解析都还在，点重试就行"
            }

            // 原样保留网络错误的中文说明，只补一句安抚。
            // 先去掉末尾标点，再拼接，避免出现“。。，原题……”这类重复标点。
            let base = trimTrailingPunctuation(trimmed)
            return base + "，原题和旧解析都还在，点重试就行"

        case .emptyResponse:
            return "AI 这次没返回内容，原题和旧解析都还在，点重试再试一次"

        case .budgetExceeded(_, _), .budgetBlocked(_), .visionUnsupported(_), .circuitOpen:
            return aiError.errorDescription ?? chineseErrorMessage(aiError)

        case .invalidBaseURL:
            return "接口地址不对，去设置里检查 Base URL"
        }
    }

    private static func trimTrailingPunctuation(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let punctuation: Set<Character> = ["，", "。", "！", "？", "；", "：", ",", ".", "!", "?", ";", ":"]

        while let last = result.last, punctuation.contains(last) {
            result.removeLast()
        }

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    enum PersistResult {
        case saved(Mistake)
        case deleted
        /// 生成期间解析被别处改过（如手动编辑），本次不覆盖，交用户决定
        case conflict
    }

    static func persist(database: AppDatabase,
                        mistakeId: String,
                        generatedText: String,
                        expectedExplanation: String) throws -> PersistResult {
        // 先取最新版本，避免解析生成期间用户改了题目或答案，随后被旧快照覆盖。
        guard let latest = database.fetchMistake(id: mistakeId) else {
            return .deleted
        }
        // 发起生成时用户确认覆盖的是当时那份解析；生成期间若又被改过，
        // 说明有更新的手动内容，绝不静默覆盖。
        guard latest.explanationText == expectedExplanation else {
            return .conflict
        }

        var updated = latest
        let trimmedGeneratedText = generatedText.trimmingCharacters(in: .whitespacesAndNewlines)

        updated.explanationText = marker + "\n" + trimmedGeneratedText

        let currentAnswer = updated.correctAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        if currentAnswer.isEmpty,
           let standardAnswer = extractStandardAnswer(from: trimmedGeneratedText) {
            updated.correctAnswer = standardAnswer
        }

        // 新生成的 AI 解析默认仍是待核验，不能因为写入了答案就当作已确认。
        updated.verifyStatusEnum = .pending
        updated.updatedAt = Date()

        try database.updateMistake(updated)
        database.bumpDataVersion()

        return .saved(updated)
    }
}