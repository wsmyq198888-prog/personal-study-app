import Foundation
import GRDB

enum Subject: String, CaseIterable, Codable {
    case chinese = "语文"
    case math = "数学"
    case english = "英语"
    case physics = "物理"
    case chemistry = "化学"
    case biology = "生物"
}

enum ErrorReason: String, CaseIterable, Codable {
    case concept = "概念不清"
    case forgotten = "知识遗忘"
    case calculation = "计算失误"
    case careless = "审题不仔细"
    case noMethod = "方法缺失"
    // S07 补齐规划错因类目（旧 rawValue 不变，历史数据/统计口径兼容）
    case writing = "书写规范问题"
    case omission = "粗心遗漏"
    case timeManagement = "时间管理"
    case other = "其他"
}

enum MasteryStatus: String, CaseIterable, Codable {
    case notMastered = "未掌握"
    case reviewing = "复习中"
    case mastered = "已掌握"
}

enum ReviewResult: String, CaseIterable, Codable {
    case independent = "独立做对"
    case hinted = "提示后做对"
    case wrong = "做错"
}

private func decodeKnowledgePoints(_ json: String) -> [String] {
    guard let data = json.data(using: .utf8) else { return [] }
    return (try? JSONDecoder().decode([String].self, from: data)) ?? []
}

private func encodeKnowledgePoints(_ points: [String]) -> String {
    guard let data = try? JSONEncoder().encode(points),
          let string = String(data: data, encoding: .utf8) else {
        return "[]"
    }
    return string
}

struct Material: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "materials"

    var id: String = UUID().uuidString
    var title: String = ""
    var subjectRaw: String = Subject.chinese.rawValue
    var grade: String = ""
    var chapter: String = ""
    var sourceType: String = ""
    var tagsJSON: String = "[]"
    var urlString: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    // Agent 自动整理（v10）：摘要与整理时间，旧备份无此字段默认空
    var agentSummary: String = ""
    var agentOrganizedAt: Date?
    // 阶段2·内容可信（v13）：教辅章节映射到课标主树节点 ID 列表
    var mappedNodeIdsJSON: String = "[]"

    init(
        id: String = UUID().uuidString,
        title: String = "",
        subjectRaw: String = Subject.chinese.rawValue,
        grade: String = "",
        chapter: String = "",
        sourceType: String = "",
        tagsJSON: String = "[]",
        urlString: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.subjectRaw = subjectRaw
        self.grade = grade
        self.chapter = chapter
        self.sourceType = sourceType
        self.tagsJSON = tagsJSON
        self.urlString = urlString
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    // 兼容旧备份（无 tagsJSON/urlString 字段）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        subjectRaw = try c.decodeIfPresent(String.self, forKey: .subjectRaw) ?? Subject.chinese.rawValue
        grade = try c.decodeIfPresent(String.self, forKey: .grade) ?? ""
        chapter = try c.decodeIfPresent(String.self, forKey: .chapter) ?? ""
        sourceType = try c.decodeIfPresent(String.self, forKey: .sourceType) ?? ""
        tagsJSON = try c.decodeIfPresent(String.self, forKey: .tagsJSON) ?? "[]"
        urlString = try c.decodeIfPresent(String.self, forKey: .urlString) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        agentSummary = try c.decodeIfPresent(String.self, forKey: .agentSummary) ?? ""
        agentOrganizedAt = try c.decodeIfPresent(Date.self, forKey: .agentOrganizedAt)
        mappedNodeIdsJSON = try c.decodeIfPresent(String.self, forKey: .mappedNodeIdsJSON) ?? "[]"
    }

    enum CodingKeys: String, CodingKey {
        case id, title, subjectRaw, grade, chapter, sourceType, tagsJSON, urlString, createdAt, updatedAt
        case agentSummary, agentOrganizedAt, mappedNodeIdsJSON
    }

    var tags: [String] {
        (try? JSONDecoder().decode([String].self, from: Data(tagsJSON.utf8))) ?? []
    }

    var subject: Subject {
        get { Subject(rawValue: subjectRaw) ?? .chinese }
        set { subjectRaw = newValue.rawValue }
    }
}

