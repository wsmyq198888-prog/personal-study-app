import Foundation
import AVFoundation
import CryptoKit
import SherpaOnnx

// MARK: - Kokoro 真人语音包（按需下载）
// 运行时 sherpa-onnx v2.0.4 官方 SPM 静态库（自签友好，模型不打包进 IPA）。
// 模型 Kokoro v1.1-zh int8（103 音色：中文女声 55 / 中文男声 45 / 英文 3），
// 逐文件从 HuggingFace 官方仓库 csukuangfj/kokoro-int8-multi-lang-v1_1 下载，
// 默认走国内镜像 hf-mirror.com，可切换官方源或自填地址；断点续传 + SHA256 校验。
// 未下载 / 合成失败时完全走原有系统声音，不影响现有功能。

// MARK: 音色目录

struct KokoroVoice: Identifiable, Hashable {
    let sid: Int          // sherpa-onnx 说话人编号
    let code: String      // 官方代号，如 zf_003 / zm_011（仅作核对标注）
    let name: String      // 中文名，如「温柔女声 1」
    let detail: String    // 分类标注，如「温柔 · 青年感」
    let female: Bool
    var id: Int { sid }
}

enum KokoroCatalog {
    /// 精选 50：女生 25 + 男生 25，各组温柔优先排前（排序依据见文件尾注）。
    static let featuredFemale: [KokoroVoice] = featuredFemaleData.map {
        KokoroVoice(sid: $0.0, code: $0.1, name: $0.2, detail: $0.3, female: true)
    }
    static let featuredMale: [KokoroVoice] = featuredMaleData.map {
        KokoroVoice(sid: $0.0, code: $0.1, name: $0.2, detail: $0.3, female: false)
    }
    /// 更多：其余中文音色 + 3 个英文音色。
    static let moreFemale: [KokoroVoice] = moreFemaleData.map {
        KokoroVoice(sid: $0.0, code: $0.1, name: $0.2, detail: $0.3, female: true)
    }
    static let moreMale: [KokoroVoice] = moreMaleData.map {
        KokoroVoice(sid: $0.0, code: $0.1, name: $0.2, detail: $0.3, female: false)
    }
    static let english: [KokoroVoice] = [
        KokoroVoice(sid: 0, code: "af_maple", name: "英文女声 1", detail: "美式英文", female: true),
        KokoroVoice(sid: 1, code: "af_sol", name: "英文女声 2", detail: "美式英文", female: true),
        KokoroVoice(sid: 2, code: "bf_vale", name: "英文女声 3", detail: "英式英文", female: true),
    ]
    static var all: [KokoroVoice] {
        featuredFemale + featuredMale + moreFemale + moreMale + english
    }
    static func voice(sid: Int) -> KokoroVoice? { all.first { $0.sid == sid } }
}

// MARK: 模型文件清单（大小与 SHA256 实测于官方包 kokoro-int8-multi-lang-v1_1）

struct KokoroModelFile {
    let name: String
    let size: Int64
    let sha256: String
}

