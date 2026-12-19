import Foundation
import CryptoKit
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
    var version = 3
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
    // S01：题库/知识库/逐页知识地图/Agent档案/用户手动修改（纠偏记录）/知识点树
    var questionBank: [BankQuestion] = []
    var knowledgeBase: [KnowledgeBaseEntry] = []
    var agentPageIndex: [AgentPageIndex] = []
    var agentProfile: [AgentProfileRecord] = []
    var correctionRecords: [CorrectionRecord] = []
    var knowledgeNodes: [KnowledgeNode] = []
    // 数据版本记录：导出时的 App 版本与数据库 schema 版本
    var appVersion: String = ""
    var schemaVersion: Int = 0
    // SHA256 校验清单（v3 起；旧 v2 备份为 nil，仍可恢复但无校验）
    var manifest: BackupManifest?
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
        questionBank = try c.decodeIfPresent([BankQuestion].self, forKey: .questionBank) ?? []
        knowledgeBase = try c.decodeIfPresent([KnowledgeBaseEntry].self, forKey: .knowledgeBase) ?? []
        agentPageIndex = try c.decodeIfPresent([AgentPageIndex].self, forKey: .agentPageIndex) ?? []
        agentProfile = try c.decodeIfPresent([AgentProfileRecord].self, forKey: .agentProfile) ?? []
        correctionRecords = try c.decodeIfPresent([CorrectionRecord].self, forKey: .correctionRecords) ?? []
        knowledgeNodes = try c.decodeIfPresent([KnowledgeNode].self, forKey: .knowledgeNodes) ?? []
        appVersion = try c.decodeIfPresent(String.self, forKey: .appVersion) ?? ""
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 0
        manifest = try c.decodeIfPresent(BackupManifest.self, forKey: .manifest)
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
         questionBank: [BankQuestion] = [],
         knowledgeBase: [KnowledgeBaseEntry] = [],
         agentPageIndex: [AgentPageIndex] = [],
         agentProfile: [AgentProfileRecord] = [],
         correctionRecords: [CorrectionRecord] = [],
         knowledgeNodes: [KnowledgeNode] = [],
         appVersion: String = "",
         schemaVersion: Int = 0,
         manifest: BackupManifest? = nil,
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
        self.questionBank = questionBank
        self.knowledgeBase = knowledgeBase
        self.agentPageIndex = agentPageIndex
        self.agentProfile = agentProfile
        self.correctionRecords = correctionRecords
        self.knowledgeNodes = knowledgeNodes
        self.appVersion = appVersion
        self.schemaVersion = schemaVersion
        self.manifest = manifest
        self.images = images
    }

    enum CodingKeys: String, CodingKey {
        case format, version, exportedAt, materials, materialPages, mistakes, reviewLogs
        case knowledgeCards, aiCacheEntries, aiUsageLogs, courseLinks, examPlans, checkIns
        case studyGoals, goalTasks, examChecklistItems, courseRecommendations, knowledgeCardReviewLogs
        case questionBank, knowledgeBase, agentPageIndex, agentProfile, correctionRecords, knowledgeNodes
        case appVersion, schemaVersion, manifest, images
    }
}

/// S01 校验清单：各类记录数量 + 每张图片的 SHA256/字节数 + 整体内容哈希。
/// 恢复前先验清单，任一不一致直接拒绝，当前数据不被覆盖。
struct BackupManifest: Codable, Equatable {
    var counts: [String: Int]
    var imageSHA256: [String: String]
    var imageBytes: [String: Int]
    var contentSHA256: String
}

enum BackupChecksum {
    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func allCounts(for backup: BackupV2) -> [String: Int] {
        [
            "materials": backup.materials.count,
            "materialPages": backup.materialPages.count,
            "mistakes": backup.mistakes.count,
            "reviewLogs": backup.reviewLogs.count,
            "knowledgeCards": backup.knowledgeCards.count,
            "aiCacheEntries": backup.aiCacheEntries.count,
            "aiUsageLogs": backup.aiUsageLogs.count,
            "courseLinks": backup.courseLinks.count,
            "examPlans": backup.examPlans.count,
            "checkIns": backup.checkIns.count,
            "studyGoals": backup.studyGoals.count,
            "goalTasks": backup.goalTasks.count,
            "examChecklistItems": backup.examChecklistItems.count,
            "courseRecommendations": backup.courseRecommendations.count,
            "knowledgeCardReviewLogs": backup.knowledgeCardReviewLogs.count,
            "questionBank": backup.questionBank.count,
            "knowledgeBase": backup.knowledgeBase.count,
            "agentPageIndex": backup.agentPageIndex.count,
            "agentProfile": backup.agentProfile.count,
            "correctionRecords": backup.correctionRecords.count,
            "knowledgeNodes": backup.knowledgeNodes.count,
            "images": backup.images.count
        ]
    }