struct MaterialPage: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "material_pages"

    var id: String = UUID().uuidString
    var materialId: String = ""
    var pageIndex: Int = 0
    var imagePath: String = ""
    var ocrText: String = ""
    var correctedText: String = ""
    var latexText: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(
        id: String = UUID().uuidString,
        materialId: String = "",
        pageIndex: Int = 0,
        imagePath: String = "",
        ocrText: String = "",
        correctedText: String = "",
        latexText: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.materialId = materialId
        self.pageIndex = pageIndex
        self.imagePath = imagePath
        self.ocrText = ocrText
        self.correctedText = correctedText
        self.latexText = latexText
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

struct Mistake: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "mistakes"

    var id: String = UUID().uuidString
    var subjectRaw: String = Subject.chinese.rawValue
    var grade: String = ""
    var chapter: String = ""
    var questionText: String = ""
    var questionLatex: String = ""
    var myWrongAnswer: String = ""
    var correctAnswer: String = ""
    var errorReasonRaw: String = ErrorReason.other.rawValue
    var knowledgePointsJSON: String = "[]"
    var masteryRaw: String = MasteryStatus.notMastered.rawValue
    var reflection: String = ""
    var explanationText: String = ""
    var tagsJSON: String = "[]"
    var imagePath: String = ""
    var cleanImagePath: String = ""
    var sourceMaterialId: String?
    var sourcePageId: String?
    var consecutiveCorrect: Int = 0
    var wrongCount: Int = 1
    var reviewCount: Int = 0
    var intervalDays: Int = 1
    var nextReviewDate: Date = Date()
    var lastReviewDate: Date?
    // FSRS-6 记忆状态（v8 迁移新增；0 = 新卡，首次自评时初始化）
    var fsrsStability: Double = 0
    var fsrsDifficulty: Double = 0
    var fsrsCardState: Int = 0
    var fsrsReps: Int = 0
    var fsrsLapses: Int = 0
    var fsrsScheduledDays: Double = 0
    var fsrsElapsedDays: Double = 0
    var fsrsLearningSteps: Int = 0
    var totalTimeSeconds: Int = 0
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    // Agent 自动分析（v10）：提取的手写过程、多解法、资料出处定位、分析时间
    var myProcessText: String = ""
    var solutionMethodsText: String = ""
    var agentSourceRefsJSON: String = "[]"
    var agentAnalyzedAt: Date?
    // 阶段2·内容可信（v13）：题型/难度/主次考点（课标树 ID）/核验状态/易错点/归类状态
    var questionType: String = ""
    var difficulty: Int = 0
    var primaryNodeId: String = ""
    var secondaryNodeIdsJSON: String = "[]"
    var verifyStatus: String = VerifyStatus.confirmed.rawValue
    var pitfallsText: String = ""
    var classifyState: String = ""
    // S06/S07/S08（v14）：分类置信度 0=未标注；自定义错因；错因待确认/已确认；
    // 变式题母题关联与验证状态（"" 普通题 / 未验证 / 已验证）
    var classifyConfidence: Double = 0
    var customErrorReason: String = ""
    var errorReasonState: String = ""
    var parentMistakeId: String = ""
    var variantState: String = ""

    init(
        id: String = UUID().uuidString,
        subjectRaw: String = Subject.chinese.rawValue,
        grade: String = "",
        chapter: String = "",
        questionText: String = "",
        questionLatex: String = "",
        myWrongAnswer: String = "",
        correctAnswer: String = "",
        errorReasonRaw: String = ErrorReason.other.rawValue,
        knowledgePointsJSON: String = "[]",
        masteryRaw: String = MasteryStatus.notMastered.rawValue,
        reflection: String = "",
        explanationText: String = "",
        tagsJSON: String = "[]",
        imagePath: String = "",
        cleanImagePath: String = "",
        sourceMaterialId: String? = nil,
        sourcePageId: String? = nil,
        consecutiveCorrect: Int = 0,
        wrongCount: Int = 1,
        reviewCount: Int = 0,
        intervalDays: Int = 1,
        nextReviewDate: Date = Date(),
        lastReviewDate: Date? = nil,
        fsrsStability: Double = 0,
        fsrsDifficulty: Double = 0,
        fsrsCardState: Int = 0,
        fsrsReps: Int = 0,
        fsrsLapses: Int = 0,
        fsrsScheduledDays: Double = 0,
        fsrsElapsedDays: Double = 0,
        fsrsLearningSteps: Int = 0,
        totalTimeSeconds: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.subjectRaw = subjectRaw
        self.grade = grade
        self.chapter = chapter
        self.questionText = questionText
        self.questionLatex = questionLatex
        self.myWrongAnswer = myWrongAnswer
        self.correctAnswer = correctAnswer
        self.errorReasonRaw = errorReasonRaw
        self.knowledgePointsJSON = knowledgePointsJSON
        self.masteryRaw = masteryRaw
        self.reflection = reflection
        self.explanationText = explanationText
        self.tagsJSON = tagsJSON
        self.imagePath = imagePath
        self.cleanImagePath = cleanImagePath
        self.sourceMaterialId = sourceMaterialId
        self.sourcePageId = sourcePageId
        self.consecutiveCorrect = consecutiveCorrect
        self.wrongCount = wrongCount
        self.reviewCount = reviewCount
        self.intervalDays = intervalDays
        self.nextReviewDate = nextReviewDate
        self.lastReviewDate = lastReviewDate
        self.fsrsStability = fsrsStability
        self.fsrsDifficulty = fsrsDifficulty
        self.fsrsCardState = fsrsCardState
        self.fsrsReps = fsrsReps
        self.fsrsLapses = fsrsLapses
        self.fsrsScheduledDays = fsrsScheduledDays
        self.fsrsElapsedDays = fsrsElapsedDays
        self.fsrsLearningSteps = fsrsLearningSteps
        self.totalTimeSeconds = totalTimeSeconds
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    // 兼容旧备份（无 explanationText/tagsJSON 字段）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        subjectRaw = try c.decodeIfPresent(String.self, forKey: .subjectRaw) ?? Subject.chinese.rawValue
        grade = try c.decodeIfPresent(String.self, forKey: .grade) ?? ""
        chapter = try c.decodeIfPresent(String.self, forKey: .chapter) ?? ""
        questionText = try c.decodeIfPresent(String.self, forKey: .questionText) ?? ""
        questionLatex = try c.decodeIfPresent(String.self, forKey: .questionLatex) ?? ""
        myWrongAnswer = try c.decodeIfPresent(String.self, forKey: .myWrongAnswer) ?? ""
        correctAnswer = try c.decodeIfPresent(String.self, forKey: .correctAnswer) ?? ""
        errorReasonRaw = try c.decodeIfPresent(String.self, forKey: .errorReasonRaw) ?? ErrorReason.other.rawValue
        knowledgePointsJSON = try c.decodeIfPresent(String.self, forKey: .knowledgePointsJSON) ?? "[]"
        masteryRaw = try c.decodeIfPresent(String.self, forKey: .masteryRaw) ?? MasteryStatus.notMastered.rawValue
        reflection = try c.decodeIfPresent(String.self, forKey: .reflection) ?? ""
        explanationText = try c.decodeIfPresent(String.self, forKey: .explanationText) ?? ""
        tagsJSON = try c.decodeIfPresent(String.self, forKey: .tagsJSON) ?? "[]"
        imagePath = try c.decodeIfPresent(String.self, forKey: .imagePath) ?? ""
        cleanImagePath = try c.decodeIfPresent(String.self, forKey: .cleanImagePath) ?? ""
        sourceMaterialId = try c.decodeIfPresent(String.self, forKey: .sourceMaterialId)
        sourcePageId = try c.decodeIfPresent(String.self, forKey: .sourcePageId)
        consecutiveCorrect = try c.decodeIfPresent(Int.self, forKey: .consecutiveCorrect) ?? 0
        wrongCount = try c.decodeIfPresent(Int.self, forKey: .wrongCount) ?? 1
        reviewCount = try c.decodeIfPresent(Int.self, forKey: .reviewCount) ?? 0
        intervalDays = try c.decodeIfPresent(Int.self, forKey: .intervalDays) ?? 1
        nextReviewDate = try c.decodeIfPresent(Date.self, forKey: .nextReviewDate) ?? Date()
        lastReviewDate = try c.decodeIfPresent(Date.self, forKey: .lastReviewDate)
        // 旧备份无 FSRS 字段：默认 0，导入时按旧间隔估算补齐
        fsrsStability = try c.decodeIfPresent(Double.self, forKey: .fsrsStability) ?? 0
        fsrsDifficulty = try c.decodeIfPresent(Double.self, forKey: .fsrsDifficulty) ?? 0
        fsrsCardState = try c.decodeIfPresent(Int.self, forKey: .fsrsCardState) ?? 0
        fsrsReps = try c.decodeIfPresent(Int.self, forKey: .fsrsReps) ?? 0
        fsrsLapses = try c.decodeIfPresent(Int.self, forKey: .fsrsLapses) ?? 0
        fsrsScheduledDays = try c.decodeIfPresent(Double.self, forKey: .fsrsScheduledDays) ?? 0
        fsrsElapsedDays = try c.decodeIfPresent(Double.self, forKey: .fsrsElapsedDays) ?? 0
        fsrsLearningSteps = try c.decodeIfPresent(Int.self, forKey: .fsrsLearningSteps) ?? 0
        totalTimeSeconds = try c.decodeIfPresent(Int.self, forKey: .totalTimeSeconds) ?? 0
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        myProcessText = try c.decodeIfPresent(String.self, forKey: .myProcessText) ?? ""
        solutionMethodsText = try c.decodeIfPresent(String.self, forKey: .solutionMethodsText) ?? ""
        agentSourceRefsJSON = try c.decodeIfPresent(String.self, forKey: .agentSourceRefsJSON) ?? "[]"
        agentAnalyzedAt = try c.decodeIfPresent(Date.self, forKey: .agentAnalyzedAt)
        questionType = try c.decodeIfPresent(String.self, forKey: .questionType) ?? ""
        difficulty = try c.decodeIfPresent(Int.self, forKey: .difficulty) ?? 0
        primaryNodeId = try c.decodeIfPresent(String.self, forKey: .primaryNodeId) ?? ""
        secondaryNodeIdsJSON = try c.decodeIfPresent(String.self, forKey: .secondaryNodeIdsJSON) ?? "[]"
        verifyStatus = try c.decodeIfPresent(String.self, forKey: .verifyStatus) ?? VerifyStatus.confirmed.rawValue
        pitfallsText = try c.decodeIfPresent(String.self, forKey: .pitfallsText) ?? ""
        classifyState = try c.decodeIfPresent(String.self, forKey: .classifyState) ?? ""
        classifyConfidence = try c.decodeIfPresent(Double.self, forKey: .classifyConfidence) ?? 0
        customErrorReason = try c.decodeIfPresent(String.self, forKey: .customErrorReason) ?? ""
        errorReasonState = try c.decodeIfPresent(String.self, forKey: .errorReasonState) ?? ""
        parentMistakeId = try c.decodeIfPresent(String.self, forKey: .parentMistakeId) ?? ""
        variantState = try c.decodeIfPresent(String.self, forKey: .variantState) ?? ""
    }

    enum CodingKeys: String, CodingKey {
        case id, subjectRaw, grade, chapter, questionText, questionLatex, myWrongAnswer, correctAnswer
        case errorReasonRaw, knowledgePointsJSON, masteryRaw, reflection, explanationText, tagsJSON
        case imagePath, cleanImagePath, sourceMaterialId, sourcePageId, consecutiveCorrect, wrongCount
        case reviewCount, intervalDays, nextReviewDate, lastReviewDate, totalTimeSeconds, createdAt, updatedAt
        case fsrsStability, fsrsDifficulty, fsrsCardState, fsrsReps, fsrsLapses
        case fsrsScheduledDays, fsrsElapsedDays, fsrsLearningSteps
        case myProcessText, solutionMethodsText, agentSourceRefsJSON, agentAnalyzedAt
        case questionType, difficulty, primaryNodeId, secondaryNodeIdsJSON, verifyStatus
        case pitfallsText, classifyState
        case classifyConfidence, customErrorReason, errorReasonState
        case parentMistakeId, variantState
    }

    /// S07 错因展示：选「其他」且填了自定义原因时显示自定义内容
    var errorReasonDisplay: String {
        let custom = customErrorReason.trimmingCharacters(in: .whitespacesAndNewlines)
        if errorReason == .other && !custom.isEmpty { return "其他：" + custom }
        return errorReason.rawValue
    }

    var tags: [String] {
        (try? JSONDecoder().decode([String].self, from: Data(tagsJSON.utf8))) ?? []
    }

    var subject: Subject {
        get { Subject(rawValue: subjectRaw) ?? .chinese }
        set { subjectRaw = newValue.rawValue }
    }

    var errorReason: ErrorReason {
        get { ErrorReason(rawValue: errorReasonRaw) ?? .other }
        set { errorReasonRaw = newValue.rawValue }
    }

    var mastery: MasteryStatus {
        get { MasteryStatus(rawValue: masteryRaw) ?? .notMastered }
        set { masteryRaw = newValue.rawValue }
    }

    var knowledgePoints: [String] {
        get { decodeKnowledgePoints(knowledgePointsJSON) }
        set { knowledgePointsJSON = encodeKnowledgePoints(newValue) }
    }
}

