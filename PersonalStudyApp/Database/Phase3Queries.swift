import Foundation
import GRDB

struct GoalProgress {
    var todayDone: Int = 0
    var todayTotal: Int = 0
    var totalDone: Int = 0
    var totalTasks: Int = 0
    var streakDays: Int = 0
    var masteredInScope: Int = 0
    var scopeMistakeTotal: Int = 0
    var achievementRate: Double = 0
}

struct ExamProgress {
    var done: Int = 0
    var total: Int = 0
    var daysLeft: Int = 0
}

private struct ExamDraftItem {
    let kind: String
    let refId: String
    let title: String
    let subtitle: String
}

private struct MaterialLite {
    let id: String
    let title: String
    let chapter: String
    let createdAt: Date
}

extension AppDatabase {

    // MARK: - Shared helpers

    private func readOr<T>(_ fallback: T, _ block: (Database) throws -> T) -> T {
        guard let writer = dbWriter else { return fallback }
        do {
            return try writer.read(block)
        } catch {
            return fallback
        }
    }

    @discardableResult
    private func performWrite<T>(_ block: (Database) throws -> T) throws -> T {
        let value = try write(block)
        bumpDataVersion()
        return value
    }

    private static func string(_ row: Row, _ column: String) -> String {
        row[column] as String? ?? ""
    }

    private static func optionalString(_ row: Row, _ column: String) -> String? {
        row[column] as String?
    }

    private static func double(_ row: Row, _ column: String) -> Double {
        row[column] ?? 0
    }

    private static func int(_ row: Row, _ column: String) -> Int {
        row[column] as Int? ?? 0
    }

    private static func bool(_ row: Row, _ column: String) -> Bool {
        row[column] as Bool? ?? false
    }

    private static func date(_ row: Row, _ column: String, fallback: Date = Date.distantPast) -> Date {
        row[column] as Date? ?? fallback
    }

    private static func optionalDate(_ row: Row, _ column: String) -> Date? {
        row[column] as Date?
    }