enum KokoroPack {
    static let files: [KokoroModelFile] = [
        KokoroModelFile(name: "model.int8.onnx", size: 114_203_914,
                        sha256: "05d793700b0b507f760c183c0e39bdd6a97b43d32fdc7bf7b54a5179f1b11222"),
        KokoroModelFile(name: "voices.bin", size: 53_790_720,
                        sha256: "e64a5a581d8c2a350d848f51c3121657cd83aa07ed6109172177345874a7244c"),
        KokoroModelFile(name: "lexicon-us-en.txt", size: 5_956_885,
                        sha256: "7daaab53a181be9885b853a8582bf1838186317e5dadacbcef9c426d6fa0da14"),
        KokoroModelFile(name: "lexicon-zh.txt", size: 2_120_131,
                        sha256: "fea060803db3e59193987f1a3436f56917bda09f3b3595b6588e46ae60cebf93"),
        KokoroModelFile(name: "phone-zh.fst", size: 88_630,
                        sha256: "1ac2b6fa56b1442320c4de7db08353bab8963a2b57f365eebcdd3a2d3562f8d7"),
        KokoroModelFile(name: "number-zh.fst", size: 64_482,
                        sha256: "743f402181fcfebf76cc2f0546b71fa26476e626fbe4e460fb7b4c3a7a8bd5bd"),
        KokoroModelFile(name: "date-zh.fst", size: 59_154,
                        sha256: "eb8aa079ae3cb81d8f4404992f39d61a0cb990947512b5b8d1e54d1f6980e718"),
        KokoroModelFile(name: "tokens.txt", size: 1_111,
                        sha256: "931ab2df2400cd65d580a22402024c2347ced8ae9ea300e545144b1aacc48e14"),
    ]
    static var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }
    static var totalSizeText: String {
        String(format: "约 %.0f MB", Double(totalSize) / 1_000_000)
    }

    /// 下载源（可配置）：默认国内镜像，官方源与自填地址可选。
    enum Source: String, CaseIterable, Identifiable {
        case mirror = "mirror"
        case official = "official"
        case custom = "custom"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .mirror: return "国内镜像（推荐）"
            case .official: return "官方源"
            case .custom: return "自填地址"
            }
        }
        var baseURL: String {
            switch self {
            case .mirror:
                return "https://hf-mirror.com/csukuangfj/kokoro-int8-multi-lang-v1_1/resolve/main"
            case .official:
                return "https://huggingface.co/csukuangfj/kokoro-int8-multi-lang-v1_1/resolve/main"
            case .custom:
                return UserDefaults.standard.string(forKey: AISettingsKeys.kokoroCustomBaseURL) ?? ""
            }
        }
    }

    static var currentSource: Source {
        let raw = UserDefaults.standard.string(forKey: AISettingsKeys.kokoroDownloadSource) ?? ""
        return Source(rawValue: raw) ?? .mirror
    }

    /// 模型目录：Application Support/KokoroVoicePack（不进备份、不打包）。
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("KokoroVoicePack", isDirectory: true)
    }
    static func fileURL(_ name: String) -> URL { directory.appendingPathComponent(name) }

    /// 已下载且大小对得上才算装好（哈希在下载完成时校验，启动只查大小求快）。
    static var isInstalled: Bool {
        files.allSatisfy { file in
            let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL(file.name).path)
            return (attrs?[.size] as? NSNumber)?.int64Value == file.size
        }
    }

    static var installedSize: Int64 {
        files.reduce(0) { sum, file in
            let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL(file.name).path)
            return sum + ((attrs?[.size] as? NSNumber)?.int64Value ?? 0)
        }
    }

    /// 当前是否选用真人语音包朗读（选了音色且包已下载）。
    static var isActive: Bool {
        selectedSid >= 0 && isInstalled
    }
    static var selectedSid: Int {
        UserDefaults.standard.object(forKey: AISettingsKeys.kokoroVoiceSid) as? Int ?? -1
    }
    static func select(sid: Int) {
        UserDefaults.standard.set(sid, forKey: AISettingsKeys.kokoroVoiceSid)
    }
    static func deselect() {
        UserDefaults.standard.set(-1, forKey: AISettingsKeys.kokoroVoiceSid)
    }
}

// MARK: 下载器（断点续传 / 暂停 / 取消 / 哈希校验）

@MainActor
final class KokoroPackDownloader: NSObject, ObservableObject {
    static let shared = KokoroPackDownloader()

    enum Phase: Equatable {
        case idle
        case downloading
        case paused
        case verifying
        case installed
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var downloadedBytes: Int64 = 0
    @Published private(set) var currentFileName: String = ""

    var progress: Double {
        guard KokoroPack.totalSize > 0 else { return 0 }
        return min(1, Double(downloadedBytes) / Double(KokoroPack.totalSize))
    }
    var isBusy: Bool { phase == .downloading || phase == .verifying }

    private var session: URLSession!
    private var task: URLSessionDownloadTask?
    private var fileIndex = 0
    private var completedBytes: Int64 = 0   // 已完成文件的总字节
    private var resumeData: Data?
    private var resumeFileName: String?
    private var pausedBytesFloor: Int64 = 0
    private var pauseGeneration = 0
    private var cancelRequested = false

    override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600
        config.waitsForConnectivity = true
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        if KokoroPack.isInstalled { phase = .installed }
        refreshDownloadedBytes()
    }