    /// 内容哈希的规范编码：去掉 manifest 本身，其余字段 sortedKeys+iso8601。
    /// 导出与校验用同一编码；导出后立即自检，编码不稳定会在备份时就报错，不会存出坏备份。
    static func canonicalData(_ backup: BackupV2) throws -> Data {
        var copy = backup
        copy.manifest = nil
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(copy)
    }

    static func makeManifest(for backup: BackupV2, imageData: [String: Data]) throws -> BackupManifest {
        var imageSHA256: [String: String] = [:]
        var imageBytes: [String: Int] = [:]
        for (name, data) in imageData {
            imageSHA256[name] = sha256Hex(data)
            imageBytes[name] = data.count
        }
        return BackupManifest(
            counts: allCounts(for: backup),
            imageSHA256: imageSHA256,
            imageBytes: imageBytes,
            contentSHA256: sha256Hex(try canonicalData(backup))
        )
    }

    /// 旧 v2 备份无清单直接通过（界面会明示未校验）；v3 必须带清单，
    /// 删掉清单不能绕过校验。有清单则逐项核对，任一不一致抛错拒绝恢复。
    /// 注意：未来给 BackupV2 加字段必须 bump version，并对旧版本跳过 contentSHA256，
    /// 否则旧备份 decode 补默认值后重编码哈希必然不一致、会被误拒绝。
    static func verify(_ backup: BackupV2) throws {
        guard let manifest = backup.manifest else {
            if backup.version >= 3 {
                throw BackupError.invalidFile("备份校验失败：v3 备份缺少校验清单（文件可能已损坏），已拒绝恢复，当前数据未被覆盖。")
            }
            return
        }
        let actual = allCounts(for: backup)
        for (key, expected) in manifest.counts {
            guard actual[key] == expected else {
                throw BackupError.invalidFile("备份校验失败：\(key) 数量与校验清单不一致，已拒绝恢复，当前数据未被覆盖。")
            }
        }
        for name in manifest.imageSHA256.keys where backup.images[name] == nil {
            throw BackupError.invalidFile("备份校验失败：清单中的图片缺失，已拒绝恢复，当前数据未被覆盖。")
        }
        for (name, base64) in backup.images {
            guard let data = Data(base64Encoded: base64),
                  manifest.imageSHA256[name] == sha256Hex(data),
                  manifest.imageBytes[name] == data.count else {
                throw BackupError.invalidFile("备份校验失败：图片内容已损坏，已拒绝恢复，当前数据未被覆盖。")
            }
        }
        guard manifest.contentSHA256 == sha256Hex(try canonicalData(backup)) else {
            throw BackupError.invalidFile("备份校验失败：文件内容与校验清单不一致（可能已损坏或被改动），已拒绝恢复，当前数据未被覆盖。")
        }
    }
}

/// 当前数据真实统计（设置页「数据与备份」展示，数字来自数据库与图片目录实测）。
struct BackupStats {
    var materials = 0
    var pages = 0
    var mistakes = 0
    var reviewLogs = 0
    var cards = 0
    var bankQuestions = 0
    var knowledgeEntries = 0
    var corrections = 0
    var imageFiles = 0
    var imageBytes: Int64 = 0

    var summaryText: String {
        let mb = Double(imageBytes) / 1_048_576
        return "资料 \(materials) 份（\(pages) 页）· 错题 \(mistakes) 道 · 复习记录 \(reviewLogs) 条 · 知识卡 \(cards) 张 · 题库 \(bankQuestions) 题 · 知识库 \(knowledgeEntries) 条 · 手动修改 \(corrections) 条 · 图片 \(imageFiles) 张（\(String(format: "%.1f", mb)) MB）"
    }
}