struct ReviewLog: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "review_logs"

    var id: String = UUID().uuidString
    var mistakeId: String = ""
    var reviewedAt: Date = Date()
    var resultRaw: String = ReviewResult.wrong.rawValue
    var timeSeconds: Int = 0
    var note: String = ""

    init(
        id: String = UUID().uuidString,
        mistakeId: String = "",
        reviewedAt: Date = Date(),
        resultRaw: String = ReviewResult.wrong.rawValue,
        timeSeconds: Int = 0,
        note: String = ""
    ) {
        self.id = id
        self.mistakeId = mistakeId
        self.reviewedAt = reviewedAt
        self.resultRaw = resultRaw
        self.timeSeconds = timeSeconds
        self.note = note
    }

    var result: ReviewResult {
        get { ReviewResult(rawValue: resultRaw) ?? .wrong }
        set { resultRaw = newValue.rawValue }
    }
}

struct KnowledgeCard: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "knowledge_cards"

    var id: String = UUID().uuidString
    var subjectRaw: String = Subject.chinese.rawValue
    var title: String = ""
    var front: String = ""
    var back: String = ""
    var knowledgePointsJSON: String = "[]"
    var sourceMaterialId: String?
    var sourcePageId: String?
    var sourceMistakeId: String?
    var masteryRaw: String = MasteryStatus.notMastered.rawValue
    var intervalDays: Int = 1
    var nextReviewDate: Date = Date()
    var lastReviewDate: Date?
    var consecutiveCorrect: Int = 0
    // FSRS-6 记忆状态（v8 迁移新增；0 = 新卡，首次自评时初始化）
    var fsrsStability: Double = 0
    var fsrsDifficulty: Double = 0
    var fsrsCardState: Int = 0
    var fsrsReps: Int = 0
    var fsrsLapses: Int = 0
    var fsrsScheduledDays: Double = 0
    var fsrsElapsedDays: Double = 0
    var fsrsLearningSteps: Int = 0
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(
        id: String = UUID().uuidString,
        subjectRaw: String = Subject.chinese.rawValue,
        title: String = "",
        front: String = "",
        back: String = "",
        knowledgePointsJSON: String = "[]",
        sourceMaterialId: String? = nil,
        sourcePageId: String? = nil,
        sourceMistakeId: String? = nil,
        masteryRaw: String = MasteryStatus.notMastered.rawValue,
        intervalDays: Int = 1,
        nextReviewDate: Date = Date(),
        lastReviewDate: Date? = nil,
        consecutiveCorrect: Int = 0,
        fsrsStability: Double = 0,
        fsrsDifficulty: Double = 0,
        fsrsCardState: Int = 0,
        fsrsReps: Int = 0,
        fsrsLapses: Int = 0,
        fsrsScheduledDays: Double = 0,
        fsrsElapsedDays: Double = 0,
        fsrsLearningSteps: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.subjectRaw = subjectRaw
        self.title = title
        self.front = front
        self.back = back
        self.knowledgePointsJSON = knowledgePointsJSON
        self.sourceMaterialId = sourceMaterialId
        self.sourcePageId = sourcePageId
        self.sourceMistakeId = sourceMistakeId
        self.masteryRaw = masteryRaw
        self.intervalDays = intervalDays
        self.nextReviewDate = nextReviewDate
        self.lastReviewDate = lastReviewDate
        self.consecutiveCorrect = consecutiveCorrect
        self.fsrsStability = fsrsStability
        self.fsrsDifficulty = fsrsDifficulty
        self.fsrsCardState = fsrsCardState
        self.fsrsReps = fsrsReps
        self.fsrsLapses = fsrsLapses
        self.fsrsScheduledDays = fsrsScheduledDays
        self.fsrsElapsedDays = fsrsElapsedDays
        self.fsrsLearningSteps = fsrsLearningSteps
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    // 兼容旧备份（无 sourceMistakeId 字段）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        subjectRaw = try c.decodeIfPresent(String.self, forKey: .subjectRaw) ?? Subject.chinese.rawValue
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        front = try c.decodeIfPresent(String.self, forKey: .front) ?? ""
        back = try c.decodeIfPresent(String.self, forKey: .back) ?? ""
        knowledgePointsJSON = try c.decodeIfPresent(String.self, forKey: .knowledgePointsJSON) ?? "[]"
        sourceMaterialId = try c.decodeIfPresent(String.self, forKey: .sourceMaterialId)
        sourcePageId = try c.decodeIfPresent(String.self, forKey: .sourcePageId)
        sourceMistakeId = try c.decodeIfPresent(String.self, forKey: .sourceMistakeId)
        masteryRaw = try c.decodeIfPresent(String.self, forKey: .masteryRaw) ?? MasteryStatus.notMastered.rawValue
        intervalDays = try c.decodeIfPresent(Int.self, forKey: .intervalDays) ?? 1
        nextReviewDate = try c.decodeIfPresent(Date.self, forKey: .nextReviewDate) ?? Date()
        lastReviewDate = try c.decodeIfPresent(Date.self, forKey: .lastReviewDate)
        consecutiveCorrect = try c.decodeIfPresent(Int.self, forKey: .consecutiveCorrect) ?? 0
        // 旧备份无 FSRS 字段：默认 0，导入时按旧间隔估算补齐
        fsrsStability = try c.decodeIfPresent(Double.self, forKey: .fsrsStability) ?? 0
        fsrsDifficulty = try c.decodeIfPresent(Double.self, forKey: .fsrsDifficulty) ?? 0
        fsrsCardState = try c.decodeIfPresent(Int.self, forKey: .fsrsCardState) ?? 0
        fsrsReps = try c.decodeIfPresent(Int.self, forKey: .fsrsReps) ?? 0
        fsrsLapses = try c.decodeIfPresent(Int.self, forKey: .fsrsLapses) ?? 0
        fsrsScheduledDays = try c.decodeIfPresent(Double.self, forKey: .fsrsScheduledDays) ?? 0
        fsrsElapsedDays = try c.decodeIfPresent(Double.self, forKey: .fsrsElapsedDays) ?? 0
        fsrsLearningSteps = try c.decodeIfPresent(Int.self, forKey: .fsrsLearningSteps) ?? 0
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    enum CodingKeys: String, CodingKey {
        case id, subjectRaw, title, front, back, knowledgePointsJSON
        case sourceMaterialId, sourcePageId, sourceMistakeId, masteryRaw
        case intervalDays, nextReviewDate, lastReviewDate, consecutiveCorrect, createdAt, updatedAt
        case fsrsStability, fsrsDifficulty, fsrsCardState, fsrsReps, fsrsLapses
        case fsrsScheduledDays, fsrsElapsedDays, fsrsLearningSteps
    }

    var subject: Subject {
        get { Subject(rawValue: subjectRaw) ?? .chinese }
        set { subjectRaw = newValue.rawValue }
    }

    var mastery: MasteryStatus {
        get { MasteryStatus(rawValue: masteryRaw) ?? .notMastered }
        set { masteryRaw = newValue.rawValue }
    }

    var knowledgePoints: [String] {
        get { decodeKnowledgePoints(knowledgePointsJSON) }
        set { knowledgePointsJSON = encodeKnowledgePoints(newValue) }
    }
}