    /// 已在磁盘上的字节数（含未下完的 .part 临时文件），界面进度与续传都以它为准。
    func refreshDownloadedBytes() {
        var total: Int64 = 0
        for file in KokoroPack.files {
            let done = fileSize(KokoroPack.fileURL(file.name))
            if done == file.size {
                total += done
            } else {
                total += min(fileSize(partURL(file.name)), file.size)
            }
        }
        // 暂停保留的 resumeData 字节不在 .part 里，进度不能倒退显示
        if resumeData != nil || phase == .paused { total = max(total, pausedBytesFloor) }
        downloadedBytes = total
        // 审计修复：.failed 提示不能被刷新覆盖成 paused/idle（错误原因会消失）
        switch phase {
        case .downloading, .verifying, .failed(_):
            break
        case .idle, .paused, .installed:
            phase = KokoroPack.isInstalled ? .installed : (total > 0 ? .paused : .idle)
        }
    }

    private func partURL(_ name: String) -> URL {
        KokoroPack.directory.appendingPathComponent(name + ".part")
    }
    private func fileSize(_ url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    func start() {
        guard !isBusy else { return }
        let base = KokoroPack.currentSource.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, URL(string: base) != nil else {
            phase = .failed("下载地址为空或不对，请检查自填地址。")
            return
        }
        try? FileManager.default.createDirectory(at: KokoroPack.directory, withIntermediateDirectories: true)
        cancelRequested = false
        pauseGeneration += 1   // 作废还没回来的暂停回调，防旧 resumeData 串台
        phase = .downloading
        fileIndex = 0
        completedBytes = 0
        downloadNext(base: base)
    }

    private func downloadNext(base: String) {
        // 跳过已下好且大小正确的文件（断点续传的核心：只补缺的）
        while fileIndex < KokoroPack.files.count {
            let file = KokoroPack.files[fileIndex]
            if fileSize(KokoroPack.fileURL(file.name)) == file.size {
                completedBytes += file.size
                fileIndex += 1
            } else {
                break
            }
        }
        guard fileIndex < KokoroPack.files.count else {
            verifyAll()
            return
        }
        let file = KokoroPack.files[fileIndex]
        currentFileName = file.name
        let urlString = base.hasSuffix("/") ? base + file.name : base + "/" + file.name
        guard let url = URL(string: urlString) else {
            phase = .failed("下载地址不对：\(urlString)")
            return
        }
        // 审计修复：暂停保留的 resumeData 优先（当前文件已下字节真保留）；
        // 没有就带 Range 从 .part 续传；服务器不支持续传时自动整文件重下
        let newTask: URLSessionDownloadTask
        if let resumeData, resumeFileName == file.name {
            newTask = session.downloadTask(withResumeData: resumeData)
            self.resumeData = nil
            resumeFileName = nil
            pausedBytesFloor = 0
        } else {
            // resumeData 与当前文件对不上（已下完/换文件）即作废，防进度虚高
            resumeData = nil
            resumeFileName = nil
            pausedBytesFloor = 0
            var request = URLRequest(url: url)
            let partSize = fileSize(partURL(file.name))
            if partSize > 0, partSize < file.size {
                request.setValue("bytes=\(partSize)-", forHTTPHeaderField: "Range")
            }
            newTask = session.downloadTask(with: request)
        }
        newTask.taskDescription = file.name
        task = newTask
        newTask.resume()
    }

    func pause() {
        guard phase == .downloading else { return }
        // 审计修复：普通 cancel() 会丢弃当前文件已下字节（.part 只在下完时才写，
        // 首个文件 114MB 暂停即全丢）。改用 cancel(byProducingResumeData:)
        // 让系统保留已下部分，继续时 downloadTask(withResumeData:) 真续传。
        pauseGeneration += 1
        let generation = pauseGeneration
        let fileName = currentFileName
        pausedBytesFloor = downloadedBytes
        phase = .paused
        if let task {
            task.cancel(byProducingResumeData: { [weak self] data in
                Task { @MainActor [weak self] in
                    guard let self, self.pauseGeneration == generation else { return }
                    self.resumeData = data
                    self.resumeFileName = data == nil ? nil : fileName
                    if data == nil { self.pausedBytesFloor = 0 }
                    self.refreshDownloadedBytes()
                }
            })
        }
        task = nil
        refreshDownloadedBytes()
    }

    func cancelAndDelete() {
        cancelRequested = true
        pauseGeneration += 1
        resumeData = nil
        resumeFileName = nil
        pausedBytesFloor = 0
        task?.cancel()
        task = nil
        KokoroEngine.shared.unload()
        try? FileManager.default.removeItem(at: KokoroPack.directory)
        downloadedBytes = 0
        currentFileName = ""
        phase = .idle
    }

    private func verifyAll() {
        phase = .verifying
        currentFileName = "校验完整性"
        Task.detached(priority: .userInitiated) {
            var badFile: String?
            for file in KokoroPack.files {
                let url = KokoroPack.fileURL(file.name)
                guard Self.sha256(of: url) == file.sha256 else {
                    badFile = file.name
                    break
                }
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if let badFile {
                    // 校验不过删掉坏文件，下次只重下这一个
                    try? FileManager.default.removeItem(at: KokoroPack.fileURL(badFile))
                    self.phase = .failed("文件 \(badFile) 校验没通过，已删掉。点继续下载只补这一个。")
                } else {
                    self.phase = .installed
                    self.currentFileName = ""
                    // 首次下载完成自动选「温柔女声 1」，立刻能用；不喜欢再换
                    if KokoroPack.selectedSid < 0 {
                        KokoroPack.select(sid: KokoroCatalog.featuredFemale[0].sid)
                    }
                    KokoroEngine.shared.preload()
                }
                self.refreshDownloadedBytes()
            }
        }
    }

    nonisolated static func sha256(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = handle.readData(ofLength: 1 << 20)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension KokoroPackDownloader: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        Task { @MainActor [weak self] in
            guard let self, self.phase == .downloading else { return }
            let file = KokoroPack.files[self.fileIndex]
            let partSize = self.fileSize(self.partURL(file.name))
            self.downloadedBytes = self.completedBytes + min(partSize + totalBytesWritten, file.size)
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // location 是临时文件，回调返回即失效，必须在这里同步搬走
        let name = downloadTask.taskDescription ?? ""
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let fm = FileManager.default
        try? fm.createDirectory(at: KokoroPack.directory, withIntermediateDirectories: true)
        let part = KokoroPack.directory.appendingPathComponent(name + ".part")
        let dest = KokoroPack.fileURL(name)
        var moveError: String?
        do {
            // 审计修复：按大小+Content-Range 判定拼法，不只看 206。
            // resumeData 续传下完的是整文件（大小=expected）必须覆盖不能拼接；
            // Range 续传的片段必须核对起始偏移与 .part 长度一致才可拼接，
            // 偏移对不上说明 .part 已不可信，清掉该文件重下（最终还有 SHA256 兜底）。
            let expected = KokoroPack.files.first { $0.name == name }?.size ?? 0
            let locationSize = ((try? fm.attributesOfItem(atPath: location.path))?[.size] as? NSNumber)?.int64Value ?? 0
            let partSize = ((try? fm.attributesOfItem(atPath: part.path))?[.size] as? NSNumber)?.int64Value ?? 0
            var rangeStart: Int64?
            if let contentRange = (downloadTask.response as? HTTPURLResponse)?
                .value(forHTTPHeaderField: "Content-Range"),
               let dash = contentRange.firstIndex(of: "-") {
                let digits = contentRange[..<dash].filter { $0.isNumber }
                rangeStart = Int64(digits)
            }
            if locationSize == expected {
                // 整文件（200 全量 / resumeData 续传完成）：直接覆盖
                try? fm.removeItem(at: part)
                try fm.moveItem(at: location, to: part)
            } else if status == 206, partSize > 0, locationSize > 0,
                      partSize + locationSize <= expected {
                if rangeStart == partSize {
                    // Range 续传片段，偏移核对一致：拼到 .part 后面
                    let handle = try FileHandle(forWritingTo: part)
                    try handle.seekToEnd()
                    let data = try Data(contentsOf: location)
                    try handle.write(contentsOf: data)
                    try handle.close()
                } else {
                    try? fm.removeItem(at: part)
                    moveError = "服务器续传位置对不上，已清掉这个文件，点继续下载重新下它。"
                }
            } else if locationSize > 0, locationSize < expected {
                // 从头下的部分内容（206 起始 0 / 200 中断）：留作 .part 下次 Range 续
                try? fm.removeItem(at: part)
                try fm.moveItem(at: location, to: part)
            } else {
                try? fm.removeItem(at: part)
                moveError = "下载的文件大小不对，已清掉重下。"
            }
            if moveError == nil {
                let actual = (try? fm.attributesOfItem(atPath: part.path))?[.size] as? NSNumber
                if actual?.int64Value == expected {
                    try? fm.removeItem(at: dest)
                    try fm.moveItem(at: part, to: dest)
                } else if (actual?.int64Value ?? 0) > expected {
                    try? fm.removeItem(at: part)
                    moveError = "下载的文件大小不对，已清掉重下。"
                }
                // actual < expected：保留 .part，由完成回调走续传重试
            }
        } catch {
            moveError = "保存下载文件失败：\(error.localizedDescription)"
        }
        Task { @MainActor [weak self] in
            guard let self, !self.cancelRequested else { return }
            if let moveError {
                self.phase = .failed(moveError)
                self.refreshDownloadedBytes()
                return
            }
            let file = KokoroPack.files[self.fileIndex]
            if self.fileSize(KokoroPack.fileURL(file.name)) == file.size {
                self.completedBytes += file.size
                self.fileIndex += 1
                self.downloadedBytes = self.completedBytes
                let base = KokoroPack.currentSource.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                self.downloadNext(base: base)
            } else {
                // 没下满（连接中断等）：保留进度，提示继续
                self.phase = .failed("下载中断了，已下部分保留着。点继续下载接着下。")
                self.refreshDownloadedBytes()
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        // 主动暂停/取消的回调忽略；其余错误如实提示（.part 保留可续传）
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        // 网络中断时系统可能附带 resumeData，存下来点继续真续传，不重下当前文件
        let errorResumeData = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let failedFileName = task.taskDescription ?? ""
        Task { @MainActor [weak self] in
            guard let self, self.phase == .downloading, !self.cancelRequested else { return }
            if let errorResumeData, !failedFileName.isEmpty {
                self.resumeData = errorResumeData
                self.resumeFileName = failedFileName
                self.pausedBytesFloor = self.downloadedBytes
            }
            self.phase = .failed("下载失败：\(error.localizedDescription)。已下部分保留着，换个网络或下载源再继续。")
            self.refreshDownloadedBytes()
        }
    }
}

// MARK: 合成引擎 + 播放器

/// 一次合成的取消盒：打断时置位，合成回调立刻返回 0 停下。
final class KokoroCancelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

/// 回调上下文：把 C 回调的样本转交 Swift 闭包。
final class KokoroCallbackContext: @unchecked Sendable {
    let cancelBox: KokoroCancelBox
    let onSamples: ([Float]) -> Void
    init(cancelBox: KokoroCancelBox, onSamples: @escaping ([Float]) -> Void) {
        self.cancelBox = cancelBox
        self.onSamples = onSamples
    }
}

final class KokoroEngine: @unchecked Sendable {
    static let shared = KokoroEngine()
    private let queue = DispatchQueue(label: "sage.kokoro.synth", qos: .userInitiated)
    private let lock = NSLock()
    private var tts: SherpaOnnxOfflineTtsWrapper?
    private var loadFailed = false

    /// 后台预加载模型（下载完成/进通话时调用），首句不等加载。
    func preload() {
        queue.async { [weak self] in _ = self?.engine() }
    }

    func unload() {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.tts = nil
            self.loadFailed = false
            self.lock.unlock()
        }
    }

    private func engine() -> SherpaOnnxOfflineTtsWrapper? {
        lock.lock()
        defer { lock.unlock() }
        if let tts { return tts }
        if loadFailed { return nil }
        guard KokoroPack.isInstalled else { return nil }
        let dir = KokoroPack.directory.path
        let kokoro = sherpaOnnxOfflineTtsKokoroModelConfig(
            model: dir + "/model.int8.onnx",
            voices: dir + "/voices.bin",
            tokens: dir + "/tokens.txt",
            lexicon: dir + "/lexicon-us-en.txt," + dir + "/lexicon-zh.txt"
        )
        let modelConfig = sherpaOnnxOfflineTtsModelConfig(kokoro: kokoro, numThreads: 2, debug: 0)
        // 数字/日期/电话读法靠这三个 FST；不带的话数字会被直接跳过（本地实测）
        var config = sherpaOnnxOfflineTtsConfig(
            model: modelConfig,
            ruleFsts: dir + "/date-zh.fst," + dir + "/number-zh.fst," + dir + "/phone-zh.fst",
            maxNumSentences: 1,
            silenceScale: 0.2
        )
        let wrapper = SherpaOnnxOfflineTtsWrapper(config: &config)
        guard wrapper.numSpeakers > 0 else {
            loadFailed = true
            return nil
        }
        tts = wrapper
        return wrapper
    }

    /// 合成一段文字，样本分片回调（整段连读、首片即出声）。
    /// onDone(success)：success=false 表示合成失败（调用方回退系统声音）。
    func synthesize(text: String, sid: Int, speed: Float, cancelBox: KokoroCancelBox,
                    onSamples: @escaping ([Float]) -> Void,
                    onDone: @escaping (Bool) -> Void) {
        queue.async { [weak self] in
            guard let self, let tts = self.engine() else {
                DispatchQueue.main.async { onDone(false) }
                return
            }
            if cancelBox.isCancelled {
                DispatchQueue.main.async { onDone(true) }
                return
            }
            var gotSamples = false
            let context = KokoroCallbackContext(cancelBox: cancelBox) { samples in
                gotSamples = true
                onSamples(samples)
            }
            let arg = Unmanaged.passRetained(context).toOpaque()
            let callback: TtsProgressCallbackWithArg = { samples, n, _, rawArg in
                guard let rawArg else { return 0 }
                let ctx = Unmanaged<KokoroCallbackContext>.fromOpaque(rawArg).takeUnretainedValue()
                if ctx.cancelBox.isCancelled { return 0 }
                if let samples, n > 0 {
                    ctx.onSamples(Array(UnsafeBufferPointer(start: samples, count: Int(n))))
                }
                return 1
            }
            var genConfig = SherpaOnnxGenerationConfigSwift()
            genConfig.sid = sid
            genConfig.speed = speed
            genConfig.silenceScale = 0.2
            let audio = tts.generateWithConfig(text: text, config: genConfig, callback: callback, arg: arg)
            Unmanaged<KokoroCallbackContext>.fromOpaque(arg).release()
            let success = cancelBox.isCancelled || gotSamples || audio.n > 0
            DispatchQueue.main.async { onDone(success) }
        }
    }
}

/// 真人包播放器：AVAudioEngine + PlayerNode，样本分片排队无缝连读，打断立刻停。
@MainActor
final class KokoroSpeaker {
    static let shared = KokoroSpeaker()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var attached = false
    private var generation = 0
    private var cancelBoxes: [KokoroCancelBox] = []

    private func ensureEngine() -> Bool {
        if !attached {
            engine.attach(player)
            let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000,
                                       channels: 1, interleaved: false)!
            engine.connect(player, to: engine.mainMixerNode, format: format)
            attached = true
        }
        if !engine.isRunning {
            engine.prepare()
            do { try engine.start() } catch { return false }
        }
        return true
    }

    /// 朗读一段（多段排队连读，互不打断）。onBufferPlayed 每片播完回调；
    /// onSynthDone(success) 合成结束回调。stop 后旧回调自动失效。
    func speak(text: String, sid: Int, speed: Float,
               onBufferScheduled: @escaping () -> Void,
               onBufferPlayed: @escaping () -> Void,
               onSynthDone: @escaping (Bool) -> Void) {
        let gen = generation
        let cancelBox = KokoroCancelBox()
        cancelBoxes.append(cancelBox)
        guard ensureEngine() else {
            onSynthDone(false)
            return
        }
        if !player.isPlaying { player.play() }
        KokoroEngine.shared.synthesize(text: text, sid: sid, speed: speed, cancelBox: cancelBox) { [weak self] samples in
            DispatchQueue.main.async {
                guard let self, self.generation == gen, !cancelBox.isCancelled else { return }
                onBufferScheduled()
                self.schedule(samples: samples, gen: gen, onPlayed: onBufferPlayed)
            }
        } onDone: { [weak self] success in
            guard let self, self.generation == gen else { return }
            onSynthDone(success)
        }
    }

    private func schedule(samples: [Float], gen: Int, onPlayed: @escaping () -> Void) {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000,
                                   channels: 1, interleaved: false)!
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        // 模型输出偏轻（本地实测峰值约 0.4），放大 1.6 倍并限幅，和系统声音音量接近
        for i in samples.indices {
            channel[i] = max(-0.98, min(0.98, samples[i] * 1.6))
        }
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                onPlayed()
            }
        }
        if !player.isPlaying { player.play() }
    }

    /// 立刻停：取消合成 + 清空已排队样本（打断/挂断/换声音都走这里）。
    func stop() {
        generation += 1
        cancelBoxes.forEach { $0.cancel() }
        cancelBoxes.removeAll()
        player.stop()
    }

    func pause() { player.pause() }
    func resume() {
        if ensureEngine(), !player.isPlaying { player.play() }
    }

    var isPlaying: Bool { player.isPlaying }
}

