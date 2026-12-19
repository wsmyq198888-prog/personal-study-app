import SwiftUI

// MARK: - 阶段4：真实错题盲测工具
// 设计样本 120 道（六科各 20），先 30 道（六科各 5）跑通流程。
// 每题记录四项：题干识别 / 科目知识点分类 / 错因判断 / 答案解析，
// 每项记 对 / 错 / 要改。自动统计各科、各题型正确率并标通过线：
// 识别 ≥90%、分类 ≥85%、解析 ≥95%（错因无硬线，只统计）。
// 数据只存本机，可删单条/整批/全部，可导出报告文本。

enum BlindVerdict: String, CaseIterable, Codable {
    case correct = "对"
    case wrong = "错"
    case fix = "要改"
}

struct BlindEntry: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var subjectRaw: String = Subject.math.rawValue
    var questionType: String = "计算题"
    var source: String = "拍照录入"
    var recognition: BlindVerdict = .correct
    var classification: BlindVerdict = .correct
    var errorReasonJudge: BlindVerdict = .correct
    var explanation: BlindVerdict = .correct
    var note: String = ""
    var linkedMistakeId: String = ""
    var linkedTitle: String = ""
    var createdAt: Date = Date()
}

struct BlindBatch: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var name: String = ""
    var targetCount: Int = 30
    var note: String = ""
    var entries: [BlindEntry] = []
    var createdAt: Date = Date()
}

enum BlindTestStore {
    private static let key = "blindtest.batches.v1"
    static let questionTypes = ["选择题", "填空题", "计算题", "证明题", "作图题", "实验题", "阅读理解", "写作", "其他"]
    static let sources = ["拍照录入", "相册导入", "试卷切题", "教辅导入", "文件导入", "手动录入", "其他"]