/// 知识卡复习日志（v8 新增）：从第一天记录，为将来离线优化 FSRS 参数攒数据。
struct KnowledgeCardReviewLog: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "knowledge_card_review_logs"

    var id: String = UUID().uuidString
    var cardId: String = ""
    var reviewedAt: Date = Date()
    var resultRaw: String = ReviewResult.wrong.rawValue
    var note: String = ""

    init(id: String = UUID().uuidString, cardId: String = "", reviewedAt: Date = Date(),
         resultRaw: String = ReviewResult.wrong.rawValue, note: String = "") {
        self.id = id
        self.cardId = cardId
        self.reviewedAt = reviewedAt
        self.resultRaw = resultRaw
        self.note = note
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        cardId = try c.decodeIfPresent(String.self, forKey: .cardId) ?? ""
        reviewedAt = try c.decodeIfPresent(Date.self, forKey: .reviewedAt) ?? Date()
        resultRaw = try c.decodeIfPresent(String.self, forKey: .resultRaw) ?? ReviewResult.wrong.rawValue
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }

    enum CodingKeys: String, CodingKey {
        case id, cardId, reviewedAt, resultRaw, note
    }
}

struct AICacheEntry: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "ai_cache_entries"

    var id: String = UUID().uuidString
    var cacheKey: String = ""
    var taskType: String = ""
    var inputHash: String = ""
    var imageHash: String = ""
    var modelName: String = ""
    var promptVersion: String = ""
    var contextId: String = ""
    var responseText: String = ""
    var createdAt: Date = Date()
    var lastUsedAt: Date = Date()

    init(
        id: String = UUID().uuidString,
        cacheKey: String = "",
        taskType: String = "",
        inputHash: String = "",
        imageHash: String = "",
        modelName: String = "",
        promptVersion: String = "",
        contextId: String = "",
        responseText: String = "",
        createdAt: Date = Date(),
        lastUsedAt: Date = Date()
    ) {
        self.id = id
        self.cacheKey = cacheKey
        self.taskType = taskType
        self.inputHash = inputHash
        self.imageHash = imageHash
        self.modelName = modelName
        self.promptVersion = promptVersion
        self.contextId = contextId
        self.responseText = responseText
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }
}