// MARK: 音色目录数据
// 来源：sherpa-onnx 官方 Kokoro v1.1-zh 音色表（zf 中文女声 sid 3-57 共 55、
// zm 中文男声 sid 58-102 共 45、af/bf 英文 sid 0-2），性别与代号以官方表为准。
// 官方不公布温柔/年龄风格；精选与排序由本地实测生成：103 个音色同句合成后
// 测音高、音高起伏、音量起伏、语速，柔和度高者排前（温柔/柔和优先），
// 音高高于同性别中位标「青年感」、低于标「成熟感」。估算仅供挑选，以试听为准。

private let featuredFemaleData: [(Int, String, String, String)] = [
    (26, "zf_042", "温柔女声 1", "温柔 · 青年感"),
    (12, "zf_018", "温柔女声 2", "温柔 · 青年感"),
    (28, "zf_044", "温柔女声 3", "温柔 · 成熟感"),
    (23, "zf_038", "温柔女声 4", "温柔 · 青年感"),
    (39, "zf_072", "温柔女声 5", "温柔 · 青年感"),
    (54, "zf_092", "柔和女声 1", "柔和 · 青年感"),
    (11, "zf_017", "柔和女声 2", "柔和 · 青年感"),
    (42, "zf_075", "柔和女声 3", "柔和 · 青年感"),
    (27, "zf_043", "柔和女声 4", "柔和 · 青年感"),
    (24, "zf_039", "柔和女声 5", "柔和 · 成熟感"),
    (31, "zf_048", "成熟女声 1", "自然 · 成熟感"),
    (52, "zf_088", "青年女声 1", "自然 · 青年感"),
    (4, "zf_002", "成熟女声 2", "自然 · 成熟感"),
    (48, "zf_084", "青年女声 2", "自然 · 青年感"),
    (50, "zf_086", "青年女声 3", "自然 · 青年感"),
    (55, "zf_093", "青年女声 4", "自然 · 青年感"),
    (22, "zf_036", "成熟女声 3", "自然 · 成熟感"),
    (37, "zf_070", "青年女声 5", "自然 · 青年感"),
    (15, "zf_022", "成熟女声 4", "自然 · 成熟感"),
    (43, "zf_076", "青年女声 6", "自然 · 青年感"),
    (3, "zf_001", "青年女声 7", "自然 · 青年感"),
    (21, "zf_032", "成熟女声 5", "自然 · 成熟感"),
    (16, "zf_023", "成熟女声 6", "自然 · 成熟感"),
    (44, "zf_077", "青年女声 8", "自然 · 青年感"),
    (6, "zf_004", "成熟女声 7", "自然 · 成熟感"),
]
private let moreFemaleData: [(Int, String, String, String)] = [
    (45, "zf_078", "成熟女声 8", "自然 · 成熟感"),
    (30, "zf_047", "成熟女声 9", "自然 · 成熟感"),
    (35, "zf_060", "青年女声 9", "自然 · 青年感"),
    (47, "zf_083", "青年女声 10", "自然 · 青年感"),
    (41, "zf_074", "青年女声 11", "自然 · 青年感"),
    (14, "zf_021", "青年女声 12", "自然 · 青年感"),
    (46, "zf_079", "成熟女声 10", "自然 · 成熟感"),
    (36, "zf_067", "青年女声 13", "自然 · 青年感"),
    (33, "zf_051", "成熟女声 11", "自然 · 成熟感"),
    (7, "zf_005", "成熟女声 12", "自然 · 成熟感"),
    (56, "zf_094", "成熟女声 13", "自然 · 成熟感"),
    (51, "zf_087", "青年女声 14", "自然 · 青年感"),
    (34, "zf_059", "成熟女声 14", "自然 · 成熟感"),
    (32, "zf_049", "青年女声 15", "自然 · 青年感"),
    (57, "zf_099", "成熟女声 15", "自然 · 成熟感"),
    (40, "zf_073", "青年女声 16", "自然 · 青年感"),
    (9, "zf_007", "成熟女声 16", "自然 · 成熟感"),
    (13, "zf_019", "成熟女声 17", "自然 · 成熟感"),
    (17, "zf_024", "成熟女声 18", "自然 · 成熟感"),
    (25, "zf_040", "成熟女声 19", "自然 · 成熟感"),
    (29, "zf_046", "成熟女声 20", "自然 · 成熟感"),
    (49, "zf_085", "青年女声 17", "自然 · 青年感"),
    (20, "zf_028", "青年女声 18", "自然 · 青年感"),
    (5, "zf_003", "成熟女声 21", "自然 · 成熟感"),
    (18, "zf_026", "成熟女声 22", "自然 · 成熟感"),
    (38, "zf_071", "青年女声 19", "自然 · 青年感"),
    (8, "zf_006", "成熟女声 23", "自然 · 成熟感"),
    (53, "zf_090", "青年女声 20", "自然 · 青年感"),
    (10, "zf_008", "成熟女声 24", "自然 · 成熟感"),
    (19, "zf_027", "成熟女声 25", "自然 · 成熟感"),
]
private let featuredMaleData: [(Int, String, String, String)] = [
    (94, "zm_081", "温柔男声 1", "温柔 · 青年感"),
    (66, "zm_020", "温柔男声 2", "温柔 · 青年感"),
    (100, "zm_097", "温柔男声 3", "温柔 · 成熟感"),
    (93, "zm_080", "温柔男声 4", "温柔 · 成熟感"),
    (89, "zm_065", "温柔男声 5", "温柔 · 青年感"),
    (92, "zm_069", "柔和男声 1", "柔和 · 青年感"),
    (102, "zm_100", "柔和男声 2", "柔和 · 青年感"),
    (75, "zm_041", "柔和男声 3", "柔和 · 青年感"),
    (98, "zm_095", "柔和男声 4", "柔和 · 青年感"),
    (80, "zm_054", "柔和男声 5", "柔和 · 青年感"),
    (78, "zm_052", "青年男声 1", "自然 · 青年感"),
    (60, "zm_011", "成熟男声 1", "自然 · 成熟感"),
    (101, "zm_098", "成熟男声 2", "自然 · 成熟感"),
    (79, "zm_053", "成熟男声 3", "自然 · 成熟感"),
    (90, "zm_066", "成熟男声 4", "自然 · 成熟感"),
    (86, "zm_062", "青年男声 2", "自然 · 青年感"),
    (58, "zm_009", "成熟男声 5", "自然 · 成熟感"),
    (96, "zm_089", "青年男声 3", "自然 · 青年感"),
    (91, "zm_068", "青年男声 4", "自然 · 青年感"),
    (81, "zm_055", "成熟男声 6", "自然 · 成熟感"),
    (99, "zm_096", "青年男声 5", "自然 · 青年感"),
    (61, "zm_012", "青年男声 6", "自然 · 青年感"),
    (97, "zm_091", "青年男声 7", "自然 · 青年感"),
    (71, "zm_033", "成熟男声 7", "自然 · 成熟感"),
    (72, "zm_034", "成熟男声 8", "自然 · 成熟感"),
]
private let moreMaleData: [(Int, String, String, String)] = [
    (95, "zm_082", "成熟男声 9", "自然 · 成熟感"),
    (73, "zm_035", "成熟男声 10", "自然 · 成熟感"),
    (68, "zm_029", "成熟男声 11", "自然 · 成熟感"),
    (76, "zm_045", "青年男声 8", "自然 · 青年感"),
    (83, "zm_057", "成熟男声 12", "自然 · 成熟感"),
    (84, "zm_058", "青年男声 9", "自然 · 青年感"),
    (62, "zm_013", "成熟男声 13", "自然 · 成熟感"),
    (87, "zm_063", "青年男声 10", "自然 · 青年感"),
    (77, "zm_050", "青年男声 11", "自然 · 青年感"),
    (63, "zm_014", "成熟男声 14", "自然 · 成熟感"),
    (82, "zm_056", "青年男声 12", "自然 · 青年感"),
    (64, "zm_015", "成熟男声 15", "自然 · 成熟感"),
    (85, "zm_061", "青年男声 13", "自然 · 青年感"),
    (88, "zm_064", "成熟男声 16", "自然 · 成熟感"),
    (65, "zm_016", "青年男声 14", "自然 · 青年感"),
    (74, "zm_037", "成熟男声 17", "自然 · 成熟感"),
    (70, "zm_031", "成熟男声 18", "自然 · 成熟感"),
    (69, "zm_030", "成熟男声 19", "自然 · 成熟感"),
    (67, "zm_025", "成熟男声 20", "自然 · 成熟感"),
    (59, "zm_010", "青年男声 15", "自然 · 青年感"),
]
