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
    }

    enum CodingKeys: String, CodingKey {
        case id, title, subjectRaw, grade, chapter, sourceType, tagsJSON, urlString, createdAt, updatedAt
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
    var totalTimeSeconds: Int = 0
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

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
        totalTimeSeconds = try c.decodeIfPresent(Int.self, forKey: .totalTimeSeconds) ?? 0
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    enum CodingKeys: String, CodingKey {
        case id, subjectRaw, grade, chapter, questionText, questionLatex, myWrongAnswer, correctAnswer
        case errorReasonRaw, knowledgePointsJSON, masteryRaw, reflection, explanationText, tagsJSON
        case imagePath, cleanImagePath, sourceMaterialId, sourcePageId, consecutiveCorrect, wrongCount
        case reviewCount, intervalDays, nextReviewDate, lastReviewDate, totalTimeSeconds, createdAt, updatedAt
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
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }

    enum CodingKeys: String, CodingKey {
        case id, subjectRaw, title, front, back, knowledgePointsJSON
        case sourceMaterialId, sourcePageId, sourceMistakeId, masteryRaw
        case intervalDays, nextReviewDate, lastReviewDate, consecutiveCorrect, createdAt, updatedAt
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
        tokenEstimated: Bool = false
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
    }

    enum CodingKeys: String, CodingKey {
        case id, usedAt, modelName, purpose, success, cacheHit
        case promptTokens, completionTokens, errorMessage, tokenEstimated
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
    var createdAt: Date = Date()

    init(
        id: String = UUID().uuidString,
        title: String = "",
        examDate: Date = Date(),
        subjectRaw: String = Subject.chinese.rawValue,
        note: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.examDate = examDate
        self.subjectRaw = subjectRaw
        self.note = note
        self.createdAt = createdAt
    }

    var subject: Subject {
        get { Subject(rawValue: subjectRaw) ?? .chinese }
        set { subjectRaw = newValue.rawValue }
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
