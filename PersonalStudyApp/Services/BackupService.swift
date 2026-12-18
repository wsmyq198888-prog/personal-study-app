import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct PageDTO: Codable {
    var id: UUID
    var pageIndex: Int
    var imageFileName: String
    var ocrText: String
    var correctedText: String
    var latexText: String
    var createdAt: Date
}

struct MaterialDTO: Codable {
    var id: UUID
    var title: String
    var subjectRaw: String
    var grade: String
    var chapter: String
    var createdAt: Date
    var updatedAt: Date
    var pages: [PageDTO]
}

struct MistakeDTO: Codable {
    var id: UUID
    var subjectRaw: String
    var grade: String
    var chapter: String
    var questionText: String
    var questionLatex: String
    var myWrongAnswer: String
    var correctAnswer: String
    var errorReasonRaw: String
    var knowledgePoints: [String]
    var masteryRaw: String
    var reflection: String
    var imageFileName: String
    var cleanImageFileName: String
    var sourcePageID: UUID?
    var consecutiveCorrect: Int
    var wrongCount: Int
    var reviewCount: Int
    var intervalDays: Double
    var easeFactor: Double
    var nextReviewDate: Date
    var lastReviewDate: Date?
    var totalTimeSeconds: Int
    var createdAt: Date
    var updatedAt: Date
}

struct ReviewLogDTO: Codable {
    var id: UUID
    var mistakeID: UUID
    var reviewedAt: Date
    var wasCorrect: Bool
    var timeSeconds: Int
    var note: String
}

struct AICacheDTO: Codable {
    var id: UUID
    var cacheKey: String
    var promptText: String
    var responseText: String
    var modelName: String
    var createdAt: Date
}

struct AIUsageDTO: Codable {
    var id: UUID
    var usedAt: Date
    var modelName: String
    var purpose: String
}

struct CourseLinkDTO: Codable {
    var id: UUID
    var title: String
    var urlString: String
    var subjectRaw: String
    var knowledgePoints: [String]
    var watched: Bool
    var createdAt: Date
}

struct ExamPlanDTO: Codable {
    var id: UUID
    var title: String
    var examDate: Date
    var subjectRaw: String
    var createdAt: Date
}

struct CheckInDTO: Codable {
    var id: UUID
    var date: Date
    var minutes: Int
}

struct BackupFile: Codable {
    var version: Int = 1

    enum CodingKeys: String, CodingKey {
        case version, exportedAt, materials, mistakes, reviewLogs
        case aiCache, aiUsage, courseLinks, examPlans, checkIns, images
    }