struct AIUsageLog: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "ai_usage_logs"

    var id: String = UUID().uuidString
    var usedAt: Date = Date()
    var modelName: String = ""
    var purpose: String = ""
    var success: Bool = true
    var cacheHit: Bool = false
    var promptTokens: Int?
    var completionTokens: Int?
    var errorMessage: String?
    var tokenEstimated: Bool = false
    var cachedTokens: Int = 0
    // S16 账本：上下文（整本书预算分组）/费用状态/线路/提示缓存是否可确认
    var contextId: String = ""
    var costState: String = ""
    var endpointName: String = ""
    var cachedKnown: Bool = false

    init(
        id: String = UUID().uuidString,
        usedAt: Date = Date(),
        modelName: String = "",
        purpose: String = "",
        success: Bool = true,
        cacheHit: Bool = false,
        promptTokens: Int? = nil,
        completionTokens: Int? = nil,
        errorMessage: String? = nil,
        tokenEstimated: Bool = false,
        cachedTokens: Int = 0,
        contextId: String = "",
        costState: String = "",
        endpointName: String = "",
        cachedKnown: Bool = false
    ) {
        self.id = id
        self.usedAt = usedAt
        self.modelName = modelName
        self.purpose = purpose
        self.success = success
        self.cacheHit = cacheHit
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.errorMessage = errorMessage
        self.tokenEstimated = tokenEstimated
        self.cachedTokens = cachedTokens
        self.contextId = contextId
        self.costState = costState
        self.endpointName = endpointName
        self.cachedKnown = cachedKnown
    }

    // 兼容旧备份（无 tokenEstimated 字段）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        usedAt = try c.decodeIfPresent(Date.self, forKey: .usedAt) ?? Date()
        modelName = try c.decodeIfPresent(String.self, forKey: .modelName) ?? ""
        purpose = try c.decodeIfPresent(String.self, forKey: .purpose) ?? ""
        success = try c.decodeIfPresent(Bool.self, forKey: .success) ?? true
        cacheHit = try c.decodeIfPresent(Bool.self, forKey: .cacheHit) ?? false
        promptTokens = try c.decodeIfPresent(Int.self, forKey: .promptTokens)
        completionTokens = try c.decodeIfPresent(Int.self, forKey: .completionTokens)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        tokenEstimated = try c.decodeIfPresent(Bool.self, forKey: .tokenEstimated) ?? false
        cachedTokens = try c.decodeIfPresent(Int.self, forKey: .cachedTokens) ?? 0
        contextId = try c.decodeIfPresent(String.self, forKey: .contextId) ?? ""
        costState = try c.decodeIfPresent(String.self, forKey: .costState) ?? ""
        endpointName = try c.decodeIfPresent(String.self, forKey: .endpointName) ?? ""
        cachedKnown = try c.decodeIfPresent(Bool.self, forKey: .cachedKnown) ?? false
    }

    enum CodingKeys: String, CodingKey {
        case id, usedAt, modelName, purpose, success, cacheHit
        case promptTokens, completionTokens, errorMessage, tokenEstimated, cachedTokens
        case contextId, costState, endpointName, cachedKnown
    }
}

struct CourseLink: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "course_links"

    var id: String = UUID().uuidString
    var title: String = ""
    var urlString: String = ""
    var subjectRaw: String = Subject.chinese.rawValue
    var knowledgePointsJSON: String = "[]"
    var watched: Bool = false
    var note: String = ""
    var createdAt: Date = Date()

    init(
        id: String = UUID().uuidString,
        title: String = "",
        urlString: String = "",
        subjectRaw: String = Subject.chinese.rawValue,
        knowledgePointsJSON: String = "[]",
        watched: Bool = false,
        note: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.subjectRaw = subjectRaw
        self.knowledgePointsJSON = knowledgePointsJSON
        self.watched = watched
        self.note = note
        self.createdAt = createdAt
    }

    var subject: Subject {
        get { Subject(rawValue: subjectRaw) ?? .chinese }
        set { subjectRaw = newValue.rawValue }
    }

    var knowledgePoints: [String] {
        get { decodeKnowledgePoints(knowledgePointsJSON) }
        set { knowledgePointsJSON = encodeKnowledgePoints(newValue) }
    }
}

struct ExamPlan: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "exam_plans"

    var id: String = UUID().uuidString
    var title: String = ""
    var examDate: Date = Date()
    var subjectRaw: String = Subject.chinese.rawValue
    var note: String = ""
    var scopeChaptersJSON: String = "[]"
    var dailyCount: Int = 15
    var sprintMode: Bool = false
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(
        id: String = UUID().uuidString,
        title: String = "",
        examDate: Date = Date(),
        subjectRaw: String = Subject.chinese.rawValue,
        note: String = "",
        scopeChaptersJSON: String = "[]",
        dailyCount: Int = 15,
        sprintMode: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.examDate = examDate
        self.subjectRaw = subjectRaw
        self.note = note
        self.scopeChaptersJSON = scopeChaptersJSON
        self.dailyCount = dailyCount
        self.sprintMode = sprintMode
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    // 兼容旧备份（无 scopeChaptersJSON/dailyCount/sprintMode/updatedAt）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        examDate = try c.decodeIfPresent(Date.self, forKey: .examDate) ?? Date()
        subjectRaw = try c.decodeIfPresent(String.self, forKey: .subjectRaw) ?? Subject.chinese.rawValue
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        scopeChaptersJSON = try c.decodeIfPresent(String.self, forKey: .scopeChaptersJSON) ?? "[]"
        dailyCount = try c.decodeIfPresent(Int.self, forKey: .dailyCount) ?? 15
        sprintMode = try c.decodeIfPresent(Bool.self, forKey: .sprintMode) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, title, examDate, subjectRaw, note, scopeChaptersJSON, dailyCount, sprintMode, createdAt, updatedAt
    }

    var subject: Subject {
        get { Subject(rawValue: subjectRaw) ?? .chinese }
        set { subjectRaw = newValue.rawValue }
    }

    var scopeChapters: [String] {
        get { decodeKnowledgePoints(scopeChaptersJSON) }
        set { scopeChaptersJSON = encodeKnowledgePoints(newValue) }
    }
}