    private static func decodeStringArray(_ json: String?) -> [String] {
        guard let json, let data = json.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    private static func makeGoal(_ row: Row) -> StudyGoal {
        StudyGoal(
            id: string(row, "id"),
            title: string(row, "title"),
            subjectRaw: string(row, "subjectRaw"),
            chapter: string(row, "chapter"),
            knowledgePointsJSON: string(row, "knowledgePointsJSON"),
            targetDate: date(row, "targetDate"),
            dailyCount: int(row, "dailyCount"),
            statusRaw: string(row, "statusRaw"),
            createdAt: date(row, "createdAt"),
            updatedAt: date(row, "updatedAt")
        )
    }

    private static func makeGoalTask(_ row: Row) -> GoalTask {
        GoalTask(
            id: string(row, "id"),
            goalId: string(row, "goalId"),
            date: date(row, "date"),
            kind: string(row, "kind"),
            refId: string(row, "refId"),
            title: string(row, "title"),
            subtitle: string(row, "subtitle"),
            done: bool(row, "done"),
            sortOrder: int(row, "sortOrder"),
            completedAt: optionalDate(row, "completedAt"),
            createdAt: date(row, "createdAt")
        )
    }

    private static func makeExamPlan(_ row: Row) -> ExamPlan {
        ExamPlan(
            id: string(row, "id"),
            title: string(row, "title"),
            examDate: date(row, "examDate"),
            subjectRaw: string(row, "subjectRaw"),
            note: string(row, "note"),
            scopeChaptersJSON: string(row, "scopeChaptersJSON"),
            dailyCount: int(row, "dailyCount"),
            sprintMode: bool(row, "sprintMode"),
            createdAt: date(row, "createdAt"),
            updatedAt: date(row, "updatedAt")
        )
    }

    private static func makeExamItem(_ row: Row) -> ExamChecklistItem {
        ExamChecklistItem(
            id: string(row, "id"),
            examId: string(row, "examId"),
            date: date(row, "date"),
            kind: string(row, "kind"),
            refId: string(row, "refId"),
            title: string(row, "title"),
            subtitle: string(row, "subtitle"),
            done: bool(row, "done"),
            sortOrder: int(row, "sortOrder"),
            completedAt: optionalDate(row, "completedAt"),
            createdAt: date(row, "createdAt")
        )
    }

    private static func makeCourseLink(_ row: Row) -> CourseLink {
        CourseLink(
            id: string(row, "id"),
            title: string(row, "title"),
            urlString: string(row, "urlString"),
            subjectRaw: string(row, "subjectRaw"),
            knowledgePointsJSON: string(row, "knowledgePointsJSON"),
            watched: bool(row, "watched"),
            note: string(row, "note"),
            createdAt: date(row, "createdAt")
        )
    }

    private static func makeCourseRecommendation(_ row: Row) -> CourseRecommendation {
        CourseRecommendation(
            id: string(row, "id"),
            subjectRaw: string(row, "subjectRaw"),
            knowledgePoint: string(row, "knowledgePoint"),
            topic: string(row, "topic"),
            keywordsJSON: string(row, "keywordsJSON"),
            reason: string(row, "reason"),
            orderIndex: int(row, "orderIndex"),
            done: bool(row, "done"),
            createdAt: date(row, "createdAt")
        )
    }

    private static func makeMistake(_ row: Row) -> Mistake {
        Mistake(
            id: string(row, "id"),
            subjectRaw: string(row, "subjectRaw"),
            grade: string(row, "grade"),
            chapter: string(row, "chapter"),
            questionText: string(row, "questionText"),
            questionLatex: string(row, "questionLatex"),
            myWrongAnswer: string(row, "myWrongAnswer"),
            correctAnswer: string(row, "correctAnswer"),
            errorReasonRaw: string(row, "errorReasonRaw"),
            knowledgePointsJSON: string(row, "knowledgePointsJSON"),
            masteryRaw: string(row, "masteryRaw"),
            reflection: string(row, "reflection"),
            explanationText: string(row, "explanationText"),
            tagsJSON: string(row, "tagsJSON"),
            imagePath: string(row, "imagePath"),
            cleanImagePath: string(row, "cleanImagePath"),
            sourceMaterialId: optionalString(row, "sourceMaterialId"),
            sourcePageId: optionalString(row, "sourcePageId"),
            consecutiveCorrect: int(row, "consecutiveCorrect"),
            wrongCount: int(row, "wrongCount"),
            reviewCount: int(row, "reviewCount"),
            intervalDays: int(row, "intervalDays"),
            nextReviewDate: date(row, "nextReviewDate"),
            lastReviewDate: optionalDate(row, "lastReviewDate"),
            fsrsStability: double(row, "fsrsStability"),
            fsrsDifficulty: double(row, "fsrsDifficulty"),
            fsrsCardState: int(row, "fsrsCardState"),
            fsrsReps: int(row, "fsrsReps"),
            fsrsLapses: int(row, "fsrsLapses"),
            fsrsScheduledDays: double(row, "fsrsScheduledDays"),
            fsrsElapsedDays: double(row, "fsrsElapsedDays"),
            fsrsLearningSteps: int(row, "fsrsLearningSteps"),
            totalTimeSeconds: int(row, "totalTimeSeconds"),
            createdAt: date(row, "createdAt"),
            updatedAt: date(row, "updatedAt")
        )
    }

    private static func makeKnowledgeCard(_ row: Row) -> KnowledgeCard {
        KnowledgeCard(
            id: string(row, "id"),
            subjectRaw: string(row, "subjectRaw"),
            title: string(row, "title"),
            front: string(row, "front"),
            back: string(row, "back"),
            knowledgePointsJSON: string(row, "knowledgePointsJSON"),
            sourceMaterialId: optionalString(row, "sourceMaterialId"),
            sourcePageId: optionalString(row, "sourcePageId"),
            sourceMistakeId: optionalString(row, "sourceMistakeId"),
            masteryRaw: string(row, "masteryRaw"),
            intervalDays: int(row, "intervalDays"),
            nextReviewDate: date(row, "nextReviewDate"),
            lastReviewDate: optionalDate(row, "lastReviewDate"),
            consecutiveCorrect: int(row, "consecutiveCorrect"),
            fsrsStability: double(row, "fsrsStability"),
            fsrsDifficulty: double(row, "fsrsDifficulty"),
            fsrsCardState: int(row, "fsrsCardState"),
            fsrsReps: int(row, "fsrsReps"),
            fsrsLapses: int(row, "fsrsLapses"),
            fsrsScheduledDays: double(row, "fsrsScheduledDays"),
            fsrsElapsedDays: double(row, "fsrsElapsedDays"),
            fsrsLearningSteps: int(row, "fsrsLearningSteps"),
            createdAt: date(row, "createdAt"),
            updatedAt: date(row, "updatedAt")
        )
    }

    private static func masteryRank(_ raw: String) -> Int {
        switch MasteryStatus(rawValue: raw) {
        case .notMastered: return 0
        case .reviewing: return 1
        case .mastered: return 2
        default: return 3
        }
    }

    private static func goalTaskTitle(for mistake: Mistake, subject: Subject) -> String {
        let text = mistake.questionText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            return "\(subject.rawValue)错题"
        }
        return String(text.prefix(30))
    }

    private static func goalTaskSubtitle(for mistake: Mistake, dayEnd: Date, extra: String? = nil) -> String {
        var parts: [String] = []
        if let extra, !extra.isEmpty {
            parts.append(extra)
        }
        if mistake.nextReviewDate < dayEnd {
            parts.append("到期")
        }
        if MasteryStatus(rawValue: mistake.masteryRaw) == .notMastered {
            parts.append("未掌握")
        }
        if let kp = mistake.knowledgePoints.first, !kp.isEmpty {
            parts.append(kp)
        }
        if let reason = ErrorReason(rawValue: mistake.errorReasonRaw) {
            parts.append(reason.rawValue)
        }
        if parts.isEmpty {
            parts.append("错题复习")
        }
        return parts.prefix(3).joined(separator: " · ")
    }

