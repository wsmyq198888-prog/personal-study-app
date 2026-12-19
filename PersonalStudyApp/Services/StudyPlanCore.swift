// StudyPlanCore.swift
// S09–S12 纯逻辑核心：多维筛选口径 / 今日任务均衡 / 掌握度统计。
// deepseek-v4-pro 编写，协调者修正（去除重复枚举定义）。
import Foundation

struct MistakeFilterCriteria: Equatable {
    var knowledge: String?
    var questionType: String?
    var difficulty: Int?
    var verifyStatus: String?
    var classifyState: String?
    var variantOnly: Bool = false
    var unverifiedVariantOnly: Bool = false
    var errorReasonPendingOnly: Bool = false
    var source: String?
    var dateRange: String?

    func matches(_ m: Mistake, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        if let k = knowledge, !m.knowledgePoints.contains(k) { return false }
        if let q = questionType, m.questionType != q { return false }
        if let d = difficulty, m.difficulty != d { return false }
        if let v = verifyStatus, m.verifyStatus != v { return false }

        if let c = classifyState {
            if c == "待归类" {
                let isPendingClassify = m.classifyState == "待归类" || (m.classifyState.isEmpty && m.primaryNodeId.isEmpty)
                if !isPendingClassify { return false }
            } else if m.classifyState != c {
                return false
            }
        }

        if variantOnly {
            let isVariant = !m.variantState.isEmpty || !m.parentMistakeId.isEmpty
            if !isVariant { return false }
        }

        if unverifiedVariantOnly && m.variantState != "未验证" { return false }
        if errorReasonPendingOnly && m.errorReasonState != "待确认" { return false }

        if let s = source {
            let isVariant = !m.variantState.isEmpty || !m.parentMistakeId.isEmpty
            let isMaterial = m.sourceMaterialId != nil || m.tags.contains("试卷切题")
            let category: String
            if isVariant {
                category = "变式题"
            } else if isMaterial {
                category = "资料/试卷"
            } else {
                category = "手动录入"
            }
            if s == "资料" || s == "试卷" {
                if category != "资料/试卷" { return false }
            } else if s != category {
                return false
            }
        }

        if let r = dateRange {
            let nowStart = calendar.startOfDay(for: now)
            let createdStart = calendar.startOfDay(for: m.createdAt)
            let days = calendar.dateComponents([.day], from: createdStart, to: nowStart).day ?? 0
            switch r {
            case "今天":
                if days != 0 { return false }
            case "近7天":
                if days < 0 || days > 6 { return false }
            case "近30天":
                if days < 0 || days > 29 { return false }
            default:
                break
            }
        }

        return true
    }
}

struct TodayBalancer {
    struct Item: Equatable {
        let id: String
        let subjectRaw: String
        let dueDate: Date
        let minutes: Int
    }

    static func balance(items: [Item], limit: Int, minutesCap: Int) -> [String] {
        let safeLimit = max(1, limit)
        let safeCap = max(1, minutesCap)

        var buckets: [String: [Item]] = [:]
        for item in items {
            buckets[item.subjectRaw, default: []].append(item)
        }

        for key in Array(buckets.keys) {
            var arr = buckets[key] ?? []
            arr.sort { a, b in
                if a.dueDate != b.dueDate { return a.dueDate < b.dueDate }
                return a.id < b.id
            }
            buckets[key] = arr
        }

        var result: [String] = []
        var selectedIds = Set<String>()
        var selectedCount: [String: Int] = [:]
        var usedMinutes = 0

        while result.count < safeLimit {
            let subjects = buckets.keys
                .filter { !(buckets[$0]?.isEmpty ?? true) }
                .sorted { a, b in
                    let ca = selectedCount[a] ?? 0
                    let cb = selectedCount[b] ?? 0
                    if ca != cb { return ca < cb }
                    let da = buckets[a]?.first?.dueDate ?? Date.distantPast
                    let db = buckets[b]?.first?.dueDate ?? Date.distantPast
                    if da != db { return da < db }
                    return a < b
                }

            if subjects.isEmpty { break }

            var progressed = false

            for subject in subjects {
                if result.count >= safeLimit { break }
                guard var bucket = buckets[subject], !bucket.isEmpty else { continue }

                var chosenIndex: Int?
                for (index, item) in bucket.enumerated() {
                    if selectedIds.contains(item.id) { continue }
                    if usedMinutes + item.minutes <= safeCap {
                        chosenIndex = index
                        break
                    }
                }

                if chosenIndex == nil && result.isEmpty {
                    chosenIndex = 0
                }

                guard let idx = chosenIndex else { continue }

                let chosen = bucket.remove(at: idx)
                buckets[subject] = bucket

                if selectedIds.insert(chosen.id).inserted {
                    result.append(chosen.id)
                    usedMinutes += chosen.minutes
                    selectedCount[subject, default: 0] += 1
                    progressed = true
                }
            }

            if !progressed { break }
        }

        return result
    }
}