struct CheckIn: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "check_ins"

    var id: String = UUID().uuidString
    var date: Date = Date()
    var minutes: Int = 0
    var note: String = ""

    init(
        id: String = UUID().uuidString,
        date: Date = Date(),
        minutes: Int = 0,
        note: String = ""
    ) {
        self.id = id
        self.date = date
        self.minutes = minutes
        self.note = note
    }
}

// MARK: - 第三阶段（上）：学习目标 / 考前清单 / 网课推荐

enum GoalStatus: String, CaseIterable, Codable {
    case active = "进行中"
    case paused = "已暂停"
    case completed = "已完成"
}

struct StudyGoal: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "study_goals"

    var id: String = UUID().uuidString
    var title: String = ""
    var subjectRaw: String = Subject.math.rawValue
    var chapter: String = ""
    var knowledgePointsJSON: String = "[]"
    var targetDate: Date = Date().addingTimeInterval(14 * 86_400)
    var dailyCount: Int = 10
    var statusRaw: String = GoalStatus.active.rawValue
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(id: String = UUID().uuidString, title: String = "",
         subjectRaw: String = Subject.math.rawValue, chapter: String = "",
         knowledgePointsJSON: String = "[]",
         targetDate: Date = Date().addingTimeInterval(14 * 86_400),
         dailyCount: Int = 10, statusRaw: String = GoalStatus.active.rawValue,
         createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id; self.title = title; self.subjectRaw = subjectRaw
        self.chapter = chapter; self.knowledgePointsJSON = knowledgePointsJSON
        self.targetDate = targetDate; self.dailyCount = dailyCount
        self.statusRaw = statusRaw; self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        subjectRaw = try c.decodeIfPresent(String.self, forKey: .subjectRaw) ?? Subject.math.rawValue
        chapter = try c.decodeIfPresent(String.self, forKey: .chapter) ?? ""
        knowledgePointsJSON = try c.decodeIfPresent(String.self, forKey: .knowledgePointsJSON) ?? "[]"
        targetDate = try c.decodeIfPresent(Date.self, forKey: .targetDate) ?? Date().addingTimeInterval(14 * 86_400)
        dailyCount = try c.decodeIfPresent(Int.self, forKey: .dailyCount) ?? 10
        statusRaw = try c.decodeIfPresent(String.self, forKey: .statusRaw) ?? GoalStatus.active.rawValue
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    enum CodingKeys: String, CodingKey {
        case id, title, subjectRaw, chapter, knowledgePointsJSON, targetDate, dailyCount, statusRaw, createdAt, updatedAt
    }

    var subject: Subject {
        get { Subject(rawValue: subjectRaw) ?? .math }
        set { subjectRaw = newValue.rawValue }
    }
    var status: GoalStatus {
        get { GoalStatus(rawValue: statusRaw) ?? .active }
        set { statusRaw = newValue.rawValue }
    }
    var knowledgePoints: [String] {
        get { decodeKnowledgePoints(knowledgePointsJSON) }
        set { knowledgePointsJSON = encodeKnowledgePoints(newValue) }
    }
}

/// 每日学习会话里的一项任务。kind: 复习错题/专项重做/知识卡/举一反三
struct GoalTask: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "goal_tasks"

    var id: String = UUID().uuidString
    var goalId: String = ""
    var date: Date = Date()
    var kind: String = "复习错题"
    var refId: String = ""
    var title: String = ""
    var subtitle: String = ""
    var done: Bool = false
    var sortOrder: Int = 0
    var completedAt: Date?
    var createdAt: Date = Date()

    init(id: String = UUID().uuidString, goalId: String = "", date: Date = Date(),
         kind: String = "复习错题", refId: String = "", title: String = "",
         subtitle: String = "", done: Bool = false, sortOrder: Int = 0,
         completedAt: Date? = nil, createdAt: Date = Date()) {
        self.id = id; self.goalId = goalId; self.date = date; self.kind = kind
        self.refId = refId; self.title = title; self.subtitle = subtitle
        self.done = done; self.sortOrder = sortOrder
        self.completedAt = completedAt; self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        goalId = try c.decodeIfPresent(String.self, forKey: .goalId) ?? ""
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "复习错题"
        refId = try c.decodeIfPresent(String.self, forKey: .refId) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    enum CodingKeys: String, CodingKey {
        case id, goalId, date, kind, refId, title, subtitle, done, sortOrder, completedAt, createdAt
    }
}

/// 考前清单一项。kind: 错题/知识点/知识卡/资料
struct ExamChecklistItem: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "exam_checklist_items"

    var id: String = UUID().uuidString
    var examId: String = ""
    var date: Date = Date()
    var kind: String = "错题"
    var refId: String = ""
    var title: String = ""
    var subtitle: String = ""
    var done: Bool = false
    var sortOrder: Int = 0
    var completedAt: Date?
    var createdAt: Date = Date()

    init(id: String = UUID().uuidString, examId: String = "", date: Date = Date(),
         kind: String = "错题", refId: String = "", title: String = "",
         subtitle: String = "", done: Bool = false, sortOrder: Int = 0,
         completedAt: Date? = nil, createdAt: Date = Date()) {
        self.id = id; self.examId = examId; self.date = date; self.kind = kind
        self.refId = refId; self.title = title; self.subtitle = subtitle
        self.done = done; self.sortOrder = sortOrder
        self.completedAt = completedAt; self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        examId = try c.decodeIfPresent(String.self, forKey: .examId) ?? ""
        date = try c.decodeIfPresent(Date.self, forKey: .date) ?? Date()
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "错题"
        refId = try c.decodeIfPresent(String.self, forKey: .refId) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        sortOrder = try c.decodeIfPresent(Int.self, forKey: .sortOrder) ?? 0
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    enum CodingKeys: String, CodingKey {
        case id, examId, date, kind, refId, title, subtitle, done, sortOrder, completedAt, createdAt
    }
}