    private static func cardTitle(for card: KnowledgeCard) -> String {
        let title = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            return String(title.prefix(30))
        }
        let front = card.front.trimmingCharacters(in: .whitespacesAndNewlines)
        if !front.isEmpty {
            return String(front.prefix(30))
        }
        return "知识卡"
    }

    private static func fetchGoalTasks(_ db: Database, goalId: String, dayStart: Date, dayEnd: Date) throws -> [GoalTask] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT * FROM goal_tasks
            WHERE goalId = ? AND date >= ? AND date < ?
            ORDER BY sortOrder ASC, createdAt ASC
            """,
            arguments: [goalId, dayStart, dayEnd]
        )
        return rows.map(makeGoalTask)
    }

    private static func fetchExamItems(_ db: Database, examId: String) throws -> [ExamChecklistItem] {
        let rows = try Row.fetchAll(
            db,
            sql: """
            SELECT * FROM exam_checklist_items
            WHERE examId = ?
            ORDER BY date ASC, sortOrder ASC, createdAt ASC
            """,
            arguments: [examId]
        )
        return rows.map(makeExamItem)
    }

    // MARK: - Goals

    func fetchGoals() -> [StudyGoal] {
        readOr([]) { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT * FROM study_goals
                ORDER BY CASE statusRaw WHEN ? THEN 0 WHEN ? THEN 1 ELSE 2 END, targetDate ASC
                """,
                arguments: [GoalStatus.active.rawValue, GoalStatus.paused.rawValue]
            )
            return rows.map(Self.makeGoal)
        }
    }

    func saveGoal(_ goal: StudyGoal) throws {
        try performWrite { db in
            try db.execute(
                sql: """
                INSERT INTO study_goals
                (id, title, subjectRaw, chapter, knowledgePointsJSON, targetDate, dailyCount, statusRaw, createdAt, updatedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    goal.id,
                    goal.title,
                    goal.subjectRaw,
                    goal.chapter,
                    goal.knowledgePointsJSON,
                    goal.targetDate,
                    goal.dailyCount,
                    goal.statusRaw,
                    goal.createdAt,
                    goal.updatedAt
                ]
            )
        }
    }

    func updateGoal(_ goal: StudyGoal) throws {
        try performWrite { db in
            try db.execute(
                sql: """
                UPDATE study_goals SET
                title = ?, subjectRaw = ?, chapter = ?, knowledgePointsJSON = ?,
                targetDate = ?, dailyCount = ?, statusRaw = ?, updatedAt = ?
                WHERE id = ?
                """,
                arguments: [
                    goal.title,
                    goal.subjectRaw,
                    goal.chapter,
                    goal.knowledgePointsJSON,
                    goal.targetDate,
                    goal.dailyCount,
                    goal.statusRaw,
                    Date(),
                    goal.id
                ]
            )
        }
    }

    func deleteGoal(id: String) throws {
        try performWrite { db in
            try db.execute(sql: "DELETE FROM goal_tasks WHERE goalId = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM study_goals WHERE id = ?", arguments: [id])
        }
    }

    func goalTasks(goalId: String, date: Date) -> [GoalTask] {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
        return readOr([]) { db in
            try Self.fetchGoalTasks(db, goalId: goalId, dayStart: dayStart, dayEnd: dayEnd)
        }
    }

    func generateGoalSession(goal: StudyGoal, date: Date, replaceUndone: Bool) throws -> [GoalTask] {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart

        let existing = goalTasks(goalId: goal.id, date: dayStart)
        if !replaceUndone && !existing.isEmpty {
            return existing
        }

        let completed = existing.filter { $0.done }
        var usedKeys = Set(completed.map { "\($0.kind)|\($0.refId)" })
        let target = max(0, goal.dailyCount - completed.count)

        let allMistakes: [Mistake] = readOr([]) { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM mistakes WHERE subjectRaw = ?",
                arguments: [goal.subject.rawValue]
            )
            return rows.map(Self.makeMistake)
        }

        var mistakes = allMistakes
        let chapterText = goal.chapter.trimmingCharacters(in: .whitespacesAndNewlines)
        if !chapterText.isEmpty {
            mistakes = mistakes.filter { $0.chapter.localizedCaseInsensitiveContains(chapterText) }
        }
        let goalKnowledgePoints = Set(goal.knowledgePoints)
        if !goalKnowledgePoints.isEmpty {
            mistakes = mistakes.filter { !Set($0.knowledgePoints).isDisjoint(with: goalKnowledgePoints) }
        }

        mistakes.sort { lhs, rhs in
            let lRank = Self.masteryRank(lhs.masteryRaw)
            let rRank = Self.masteryRank(rhs.masteryRaw)
            if lRank != rRank { return lRank < rRank }
            if lhs.nextReviewDate != rhs.nextReviewDate { return lhs.nextReviewDate < rhs.nextReviewDate }
            return lhs.wrongCount > rhs.wrongCount
        }

        let cards: [KnowledgeCard] = readOr([]) { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM knowledge_cards WHERE subjectRaw = ?",
                arguments: [goal.subject.rawValue]
            )
            return rows.map(Self.makeKnowledgeCard)
        }

        var cardCandidates = cards.filter {
            $0.nextReviewDate < dayEnd || MasteryStatus(rawValue: $0.masteryRaw) != .mastered
        }
        cardCandidates.sort { lhs, rhs in
            let lDue = lhs.nextReviewDate < dayEnd ? 0 : 1
            let rDue = rhs.nextReviewDate < dayEnd ? 0 : 1
            if lDue != rDue { return lDue < rDue }
            let lMastery = MasteryStatus(rawValue: lhs.masteryRaw) == .mastered ? 1 : 0
            let rMastery = MasteryStatus(rawValue: rhs.masteryRaw) == .mastered ? 1 : 0
            if lMastery != rMastery { return lMastery < rMastery }
            return lhs.nextReviewDate < rhs.nextReviewDate
        }

        let stats = knowledgePointStats(subject: goal.subject)
        var weakStats = stats.filter { $0.notMasteredCount > 0 }
        if !goalKnowledgePoints.isEmpty {
            weakStats = weakStats.filter { goalKnowledgePoints.contains($0.name) }
        }
        weakStats.sort { $0.weaknessScore > $1.weaknessScore }

        var generated: [GoalTask] = []
        let now = Date()

        func addMistake(_ mistake: Mistake, kind: String, extra: String? = nil) -> Bool {
            let key = "\(kind)|\(mistake.id)"
            guard !usedKeys.contains(key) else { return false }
            usedKeys.insert(key)
            generated.append(
                GoalTask(
                    id: UUID().uuidString,
                    goalId: goal.id,
                    date: dayStart,
                    kind: kind,
                    refId: mistake.id,
                    title: Self.goalTaskTitle(for: mistake, subject: goal.subject),
                    subtitle: Self.goalTaskSubtitle(for: mistake, dayEnd: dayEnd, extra: extra),
                    done: false,
                    sortOrder: 0,
                    completedAt: nil,
                    createdAt: now
                )
            )
            return true
        }

        func addCard(_ card: KnowledgeCard) -> Bool {
            let key = "知识卡|\(card.id)"
            guard !usedKeys.contains(key) else { return false }
            usedKeys.insert(key)

            var parts: [String] = []
            if card.nextReviewDate < dayEnd { parts.append("到期") }
            if MasteryStatus(rawValue: card.masteryRaw) != .mastered { parts.append("未掌握") }
            if let kp = card.knowledgePoints.first, !kp.isEmpty { parts.append(kp) }
            if parts.isEmpty { parts.append("知识卡") }

            generated.append(
                GoalTask(
                    id: UUID().uuidString,
                    goalId: goal.id,
                    date: dayStart,
                    kind: "知识卡",
                    refId: card.id,
                    title: Self.cardTitle(for: card),
                    subtitle: parts.prefix(3).joined(separator: " · "),
                    done: false,
                    sortOrder: 0,
                    completedAt: nil,
                    createdAt: now
                )
            )
            return true
        }

        func addWeakKnowledgePoint(_ stat: KnowledgePointStat) -> Bool {
            let key = "专项重做|\(stat.name)"
            guard !usedKeys.contains(key) else { return false }
            usedKeys.insert(key)
            generated.append(
                GoalTask(
                    id: UUID().uuidString,
                    goalId: goal.id,
                    date: dayStart,
                    kind: "专项重做",
                    refId: stat.name,
                    title: "\(stat.name)专项重做",
                    subtitle: "薄弱知识点 · 未掌握 \(stat.notMasteredCount) 题",
                    done: false,
                    sortOrder: 0,
                    completedAt: nil,
                    createdAt: now
                )
            )
            return true
        }

        func uniqueMistakes(_ list: [Mistake]) -> [Mistake] {
            var seen = Set<String>()
            return list.filter { seen.insert($0.id).inserted }
        }

        let dueMistakes = mistakes.filter { $0.nextReviewDate < dayEnd }
        let notMasteredMistakes = mistakes.filter {
            MasteryStatus(rawValue: $0.masteryRaw) != .mastered
        }
        let orderedMistakes = uniqueMistakes(dueMistakes + notMasteredMistakes + mistakes)

        var reviewTarget = min(target, max(0, Int((Double(target) * 0.6).rounded())))
        var cardTarget = min(target - reviewTarget, max(0, Int((Double(target) * 0.2).rounded())))
        var specialTarget = target - reviewTarget - cardTarget
        var wantsSpecial = false
        var wantsSimilar = false
        if specialTarget >= 1 {
            wantsSpecial = true
            specialTarget -= 1
        }
        if specialTarget >= 1 {
            wantsSimilar = true
            specialTarget -= 1
        }
        reviewTarget += specialTarget

        var reviewAdded = 0
        for mistake in orderedMistakes where reviewAdded < reviewTarget {
            if addMistake(mistake, kind: "复习错题") {
                reviewAdded += 1
            }
        }

        var cardAdded = 0
        for card in cardCandidates where cardAdded < cardTarget {
            if addCard(card) {
                cardAdded += 1
            }
        }

        if wantsSpecial, let weakest = weakStats.first {
            _ = addWeakKnowledgePoint(weakest)
        }

        if wantsSimilar {
            if let similar = orderedMistakes.first(where: {
                MasteryStatus(rawValue: $0.masteryRaw) == .notMastered
                    && !usedKeys.contains("举一反三|\($0.id)")
            }) {
                _ = addMistake(similar, kind: "举一反三", extra: "举一反三")
            }
        }

        let fillCandidates = uniqueMistakes(notMasteredMistakes + mistakes)
        for mistake in fillCandidates where generated.count < target {
            _ = addMistake(mistake, kind: "复习错题")
        }
        if generated.count < target {
            for mistake in fillCandidates where generated.count < target {
                _ = addMistake(mistake, kind: "举一反三", extra: "举一反三")
            }
        }

        return try performWrite { db in
            try db.execute(
                sql: """
                DELETE FROM goal_tasks
                WHERE goalId = ? AND date >= ? AND date < ? AND done = 0
                """,
                arguments: [goal.id, dayStart, dayEnd]
            )

            let maxSort = try Int.fetchOne(
                db,
                sql: """
                SELECT MAX(sortOrder) FROM goal_tasks
                WHERE goalId = ? AND date >= ? AND date < ?
                """,
                arguments: [goal.id, dayStart, dayEnd]
            ) ?? -1

            for (index, task) in generated.prefix(target).enumerated() {
                let sortOrder = maxSort + 1 + index
                try db.execute(
                    sql: """
                    INSERT INTO goal_tasks
                    (id, goalId, date, kind, refId, title, subtitle, done, sortOrder, completedAt, createdAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        task.id,
                        task.goalId,
                        dayStart,
                        task.kind,
                        task.refId,
                        task.title,
                        task.subtitle,
                        false,
                        sortOrder,
                        nil as Date?,
                        task.createdAt
                    ]
                )
            }

            return try Self.fetchGoalTasks(db, goalId: goal.id, dayStart: dayStart, dayEnd: dayEnd)
        }
    }

    func toggleGoalTask(id: String, done: Bool) throws {
        try performWrite { db in
            let now = Date()
            try db.execute(
                sql: "UPDATE goal_tasks SET done = ?, completedAt = ? WHERE id = ?",
                arguments: [done, done ? now : nil, id]
            )

            if done {
                let calendar = Calendar.current
                let dayStart = calendar.startOfDay(for: now)
                let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
                try db.execute(
                    sql: """
                    INSERT INTO check_ins (date, minutes)
                    SELECT ?, 1
                    WHERE NOT EXISTS (
                        SELECT 1 FROM check_ins WHERE date >= ? AND date < ?
                    )
                    """,
                    arguments: [dayStart, dayStart, dayEnd]
                )
            }
        }
    }

    func goalProgress(goal: StudyGoal) -> GoalProgress {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())

        let todayTasks = goalTasks(goalId: goal.id, date: today)
        let todayDone = todayTasks.filter { $0.done }.count
        let todayTotal = todayTasks.count

        let totalTasks = readOr(0) { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM goal_tasks WHERE goalId = ?",
                arguments: [goal.id]
            ) ?? 0
        }

        let totalDone = readOr(0) { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM goal_tasks WHERE goalId = ? AND done = 1",
                arguments: [goal.id]
            ) ?? 0
        }

        let doneDates: [Date] = readOr([]) { db in
            try Date.fetchAll(
                db,
                sql: """
                SELECT DISTINCT date FROM goal_tasks
                WHERE goalId = ? AND done = 1
                ORDER BY date DESC
                """,
                arguments: [goal.id]
            )
        }

        let completedDays = Set(doneDates.map { calendar.startOfDay(for: $0) })
        var streak = 0
        var cursor = today
        if !completedDays.contains(today) {
            cursor = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        }
        while completedDays.contains(cursor) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }

        let scoped: [Mistake] = readOr([]) { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM mistakes WHERE subjectRaw = ?",
                arguments: [goal.subject.rawValue]
            )
            return rows.map(Self.makeMistake)
        }

        var scopeMistakes = scoped
        let chapterText = goal.chapter.trimmingCharacters(in: .whitespacesAndNewlines)
        if !chapterText.isEmpty {
            scopeMistakes = scopeMistakes.filter {
                $0.chapter.localizedCaseInsensitiveContains(chapterText)
            }
        }
        let knowledgePoints = Set(goal.knowledgePoints)
        if !knowledgePoints.isEmpty {
            scopeMistakes = scopeMistakes.filter {
                !Set($0.knowledgePoints).isDisjoint(with: knowledgePoints)
            }
        }

        let scopeTotal = scopeMistakes.count
        let masteredInScope = scopeMistakes.filter {
            MasteryStatus(rawValue: $0.masteryRaw) == .mastered
        }.count

        var achievementRate = 0.0
        if scopeTotal > 0 {
            achievementRate = Double(masteredInScope) / Double(scopeTotal)
        } else if totalTasks > 0 {
            achievementRate = Double(totalDone) / Double(totalTasks)
        }

        return GoalProgress(
            todayDone: todayDone,
            todayTotal: todayTotal,
            totalDone: totalDone,
            totalTasks: totalTasks,
            streakDays: streak,
            masteredInScope: masteredInScope,
            scopeMistakeTotal: scopeTotal,
            achievementRate: achievementRate
        )
    }

    // MARK: - Exams

    func fetchExamPlans() -> [ExamPlan] {
        readOr([]) { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM exam_plans ORDER BY examDate ASC, createdAt ASC"
            )
            return rows.map(Self.makeExamPlan)
        }
    }

    func saveExamPlan(_ plan: ExamPlan) throws {
        try performWrite { db in
            try db.execute(
                sql: """
                INSERT INTO exam_plans
                (id, title, examDate, subjectRaw, note, scopeChaptersJSON, dailyCount, sprintMode, createdAt, updatedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    plan.id,
                    plan.title,
                    plan.examDate,
                    plan.subjectRaw,
                    plan.note,
                    plan.scopeChaptersJSON,
                    plan.dailyCount,
                    plan.sprintMode,
                    plan.createdAt,
                    plan.updatedAt
                ]
            )
        }
    }

    func updateExamPlan(_ plan: ExamPlan) throws {
        try performWrite { db in
            try db.execute(
                sql: """
                UPDATE exam_plans SET
                title = ?, examDate = ?, subjectRaw = ?, note = ?, scopeChaptersJSON = ?,
                dailyCount = ?, sprintMode = ?, updatedAt = ?
                WHERE id = ?
                """,
                arguments: [
                    plan.title,
                    plan.examDate,
                    plan.subjectRaw,
                    plan.note,
                    plan.scopeChaptersJSON,
                    plan.dailyCount,
                    plan.sprintMode,
                    Date(),
                    plan.id
                ]
            )
        }
    }

    func deleteExamPlan(id: String) throws {
        try performWrite { db in
            try db.execute(
                sql: "DELETE FROM exam_checklist_items WHERE examId = ?",
                arguments: [id]
            )
            try db.execute(
                sql: "DELETE FROM exam_plans WHERE id = ?",
                arguments: [id]
            )
        }
    }

    func examChecklist(examId: String) -> [ExamChecklistItem] {
        readOr([]) { db in
            try Self.fetchExamItems(db, examId: examId)
        }
    }

    func generateExamChecklist(plan: ExamPlan, replaceUndone: Bool) throws -> [ExamChecklistItem] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())

        let existing = examChecklist(examId: plan.id)
        if !replaceUndone && !existing.isEmpty {
            return existing
        }

        let completed = existing.filter { $0.done }
        var usedKeys = Set(completed.map { "\($0.kind)|\($0.refId)" })

        let scopeWords = plan.scopeChapters
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        func matchesScope(_ text: String) -> Bool {
            guard !scopeWords.isEmpty else { return true }
            return scopeWords.contains { text.localizedCaseInsensitiveContains($0) }
        }

        func matchesScope(_ values: [String]) -> Bool {
            guard !scopeWords.isEmpty else { return true }
            return values.contains { value in
                scopeWords.contains { value.localizedCaseInsensitiveContains($0) }
            }
        }

        let allMistakes: [Mistake] = readOr([]) { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM mistakes WHERE subjectRaw = ?",
                arguments: [plan.subject.rawValue]
            )
            return rows.map(Self.makeMistake)
        }

        let subjectMistakes = allMistakes.filter { mistake in
            if scopeWords.isEmpty { return true }
            return matchesScope(mistake.chapter)
                || matchesScope(mistake.questionText)
                || matchesScope(mistake.knowledgePoints)
        }

        var unmasteredMistakes = subjectMistakes.filter {
            MasteryStatus(rawValue: $0.masteryRaw) != .mastered
        }
        unmasteredMistakes.sort { lhs, rhs in
            let lRank = Self.masteryRank(lhs.masteryRaw)
            let rRank = Self.masteryRank(rhs.masteryRaw)
            if lRank != rRank { return lRank < rRank }
            if lhs.wrongCount != rhs.wrongCount { return lhs.wrongCount > rhs.wrongCount }
            return lhs.nextReviewDate < rhs.nextReviewDate
        }

        let stats = knowledgePointStats(subject: plan.subject)

        var topErrorByKnowledgePoint: [String: String] = [:]
        for stat in stats {
            if let reason = stat.topErrorReasonRaw {
                topErrorByKnowledgePoint[stat.name] = reason
            }
        }

        func isHighFrequency(_ mistake: Mistake) -> Bool {
            if mistake.wrongCount >= 2 { return true }
            for kp in mistake.knowledgePoints {
                if let top = topErrorByKnowledgePoint[kp], top == mistake.errorReasonRaw {
                    return true
                }
            }
            return false
        }

        var highFrequencyMistakes = subjectMistakes.filter(isHighFrequency)
        highFrequencyMistakes.sort { lhs, rhs in
            if lhs.wrongCount != rhs.wrongCount { return lhs.wrongCount > rhs.wrongCount }
            return lhs.nextReviewDate < rhs.nextReviewDate
        }

        var weakStats = stats.filter { $0.notMasteredCount > 0 }
        if !scopeWords.isEmpty {
            weakStats = weakStats.filter { matchesScope($0.name) }
        }
        weakStats.sort { $0.weaknessScore > $1.weaknessScore }

        let cards: [KnowledgeCard] = readOr([]) { db in
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT * FROM knowledge_cards WHERE subjectRaw = ?",
                arguments: [plan.subject.rawValue]
            )
            return rows.map(Self.makeKnowledgeCard)
        }

        var unmasteredCards = cards.filter {
            MasteryStatus(rawValue: $0.masteryRaw) != .mastered
        }
        if !scopeWords.isEmpty {
            unmasteredCards = unmasteredCards.filter { card in
                matchesScope(card.title)
                    || matchesScope(card.front)
                    || matchesScope(card.knowledgePoints)
            }
        }
        unmasteredCards.sort { lhs, rhs in
            if lhs.nextReviewDate != rhs.nextReviewDate {
                return lhs.nextReviewDate < rhs.nextReviewDate
            }
            return lhs.intervalDays > rhs.intervalDays
        }

        let materials: [MaterialLite] = readOr([]) { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                SELECT * FROM materials
                WHERE subjectRaw = ?
                ORDER BY createdAt DESC
                """,
                arguments: [plan.subject.rawValue]
            )
            return rows.map { row in
                MaterialLite(
                    id: Self.string(row, "id"),
                    title: Self.string(row, "title"),
                    chapter: Self.string(row, "chapter"),
                    createdAt: Self.date(row, "createdAt")
                )
            }
        }

        var scopedMaterials = materials.filter { material in
            if scopeWords.isEmpty { return true }
            return matchesScope(material.title) || matchesScope(material.chapter)
        }
        if scopeWords.isEmpty {
            scopedMaterials = Array(scopedMaterials.prefix(5))
        }

        var drafts: [ExamDraftItem] = []

        func appendDraft(kind: String, refId: String, title: String, subtitle: String) {
            let key = "\(kind)|\(refId)"
            guard !usedKeys.contains(key) else { return }
            usedKeys.insert(key)
            drafts.append(ExamDraftItem(kind: kind, refId: refId, title: title, subtitle: subtitle))
        }

        func mistakeTitle(_ mistake: Mistake) -> String {
            let text = mistake.questionText.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return "\(plan.subject.rawValue)错题" }
            return String(text.prefix(30))
        }

        func mistakeSubtitle(_ mistake: Mistake) -> String {
            var parts: [String] = ["错题"]
            if MasteryStatus(rawValue: mistake.masteryRaw) == .notMastered {
                parts.append("未掌握")
            } else if let mastery = MasteryStatus(rawValue: mistake.masteryRaw) {
                parts.append(mastery.rawValue)
            }
            if let kp = mistake.knowledgePoints.first, !kp.isEmpty {
                parts.append(kp)
            }
            if let reason = ErrorReason(rawValue: mistake.errorReasonRaw) {
                parts.append(reason.rawValue)
            }
            return parts.joined(separator: " · ")
        }

        func uniqueMistakes(_ list: [Mistake]) -> [Mistake] {
            var seen = Set<String>()
            return list.filter { seen.insert($0.id).inserted }
        }

        if plan.sprintMode {
            for mistake in unmasteredMistakes {
                appendDraft(
                    kind: "错题",
                    refId: mistake.id,
                    title: mistakeTitle(mistake),
                    subtitle: mistakeSubtitle(mistake)
                )
            }
            for mistake in uniqueMistakes(highFrequencyMistakes) {
                appendDraft(
                    kind: "错题",
                    refId: mistake.id,
                    title: mistakeTitle(mistake),
                    subtitle: mistakeSubtitle(mistake)
                )
            }
            for stat in weakStats {
                appendDraft(
                    kind: "知识点",
                    refId: stat.name,
                    title: "\(stat.name)专项复习",
                    subtitle: "薄弱知识点 · 未掌握 \(stat.notMasteredCount) 题"
                )
            }
        } else {
            for mistake in unmasteredMistakes {
                appendDraft(
                    kind: "错题",
                    refId: mistake.id,
                    title: mistakeTitle(mistake),
                    subtitle: mistakeSubtitle(mistake)
                )
            }
            for stat in weakStats {
                appendDraft(
                    kind: "知识点",
                    refId: stat.name,
                    title: "\(stat.name)专项复习",
                    subtitle: "薄弱知识点 · 未掌握 \(stat.notMasteredCount) 题"
                )
            }
            for card in unmasteredCards {
                appendDraft(
                    kind: "知识卡",
                    refId: card.id,
                    title: Self.cardTitle(for: card),
                    subtitle: "知识卡 · 未掌握"
                )
            }
            for material in scopedMaterials {
                var subtitle = "资料"
                let chapter = material.chapter.trimmingCharacters(in: .whitespacesAndNewlines)
                if !chapter.isEmpty {
                    subtitle += " · \(chapter)"
                }
                appendDraft(
                    kind: "资料",
                    refId: material.id,
                    title: material.title.isEmpty ? "学习资料" : material.title,
                    subtitle: subtitle
                )
            }
        }

        let examDay = calendar.startOfDay(for: plan.examDate)
        var days: [Date] = []
        var cursor = today
        while cursor < examDay {
            days.append(cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        if days.isEmpty {
            days = [today]
        }

        let perDay = max(1, plan.dailyCount)
        var sortByDay: [Date: Int] = [:]
        var insertions: [(item: ExamDraftItem, day: Date, sortOrder: Int)] = []

        for (index, draft) in drafts.enumerated() {
            let dayIndex = min(index / perDay, days.count - 1)
            let day = days[dayIndex]
            let sortOrder = sortByDay[day, default: 0]
            sortByDay[day] = sortOrder + 1
            insertions.append((draft, day, sortOrder))
        }

        return try performWrite { db in
            try db.execute(
                sql: "DELETE FROM exam_checklist_items WHERE examId = ? AND done = 0",
                arguments: [plan.id]
            )

            let now = Date()
            for insertion in insertions {
                try db.execute(
                    sql: """
                    INSERT INTO exam_checklist_items
                    (id, examId, date, kind, refId, title, subtitle, done, sortOrder, completedAt, createdAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        UUID().uuidString,
                        plan.id,
                        insertion.day,
                        insertion.item.kind,
                        insertion.item.refId,
                        insertion.item.title,
                        insertion.item.subtitle,
                        false,
                        insertion.sortOrder,
                        nil as Date?,
                        now
                    ]
                )
            }

            return try Self.fetchExamItems(db, examId: plan.id)
        }
    }

    func toggleExamItem(id: String, done: Bool) throws {
        try performWrite { db in
            let now = Date()
            try db.execute(
                sql: "UPDATE exam_checklist_items SET done = ?, completedAt = ? WHERE id = ?",
                arguments: [done, done ? now : nil, id]
            )
        }
    }

    func examProgress(plan: ExamPlan) -> ExamProgress {
        let items = examChecklist(examId: plan.id)
        let done = items.filter { $0.done }.count
        let total = items.count

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let examDay = calendar.startOfDay(for: plan.examDate)
        let rawDaysLeft = calendar.dateComponents([.day], from: today, to: examDay).day ?? 0

        return ExamProgress(
            done: done,
            total: total,
            daysLeft: max(0, rawDaysLeft)
        )
    }

    // MARK: - Course Links

    func fetchCourseLinks(subject: Subject?) -> [CourseLink] {
        if let subject {
            return readOr([]) { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM course_links
                    WHERE subjectRaw = ?
                    ORDER BY createdAt DESC
                    """,
                    arguments: [subject.rawValue]
                )
                return rows.map(Self.makeCourseLink)
            }
        } else {
            return readOr([]) { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: "SELECT * FROM course_links ORDER BY createdAt DESC"
                )
                return rows.map(Self.makeCourseLink)
            }
        }
    }

    func saveCourseLink(_ link: CourseLink) throws {
        try performWrite { db in
            try db.execute(
                sql: """
                INSERT INTO course_links
                (id, title, urlString, subjectRaw, knowledgePointsJSON, watched, note, createdAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                arguments: [
                    link.id,
                    link.title,
                    link.urlString,
                    link.subjectRaw,
                    link.knowledgePointsJSON,
                    link.watched,
                    link.note,
                    link.createdAt
                ]
            )
        }
    }

    func updateCourseLink(_ link: CourseLink) throws {
        try performWrite { db in
            try db.execute(
                sql: """
                UPDATE course_links SET
                title = ?, urlString = ?, subjectRaw = ?, knowledgePointsJSON = ?,
                watched = ?, note = ?
                WHERE id = ?
                """,
                arguments: [
                    link.title,
                    link.urlString,
                    link.subjectRaw,
                    link.knowledgePointsJSON,
                    link.watched,
                    link.note,
                    link.id
                ]
            )
        }
    }

    func deleteCourseLink(id: String) throws {
        try performWrite { db in
            try db.execute(
                sql: "DELETE FROM course_links WHERE id = ?",
                arguments: [id]
            )
        }
    }

    func toggleCourseLinkWatched(id: String) throws {
        try performWrite { db in
            try db.execute(
                sql: """
                UPDATE course_links
                SET watched = CASE WHEN watched = 1 THEN 0 ELSE 1 END
                WHERE id = ?
                """,
                arguments: [id]
            )
        }
    }

    // MARK: - Course Recommendations

    func fetchCourseRecommendations(subject: Subject?) -> [CourseRecommendation] {
        if let subject {
            return readOr([]) { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM course_recommendations
                    WHERE subjectRaw = ?
                    ORDER BY orderIndex ASC, createdAt ASC
                    """,
                    arguments: [subject.rawValue]
                )
                return rows.map(Self.makeCourseRecommendation)
            }
        } else {
            return readOr([]) { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT * FROM course_recommendations
                    ORDER BY orderIndex ASC, createdAt ASC
                    """
                )
                return rows.map(Self.makeCourseRecommendation)
            }
        }
    }

    func replaceCourseRecommendations(subject: Subject, knowledgePoint: String, items: [CourseRecommendation]) throws {
        try performWrite { db in
            try db.execute(
                sql: """
                DELETE FROM course_recommendations
                WHERE subjectRaw = ? AND knowledgePoint = ?
                """,
                arguments: [subject.rawValue, knowledgePoint]
            )

            for item in items {
                try db.execute(
                    sql: """
                    INSERT INTO course_recommendations
                    (id, subjectRaw, knowledgePoint, topic, keywordsJSON, reason, orderIndex, done, createdAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    arguments: [
                        item.id,
                        item.subjectRaw,
                        item.knowledgePoint,
                        item.topic,
                        item.keywordsJSON,
                        item.reason,
                        item.orderIndex,
                        item.done,
                        item.createdAt
                    ]
                )
            }
        }
    }

    func toggleCourseRecommendationDone(id: String) throws {
        try performWrite { db in
            try db.execute(
                sql: """
                UPDATE course_recommendations
                SET done = CASE WHEN done = 1 THEN 0 ELSE 1 END
                WHERE id = ?
                """,
                arguments: [id]
            )
        }
    }

    func deleteCourseRecommendation(id: String) throws {
        try performWrite { db in
            try db.execute(
                sql: "DELETE FROM course_recommendations WHERE id = ?",
                arguments: [id]
            )
        }
    }

    // MARK: - Summaries

    func activeGoalSummary() -> (goal: StudyGoal, progress: GoalProgress)? {
        let goals = fetchGoals()
        guard let goal = goals.first(where: { $0.status == .active }) else {
            return nil
        }
        return (goal, goalProgress(goal: goal))
    }

    func upcomingExam() -> ExamPlan? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return fetchExamPlans().first {
            calendar.startOfDay(for: $0.examDate) >= today
        }
    }
}
