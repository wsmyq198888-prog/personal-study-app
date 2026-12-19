import SwiftUI
import AVFoundation

// MARK: - 真人语音包界面（设置页与通话「换声音」共用同一套选择）

/// 试听真人音色。设置页试听需切播放会话（否则静音键会闷掉声音）；
/// 通话中试听不动会话，避免打断通话的回声消除配置。
enum KokoroPreview {
    /// 独立播放器：试听不清空通话讲解已排队的声音。
    @MainActor static let speaker = KokoroSpeaker()

    @MainActor static func play(sid: Int, configureSession: Bool) {
        SageVoice.stopPreview()
        if configureSession {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default)
            try? session.setActive(true)
        }
        speaker.stop()
        let rate = UserDefaults.standard.object(forKey: AISettingsKeys.voiceRate) as? Double ?? 0.48
        let speed = Float(min(max(rate / 0.48, 0.7), 1.4))
        speaker.speak(
            text: "你好，我是 Sage。我们一起把这道题慢慢讲清楚，懂了没有？",
            sid: sid, speed: speed,
            onBufferScheduled: {}, onBufferPlayed: {},
            onSynthDone: { _ in }
        )
    }

    @MainActor static func stop() {
        speaker.stop()
    }
}

struct KokoroVoiceRow: View {
    let voice: KokoroVoice
    let isSelected: Bool
    let configureSessionForPreview: Bool
    var onSelect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onSelect) {
                HStack(spacing: 8) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(voice.name)
                            .foregroundStyle(.primary)
                        Text("\(voice.detail) · 官方代号 \(voice.code)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            Spacer()
            Button("试听") {
                KokoroPreview.play(sid: voice.sid, configureSession: configureSessionForPreview)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}

/// 精选 50（女生 25 / 男生 25，温柔优先）+ 更多。设置页与通话面板共用。
struct KokoroVoiceSections: View {
    @AppStorage(AISettingsKeys.kokoroVoiceSid) private var selectedSid = -1
    var configureSessionForPreview: Bool
    var onChanged: () -> Void = {}
    @State private var showMore = false

    private func select(_ voice: KokoroVoice) {
        KokoroPack.select(sid: voice.sid)
        selectedSid = voice.sid
        onChanged()
    }

    var body: some View {
        Section("真人女声 · 精选 25（温柔优先）") {
            ForEach(KokoroCatalog.featuredFemale) { voice in
                KokoroVoiceRow(voice: voice, isSelected: selectedSid == voice.sid,
                               configureSessionForPreview: configureSessionForPreview) {
                    select(voice)
                }
            }
        }
        Section("真人男声 · 精选 25（温柔优先）") {
            ForEach(KokoroCatalog.featuredMale) { voice in
                KokoroVoiceRow(voice: voice, isSelected: selectedSid == voice.sid,
                               configureSessionForPreview: configureSessionForPreview) {
                    select(voice)
                }
            }
        }
        Section {
            DisclosureGroup("更多音色（其余中文 \(KokoroCatalog.moreFemale.count + KokoroCatalog.moreMale.count) 款 + 英文 3 款）",
                            isExpanded: $showMore) {
                ForEach(KokoroCatalog.moreFemale) { voice in
                    KokoroVoiceRow(voice: voice, isSelected: selectedSid == voice.sid,
                                   configureSessionForPreview: configureSessionForPreview) {
                        select(voice)
                    }
                }
                ForEach(KokoroCatalog.moreMale) { voice in
                    KokoroVoiceRow(voice: voice, isSelected: selectedSid == voice.sid,
                                   configureSessionForPreview: configureSessionForPreview) {
                        select(voice)
                    }
                }
                ForEach(KokoroCatalog.english) { voice in
                    KokoroVoiceRow(voice: voice, isSelected: selectedSid == voice.sid,
                                   configureSessionForPreview: configureSessionForPreview) {
                        select(voice)
                    }
                }
            }
            Text("温柔/青年/成熟标注按本地合成实测的音高与柔和度排序估算，官方只公布性别与代号；以试听为准，选到喜欢的点一下就生效。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// 设置页「真人语音包」整段：下载/进度/暂停/继续/删除 + 下载源 + 音色选择。
struct KokoroPackSettingsSections: View {
    @ObservedObject private var downloader = KokoroPackDownloader.shared
    @AppStorage(AISettingsKeys.kokoroVoiceSid) private var selectedSid = -1
    @AppStorage(AISettingsKeys.kokoroDownloadSource) private var sourceRaw = KokoroPack.Source.mirror.rawValue
    @AppStorage(AISettingsKeys.kokoroCustomBaseURL) private var customBaseURL = ""
    @State private var showDeleteConfirm = false

    private var source: KokoroPack.Source {
        KokoroPack.Source(rawValue: sourceRaw) ?? .mirror
    }

    var body: some View {
        Section("真人语音包（Kokoro，\(KokoroPack.totalSizeText)）") {
            statusRows
            downloadControls
            Picker("下载源", selection: $sourceRaw) {
                ForEach(KokoroPack.Source.allCases) { item in
                    Text(item.label).tag(item.rawValue)
                }
            }
            if source == .custom {
                TextField("自填下载地址（文件所在目录）", text: $customBaseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
            }
            Text("下载后讲题用真人感声音离线朗读，不联网、不花流量；没下载或删掉时自动用下面的系统声音，一点不受影响。建议连 Wi-Fi 下载，下载可暂停、断网后继续。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if downloader.phase == .installed {
            KokoroVoiceSections(configureSessionForPreview: true)
            Section {
                Button("不用真人包，改回系统声音") {
                    KokoroPack.deselect()
                    selectedSid = -1
                    KokoroPreview.stop()
                }
                Button("删除真人语音包（省 \(KokoroPack.totalSizeText) 空间）", role: .destructive) {
                    showDeleteConfirm = true
                }
            }
            .alert("删除真人语音包？", isPresented: $showDeleteConfirm) {
                Button("删除", role: .destructive) {
                    KokoroPreview.stop()
                    KokoroPack.deselect()
                    selectedSid = -1
                    downloader.cancelAndDelete()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("删掉后自动改回系统声音，之后想用可以重新下载。")
            }
        }
    }

    @ViewBuilder
    private var statusRows: some View {
        switch downloader.phase {
        case .installed:
            Label("已下载，\(KokoroCatalog.voice(sid: selectedSid).map { "当前用「\($0.name)」" } ?? "还没选音色，在下面挑一款")",
                  systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .downloading:
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: downloader.progress)
                Text("正在下载 \(percentText)（\(mbText(downloader.downloadedBytes)) / \(mbText(KokoroPack.totalSize))）\(downloader.currentFileName.isEmpty ? "" : " · \(downloader.currentFileName)")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .verifying:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("下载完成，正在校验文件完整性…")
            }
        case .paused:
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: downloader.progress)
                Text("已暂停，已下 \(percentText)（\(mbText(downloader.downloadedBytes)) / \(mbText(KokoroPack.totalSize))），继续下载不用重头来。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .failed(let message):
            Text(message)
                .font(.footnote)
                .foregroundStyle(.orange)
        case .idle:
            Label("还没下载。下载后有 50 款精选真人音色可选（女生 25 / 男生 25）。",
                  systemImage: "arrow.down.circle")
        }
    }

    @ViewBuilder
    private var downloadControls: some View {
        switch downloader.phase {
        case .idle:
            Button {
                downloader.start()
            } label: {
                Label("下载真人语音包（\(KokoroPack.totalSizeText)）", systemImage: "arrow.down.circle.fill")
            }
        case .downloading:
            Button("暂停下载") { downloader.pause() }
        case .paused, .failed:
            Button {
                downloader.start()
            } label: {
                Label("继续下载", systemImage: "arrow.down.circle.fill")
            }
            Button("放弃并清掉已下部分", role: .destructive) {
                downloader.cancelAndDelete()
            }
        case .verifying, .installed:
            EmptyView()
        }
    }

    private var percentText: String {
        String(format: "%.0f%%", downloader.progress * 100)
    }
    private func mbText(_ bytes: Int64) -> String {
        String(format: "%.0f MB", Double(bytes) / 1_000_000)
    }
}
