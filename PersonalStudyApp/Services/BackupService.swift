import Foundation
import SwiftUI
import UniformTypeIdentifiers
import GRDB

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

struct BackupV2: Codable {
    var format = "personal-study-backup"
    var version = 2
    var exportedAt: Date
    var materials: [Material]
    var materialPages: [MaterialPage]
    var mistakes: [Mistake]
    var reviewLogs: [ReviewLog]
    var knowledgeCards: [KnowledgeCard]
    var aiCacheEntries: [AICacheEntry]
    var aiUsageLogs: [AIUsageLog]
    var courseLinks: [CourseLink]
    var examPlans: [ExamPlan]
    var checkIns: [CheckIn]
    var studyGoals: [StudyGoal] = []
    var goalTasks: [GoalTask] = []
    var examChecklistItems: [ExamChecklistItem] = []
    var courseRecommendations: [CourseRecommendation] = []
    var knowledgeCardReviewLogs: [KnowledgeCardReviewLog] = []
    var images: [String: String]

    // 兼容旧备份（无第三阶段新表字段）
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? "personal-study-backup"
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 2
        exportedAt = try c.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
        materials = try c.decodeIfPresent([Material].self, forKey: .materials) ?? []
        materialPages = try c.decodeIfPresent([MaterialPage].self, forKey: .materialPages) ?? []
        mistakes = try c.decodeIfPresent([Mistake].self, forKey: .mistakes) ?? []
        reviewLogs = try c.decodeIfPresent([ReviewLog].self, forKey: .reviewLogs) ?? []
        knowledgeCards = try c.decodeIfPresent([KnowledgeCard].self, forKey: .knowledgeCards) ?? []
        aiCacheEntries = try c.decodeIfPresent([AICacheEntry].self, forKey: .aiCacheEntries) ?? []
        aiUsageLogs = try c.decodeIfPresent([AIUsageLog].self, forKey: .aiUsageLogs) ?? []
        courseLinks = try c.decodeIfPresent([CourseLink].self, forKey: .courseLinks) ?? []
        examPlans = try c.decodeIfPresent([ExamPlan].self, forKey: .examPlans) ?? []
        checkIns = try c.decodeIfPresent([CheckIn].self, forKey: .checkIns) ?? []
        studyGoals = try c.decodeIfPresent([StudyGoal].self, forKey: .studyGoals) ?? []
        goalTasks = try c.decodeIfPresent([GoalTask].self, forKey: .goalTasks) ?? []
        examChecklistItems = try c.decodeIfPresent([ExamChecklistItem].self, forKey: .examChecklistItems) ?? []
        courseRecommendations = try c.decodeIfPresent([CourseRecommendation].self, forKey: .courseRecommendations) ?? []
        // 旧备份无知识卡复习日志字段，默认空
        knowledgeCardReviewLogs = try c.decodeIfPresent([KnowledgeCardReviewLog].self, forKey: .knowledgeCardReviewLogs) ?? []
        images = try c.decodeIfPresent([String: String].self, forKey: .images) ?? [:]
    }

    init(exportedAt: Date, materials: [Material], materialPages: [MaterialPage],
         mistakes: [Mistake], reviewLogs: [ReviewLog], knowledgeCards: [KnowledgeCard],
         aiCacheEntries: [AICacheEntry], aiUsageLogs: [AIUsageLog],
         courseLinks: [CourseLink], examPlans: [ExamPlan], checkIns: [CheckIn],
         studyGoals: [StudyGoal] = [], goalTasks: [GoalTask] = [],
         examChecklistItems: [ExamChecklistItem] = [],
         courseRecommendations: [CourseRecommendation] = [],
         knowledgeCardReviewLogs: [KnowledgeCardReviewLog] = [],
         images: [String: String]) {
        self.exportedAt = exportedAt
        self.materials = materials
        self.materialPages = materialPages
        self.mistakes = mistakes
        self.reviewLogs = reviewLogs
        self.knowledgeCards = knowledgeCards
        self.aiCacheEntries = aiCacheEntries
        self.aiUsageLogs = aiUsageLogs
        self.courseLinks = courseLinks
        self.examPlans = examPlans
        self.checkIns = checkIns
        self.studyGoals = studyGoals
        self.goalTasks = goalTasks
        self.examChecklistItems = examChecklistItems
        self.courseRecommendations = courseRecommendations
        self.knowledgeCardReviewLogs = knowledgeCardReviewLogs
        self.images = images
    }

    enum CodingKeys: String, CodingKey {
        case format, version, exportedAt, materials, materialPages, mistakes, reviewLogs
        case knowledgeCards, aiCacheEntries, aiUsageLogs, courseLinks, examPlans, checkIns
        case studyGoals, goalTasks, examChecklistItems, courseRecommendations, knowledgeCardReviewLogs, images
    }
}

