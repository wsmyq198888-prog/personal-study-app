import Foundation
import SwiftData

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
    case calculation = "计算失误"
    case careless = "审题不仔细"
    case noIdea = "没思路"
    case other = "其他"
}

enum MasteryStatus: String, CaseIterable, Codable {
    case notMastered = "未掌握"
    case reviewing = "复习中"
    case mastered = "已掌握"
}

@Model
final class StudyMaterial {
    var id: UUID = UUID()
    var title: String = ""
    var subjectRaw: String = Subject.chinese.rawValue
    var grade: String = ""
    var chapter: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    @Relationship(deleteRule: .cascade, inverse: \MaterialPage.material)
    var pages: [MaterialPage] = []

    init(id: UUID = UUID(),
         title: String = "",
         subjectRaw: String = Subject.chinese.rawValue,
         grade: String = "",
         chapter: String = "",
         createdAt: Date = Date(),
         updatedAt: Date = Date(),
         pages: [MaterialPage] = []) {
        self.id = id
        self.title = title
        self.subjectRaw = subjectRaw
        self.grade = grade
        self.chapter = chapter
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.pages = pages
    }
}

@Model
final class MaterialPage {
    var id: UUID = UUID()
    var pageIndex: Int = 0
    var imageFileName: String = ""
    var ocrText: String = ""
    var correctedText: String = ""
    var latexText: String = ""
    var createdAt: Date = Date()
    var material: StudyMaterial?

    init(id: UUID = UUID(),
         pageIndex: Int = 0,
         imageFileName: String = "",
         ocrText: String = "",
         correctedText: String = "",
         latexText: String = "",
         createdAt: Date = Date(),
         material: StudyMaterial? = nil) {
        self.id = id
        self.pageIndex = pageIndex
        self.imageFileName = imageFileName
        self.ocrText = ocrText
        self.correctedText = correctedText
        self.latexText = latexText
        self.createdAt = createdAt
        self.material = material
    }
}

