import SwiftUI
import AVFoundation

// MARK: - 阶段3：语音量化测试
// 首字延迟/打断响应由通话过程自动计时落本地记录；
// 误打断/断句误切按引导自测后点记；语音包下载耗时/续传看实时状态；
// 音色试听清单逐款可试听打勾。结果本地保存，可导出分享。
// 目标值：首字 ≤2.5 秒，打断 ≤0.5 秒。

struct VoiceTestRecord: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var kind: String          // firstVoice / interrupt / falseInterrupt / segmentation / note
    var seconds: Double?      // 计时类才有
    var passed: Bool?         // 自测类才有
    var note: String = ""
    var createdAt: Date = Date()
}

enum VoiceTestStore {
    private static let recordsKey = "voice.test.records.v1"
    private static let checklistKey = "voice.test.voiceChecklist.v1"
    private static let downloadStartKey = "voice.test.downloadStartedAt"
    private static let downloadBytesAtStartKey = "voice.test.downloadBytesAtStart"

    static func records() -> [VoiceTestRecord] {
        guard let data = UserDefaults.standard.data(forKey: recordsKey),
              let decoded = try? JSONDecoder().decode([VoiceTestRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    static func add(_ record: VoiceTestRecord) {
        var list = records()
        list.insert(record, at: 0)
        if list.count > 200 { list = Array(list.prefix(200)) }
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: recordsKey)
        }
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: recordsKey)
    }

    static func medianSeconds(kind: String) -> Double? {
        let values = records().filter { $0.kind == kind }.compactMap(\.seconds).sorted()
        guard !values.isEmpty else { return nil }
        let mid = values.count / 2
        if values.count % 2 == 1 { return values[mid] }
        return (values[mid - 1] + values[mid]) / 2
    }

    static func count(kind: String) -> Int {
        records().filter { $0.kind == kind }.count
    }

    static func checkedVoices() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: checklistKey) ?? [])
    }

    static func toggleVoice(_ name: String) {
        var set = checkedVoices()
        if set.contains(name) { set.remove(name) } else { set.insert(name) }
        UserDefaults.standard.set(Array(set), forKey: checklistKey)
    }

    static func markDownloadStarted(bytes: Int64) {
        let defaults = UserDefaults.standard
        defaults.set(Date().timeIntervalSince1970, forKey: downloadStartKey)
        defaults.set(bytes, forKey: downloadBytesAtStartKey)
    }

    static func downloadElapsedText(currentBytes: Int64) -> String? {
        let defaults = UserDefaults.standard
        let start = defaults.double(forKey: downloadStartKey)
        guard start > 0 else { return nil }
        let elapsed = Date().timeIntervalSince1970 - start
        let startBytes = defaults.object(forKey: downloadBytesAtStartKey) as? Int64 ?? 0
        let gainedMB = Double(max(0, currentBytes - startBytes)) / 1_000_000
        return String(format: "本次已用 %.0f 秒，新下 %.0f MB", elapsed, gainedMB)
    }

    static func exportText() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var lines: [String] = ["Sage 语音量化测试记录（目标：首字≤2.5秒，打断≤0.5秒）"]
        if let m = medianSeconds(kind: "firstVoice") {
            lines.append(String(format: "首字延迟中位数 %.2f 秒（%d 次）", m, count(kind: "firstVoice")))
        }
        if let m = medianSeconds(kind: "interrupt") {
            lines.append(String(format: "打断响应中位数 %.2f 秒（%d 次）", m, count(kind: "interrupt")))
        }
        lines.append("误打断计数 \(count(kind: "falseInterrupt")) 次")
        let seg = records().filter { $0.kind == "segmentation" }
        lines.append("断句自测 \(seg.count) 次，通过 \(seg.filter { $0.passed == true }.count) 次")
        lines.append("音色已试听 \(checkedVoices().count) 款")
        lines.append("--- 明细（新到旧）---")
        for record in records() {
            var line = "\(formatter.string(from: record.createdAt)) \(kindLabel(record.kind))"
            if let seconds = record.seconds {
                line += String(format: " %.2f 秒", seconds)
            }
            if let passed = record.passed {
                line += passed ? " 通过" : " 未通过"
            }
            if !record.note.isEmpty { line += " \(record.note)" }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    static func kindLabel(_ kind: String) -> String {
        switch kind {
        case "firstVoice": return "首字延迟"
        case "interrupt": return "打断响应"
        case "falseInterrupt": return "误打断"
        case "segmentation": return "断句自测"
        default: return kind
        }
    }
}