/// AI 网课主题推荐（只存主题/关键词/顺序，不存编造链接）
struct CourseRecommendation: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "course_recommendations"

    var id: String = UUID().uuidString
    var subjectRaw: String = Subject.math.rawValue
    var knowledgePoint: String = ""
    var topic: String = ""
    var keywordsJSON: String = "[]"
    var reason: String = ""
    var orderIndex: Int = 0
    var done: Bool = false
    var createdAt: Date = Date()

    init(id: String = UUID().uuidString, subjectRaw: String = Subject.math.rawValue,
         knowledgePoint: String = "", topic: String = "", keywordsJSON: String = "[]",
         reason: String = "", orderIndex: Int = 0, done: Bool = false,
         createdAt: Date = Date()) {
        self.id = id; self.subjectRaw = subjectRaw; self.knowledgePoint = knowledgePoint
        self.topic = topic; self.keywordsJSON = keywordsJSON; self.reason = reason
        self.orderIndex = orderIndex; self.done = done; self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        subjectRaw = try c.decodeIfPresent(String.self, forKey: .subjectRaw) ?? Subject.math.rawValue
        knowledgePoint = try c.decodeIfPresent(String.self, forKey: .knowledgePoint) ?? ""
        topic = try c.decodeIfPresent(String.self, forKey: .topic) ?? ""
        keywordsJSON = try c.decodeIfPresent(String.self, forKey: .keywordsJSON) ?? "[]"
        reason = try c.decodeIfPresent(String.self, forKey: .reason) ?? ""
        orderIndex = try c.decodeIfPresent(Int.self, forKey: .orderIndex) ?? 0
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    enum CodingKeys: String, CodingKey {
        case id, subjectRaw, knowledgePoint, topic, keywordsJSON, reason, orderIndex, done, createdAt
    }

    var subject: Subject {
        get { Subject(rawValue: subjectRaw) ?? .math }
        set { subjectRaw = newValue.rawValue }
    }
    var keywords: [String] {
        get { decodeKnowledgePoints(keywordsJSON) }
        set { keywordsJSON = encodeKnowledgePoints(newValue) }
    }
}

// MARK: - Agent 智能学习助手（v10）

/// Agent 后台任务：资料自动整理 / 错题自动分析 / 等待用户确认
struct AgentTask: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "agent_tasks"
    var id: String = UUID().uuidString
    var kind: String = ""        // material / mistake
    var targetId: String = ""
    var status: String = "pending" // pending/asking/running/done/failed/skipped
    var userNote: String = ""
    var resultText: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
}

/// Agent 记忆档案（单行 id="main"，由本地数据派生，可重算，不进备份）
struct AgentProfileRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "agent_profile"
    var id: String = "main"
    var profileJSON: String = "{}"
    var summaryText: String = ""
    var updatedAt: Date = Date()
}

/// 资料逐页知识地图：页码 → 知识点 → 例题（Agent 消化教辅后生成）
struct AgentPageIndex: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "agent_page_index"
    var id: String = UUID().uuidString
    var materialId: String = ""
    var pageId: String = ""
    var pageIndex: Int = 0
    var knowledgePointsJSON: String = "[]"
    var summary: String = ""
    var examplesText: String = ""
    var updatedAt: Date = Date()
    // 阶段2（v13）：本页教辅内容映射到的课标节点 ID 列表
    var mappedNodeIdsJSON: String = "[]"
    // S23（v17）：逐页地图状态 done/empty/missing，空=旧数据未标注
    var mapStatus: String = ""

    var knowledgePoints: [String] {
        get { decodeKnowledgePoints(knowledgePointsJSON) }
        set { knowledgePointsJSON = encodeKnowledgePoints(newValue) }
    }
}

/// Agent 动作日志（对话办事可撤销）
struct AgentActionRecord: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "agent_actions"
    var id: String = UUID().uuidString
    var kind: String = ""
    var detail: String = ""
    var undoJSON: String = "{}"
    var createdAt: Date = Date()
    var undoneAt: Date?
}

/// 错题分析定位到的资料出处（存 mistakes.agentSourceRefsJSON）
struct AgentSourceRef: Codable, Identifiable, Equatable {
    var id: String { materialId + "|" + pageId }
    var materialId: String = ""
    var materialTitle: String = ""
    var pageId: String = ""
    var pageIndex: Int = 0
    var knowledgePoint: String = ""
}

extension Mistake {
    var agentSourceRefs: [AgentSourceRef] {
        get { (try? JSONDecoder().decode([AgentSourceRef].self, from: Data(agentSourceRefsJSON.utf8))) ?? [] }
        set {
            if let data = try? JSONEncoder().encode(newValue),
               let text = String(data: data, encoding: .utf8) {
                agentSourceRefsJSON = text
            }
        }
    }
}

// MARK: - Agent 题库 + 知识库（v11）

/// 题库题目：错题干净版 / 教辅例题 / 卷子题，详解+多解法，去重靠 contentHash
struct BankQuestion: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "question_bank"
    var id: String = UUID().uuidString
    var subjectRaw: String = Subject.math.rawValue
    var unit: String = ""
    var chapter: String = ""
    var knowledgePointsJSON: String = "[]"
    var difficulty: Int = 3
    var questionText: String = ""
    var correctAnswer: String = ""
    var explanationText: String = ""
    var methodsText: String = ""
    var errorReasonRaw: String = ""
    var sourceKind: String = ""   // mistake / material_example / exam
    var sourceMaterialId: String = ""
    var sourceMaterialTitle: String = ""
    var sourcePageId: String = ""
    var sourcePageIndex: Int = 0
    var sourceMistakeId: String = ""
    var contentHash: String = ""
    var masteryRaw: String = MasteryStatus.notMastered.rawValue
    var intervalDays: Int = 1
    var nextReviewDate: Date = Date()
    var reviewCount: Int = 0
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    // 阶段2·内容可信（v13）：AI 入库默认待核验
    var questionType: String = ""
    var primaryNodeId: String = ""
    var secondaryNodeIdsJSON: String = "[]"
    var verifyStatus: String = VerifyStatus.pending.rawValue
    var pitfallsText: String = ""
    var classifyState: String = ""
    // S24（v17）：详解重新生成时旧详解历史（JSON 数组，最近 5 条）
    var explanationHistoryJSON: String = "[]"

    var subject: Subject { Subject(rawValue: subjectRaw) ?? .math }
    var knowledgePoints: [String] {
        get { decodeKnowledgePoints(knowledgePointsJSON) }
        set { knowledgePointsJSON = encodeKnowledgePoints(newValue) }
    }
}

/// 知识库条目：教辅重点按单元/小结结构整理，关联来源页
struct KnowledgeBaseEntry: Codable, FetchableRecord, PersistableRecord, Identifiable, Equatable {
    static let databaseTableName = "knowledge_base"
    var id: String = UUID().uuidString
    var subjectRaw: String = Subject.math.rawValue
    var unit: String = ""
    var section: String = ""
    var title: String = ""
    var content: String = ""
    var knowledgePointsJSON: String = "[]"
    var sourceMaterialId: String = ""
    var sourceMaterialTitle: String = ""
    var sourcePageId: String = ""
    var sourcePageIndex: Int = 0
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    // 阶段2·内容可信（v13）：映射课标节点 + AI 入库默认待核验
    var mappedNodeId: String = ""
    var verifyStatus: String = VerifyStatus.pending.rawValue
    // S25（v17）：科目|单元|小结|标题归一化哈希，重复导入去重（旧数据为空走旧三元组校验）
    var contentHash: String = ""