@Model
final class Mistake {
    var id: UUID = UUID()
    var subjectRaw: String = Subject.chinese.rawValue
    var grade: String = ""
    var chapter: String = ""
    var questionText: String = ""
    var questionLatex: String = ""
    var myWrongAnswer: String = ""
    var correctAnswer: String = ""
    var errorReasonRaw: String = ErrorReason.other.rawValue
    var knowledgePoints: [String] = []
    var masteryRaw: String = MasteryStatus.notMastered.rawValue
    var reflection: String = ""
    var imageFileName: String = ""
    var cleanImageFileName: String = ""
    var sourcePageID: UUID? = nil
    var consecutiveCorrect: Int = 0
    var wrongCount: Int = 1
    var reviewCount: Int = 0
    var intervalDays: Double = 1.0
    var easeFactor: Double = 2.5
    var nextReviewDate: Date = Date()
    var lastReviewDate: Date? = nil
    var totalTimeSeconds: Int = 0
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(id: UUID = UUID(),
         subjectRaw: String = Subject.chinese.rawValue,
         grade: String = "",
         chapter: String = "",
         questionText: String = "",
         questionLatex: String = "",
         myWrongAnswer: String = "",
         correctAnswer: String = "",
         errorReasonRaw: String = ErrorReason.other.rawValue,
         knowledgePoints: [String] = [],
         masteryRaw: String = MasteryStatus.notMastered.rawValue,
         reflection: String = "",
         imageFileName: String = "",
         cleanImageFileName: String = "",
         sourcePageID: UUID? = nil,
         consecutiveCorrect: Int = 0,
         wrongCount: Int = 1,
         reviewCount: Int = 0,
         intervalDays: Double = 1.0,
         easeFactor: Double = 2.5,
         nextReviewDate: Date = Date(),
         lastReviewDate: Date? = nil,
         totalTimeSeconds: Int = 0,
         createdAt: Date = Date(),
         updatedAt: Date = Date()) {
        self.id = id
        self.subjectRaw = subjectRaw
        self.grade = grade
        self.chapter = chapter
        self.questionText = questionText
        self.questionLatex = questionLatex
        self.myWrongAnswer = myWrongAnswer
        self.correctAnswer = correctAnswer
        self.errorReasonRaw = errorReasonRaw
        self.knowledgePoints = knowledgePoints
        self.masteryRaw = masteryRaw
        self.reflection = reflection
        self.imageFileName = imageFileName
        self.cleanImageFileName = cleanImageFileName
        self.sourcePageID = sourcePageID
        self.consecutiveCorrect = consecutiveCorrect
        self.wrongCount = wrongCount
        self.reviewCount = reviewCount
        self.intervalDays = intervalDays
        self.easeFactor = easeFactor
        self.nextReviewDate = nextReviewDate
        self.lastReviewDate = lastReviewDate
        self.totalTimeSeconds = totalTimeSeconds
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

@Model
final class ReviewLog {
    var id: UUID = UUID()
    var mistakeID: UUID = UUID()
    var reviewedAt: Date = Date()
    var wasCorrect: Bool = false
    var timeSeconds: Int = 0
    var note: String = ""

    init(id: UUID = UUID(),
         mistakeID: UUID = UUID(),
         reviewedAt: Date = Date(),
         wasCorrect: Bool = false,
         timeSeconds: Int = 0,
         note: String = "") {
        self.id = id
        self.mistakeID = mistakeID
        self.reviewedAt = reviewedAt
        self.wasCorrect = wasCorrect
        self.timeSeconds = timeSeconds
        self.note = note
    }
}

@Model
final class AICacheEntry {
    var id: UUID = UUID()
    var cacheKey: String = ""
    var promptText: String = ""
    var responseText: String = ""
    var modelName: String = ""
    var createdAt: Date = Date()

    init(id: UUID = UUID(),
         cacheKey: String = "",
         promptText: String = "",
         responseText: String = "",
         modelName: String = "",
         createdAt: Date = Date()) {
        self.id = id
        self.cacheKey = cacheKey
        self.promptText = promptText
        self.responseText = responseText
        self.modelName = modelName
        self.createdAt = createdAt
    }
}

@Model
final class AIUsageLog {
    var id: UUID = UUID()
    var usedAt: Date = Date()
    var modelName: String = ""
    var purpose: String = ""

    init(id: UUID = UUID(),
         usedAt: Date = Date(),
         modelName: String = "",
         purpose: String = "") {
        self.id = id
        self.usedAt = usedAt
        self.modelName = modelName
        self.purpose = purpose
    }
}

@Model
final class CourseLink {
    var id: UUID = UUID()
    var title: String = ""
    var urlString: String = ""
    var subjectRaw: String = Subject.chinese.rawValue
    var knowledgePoints: [String] = []
    var watched: Bool = false
    var createdAt: Date = Date()

    init(id: UUID = UUID(),
         title: String = "",
         urlString: String = "",
         subjectRaw: String = Subject.chinese.rawValue,
         knowledgePoints: [String] = [],
         watched: Bool = false,
         createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.urlString = urlString
        self.subjectRaw = subjectRaw
        self.knowledgePoints = knowledgePoints
        self.watched = watched
        self.createdAt = createdAt
    }
}

@Model
final class ExamPlan {
    var id: UUID = UUID()
    var title: String = ""
    var examDate: Date = Date()
    var subjectRaw: String = Subject.chinese.rawValue
    var createdAt: Date = Date()

    init(id: UUID = UUID(),
         title: String = "",
         examDate: Date = Date(),
         subjectRaw: String = Subject.chinese.rawValue,
         createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.examDate = examDate
        self.subjectRaw = subjectRaw
        self.createdAt = createdAt
    }
}

@Model
final class StudyCheckIn {
    var id: UUID = UUID()
    var date: Date = Date()
    var minutes: Int = 0

    init(id: UUID = UUID(),
         date: Date = Date(),
         minutes: Int = 0) {
        self.id = id
        self.date = date
        self.minutes = minutes
    }
}

extension StudyMaterial {
    var subject: Subject {
        get { Subject(rawValue: subjectRaw) ?? .chinese }
        set { subjectRaw = newValue.rawValue }
    }
}

extension MaterialPage {
    var materialSubject: Subject {
        material?.subject ?? .chinese
    }
}

extension Mistake {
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
}

extension CourseLink {
    var subject: Subject {
        get { Subject(rawValue: subjectRaw) ?? .chinese }
        set { subjectRaw = newValue.rawValue }
    }
}

extension ExamPlan {
    var subject: Subject {
        get { Subject(rawValue: subjectRaw) ?? .chinese }
        set { subjectRaw = newValue.rawValue }
    }
}