/// 恢复完成报告：回读核对后的真实数量，展示给用户验收。
struct RestoreReport {
    var message: String
    var verifiedImageCount: Int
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
        // S01：全部用户数据表在同一事务内读取，保证备份是同一时刻的一致快照。
        // 不进备份：embedding_chunks（派生向量，可重建）、agent_tasks（任务队列）、
        // agent_actions（撤销日志）、diagnostic_logs（本地诊断）——恢复时一并清空防串数据。
        // API Key 只存 Keychain，从不读入备份。
        let (materials, materialPages, mistakes, reviewLogs, knowledgeCards, aiCacheEntries, aiUsageLogs, courseLinks, examPlans, checkIns, studyGoals, goalTasks, examChecklistItems, courseRecommendations, knowledgeCardReviewLogs, questionBank, knowledgeBase, agentPageIndex, agentProfile, correctionRecords, knowledgeNodes) = try database.write { db in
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
            let questionBank = try BankQuestion.fetchAll(db)
            let knowledgeBase = try KnowledgeBaseEntry.fetchAll(db)
            let agentPageIndex = try AgentPageIndex.fetchAll(db)
            let agentProfile = try AgentProfileRecord.fetchAll(db)
            let correctionRecords = try CorrectionRecord.fetchAll(db)
            let knowledgeNodes = try KnowledgeNode.fetchAll(db)
            return (materials, materialPages, mistakes, reviewLogs, knowledgeCards, aiCacheEntries, aiUsageLogs, courseLinks, examPlans, checkIns, studyGoals, goalTasks, examChecklistItems, courseRecommendations, knowledgeCardReviewLogs, questionBank, knowledgeBase, agentPageIndex, agentProfile, correctionRecords, knowledgeNodes)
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
        var imageData: [String: Data] = [:]
        for name in imageNames {
            if let data = ImageStore.loadData(fileName: name) {
                images[name] = data.base64EncodedString()
                imageData[name] = data
            }
        }

        var backup = BackupV2(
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
            questionBank: questionBank,
            knowledgeBase: knowledgeBase,
            agentPageIndex: agentPageIndex,
            agentProfile: agentProfile,
            correctionRecords: correctionRecords,
            knowledgeNodes: knowledgeNodes,
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "",
            schemaVersion: AppDatabase.schemaVersion,
            images: images
        )
        backup.manifest = try BackupChecksum.makeManifest(for: backup, imageData: imageData)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(backup)
        // 导出自检：刚生成的备份必须能通过完整性校验，否则报错而不是存出坏备份
        let selfCheck = integritySummary(data)
        guard selfCheck.isValid else {
            throw BackupError.invalidFile("备份生成后自检未通过（\(selfCheck.message)），未保存，请重试。")
        }
        return data
    }

    struct IntegritySummary {
        var isValid: Bool
        var message: String
        var materialCount: Int = 0
        var mistakeCount: Int = 0
        var cardCount: Int = 0
        var imageCount: Int = 0
        var missingImageCount: Int = 0
        var reviewLogCount: Int = 0
        var bankCount: Int = 0
        var knowledgeCount: Int = 0
        var correctionCount: Int = 0
        var hasManifest: Bool = false
    }

    /// 设置页统计：数据库 COUNT + 图片目录实测，数字真实不估算。
    static func currentStats(database: AppDatabase) -> BackupStats {
        var stats = BackupStats()
        if let writer = database.dbWriter {
            let counts = try? writer.read { db -> [String: Int] in
                var result: [String: Int] = [:]
                for table in ["materials", "material_pages", "mistakes", "review_logs",
                              "knowledge_cards", "question_bank", "knowledge_base", "correction_records"] {
                    result[table] = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0
                }
                return result
            }
            if let counts {
                stats.materials = counts["materials"] ?? 0
                stats.pages = counts["material_pages"] ?? 0
                stats.mistakes = counts["mistakes"] ?? 0
                stats.reviewLogs = counts["review_logs"] ?? 0
                stats.cards = counts["knowledge_cards"] ?? 0
                stats.bankQuestions = counts["question_bank"] ?? 0
                stats.knowledgeEntries = counts["knowledge_base"] ?? 0
                stats.corrections = counts["correction_records"] ?? 0
            }
        }
        for name in ImageStore.allFileNames() {
            if let data = ImageStore.loadData(fileName: name) {
                stats.imageFiles += 1
                stats.imageBytes += Int64(data.count)
            }
        }
        return stats
    }