    var subject: Subject { Subject(rawValue: subjectRaw) ?? .math }
    var knowledgePoints: [String] {
        get { decodeKnowledgePoints(knowledgePointsJSON) }
        set { knowledgePointsJSON = encodeKnowledgePoints(newValue) }
    }
}

// MARK: - S23-S25 旧备份兼容解码（新字段缺失不整包失败）
extension AgentPageIndex {
    enum CodingKeys: String, CodingKey {
        case id, materialId, pageId, pageIndex, knowledgePointsJSON, summary, examplesText, updatedAt, mappedNodeIdsJSON, mapStatus
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        materialId = try c.decodeIfPresent(String.self, forKey: .materialId) ?? ""
        pageId = try c.decodeIfPresent(String.self, forKey: .pageId) ?? ""
        pageIndex = try c.decodeIfPresent(Int.self, forKey: .pageIndex) ?? 0
        knowledgePointsJSON = try c.decodeIfPresent(String.self, forKey: .knowledgePointsJSON) ?? "[]"
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        examplesText = try c.decodeIfPresent(String.self, forKey: .examplesText) ?? ""
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        mappedNodeIdsJSON = try c.decodeIfPresent(String.self, forKey: .mappedNodeIdsJSON) ?? "[]"
        mapStatus = try c.decodeIfPresent(String.self, forKey: .mapStatus) ?? ""
    }
}

extension BankQuestion {
    enum CodingKeys: String, CodingKey {
        case id, subjectRaw, unit, chapter, knowledgePointsJSON, difficulty, questionText, correctAnswer
        case explanationText, methodsText, errorReasonRaw, sourceKind, sourceMaterialId, sourceMaterialTitle
        case sourcePageId, sourcePageIndex, sourceMistakeId, contentHash, masteryRaw, intervalDays
        case nextReviewDate, reviewCount, createdAt, updatedAt
        case questionType, primaryNodeId, secondaryNodeIdsJSON, verifyStatus, pitfallsText, classifyState
        case explanationHistoryJSON
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        subjectRaw = try c.decodeIfPresent(String.self, forKey: .subjectRaw) ?? Subject.math.rawValue
        unit = try c.decodeIfPresent(String.self, forKey: .unit) ?? ""
        chapter = try c.decodeIfPresent(String.self, forKey: .chapter) ?? ""
        knowledgePointsJSON = try c.decodeIfPresent(String.self, forKey: .knowledgePointsJSON) ?? "[]"
        difficulty = try c.decodeIfPresent(Int.self, forKey: .difficulty) ?? 3
        questionText = try c.decodeIfPresent(String.self, forKey: .questionText) ?? ""
        correctAnswer = try c.decodeIfPresent(String.self, forKey: .correctAnswer) ?? ""
        explanationText = try c.decodeIfPresent(String.self, forKey: .explanationText) ?? ""
        methodsText = try c.decodeIfPresent(String.self, forKey: .methodsText) ?? ""
        errorReasonRaw = try c.decodeIfPresent(String.self, forKey: .errorReasonRaw) ?? ""
        sourceKind = try c.decodeIfPresent(String.self, forKey: .sourceKind) ?? ""
        sourceMaterialId = try c.decodeIfPresent(String.self, forKey: .sourceMaterialId) ?? ""
        sourceMaterialTitle = try c.decodeIfPresent(String.self, forKey: .sourceMaterialTitle) ?? ""
        sourcePageId = try c.decodeIfPresent(String.self, forKey: .sourcePageId) ?? ""
        sourcePageIndex = try c.decodeIfPresent(Int.self, forKey: .sourcePageIndex) ?? 0
        sourceMistakeId = try c.decodeIfPresent(String.self, forKey: .sourceMistakeId) ?? ""
        contentHash = try c.decodeIfPresent(String.self, forKey: .contentHash) ?? ""
        masteryRaw = try c.decodeIfPresent(String.self, forKey: .masteryRaw) ?? MasteryStatus.notMastered.rawValue
        intervalDays = try c.decodeIfPresent(Int.self, forKey: .intervalDays) ?? 1
        nextReviewDate = try c.decodeIfPresent(Date.self, forKey: .nextReviewDate) ?? Date()
        reviewCount = try c.decodeIfPresent(Int.self, forKey: .reviewCount) ?? 0
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        questionType = try c.decodeIfPresent(String.self, forKey: .questionType) ?? ""
        primaryNodeId = try c.decodeIfPresent(String.self, forKey: .primaryNodeId) ?? ""
        secondaryNodeIdsJSON = try c.decodeIfPresent(String.self, forKey: .secondaryNodeIdsJSON) ?? "[]"
        verifyStatus = try c.decodeIfPresent(String.self, forKey: .verifyStatus) ?? VerifyStatus.pending.rawValue
        pitfallsText = try c.decodeIfPresent(String.self, forKey: .pitfallsText) ?? ""
        classifyState = try c.decodeIfPresent(String.self, forKey: .classifyState) ?? ""
        explanationHistoryJSON = try c.decodeIfPresent(String.self, forKey: .explanationHistoryJSON) ?? "[]"
    }
}

extension KnowledgeBaseEntry {
    enum CodingKeys: String, CodingKey {
        case id, subjectRaw, unit, section, title, content, knowledgePointsJSON
        case sourceMaterialId, sourceMaterialTitle, sourcePageId, sourcePageIndex, createdAt, updatedAt
        case mappedNodeId, verifyStatus, contentHash
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        subjectRaw = try c.decodeIfPresent(String.self, forKey: .subjectRaw) ?? Subject.math.rawValue
        unit = try c.decodeIfPresent(String.self, forKey: .unit) ?? ""
        section = try c.decodeIfPresent(String.self, forKey: .section) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        knowledgePointsJSON = try c.decodeIfPresent(String.self, forKey: .knowledgePointsJSON) ?? "[]"
        sourceMaterialId = try c.decodeIfPresent(String.self, forKey: .sourceMaterialId) ?? ""
        sourceMaterialTitle = try c.decodeIfPresent(String.self, forKey: .sourceMaterialTitle) ?? ""
        sourcePageId = try c.decodeIfPresent(String.self, forKey: .sourcePageId) ?? ""
        sourcePageIndex = try c.decodeIfPresent(Int.self, forKey: .sourcePageIndex) ?? 0
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        mappedNodeId = try c.decodeIfPresent(String.self, forKey: .mappedNodeId) ?? ""
        verifyStatus = try c.decodeIfPresent(String.self, forKey: .verifyStatus) ?? VerifyStatus.pending.rawValue
        contentHash = try c.decodeIfPresent(String.self, forKey: .contentHash) ?? ""
    }
}