struct VoiceTestView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var downloader = KokoroPackDownloader.shared
    @State private var records: [VoiceTestRecord] = []
    @State private var checkedVoices: Set<String> = []
    @State private var showClearConfirm = false
    @State private var downloadTimerText = ""

    var body: some View {
        Form {
            Section("目标值") {
                LabeledContent("首字延迟（你说完 → AI 出声）") {
                    Text("≤ 2.5 秒").monospacedDigit()
                }
                LabeledContent("打断响应（你开口 → AI 停声）") {
                    Text("≤ 0.5 秒").monospacedDigit()
                }
                Text("不用自己掐表：正常用语音讲题通话，每轮会自动计时记到这里。首字从你说完最后一句算起；打断从系统判定你开口算起（开口判定本身约 0.1 秒）。测 10 次看中位数。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("自动计时结果") {
                metricRow(title: "首字延迟中位数", kind: "firstVoice", target: 2.5)
                metricRow(title: "打断响应中位数", kind: "interrupt", target: 0.5)
                LabeledContent("误打断计数") {
                    Text("\(records.filter { $0.kind == "falseInterrupt" }.count) 次")
                        .monospacedDigit()
                }
                Button {
                    VoiceTestStore.add(VoiceTestRecord(kind: "falseInterrupt",
                                                       note: "朗读中没说话它自己停了"))
                    reload()
                } label: {
                    Label("记一次误打断（没说话它自己停了）", systemImage: "exclamationmark.bubble")
                }
                Text("误打断测法：外放让它朗读 5 分钟，你不说话，看它自己停几次，停一次点一次。目标 0 次。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("断句误切自测") {
                Text("引导：进语音讲题，说一句长话，中间故意停顿约 1 秒再继续说完。看它有没有把一句话切成两句提前回答。测 5 次。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button {
                        VoiceTestStore.add(VoiceTestRecord(kind: "segmentation", passed: true,
                                                           note: "停顿1秒没被切"))
                        reload()
                    } label: {
                        Label("没误切", systemImage: "checkmark.circle.fill")
                    }
                    .tint(.green)
                    Button {
                        VoiceTestStore.add(VoiceTestRecord(kind: "segmentation", passed: false,
                                                           note: "停顿被切成两句"))
                        reload()
                    } label: {
                        Label("被误切了", systemImage: "xmark.circle.fill")
                    }
                    .tint(.red)
                }
                let seg = records.filter { $0.kind == "segmentation" }
                LabeledContent("自测进度") {
                    Text("\(seg.count) 次，通过 \(seg.filter { $0.passed == true }.count) 次")
                        .monospacedDigit()
                }
            }

            Section("语音包下载耗时 / 续传") {
                downloadStatusRows
                if !downloadTimerText.isEmpty {
                    Text(downloadTimerText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Text("测法：点开始/继续后这里计时；中途暂停再继续，看进度是否保留不重下；断网再恢复同理。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("音色试听清单（系统十款）") {
                ForEach(SageVoice.presets) { preset in
                    HStack(spacing: 10) {
                        Button {
                            VoiceTestStore.toggleVoice(preset.name)
                            checkedVoices = VoiceTestStore.checkedVoices()
                        } label: {
                            Image(systemName: checkedVoices.contains(preset.name)
                                  ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(checkedVoices.contains(preset.name)
                                                 ? Color.green : Color.secondary)
                        }
                        .buttonStyle(.borderless)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.name)
                            Text(preset.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("试听") {
                            KokoroPreview.stop()
                            SageVoice.preview(preset)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                Text("真人语音包 50 款在设置「真人语音包」里逐款试听；这里先把系统十款听完打勾，理科例句已内置。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("记录") {
                if records.isEmpty {
                    Text("还没有记录。先去语音讲题聊几轮，或按上面引导自测。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(records.prefix(30)) { record in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(recordTitle(record))
                                Text(record.createdAt, style: .time)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let seconds = record.seconds {
                                Text(String(format: "%.2f 秒", seconds))
                                    .monospacedDigit()
                                    .foregroundStyle(secondsColor(record.kind, seconds))
                            }
                        }
                    }
                }
                ShareLink(item: VoiceTestStore.exportText()) {
                    Label("导出测试结果", systemImage: "square.and.arrow.up")
                }
                if !records.isEmpty {
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label("清空记录", systemImage: "trash")
                    }
                }
            }
        }
        .navigationTitle("语音量化测试")
        .navigationBarTitleDisplayMode(.large)
        .tint(AppTheme.accent(colorScheme))
        .onAppear { reload() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            if downloader.phase == .downloading {
                downloadTimerText = VoiceTestStore.downloadElapsedText(
                    currentBytes: downloader.downloadedBytes) ?? ""
            }
        }
        .confirmationDialog("清空全部语音测试记录？", isPresented: $showClearConfirm,
                            titleVisibility: .visible) {
            Button("清空", role: .destructive) {
                VoiceTestStore.clear()
                reload()
            }
            Button("取消", role: .cancel) {}
        }
    }

    @ViewBuilder
    private var downloadStatusRows: some View {
        switch downloader.phase {
        case .installed:
            Label("语音包已下载（\(KokoroPack.totalSizeText)）", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .downloading:
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: downloader.progress)
                Text("正在下载 \(percentText)（\(mbText(downloader.downloadedBytes)) / \(mbText(KokoroPack.totalSize))）")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("暂停下载（测续传）") { downloader.pause() }
        case .verifying:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("下载完成，正在校验…")
            }
        case .paused:
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: downloader.progress)
                Text("已暂停，已下 \(percentText)，继续不用重头来。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button {
                VoiceTestStore.markDownloadStarted(bytes: downloader.downloadedBytes)
                downloader.start()
            } label: {
                Label("继续下载并计时", systemImage: "arrow.down.circle.fill")
            }
        case .failed(let message):
            Text(message).font(.footnote).foregroundStyle(.orange)
            Button {
                VoiceTestStore.markDownloadStarted(bytes: downloader.downloadedBytes)
                downloader.start()
            } label: {
                Label("重试下载并计时", systemImage: "arrow.down.circle.fill")
            }
        case .idle:
            Label("还没下载语音包", systemImage: "arrow.down.circle")
            Button {
                VoiceTestStore.markDownloadStarted(bytes: downloader.downloadedBytes)
                downloader.start()
            } label: {
                Label("开始下载并计时（\(KokoroPack.totalSizeText)）", systemImage: "arrow.down.circle.fill")
            }
        }
    }

    private var percentText: String {
        String(format: "%.0f%%", downloader.progress * 100)
    }

    private func mbText(_ bytes: Int64) -> String {
        String(format: "%.0f MB", Double(bytes) / 1_000_000)
    }

    private func metricRow(title: String, kind: String, target: Double) -> some View {
        let values = records.filter { $0.kind == kind }.compactMap(\.seconds).sorted()
        return LabeledContent(title) {
            if values.isEmpty {
                Text("还没测").foregroundStyle(.secondary)
            } else {
                let mid = values.count / 2
                let median = values.count % 2 == 1 ? values[mid] : (values[mid - 1] + values[mid]) / 2
                Text(String(format: "%.2f 秒（%d 次）%@", median, values.count,
                            median <= target ? "达标" : "未达标"))
                    .monospacedDigit()
                    .foregroundStyle(median <= target ? Color.green : Color.orange)
            }
        }
    }

    private func recordTitle(_ record: VoiceTestRecord) -> String {
        var title = VoiceTestStore.kindLabel(record.kind)
        if let passed = record.passed {
            title += passed ? " · 通过" : " · 未通过"
        }
        if !record.note.isEmpty {
            title += " · \(record.note)"
        }
        return title
    }

    private func secondsColor(_ kind: String, _ seconds: Double) -> Color {
        switch kind {
        case "firstVoice": return seconds <= 2.5 ? .green : .orange
        case "interrupt": return seconds <= 0.5 ? .green : .orange
        default: return .primary
        }
    }

    private func reload() {
        records = VoiceTestStore.records()
        checkedVoices = VoiceTestStore.checkedVoices()
        downloader.refreshDownloadedBytes()
    }
}