enum BackupError: LocalizedError {
    case unsupportedVersion
    case invalidFile(String)
    case brokenReference

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion:
            return "不支持的备份版本"
        case .invalidFile(let message):
            return message
        case .brokenReference:
            return "备份文件存在损坏的引用关系"
        }
    }
}

enum BackupService {
    static func suggestedFileName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "学习备份-\(formatter.string(from: Date()))"
    }

    static func exportData(database: AppDatabase) throws -> Data {
        let (materials, materialPages, mistakes, reviewLogs, knowledgeCards, aiCacheEntries, aiUsageLogs, courseLinks, examPlans, checkIns, studyGoals, goalTasks, examChecklistItems, courseRecommendations, knowledgeCardReviewLogs) = try database.write { db in
            let materials = try Material.fetchAll(db)
            let materialPages = try MaterialPage.fetchAll(db)
            let mistakes = try Mistake.fetchAll(db)
            let reviewLogs = try ReviewLog.fetchAll(db)
            let knowledgeCards = try KnowledgeCard.fetchAll(db)
            let aiCacheEntries = try AICacheEntry.fetchAll(db)
            let aiUsageLogs = try AIUsageLog.fetchAll(db)
            let courseLinks = try CourseLink.fetchAll(db)
            let examPlans = try ExamPlan.fetchAll(db)
            let checkIns = try CheckIn.fetchAll(db)
            let studyGoals = try StudyGoal.fetchAll(db)
            let goalTasks = try GoalTask.fetchAll(db)
            let examChecklistItems = try ExamChecklistItem.fetchAll(db)
            let courseRecommendations = try CourseRecommendation.fetchAll(db)
            let knowledgeCardReviewLogs = try KnowledgeCardReviewLog.fetchAll(db)
            return (materials, materialPages, mistakes, reviewLogs, knowledgeCards, aiCacheEntries, aiUsageLogs, courseLinks, examPlans, checkIns, studyGoals, goalTasks, examChecklistItems, courseRecommendations, knowledgeCardReviewLogs)
        }

        var imageNames = Set<String>()
        for page in materialPages where !page.imagePath.isEmpty {
            imageNames.insert(page.imagePath)
        }
        for mistake in mistakes {
            if !mistake.imagePath.isEmpty { imageNames.insert(mistake.imagePath) }
            if !mistake.cleanImagePath.isEmpty { imageNames.insert(mistake.cleanImagePath) }
        }

        var images: [String: String] = [:]
        for name in imageNames {
            if let data = ImageStore.loadData(fileName: name) {
                images[name] = data.base64EncodedString()
            }
        }

        let backup = BackupV2(
            exportedAt: Date(),
            materials: materials,
            materialPages: materialPages,
            mistakes: mistakes,
            reviewLogs: reviewLogs,
            knowledgeCards: knowledgeCards,
            aiCacheEntries: aiCacheEntries,
            aiUsageLogs: aiUsageLogs,
            courseLinks: courseLinks,
            examPlans: examPlans,
            checkIns: checkIns,
            studyGoals: studyGoals,
            goalTasks: goalTasks,
            examChecklistItems: examChecklistItems,
            courseRecommendations: courseRecommendations,
            knowledgeCardReviewLogs: knowledgeCardReviewLogs,
            images: images
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(backup)
    }

    struct IntegritySummary {
        var isValid: Bool
        var message: String
        var materialCount: Int = 0
        var mistakeCount: Int = 0
        var cardCount: Int = 0
        var imageCount: Int = 0
        var missingImageCount: Int = 0
    }

    /// 备份完整性校验：格式/版本/引用关系/图片齐全度。只校验不写入。
    static func integritySummary(_ data: Data) -> IntegritySummary {
        guard data.count <= 300 * 1024 * 1024 else {
            return IntegritySummary(isValid: false, message: "备份文件过大（超过 300MB），不能导入。")
        }
        let peekDecoder = JSONDecoder()
        guard let peek = try? peekDecoder.decode(Peek.self, from: data) else {
            return IntegritySummary(isValid: false, message: "备份文件无法识别或已损坏，不能导入。")
        }
        guard peek.format == "personal-study-backup" else {
            return IntegritySummary(isValid: true,
                                    message: "这是旧版备份格式，可以导入（图片与数据按旧版规则恢复）。")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let backup = try? decoder.decode(BackupV2.self, from: data) else {
            return IntegritySummary(isValid: false, message: "备份文件无法识别或已损坏，不能导入。")
        }
        guard backup.version == 2 else {
            return IntegritySummary(isValid: false, message: "不支持的备份版本（v\(backup.version)），不能导入。")
        }
        let materialIDs = Set(backup.materials.map { $0.id })
        let brokenPages = backup.materialPages.filter { !materialIDs.contains($0.materialId) }.count
        let mistakeIDs = Set(backup.mistakes.map { $0.id })
        let brokenLogs = backup.reviewLogs.filter { !mistakeIDs.contains($0.mistakeId) }.count
        var referenced = Set<String>()
        for page in backup.materialPages where !page.imagePath.isEmpty { referenced.insert(page.imagePath) }
        for mistake in backup.mistakes {
            if !mistake.imagePath.isEmpty { referenced.insert(mistake.imagePath) }
            if !mistake.cleanImagePath.isEmpty { referenced.insert(mistake.cleanImagePath) }
        }
        let missing = referenced.filter { backup.images[$0] == nil && backup.images[($0 as NSString).lastPathComponent] == nil }.count
        var summary = IntegritySummary(
            isValid: brokenPages == 0 && brokenLogs == 0,
            message: "",
            materialCount: backup.materials.count,
            mistakeCount: backup.mistakes.count,
            cardCount: backup.knowledgeCards.count,
            imageCount: backup.images.count,
            missingImageCount: missing)
        var parts = ["资料 \(summary.materialCount) 份", "错题 \(summary.mistakeCount) 道",
                     "知识卡 \(summary.cardCount) 张", "图片 \(summary.imageCount) 张"]
        if missing > 0 { parts.append("缺失图片 \(missing) 张（导入后这些图会是空的）") }
        if brokenPages > 0 || brokenLogs > 0 {
            parts.append("引用损坏 \(brokenPages + brokenLogs) 处，不能导入")
        }
        summary.message = parts.joined(separator: "，") + "。"
        return summary
    }

    static func importData(_ data: Data, database: AppDatabase) throws {
        // 审计修复：导入大小上限，防止超大/恶意备份耗尽内存
        guard data.count <= 300 * 1024 * 1024 else {
            throw BackupError.invalidFile("备份文件过大（超过 300MB），已拒绝导入")
        }
        let peekDecoder = JSONDecoder()
        guard let peek = try? peekDecoder.decode(Peek.self, from: data) else {
            throw BackupError.invalidFile("备份文件无法识别或已损坏")
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if peek.format == "personal-study-backup" {
            let backup: BackupV2
            do {
                backup = try decoder.decode(BackupV2.self, from: data)
            } catch {
                throw BackupError.invalidFile("备份文件无法识别或已损坏")
            }

            guard backup.version == 2 else {
                throw BackupError.unsupportedVersion
            }

            let materialIDs = Set(backup.materials.map(\.id))
            for page in backup.materialPages {
                guard materialIDs.contains(page.materialId) else {
                    throw BackupError.brokenReference
                }
            }

            let mistakeIDs = Set(backup.mistakes.map(\.id))
            for log in backup.reviewLogs {
                guard mistakeIDs.contains(log.mistakeId) else {
                    throw BackupError.brokenReference
                }
            }

            try replaceAll(
                materials: backup.materials,
                materialPages: backup.materialPages,
                mistakes: backup.mistakes,
                reviewLogs: backup.reviewLogs,
                knowledgeCards: backup.knowledgeCards,
                aiCacheEntries: backup.aiCacheEntries,
                aiUsageLogs: backup.aiUsageLogs,
                courseLinks: backup.courseLinks,
                examPlans: backup.examPlans,
                checkIns: backup.checkIns,
                studyGoals: backup.studyGoals,
                goalTasks: backup.goalTasks,
                examChecklistItems: backup.examChecklistItems,
                courseRecommendations: backup.courseRecommendations,
                knowledgeCardReviewLogs: backup.knowledgeCardReviewLogs,
                images: backup.images,
                database: database
            )
        } else {
            let legacy: LegacyBackup
            do {
                legacy = try decoder.decode(LegacyBackup.self, from: data)
            } catch {
                throw BackupError.invalidFile("备份文件无法识别或已损坏")
            }

            let materials = legacy.materials.map { m in
                Material(
                    id: m.id.uuidString,
                    title: m.title,
                    subjectRaw: m.subjectRaw,
                    grade: m.grade,
                    chapter: m.chapter,
                    createdAt: m.createdAt,
                    updatedAt: m.updatedAt
                )
            }

            let materialPages = legacy.materials.flatMap { m in
                m.pages.map { p in
                    MaterialPage(
                        id: p.id.uuidString,
                        materialId: m.id.uuidString,
                        pageIndex: p.pageIndex,
                        imagePath: p.imageFileName,
                        ocrText: p.ocrText,
                        correctedText: p.correctedText,
                        latexText: p.latexText,
                        createdAt: p.createdAt
                    )
                }
            }

            let mistakes = legacy.mistakes.map { m in
                let kpJSON: String
                if let data = try? JSONEncoder().encode(m.knowledgePoints),
                   let str = String(data: data, encoding: .utf8) {
                    kpJSON = str
                } else {
                    kpJSON = "[]"
                }
                let errorReason = m.errorReasonRaw == "没思路" ? "方法缺失" : m.errorReasonRaw
                let interval = Int(max(1.0, round(m.intervalDays)))
                return Mistake(
                    id: m.id.uuidString,
                    subjectRaw: m.subjectRaw,
                    grade: m.grade,
                    chapter: m.chapter,
                    questionText: m.questionText,
                    questionLatex: m.questionLatex,
                    myWrongAnswer: m.myWrongAnswer,
                    correctAnswer: m.correctAnswer,
                    errorReasonRaw: errorReason,
                    knowledgePointsJSON: kpJSON,
                    masteryRaw: m.masteryRaw,
                    reflection: m.reflection,
                    imagePath: m.imageFileName,
                    cleanImagePath: m.cleanImageFileName,
                    sourcePageId: m.sourcePageID?.uuidString,
                    consecutiveCorrect: m.consecutiveCorrect,
                    wrongCount: m.wrongCount,
                    reviewCount: m.reviewCount,
                    intervalDays: interval,
                    nextReviewDate: m.nextReviewDate,
                    lastReviewDate: m.lastReviewDate,
                    totalTimeSeconds: m.totalTimeSeconds,
                    createdAt: m.createdAt,
                    updatedAt: m.updatedAt
                )
            }

            let reviewLogs = legacy.reviewLogs.map { r in
                ReviewLog(
                    id: r.id.uuidString,
                    mistakeId: r.mistakeID.uuidString,
                    reviewedAt: r.reviewedAt,
                    resultRaw: r.wasCorrect ? "独立做对" : "做错",
                    timeSeconds: r.timeSeconds,
                    note: r.note
                )
            }

            let aiCacheEntries = legacy.aiCache.map { c in
                AICacheEntry(
                    id: c.id.uuidString,
                    cacheKey: c.cacheKey,
                    taskType: "legacy",
                    modelName: c.modelName,
                    responseText: c.responseText,
                    createdAt: c.createdAt,
                    lastUsedAt: c.createdAt
                )
            }

            let aiUsageLogs = legacy.aiUsage.map { u in
                AIUsageLog(
                    id: u.id.uuidString,
                    usedAt: u.usedAt,
                    modelName: u.modelName,
                    purpose: u.purpose,
                    success: true,
                    cacheHit: false
                )
            }

            let courseLinks = legacy.courseLinks.map { c in
                let kpJSON: String
                if let data = try? JSONEncoder().encode(c.knowledgePoints),
                   let str = String(data: data, encoding: .utf8) {
                    kpJSON = str
                } else {
                    kpJSON = "[]"
                }
                return CourseLink(
                    id: c.id.uuidString,
                    title: c.title,
                    urlString: c.urlString,
                    subjectRaw: c.subjectRaw,
                    knowledgePointsJSON: kpJSON,
                    watched: c.watched,
                    createdAt: c.createdAt
                )
            }

            let examPlans = legacy.examPlans.map { e in
                ExamPlan(
                    id: e.id.uuidString,
                    title: e.title,
                    examDate: e.examDate,
                    subjectRaw: e.subjectRaw,
                    createdAt: e.createdAt
                )
            }

            let checkIns = legacy.checkIns.map { c in
                CheckIn(
                    id: c.id.uuidString,
                    date: c.date,
                    minutes: c.minutes
                )
            }

            try replaceAll(
                materials: materials,
                materialPages: materialPages,
                mistakes: mistakes,
                reviewLogs: reviewLogs,
                knowledgeCards: [],
                aiCacheEntries: aiCacheEntries,
                aiUsageLogs: aiUsageLogs,
                courseLinks: courseLinks,
                examPlans: examPlans,
                checkIns: checkIns,
                studyGoals: [],
                goalTasks: [],
                examChecklistItems: [],
                courseRecommendations: [],
                knowledgeCardReviewLogs: [],
                images: legacy.images,
                database: database
            )
        }
    }

    private static func replaceAll(
        materials: [Material],
        materialPages: [MaterialPage],
        mistakes: [Mistake],
        reviewLogs: [ReviewLog],
        knowledgeCards: [KnowledgeCard],
        aiCacheEntries: [AICacheEntry],
        aiUsageLogs: [AIUsageLog],
        courseLinks: [CourseLink],
        examPlans: [ExamPlan],
        checkIns: [CheckIn],
        studyGoals: [StudyGoal],
        goalTasks: [GoalTask],
        examChecklistItems: [ExamChecklistItem],
        courseRecommendations: [CourseRecommendation],
        knowledgeCardReviewLogs: [KnowledgeCardReviewLog],
        images: [String: String],
        database: AppDatabase
    ) throws {
        // 审计修复（P1 原子性）：先完整校验，再把图片写到全新文件名（永不覆盖旧图），
        // DB 事务成为唯一提交点；事务失败只删暂存新图，旧数据与旧图完好。
        func ensureUniqueIDs<T>(_ items: [T], _ id: (T) -> String) throws {
            var seen = Set<String>()
            for item in items {
                let value = id(item)
                guard !value.isEmpty, seen.insert(value).inserted else {
                    throw BackupError.invalidFile("备份文件存在重复或空的记录编号，已拒绝导入")
                }
            }
        }
        try ensureUniqueIDs(materials, \.id)
        try ensureUniqueIDs(materialPages, \.id)
        try ensureUniqueIDs(mistakes, \.id)
        try ensureUniqueIDs(reviewLogs, \.id)
        try ensureUniqueIDs(knowledgeCards, \.id)
        try ensureUniqueIDs(aiCacheEntries, \.id)
        try ensureUniqueIDs(aiUsageLogs, \.id)
        try ensureUniqueIDs(courseLinks, \.id)
        try ensureUniqueIDs(examPlans, \.id)
        try ensureUniqueIDs(checkIns, \.id)
        try ensureUniqueIDs(studyGoals, \.id)
        try ensureUniqueIDs(goalTasks, \.id)
        try ensureUniqueIDs(examChecklistItems, \.id)
        try ensureUniqueIDs(courseRecommendations, \.id)
        try ensureUniqueIDs(knowledgeCardReviewLogs, \.id)

        var imageData: [String: Data] = [:]
        for (name, base64) in images {
            guard let data = Data(base64Encoded: base64) else {
                throw BackupError.invalidFile("备份文件无法识别或已损坏")
            }
            imageData[name] = data
        }

        // 图片重映射到全新 UUID 文件名，记录引用同步改名
        var nameMap: [String: String] = [:]
        var stagedNames: [String] = []
        do {
            for (name, data) in imageData {
                let ext = (name as NSString).pathExtension
                let newName = "\(UUID().uuidString).\(ext.isEmpty ? "jpg" : ext)"
                try ImageStore.write(data: data, fileName: newName)
                nameMap[name] = newName
                stagedNames.append(newName)
            }
        } catch {
            for name in stagedNames { ImageStore.delete(fileName: name) }
            throw error
        }
        func remapped(_ path: String) -> String {
            if path.isEmpty { return path }
            return nameMap[path] ?? nameMap[(path as NSString).lastPathComponent] ?? path
        }
        var materialPages = materialPages
        for i in materialPages.indices { materialPages[i].imagePath = remapped(materialPages[i].imagePath) }
        var mistakes = mistakes
        for i in mistakes.indices {
            mistakes[i].imagePath = remapped(mistakes[i].imagePath)
            mistakes[i].cleanImagePath = remapped(mistakes[i].cleanImagePath)
            // 旧备份无 FSRS 状态：按旧间隔/复习次数估算，到期日不变
            mistakes[i].estimateFSRSIfNeeded()
        }
        var knowledgeCards = knowledgeCards
        for i in knowledgeCards.indices {
            knowledgeCards[i].estimateFSRSIfNeeded()
        }

        do {
            try database.write { db in
            try GoalTask.deleteAll(db)
            try ExamChecklistItem.deleteAll(db)
            try CourseRecommendation.deleteAll(db)
            try StudyGoal.deleteAll(db)
            try ReviewLog.deleteAll(db)
            try KnowledgeCardReviewLog.deleteAll(db)
            try AIUsageLog.deleteAll(db)
            try AICacheEntry.deleteAll(db)
            try KnowledgeCard.deleteAll(db)
            try CourseLink.deleteAll(db)
            try ExamPlan.deleteAll(db)
            try CheckIn.deleteAll(db)
            // 向量是派生数据不进备份：导入后清空，后台按新数据重建
            try db.execute(sql: "DELETE FROM embedding_chunks")
            // 任务队列指向旧数据：导入后清空，防止打开 App 时对不存在的资料/错题误续跑
            try db.execute(sql: "DELETE FROM agent_tasks")
            try Mistake.deleteAll(db)
            try MaterialPage.deleteAll(db)
            try Material.deleteAll(db)

            for material in materials {
                try material.insert(db)
            }
            for page in materialPages {
                try page.insert(db)
            }
            for mistake in mistakes {
                try mistake.insert(db)
            }
            for log in reviewLogs {
                try log.insert(db)
            }
            for card in knowledgeCards {
                try card.insert(db)
            }
            for log in knowledgeCardReviewLogs where knowledgeCards.contains(where: { $0.id == log.cardId }) {
                try log.insert(db)
            }
            for cache in aiCacheEntries {
                try cache.insert(db)
            }
            for log in aiUsageLogs {
                try log.insert(db)
            }
            for link in courseLinks {
                try link.insert(db)
            }
            for plan in examPlans {
                try plan.insert(db)
            }
            for checkIn in checkIns {
                try checkIn.insert(db)
            }
            for goal in studyGoals {
                try goal.insert(db)
            }
            for task in goalTasks where studyGoals.contains(where: { $0.id == task.goalId }) {
                try task.insert(db)
            }
            for item in examChecklistItems where examPlans.contains(where: { $0.id == item.examId }) {
                try item.insert(db)
            }
            for rec in courseRecommendations {
                try rec.insert(db)
            }
            }
        } catch {
            // 事务失败：只清理暂存新图，旧数据库与旧图片保持原样
            for name in stagedNames { ImageStore.delete(fileName: name) }
            throw error
        }

        var referencedImages = Set<String>()
        for page in materialPages where !page.imagePath.isEmpty {
            referencedImages.insert(page.imagePath)
        }
        for mistake in mistakes {
            if !mistake.imagePath.isEmpty { referencedImages.insert(mistake.imagePath) }
            if !mistake.cleanImagePath.isEmpty { referencedImages.insert(mistake.cleanImagePath) }
        }

        for name in ImageStore.allFileNames() where !referencedImages.contains(name) {
            ImageStore.delete(fileName: name)
        }

        database.bumpDataVersion()
    }

    private struct Peek: Decodable {
        var format: String?
        var version: Int?
    }

    private struct LegacyBackup: Decodable {
        var exportedAt: Date
        var materials: [LegacyMaterial]
        var mistakes: [LegacyMistake]
        var reviewLogs: [LegacyReviewLog]
        var aiCache: [LegacyAICache]
        var aiUsage: [LegacyAIUsage]
        var courseLinks: [LegacyCourseLink]
        var examPlans: [LegacyExamPlan]
        var checkIns: [LegacyCheckIn]
        var images: [String: String]
    }

    private struct LegacyMaterial: Decodable {
        var id: UUID
        var title: String
        var subjectRaw: String
        var grade: String
        var chapter: String
        var createdAt: Date
        var updatedAt: Date
        var pages: [LegacyPage]
    }

    private struct LegacyPage: Decodable {
        var id: UUID
        var pageIndex: Int
        var imageFileName: String
        var ocrText: String
        var correctedText: String
        var latexText: String
        var createdAt: Date
    }

    private struct LegacyMistake: Decodable {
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

    private struct LegacyReviewLog: Decodable {
        var id: UUID
        var mistakeID: UUID
        var reviewedAt: Date
        var wasCorrect: Bool
        var timeSeconds: Int
        var note: String
    }

    private struct LegacyAICache: Decodable {
        var id: UUID
        var cacheKey: String
        var promptText: String
        var responseText: String
        var modelName: String
        var createdAt: Date
    }

    private struct LegacyAIUsage: Decodable {
        var id: UUID
        var usedAt: Date
        var modelName: String
        var purpose: String
    }

    private struct LegacyCourseLink: Decodable {
        var id: UUID
        var title: String
        var urlString: String
        var subjectRaw: String
        var knowledgePoints: [String]
        var watched: Bool
        var createdAt: Date
    }

    private struct LegacyExamPlan: Decodable {
        var id: UUID
        var title: String
        var examDate: Date
        var subjectRaw: String
        var createdAt: Date
    }

    private struct LegacyCheckIn: Decodable {
        var id: UUID
        var date: Date
        var minutes: Int
    }
}