    /// 引用关系校验（deepseek-v4-pro 写，协调者修正 materialId 非可选）：任一悬空引用拒绝恢复。
    static func validateReferences(_ backup: BackupV2) throws {
        let materialIDs = Set(backup.materials.map(\.id))
        for page in backup.materialPages where !materialIDs.contains(page.materialId) {
            throw BackupError.brokenReference
        }
        let mistakeIDs = Set(backup.mistakes.map(\.id))
        for log in backup.reviewLogs where !mistakeIDs.contains(log.mistakeId) {
            throw BackupError.brokenReference
        }
        let cardIDs = Set(backup.knowledgeCards.map(\.id))
        for log in backup.knowledgeCardReviewLogs where !cardIDs.contains(log.cardId) {
            throw BackupError.brokenReference
        }
        let goalIDs = Set(backup.studyGoals.map(\.id))
        for task in backup.goalTasks where !goalIDs.contains(task.goalId) {
            throw BackupError.brokenReference
        }
        let examIDs = Set(backup.examPlans.map(\.id))
        for item in backup.examChecklistItems where !examIDs.contains(item.examId) {
            throw BackupError.brokenReference
        }
        for entry in backup.agentPageIndex where !entry.materialId.isEmpty && !materialIDs.contains(entry.materialId) {
            throw BackupError.brokenReference
        }
        // questionBank/knowledgeBase 的来源 ID 允许悬空（来源资料/错题可能已删），不强制。
    }