    init(version: Int = 1, exportedAt: Date, materials: [MaterialDTO],
         mistakes: [MistakeDTO], reviewLogs: [ReviewLogDTO],
         aiCache: [AICacheDTO], aiUsage: [AIUsageDTO],
         courseLinks: [CourseLinkDTO], examPlans: [ExamPlanDTO],
         checkIns: [CheckInDTO], images: [String: String]) {
        self.version = version
        self.exportedAt = exportedAt
        self.materials = materials
        self.mistakes = mistakes
        self.reviewLogs = reviewLogs
        self.aiCache = aiCache
        self.aiUsage = aiUsage
        self.courseLinks = courseLinks
        self.examPlans = examPlans
        self.checkIns = checkIns
        self.images = images
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        exportedAt = try c.decode(Date.self, forKey: .exportedAt)
        materials = try c.decode([MaterialDTO].self, forKey: .materials)
        mistakes = try c.decode([MistakeDTO].self, forKey: .mistakes)
        reviewLogs = try c.decode([ReviewLogDTO].self, forKey: .reviewLogs)
        aiCache = try c.decode([AICacheDTO].self, forKey: .aiCache)
        aiUsage = try c.decode([AIUsageDTO].self, forKey: .aiUsage)
        courseLinks = try c.decode([CourseLinkDTO].self, forKey: .courseLinks)
        examPlans = try c.decode([ExamPlanDTO].self, forKey: .examPlans)
        checkIns = try c.decode([CheckInDTO].self, forKey: .checkIns)
        images = try c.decode([String: String].self, forKey: .images)
    }
    var exportedAt: Date
    var materials: [MaterialDTO]
    var mistakes: [MistakeDTO]
    var reviewLogs: [ReviewLogDTO]
    var aiCache: [AICacheDTO]
    var aiUsage: [AIUsageDTO]
    var courseLinks: [CourseLinkDTO]
    var examPlans: [ExamPlanDTO]
    var checkIns: [CheckInDTO]
    var images: [String: String]
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

enum BackupService {
    static func exportData(context: ModelContext) throws -> Data {
        let materials = try context.fetch(FetchDescriptor<StudyMaterial>())
        let mistakes = try context.fetch(FetchDescriptor<Mistake>())
        let reviewLogs = try context.fetch(FetchDescriptor<ReviewLog>())
        let aiCacheEntries = try context.fetch(FetchDescriptor<AICacheEntry>())
        let aiUsageLogs = try context.fetch(FetchDescriptor<AIUsageLog>())
        let courseLinks = try context.fetch(FetchDescriptor<CourseLink>())
        let examPlans = try context.fetch(FetchDescriptor<ExamPlan>())
        let checkIns = try context.fetch(FetchDescriptor<StudyCheckIn>())

        var imageNames = Set<String>()

        for material in materials {
            for page in material.pages {
                if !page.imageFileName.isEmpty {
                    imageNames.insert(page.imageFileName)
                }
            }
        }

        for mistake in mistakes {
            if !mistake.imageFileName.isEmpty {
                imageNames.insert(mistake.imageFileName)
            }
            if !mistake.cleanImageFileName.isEmpty {
                imageNames.insert(mistake.cleanImageFileName)
            }
        }

        var images: [String: String] = [:]
        for name in imageNames {
            if let data = ImageStore.loadData(fileName: name) {
                images[name] = data.base64EncodedString()
            }
        }

        let materialDTOs = materials.map { material in
            MaterialDTO(
                id: material.id,
                title: material.title,
                subjectRaw: material.subjectRaw,
                grade: material.grade,
                chapter: material.chapter,
                createdAt: material.createdAt,
                updatedAt: material.updatedAt,
                pages: material.pages
                    .sorted { $0.pageIndex < $1.pageIndex }
                    .map { page in
                        PageDTO(
                            id: page.id,
                            pageIndex: page.pageIndex,
                            imageFileName: page.imageFileName,
                            ocrText: page.ocrText,
                            correctedText: page.correctedText,
                            latexText: page.latexText,
                            createdAt: page.createdAt
                        )
                    }
            )
        }

        let mistakeDTOs = mistakes.map { mistake in
            MistakeDTO(
                id: mistake.id,
                subjectRaw: mistake.subjectRaw,
                grade: mistake.grade,
                chapter: mistake.chapter,
                questionText: mistake.questionText,
                questionLatex: mistake.questionLatex,
                myWrongAnswer: mistake.myWrongAnswer,
                correctAnswer: mistake.correctAnswer,
                errorReasonRaw: mistake.errorReasonRaw,
                knowledgePoints: mistake.knowledgePoints,
                masteryRaw: mistake.masteryRaw,
                reflection: mistake.reflection,
                imageFileName: mistake.imageFileName,
                cleanImageFileName: mistake.cleanImageFileName,
                sourcePageID: mistake.sourcePageID,
                consecutiveCorrect: mistake.consecutiveCorrect,
                wrongCount: mistake.wrongCount,
                reviewCount: mistake.reviewCount,
                intervalDays: mistake.intervalDays,
                easeFactor: mistake.easeFactor,
                nextReviewDate: mistake.nextReviewDate,
                lastReviewDate: mistake.lastReviewDate,
                totalTimeSeconds: mistake.totalTimeSeconds,
                createdAt: mistake.createdAt,
                updatedAt: mistake.updatedAt
            )
        }

        let reviewLogDTOs = reviewLogs.map { item in
            ReviewLogDTO(
                id: item.id,
                mistakeID: item.mistakeID,
                reviewedAt: item.reviewedAt,
                wasCorrect: item.wasCorrect,
                timeSeconds: item.timeSeconds,
                note: item.note
            )
        }

        let aiCacheDTOs = aiCacheEntries.map { item in
            AICacheDTO(
                id: item.id,
                cacheKey: item.cacheKey,
                promptText: item.promptText,
                responseText: item.responseText,
                modelName: item.modelName,
                createdAt: item.createdAt
            )
        }

        let aiUsageDTOs = aiUsageLogs.map { item in
            AIUsageDTO(
                id: item.id,
                usedAt: item.usedAt,
                modelName: item.modelName,
                purpose: item.purpose
            )
        }

        let courseLinkDTOs = courseLinks.map { item in
            CourseLinkDTO(
                id: item.id,
                title: item.title,
                urlString: item.urlString,
                subjectRaw: item.subjectRaw,
                knowledgePoints: item.knowledgePoints,
                watched: item.watched,
                createdAt: item.createdAt
            )
        }

        let examPlanDTOs = examPlans.map { item in
            ExamPlanDTO(
                id: item.id,
                title: item.title,
                examDate: item.examDate,
                subjectRaw: item.subjectRaw,
                createdAt: item.createdAt
            )
        }

        let checkInDTOs = checkIns.map { item in
            CheckInDTO(
                id: item.id,
                date: item.date,
                minutes: item.minutes
            )
        }

        let backup = BackupFile(
            exportedAt: Date(),
            materials: materialDTOs,
            mistakes: mistakeDTOs,
            reviewLogs: reviewLogDTOs,
            aiCache: aiCacheDTOs,
            aiUsage: aiUsageDTOs,
            courseLinks: courseLinkDTOs,
            examPlans: examPlanDTOs,
            checkIns: checkInDTOs,
            images: images
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(backup)
    }

    static func importData(_ data: Data, context: ModelContext) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(BackupFile.self, from: data)

        // 先把图片全部写好（覆盖写），写失败时旧数据原封不动
        for (fileName, base64) in backup.images {
            guard let imageData = Data(base64Encoded: base64) else { continue }
            try ImageStore.write(data: imageData, fileName: fileName)
        }

        try deleteAll(ReviewLog.self, context: context)
        try deleteAll(AIUsageLog.self, context: context)
        try deleteAll(AICacheEntry.self, context: context)
        try deleteAll(CourseLink.self, context: context)
        try deleteAll(ExamPlan.self, context: context)
        try deleteAll(StudyCheckIn.self, context: context)
        try deleteAll(Mistake.self, context: context)
        try deleteAll(MaterialPage.self, context: context)
        try deleteAll(StudyMaterial.self, context: context)

        for dto in backup.materials {
            let material = StudyMaterial(
                id: dto.id,
                title: dto.title,
                subjectRaw: dto.subjectRaw,
                grade: dto.grade,
                chapter: dto.chapter,
                createdAt: dto.createdAt,
                updatedAt: dto.updatedAt
            )
            context.insert(material)

            var pages: [MaterialPage] = []
            for pageDTO in dto.pages {
                let page = MaterialPage(
                    id: pageDTO.id,
                    pageIndex: pageDTO.pageIndex,
                    imageFileName: pageDTO.imageFileName,
                    ocrText: pageDTO.ocrText,
                    correctedText: pageDTO.correctedText,
                    latexText: pageDTO.latexText,
                    createdAt: pageDTO.createdAt
                )
                page.material = material
                context.insert(page)
                pages.append(page)
            }
            material.pages = pages
        }

        for dto in backup.mistakes {
            let mistake = Mistake(
                id: dto.id,
                subjectRaw: dto.subjectRaw,
                grade: dto.grade,
                chapter: dto.chapter,
                questionText: dto.questionText,
                questionLatex: dto.questionLatex,
                myWrongAnswer: dto.myWrongAnswer,
                correctAnswer: dto.correctAnswer,
                errorReasonRaw: dto.errorReasonRaw,
                knowledgePoints: dto.knowledgePoints,
                masteryRaw: dto.masteryRaw,
                reflection: dto.reflection,
                imageFileName: dto.imageFileName,
                cleanImageFileName: dto.cleanImageFileName,
                sourcePageID: dto.sourcePageID,
                consecutiveCorrect: dto.consecutiveCorrect,
                wrongCount: dto.wrongCount,
                reviewCount: dto.reviewCount,
                intervalDays: dto.intervalDays,
                easeFactor: dto.easeFactor,
                nextReviewDate: dto.nextReviewDate,
                lastReviewDate: dto.lastReviewDate,
                totalTimeSeconds: dto.totalTimeSeconds,
                createdAt: dto.createdAt,
                updatedAt: dto.updatedAt
            )
            context.insert(mistake)
        }

        for dto in backup.reviewLogs {
            let reviewLog = ReviewLog(
                id: dto.id,
                mistakeID: dto.mistakeID,
                reviewedAt: dto.reviewedAt,
                wasCorrect: dto.wasCorrect,
                timeSeconds: dto.timeSeconds,
                note: dto.note
            )
            context.insert(reviewLog)
        }

        for dto in backup.aiCache {
            let entry = AICacheEntry(
                id: dto.id,
                cacheKey: dto.cacheKey,
                promptText: dto.promptText,
                responseText: dto.responseText,
                modelName: dto.modelName,
                createdAt: dto.createdAt
            )
            context.insert(entry)
        }

        for dto in backup.aiUsage {
            let log = AIUsageLog(
                id: dto.id,
                usedAt: dto.usedAt,
                modelName: dto.modelName,
                purpose: dto.purpose
            )
            context.insert(log)
        }

        for dto in backup.courseLinks {
            let link = CourseLink(
                id: dto.id,
                title: dto.title,
                urlString: dto.urlString,
                subjectRaw: dto.subjectRaw,
                knowledgePoints: dto.knowledgePoints,
                watched: dto.watched,
                createdAt: dto.createdAt
            )
            context.insert(link)
        }

        for dto in backup.examPlans {
            let plan = ExamPlan(
                id: dto.id,
                title: dto.title,
                examDate: dto.examDate,
                subjectRaw: dto.subjectRaw,
                createdAt: dto.createdAt
            )
            context.insert(plan)
        }

        for dto in backup.checkIns {
            let checkIn = StudyCheckIn(
                id: dto.id,
                date: dto.date,
                minutes: dto.minutes
            )
            context.insert(checkIn)
        }

        try context.save()

        // 清理导入后无引用的孤儿图片
        var referenced = Set<String>()
        for material in backup.materials {
            for page in material.pages where !page.imageFileName.isEmpty {
                referenced.insert(page.imageFileName)
            }
        }
        for mistake in backup.mistakes {
            if !mistake.imageFileName.isEmpty { referenced.insert(mistake.imageFileName) }
            if !mistake.cleanImageFileName.isEmpty { referenced.insert(mistake.cleanImageFileName) }
        }
        for fileName in ImageStore.allFileNames() where !referenced.contains(fileName) {
            ImageStore.delete(fileName: fileName)
        }
    }

    static func suggestedFileName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return "学习备份-\(formatter.string(from: Date()))"
    }

    private static func deleteAll<T: PersistentModel>(_ type: T.Type, context: ModelContext) throws {
        let descriptor = FetchDescriptor<T>()
        let items = try context.fetch(descriptor)
        for item in items {
            context.delete(item)
        }
    }
}