    static func batches() -> [BlindBatch] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([BlindBatch].self, from: data) else {
            return []
        }
        return decoded.sorted { $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.id > $1.id }
    }

    static func save(_ batches: [BlindBatch]) {
        if let data = try? JSONEncoder().encode(batches) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func upsert(_ batch: BlindBatch) {
        var list = batches()
        if let index = list.firstIndex(where: { $0.id == batch.id }) {
            list[index] = batch
        } else {
            list.insert(batch, at: 0)
        }
        save(list)
    }

    static func delete(batchId: String) {
        save(batches().filter { $0.id != batchId })
    }

    static func clearAll() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    // 四项正确率：对=1，要改/错=0。通过线：识别90 分类85 解析95，错因无硬线。
    static func rates(entries: [BlindEntry]) -> [(label: String, correct: Int, total: Int, threshold: Double?)] {
        let total = entries.count
        return [
            ("识别", entries.filter { $0.recognition == .correct }.count, total, 0.90),
            ("分类", entries.filter { $0.classification == .correct }.count, total, 0.85),
            ("错因", entries.filter { $0.errorReasonJudge == .correct }.count, total, nil),
            ("解析", entries.filter { $0.explanation == .correct }.count, total, 0.95)
        ]
    }

    static func rateText(correct: Int, total: Int) -> String {
        guard total > 0 else { return "—" }
        return String(format: "%.0f%%", Double(correct) / Double(total) * 100)
    }

    static func isBelowLine(correct: Int, total: Int, threshold: Double?) -> Bool {
        guard let threshold, total > 0 else { return false }
        return Double(correct) / Double(total) < threshold
    }

    static func exportText(batch: BlindBatch) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        var lines: [String] = []
        lines.append("Sage 真实错题盲测报告：\(batch.name)")
        lines.append("创建时间 \(formatter.string(from: batch.createdAt))，目标 \(batch.targetCount) 道，已测 \(batch.entries.count) 道")
        if !batch.note.isEmpty { lines.append("备注：\(batch.note)") }
        lines.append("通过线：识别≥90% 分类≥85% 解析≥95%（错因只统计）")
        lines.append("--- 总体 ---")
        for item in rates(entries: batch.entries) {
            let flag = isBelowLine(correct: item.correct, total: item.total, threshold: item.threshold) ? " 未达线" : ""
            lines.append("\(item.label) \(item.correct)/\(item.total) = \(rateText(correct: item.correct, total: item.total))\(flag)")
        }
        lines.append("--- 各科 ---")
        for subject in Subject.allCases {
            let sub = batch.entries.filter { $0.subjectRaw == subject.rawValue }
            if sub.isEmpty { continue }
            let parts = rates(entries: sub).map { "\($0.label) \(rateText(correct: $0.correct, total: $0.total))" }
            lines.append("\(subject.rawValue)（\(sub.count)道）：\(parts.joined(separator: " "))")
        }
        lines.append("--- 各题型 ---")
        for type in questionTypes {
            let sub = batch.entries.filter { $0.questionType == type }
            if sub.isEmpty { continue }
            let parts = rates(entries: sub).map { "\($0.label) \(rateText(correct: $0.correct, total: $0.total))" }
            lines.append("\(type)（\(sub.count)道）：\(parts.joined(separator: " "))")
        }
        lines.append("--- 明细 ---")
        for (index, entry) in batch.entries.enumerated() {
            var line = "\(index + 1). \(entry.subjectRaw)·\(entry.questionType)·\(entry.source) 识别\(entry.recognition.rawValue)/分类\(entry.classification.rawValue)/错因\(entry.errorReasonJudge.rawValue)/解析\(entry.explanation.rawValue)"
            if !entry.linkedTitle.isEmpty { line += " 关联错题：\(entry.linkedTitle)" }
            if !entry.note.isEmpty { line += " 备注：\(entry.note)" }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}

struct BlindTestView: View {
    @State private var batches: [BlindBatch] = []
    @State private var showingNewBatch = false
    @State private var showingClearConfirm = false

    var body: some View {
        Form {
            Section {
                Text("用真实错题测识别准不准：设计样本 120 道（六科各 20，含手写过程、几何图、电路图、受力图、实验装置图），先拍 30 道（六科各 5）跑通流程。每道走完整流程：导入 → 识别 → 分类 → 解析 → 入库，你只记对/错/要改。通过线：识别≥90%、分类≥85%、解析≥95%，没达线的会标红。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button {
                    showingNewBatch = true
                } label: {
                    Label("新建盲测批次", systemImage: "plus.circle.fill")
                }
            }
            Section("批次（\(batches.count)）") {
                if batches.isEmpty {
                    Text("还没有批次。点上面新建一个，先定 30 道目标。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(batches) { batch in
                    NavigationLink {
                        BlindBatchDetailView(batchId: batch.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(batch.name.isEmpty ? "未命名批次" : batch.name)
                                .font(.headline)
                            Text("已测 \(batch.entries.count)/\(batch.targetCount) 道 · \(overallSummary(batch))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in
                    let ids = offsets.map { batches[$0].id }
                    for id in ids {
                        BlindTestStore.delete(batchId: id)
                    }
                    reload()
                }
            }
            if !batches.isEmpty {
                Section {
                    Button(role: .destructive) {
                        showingClearConfirm = true
                    } label: {
                        Label("清空全部盲测数据", systemImage: "trash")
                    }
                    Text("盲测数据只存在这台手机里，不进备份。左滑可删单个批次。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("盲测工具")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .sheet(isPresented: $showingNewBatch) {
            BlindNewBatchSheet { reload() }
        }
        .confirmationDialog("清空全部盲测数据？", isPresented: $showingClearConfirm, titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                BlindTestStore.clearAll()
                reload()
            }
            Button("取消", role: .cancel) {}
        }
    }

    private func reload() { batches = BlindTestStore.batches() }

    private func overallSummary(_ batch: BlindBatch) -> String {
        guard !batch.entries.isEmpty else { return "还没记录" }
        return BlindTestStore.rates(entries: batch.entries)
            .map { "\($0.label)\(BlindTestStore.rateText(correct: $0.correct, total: $0.total))" }
            .joined(separator: " ")
    }
}

struct BlindNewBatchSheet: View {
    @Environment(\.dismiss) private var dismiss
    var onSaved: () -> Void
    @State private var name = ""
    @State private var targetCount = 30
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("批次") {
                    TextField("批次名，如：第一批30道", text: $name)
                    Picker("目标道数", selection: $targetCount) {
                        Text("30 道（六科各5，先跑通）").tag(30)
                        Text("60 道（六科各10）").tag(60)
                        Text("120 道（六科各20，设计样本）").tag(120)
                    }
                    TextField("备注（可选）", text: $note)
                }
            }
            .navigationTitle("新建盲测批次")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        let formatter = DateFormatter()
                        formatter.locale = Locale(identifier: "zh_CN")
                        formatter.dateFormat = "M月d日"
                        let finalName = name.trimmingCharacters(in: .whitespaces).isEmpty
                            ? "\(formatter.string(from: Date()))盲测\(targetCount)道"
                            : name.trimmingCharacters(in: .whitespaces)
                        BlindTestStore.upsert(BlindBatch(name: finalName, targetCount: targetCount, note: note))
                        onSaved()
                        dismiss()
                    }
                }
            }
        }
    }
}

struct BlindBatchDetailView: View {
    let batchId: String
    @State private var batch: BlindBatch?
    @State private var showingAddEntry = false

    var body: some View {
        Form {
            if let batch {
                Section("进度") {
                    LabeledContent("已测 / 目标") {
                        Text("\(batch.entries.count) / \(batch.targetCount) 道")
                            .monospacedDigit()
                    }
                    ProgressView(value: Double(min(batch.entries.count, batch.targetCount)),
                                 total: Double(max(1, batch.targetCount)))
                    Button {
                        showingAddEntry = true
                    } label: {
                        Label("记录一道题", systemImage: "plus.circle.fill")
                    }
                    ShareLink(item: BlindTestStore.exportText(batch: batch)) {
                        Label("导出报告", systemImage: "square.and.arrow.up")
                    }
                }
                Section("总体正确率（红=未达通过线）") {
                    ForEach(Array(BlindTestStore.rates(entries: batch.entries).enumerated()), id: \.offset) { _, item in
                        rateRow(label: item.label, correct: item.correct, total: item.total, threshold: item.threshold)
                    }
                }
                Section("各科") {
                    ForEach(Subject.allCases, id: \.rawValue) { subject in
                        let sub = batch.entries.filter { $0.subjectRaw == subject.rawValue }
                        if sub.isEmpty {
                            LabeledContent(subject.rawValue) {
                                Text("未测").foregroundStyle(.secondary)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(subject.rawValue)（\(sub.count)道）").font(.subheadline.weight(.semibold))
                                ForEach(Array(BlindTestStore.rates(entries: sub).enumerated()), id: \.offset) { _, item in
                                    rateRow(label: item.label, correct: item.correct, total: item.total, threshold: item.threshold)
                                }
                            }
                        }
                    }
                }
                Section("各题型") {
                    let present = BlindTestStore.questionTypes.filter { type in
                        batch.entries.contains { $0.questionType == type }
                    }
                    if present.isEmpty {
                        Text("还没记录。").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(present, id: \.self) { type in
                        let sub = batch.entries.filter { $0.questionType == type }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(type)（\(sub.count)道）").font(.subheadline.weight(.semibold))
                            ForEach(Array(BlindTestStore.rates(entries: sub).enumerated()), id: \.offset) { _, item in
                                rateRow(label: item.label, correct: item.correct, total: item.total, threshold: item.threshold)
                            }
                        }
                    }
                }
                Section("明细（左滑删除）") {
                    if batch.entries.isEmpty {
                        Text("点上面「记录一道题」开始。").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(Array(batch.entries.enumerated()), id: \.element.id) { index, entry in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(index + 1). \(entry.subjectRaw)·\(entry.questionType)·\(entry.source)")
                                .font(.subheadline.weight(.medium))
                            Text("识别\(entry.recognition.rawValue) 分类\(entry.classification.rawValue) 错因\(entry.errorReasonJudge.rawValue) 解析\(entry.explanation.rawValue)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if !entry.linkedTitle.isEmpty {
                                Text("关联错题：\(entry.linkedTitle)").font(.caption).foregroundStyle(.secondary)
                            }
                            if !entry.note.isEmpty {
                                Text(entry.note).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        var updated = batch
                        for offset in offsets.sorted(by: >) {
                            updated.entries.remove(at: offset)
                        }
                        BlindTestStore.upsert(updated)
                        self.batch = updated
                    }
                }
            } else {
                Section {
                    Text("批次不存在，可能已被删除。").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(batch?.name ?? "盲测批次")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .sheet(isPresented: $showingAddEntry) {
            BlindAddEntrySheet(batchId: batchId) { reload() }
        }
    }

    private func reload() {
        batch = BlindTestStore.batches().first { $0.id == batchId }
    }

    @ViewBuilder
    private func rateRow(label: String, correct: Int, total: Int, threshold: Double?) -> some View {
        let below = BlindTestStore.isBelowLine(correct: correct, total: total, threshold: threshold)
        LabeledContent {
            Text("\(correct)/\(total) = \(BlindTestStore.rateText(correct: correct, total: total))\(below ? " 未达线" : "")")
                .monospacedDigit()
                .foregroundStyle(below ? Color.red : Color.primary)
                .fontWeight(below ? .semibold : .regular)
        } label: {
            Text(threshold.map { "\(label)（线\(Int($0 * 100))%）" } ?? label)
        }
    }
}

struct BlindAddEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var database: AppDatabase
    let batchId: String
    var onSaved: () -> Void

    @State private var subjectRaw = Subject.math.rawValue
    @State private var questionType = "计算题"
    @State private var source = "拍照录入"
    @State private var recognition: BlindVerdict = .correct
    @State private var classification: BlindVerdict = .correct
    @State private var errorReasonJudge: BlindVerdict = .correct
    @State private var explanation: BlindVerdict = .correct
    @State private var note = ""
    @State private var linkedMistakeId = ""
    @State private var recentMistakes: [Mistake] = []

    var body: some View {
        NavigationStack {
            Form {
                Section("这道题") {
                    Picker("科目", selection: $subjectRaw) {
                        ForEach(Subject.allCases, id: \.rawValue) { subject in
                            Text(subject.rawValue).tag(subject.rawValue)
                        }
                    }
                    Picker("题型", selection: $questionType) {
                        ForEach(BlindTestStore.questionTypes, id: \.self) { type in
                            Text(type).tag(type)
                        }
                    }
                    Picker("来源", selection: $source) {
                        ForEach(BlindTestStore.sources, id: \.self) { item in
                            Text(item).tag(item)
                        }
                    }
                    if !recentMistakes.isEmpty {
                        Picker("关联已有错题（快速填）", selection: $linkedMistakeId) {
                            Text("不关联").tag("")
                            ForEach(recentMistakes) { mistake in
                                Text(mistakeTitle(mistake)).tag(mistake.id)
                            }
                        }
                        .onChange(of: linkedMistakeId) { _, newValue in
                            if let mistake = recentMistakes.first(where: { $0.id == newValue }) {
                                subjectRaw = mistake.subjectRaw
                                if BlindTestStore.questionTypes.contains(mistake.questionType) {
                                    questionType = mistake.questionType
                                }
                            }
                        }
                    }
                }
                Section("四项判定") {
                    verdictPicker("题干识别", selection: $recognition)
                    verdictPicker("科目/知识点分类", selection: $classification)
                    verdictPicker("错因判断", selection: $errorReasonJudge)
                    verdictPicker("答案解析", selection: $explanation)
                    Text("对=不用改；要改=改几个字/选错小项；错=整体不对。要改和错都不算正确。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("备注") {
                    TextField("哪里错了（可选）", text: $note, axis: .vertical)
                        .lineLimit(2...4)
                }
            }
            .navigationTitle("记录一道题")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                recentMistakes = Array(database.fetchMistakes(filter: .all).prefix(50))
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard var batch = BlindTestStore.batches().first(where: { $0.id == batchId }) else {
                            dismiss()
                            return
                        }
                        let linked = recentMistakes.first { $0.id == linkedMistakeId }
                        batch.entries.append(BlindEntry(
                            subjectRaw: subjectRaw,
                            questionType: questionType,
                            source: source,
                            recognition: recognition,
                            classification: classification,
                            errorReasonJudge: errorReasonJudge,
                            explanation: explanation,
                            note: note,
                            linkedMistakeId: linkedMistakeId,
                            linkedTitle: linked.map { mistakeTitle($0) } ?? ""
                        ))
                        BlindTestStore.upsert(batch)
                        onSaved()
                        dismiss()
                    }
                }
            }
        }
    }

    private func verdictPicker(_ title: String, selection: Binding<BlindVerdict>) -> some View {
        Picker(title, selection: selection) {
            ForEach(BlindVerdict.allCases, id: \.rawValue) { verdict in
                Text(verdict.rawValue).tag(verdict)
            }
        }
        .pickerStyle(.segmented)
    }

    private func mistakeTitle(_ mistake: Mistake) -> String {
        let text = mistake.questionText.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = text.isEmpty ? "（无题干文字）" : String(text.prefix(24))
        return "\(mistake.subjectRaw) \(head)"
    }
}