    /// 备份完整性校验：格式/版本/SHA256清单/引用关系/图片齐全度。只校验不写入。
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
        guard backup.version == 2 || backup.version == 3 else {
            return IntegritySummary(isValid: false, message: "不支持的备份版本（v\(backup.version)），不能导入。")
        }
        // SHA256 校验清单：内容被改动/损坏在此拦截，恢复不会覆盖当前数据
        do {
            try BackupChecksum.verify(backup)
        } catch {
            return IntegritySummary(isValid: false, message: chineseErrorMessage(error))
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
            missingImageCount: missing,
            reviewLogCount: backup.reviewLogs.count,
            bankCount: backup.questionBank.count,
            knowledgeCount: backup.knowledgeBase.count,
            correctionCount: backup.correctionRecords.count,
            hasManifest: backup.manifest != nil)
        var parts = ["资料 \(summary.materialCount) 份", "错题 \(summary.mistakeCount) 道",
                     "复习记录 \(summary.reviewLogCount) 条", "知识卡 \(summary.cardCount) 张",
                     "题库 \(summary.bankCount) 题", "知识库 \(summary.knowledgeCount) 条",
                     "手动修改 \(summary.correctionCount) 条", "图片 \(summary.imageCount) 张"]
        parts.append(summary.hasManifest ? "SHA256 校验清单通过" : "旧版备份无校验清单（恢复后题库/知识库/手动修改将被清空）")
        if missing > 0 { parts.append("缺失图片 \(missing) 张（导入后这些图会是空的）") }
        if brokenPages > 0 || brokenLogs > 0 {
            parts.append("引用损坏 \(brokenPages + brokenLogs) 处，不能导入")
        }
        summary.message = parts.joined(separator: "，") + "。"
        return summary
    }

    @discardableResult
    static func importData(_ data: Data, database: AppDatabase) throws -> RestoreReport {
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

            guard backup.version == 2 || backup.version == 3 else {
                throw BackupError.unsupportedVersion
            }

            // 恢复前完整校验：SHA256 清单 + 引用关系，任一失败不触碰当前数据
            try BackupChecksum.verify(backup)
            try validateReferences(backup)

            return try replaceAll(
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
                questionBank: backup.questionBank,
                knowledgeBase: backup.knowledgeBase,
                agentPageIndex: backup.agentPageIndex,
                agentProfile: backup.agentProfile,
                correctionRecords: backup.correctionRecords,
                knowledgeNodes: backup.knowledgeNodes,
                manifest: backup.manifest,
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

            return try replaceAll(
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
        questionBank: [BankQuestion] = [],
        knowledgeBase: [KnowledgeBaseEntry] = [],
        agentPageIndex: [AgentPageIndex] = [],
        agentProfile: [AgentProfileRecord] = [],
        correctionRecords: [CorrectionRecord] = [],
        knowledgeNodes: [KnowledgeNode] = [],
        manifest: BackupManifest? = nil,
        images: [String: String],
        database: AppDatabase
    ) throws -> RestoreReport {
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
        try ensureUniqueIDs(questionBank, \.id)
        try ensureUniqueIDs(knowledgeBase, \.id)
        try ensureUniqueIDs(agentPageIndex, \.id)
        try ensureUniqueIDs(agentProfile, \.id)
        try ensureUniqueIDs(correctionRecords, \.id)
        try ensureUniqueIDs(knowledgeNodes, \.id)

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
            // S20 逐页建库状态是派生数据：导入后清空，防误跳页/假完成
            try db.execute(sql: "DELETE FROM bank_page_states")
            // 撤销日志指向旧数据：导入后清空，防止撤销到不存在的记录
            try db.execute(sql: "DELETE FROM agent_actions")
            // S01 新表：与备份严格一致，旧备份无此数据时清空（不与恢复后数据混杂）
            try db.execute(sql: "DELETE FROM question_bank")
            try db.execute(sql: "DELETE FROM knowledge_base")
            try db.execute(sql: "DELETE FROM agent_page_index")
            try db.execute(sql: "DELETE FROM agent_profile")
            try db.execute(sql: "DELETE FROM correction_records")
            try db.execute(sql: "DELETE FROM knowledge_nodes")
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
            for node in knowledgeNodes {
                try node.insert(db)
            }
            for question in questionBank {
                try question.insert(db)
            }
            for entry in knowledgeBase {
                try entry.insert(db)
            }
            for entry in agentPageIndex {
                try entry.insert(db)
            }
            for profile in agentProfile {
                try profile.insert(db)
            }
            for record in correctionRecords {
                try record.insert(db)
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

        // 知识点树预置骨架补齐（旧备份无节点时靠种子恢复，用户自建节点已随备份恢复）
        if let writer = database.dbWriter {
            KnowledgeTree.ensureSeeded(writer: writer)
        }

        // 恢复后回读核对：数量与备份一致、每张图片可读且哈希一致，才报告成功
        // 数据此时已提交：回读问题只记警告如实报告，不抛错误报“恢复失败”
        var verifiedImages = 0
        var imageWarnings: [String] = []
        for (originalName, newName) in nameMap {
            guard let data = ImageStore.loadData(fileName: newName) else {
                imageWarnings.append("图片回读失败（\(originalName)）")
                continue
            }
            if let expected = manifest?.imageSHA256[originalName],
               BackupChecksum.sha256Hex(data) != expected {
                imageWarnings.append("图片校验不一致（\(originalName)）")
                continue
            }
            verifiedImages += 1
        }
        var readbackNote = ""
        if let writer = database.dbWriter {
            let counts = try? writer.read { db -> [String: Int] in
                var result: [String: Int] = [:]
                for table in ["materials", "material_pages", "mistakes", "review_logs",
                              "knowledge_cards", "question_bank", "knowledge_base", "correction_records"] {
                    result[table] = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? -1
                }
                return result
            }
            if let counts {
                let expected: [String: Int] = [
                    "materials": materials.count, "material_pages": materialPages.count,
                    "mistakes": mistakes.count, "review_logs": reviewLogs.count,
                    "knowledge_cards": knowledgeCards.count, "question_bank": questionBank.count,
                    "knowledge_base": knowledgeBase.count, "correction_records": correctionRecords.count
                ]
                let mismatched = expected.filter { counts[$0.key] != $0.value }.map(\.key)
                readbackNote = mismatched.isEmpty
                    ? "回读核对通过：数量与备份一致。"
                    : "回读核对发现数量不一致（\(mismatched.joined(separator: "、"))），请检查后重新恢复。"
            }
        }

        database.bumpDataVersion()
        let warningText = imageWarnings.isEmpty ? "" : "警告：\(imageWarnings.joined(separator: "；"))，建议重新恢复一次备份。"
        let message = "恢复完成：资料 \(materials.count) 份（\(materialPages.count) 页）、错题 \(mistakes.count) 道、复习记录 \(reviewLogs.count) 条、知识卡 \(knowledgeCards.count) 张、题库 \(questionBank.count) 题、知识库 \(knowledgeBase.count) 条、手动修改 \(correctionRecords.count) 条、图片 \(verifiedImages) 张已校验。\(readbackNote)\(warningText)"
        return RestoreReport(message: message, verifiedImageCount: verifiedImages)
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