struct MasteryOverview: Equatable {
    struct SubjectStat: Equatable, Identifiable {
        var id: String { subjectRaw }
        let subjectRaw: String
        var confirmedTotal = 0
        var mastered = 0
        var reviewing = 0
        var notMastered = 0
        var pendingVerify = 0
        var unverifiedVariant = 0
        var cardTotal = 0
        var cardMastered = 0
        var cardDue = 0
        var masteryRate: Double {
            confirmedTotal > 0 ? Double(mastered) / Double(confirmedTotal) : 0
        }
    }

    var subjects: [SubjectStat] = []
    var confirmedTotal = 0
    var mastered = 0
    var reviewing = 0
    var notMastered = 0
    var pendingVerify = 0
    var unverifiedVariant = 0
    var cardTotal = 0
    var cardMastered = 0
    var cardDue = 0
    var reviewTotal7d = 0
    var reviewIndependent7d = 0
    var reviewHinted7d = 0
    var reviewWrong7d = 0

    var masteryRate: Double {
        confirmedTotal > 0 ? Double(mastered) / Double(confirmedTotal) : 0
    }

    var independentRate7d: Double {
        reviewTotal7d > 0 ? Double(reviewIndependent7d) / Double(reviewTotal7d) : 0
    }
}

enum MasteryAggregator {
    static func overview(mistakes: [Mistake], cards: [KnowledgeCard], reviewResultRaws7d: [String], now: Date = Date(), calendar: Calendar = .current) -> MasteryOverview {
        var stats: [String: MasteryOverview.SubjectStat] = [:]
        for subject in Subject.allCases {
            stats[subject.rawValue] = MasteryOverview.SubjectStat(subjectRaw: subject.rawValue)
        }

        for m in mistakes {
            var stat = stats[m.subjectRaw] ?? MasteryOverview.SubjectStat(subjectRaw: m.subjectRaw)

            let isUnverifiedVariant = m.variantState == "未验证"
            let isPendingVerify = m.verifyStatus == VerifyStatus.pending.rawValue

            if isUnverifiedVariant {
                stat.unverifiedVariant += 1
            } else if isPendingVerify {
                stat.pendingVerify += 1
            } else {
                stat.confirmedTotal += 1
                switch m.masteryRaw {
                case MasteryStatus.mastered.rawValue:
                    stat.mastered += 1
                case MasteryStatus.reviewing.rawValue:
                    stat.reviewing += 1
                default:
                    stat.notMastered += 1
                }
            }

            stats[m.subjectRaw] = stat
        }

        let todayStart = calendar.startOfDay(for: now)
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86400)

        for c in cards {
            var stat = stats[c.subjectRaw] ?? MasteryOverview.SubjectStat(subjectRaw: c.subjectRaw)
            stat.cardTotal += 1
            if c.masteryRaw == MasteryStatus.mastered.rawValue {
                stat.cardMastered += 1
            }
            if c.nextReviewDate < tomorrowStart {
                stat.cardDue += 1
            }
            stats[c.subjectRaw] = stat
        }

        var overview = MasteryOverview()
        overview.subjects = Subject.allCases.map { stats[$0.rawValue] ?? MasteryOverview.SubjectStat(subjectRaw: $0.rawValue) }

        for s in overview.subjects {
            overview.confirmedTotal += s.confirmedTotal
            overview.mastered += s.mastered
            overview.reviewing += s.reviewing
            overview.notMastered += s.notMastered
            overview.pendingVerify += s.pendingVerify
            overview.unverifiedVariant += s.unverifiedVariant
            overview.cardTotal += s.cardTotal
            overview.cardMastered += s.cardMastered
            overview.cardDue += s.cardDue
        }

        for raw in reviewResultRaws7d {
            switch raw {
            case ReviewResult.independent.rawValue:
                overview.reviewIndependent7d += 1
                overview.reviewTotal7d += 1
            case ReviewResult.hinted.rawValue:
                overview.reviewHinted7d += 1
                overview.reviewTotal7d += 1
            case ReviewResult.wrong.rawValue:
                overview.reviewWrong7d += 1
                overview.reviewTotal7d += 1
            default:
                break
            }
        }

        return overview
    }
}