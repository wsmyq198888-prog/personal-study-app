// PersonalStudyApp/Services/OnDeviceEmbedding.swift
// 端侧语义检索（v1.1.2）：Apple NaturalLanguage 本机句向量 + GRDB BLOB 存储。
//
// 模型选择（已核实 Apple 文档/WWDC23）：
// - 首选 NLContextualEmbedding(language: .simplifiedChinese)：iOS 17+，
//   CJK 多语言 BERT 模型覆盖中文；模型资产可能需要系统下载，
//   必须先 requestAssets 确认 hasAvailableAssets 才能 load/推理。
// - 资产不可用（离线未下载等）时降级 NLEmbedding.sentenceEmbedding
//   (for: .simplifiedChinese)：iOS 14+ 静态句向量，系统自带、无需下载。
// - 两者都不可用时后端为 .unavailable，检索层降级纯 FTS5 并在界面说明，
//   不出现静默死入口。
// 不同模型的向量不可混比：每条向量记录 modelId，检索只比当前模型，
// 模型切换后旧向量在下一次建索引时自动重算替换。
import Foundation
import NaturalLanguage
import GRDB
import CryptoKit
import Combine

enum EmbeddingBackend: Equatable {
    case contextual   // NLContextualEmbedding（iOS 17 CJK 模型）
    case sentence     // NLEmbedding 简体中文静态句向量
    case unavailable

    var displayName: String {
        switch self {
        case .contextual: return "系统上下文模型（中文）"
        case .sentence: return "系统句向量模型（简体中文）"
        case .unavailable: return "本机语义模型不可用"
        }
    }
}

/// 线程安全的端侧向量引擎。NaturalLanguage 对象非线程安全，
/// 全部推理在锁内串行执行；单用户数据量下足够。
final class OnDeviceEmbeddingEngine: @unchecked Sendable {
    static let shared = OnDeviceEmbeddingEngine()

    private let lock = NSLock()
    private var contextual: NLContextualEmbedding?
    private var contextualLoaded = false
    private var sentence: NLEmbedding?
    private var sentenceProbed = false
    private(set) var backend: EmbeddingBackend = .unavailable
    private(set) var modelId: String = ""

    private init() {}

    /// 准备模型：优先上下文模型（资产需下载时等待至多 timeoutSeconds），
    /// 不可用则降级静态句向量。重复调用直接返回已就绪后端。
    func prepare(timeoutSeconds: Double) async -> EmbeddingBackend {
        lock.lock()
        let ready = backend
        lock.unlock()
        if ready != .unavailable { return ready }

        if let model = NLContextualEmbedding(language: .simplifiedChinese) {
            var assetsReady = model.hasAvailableAssets
            if !assetsReady {
                assetsReady = await Self.requestAssets(model, timeoutSeconds: timeoutSeconds)
            }
            if assetsReady {
                lock.lock()
                do {
                    if !contextualLoaded {
                        try model.load()
                        contextualLoaded = true
                    }
                    contextual = model
                    backend = .contextual
                    modelId = "nlctx-\(model.modelIdentifier)-r\(model.revision)"
                    let result = backend
                    lock.unlock()
                    return result
                } catch {
                    lock.unlock()
                    // load 失败继续降级静态句向量，不让入口死掉
                }
            }
        }

        lock.lock()
        if !sentenceProbed {
            sentence = NLEmbedding.sentenceEmbedding(for: .simplifiedChinese)
            sentenceProbed = true
        }
        if sentence != nil {
            backend = .sentence
            modelId = "nlsent-zh-Hans"
        } else {
            backend = .unavailable
            modelId = ""
        }
        let result = backend
        lock.unlock()
        return result
    }

    private static func requestAssets(_ model: NLContextualEmbedding, timeoutSeconds: Double) async -> Bool {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce()
            model.requestAssets { _, _ in
                // 不依赖 AssetsResult 具体枚举，以资产是否真在设备上为准
                once.resume(continuation, with: model.hasAvailableAssets)
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds) {
                once.resume(continuation, with: model.hasAvailableAssets)
            }
        }
    }

    /// 文本 -> L2 归一化向量；模型未就绪/文本为空/推理失败返回 nil。
    func embed(_ text: String) -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }

        switch backend {
        case .contextual:
            guard let model = contextual else { return nil }
            do {
                let result = try model.embeddingResult(for: trimmed, language: .simplifiedChinese)
                var sum = [Double](repeating: 0, count: model.dimension)
                var count = 0
                result.enumerateTokenVectors(in: trimmed.startIndex..<trimmed.endIndex) { vector, _ in
                    if vector.count == sum.count {
                        for i in sum.indices { sum[i] += vector[i] }
                        count += 1
                    }
                    return true
                }
                guard count > 0 else { return nil }
                return Self.normalized(sum.map { Float($0 / Double(count)) })
            } catch {
                return nil
            }
        case .sentence:
            // 静态句向量对长文本支持有限，取前段代表整块（关键词路仍覆盖全文）
            guard let model = sentence,
                  let vector = model.vector(for: String(trimmed.prefix(240))) else { return nil }
            return Self.normalized(vector.map { Float($0) })
        case .unavailable:
            return nil
        }
    }

    static func normalized(_ vector: [Float]) -> [Float]? {
        var norm: Float = 0
        for v in vector { norm += v * v }
        norm = norm.squareRoot()
        guard norm > 0, norm.isFinite else { return nil }
        return vector.map { $0 / norm }
    }

    /// 两向量均已归一化时余弦 = 点积；维度不一致返回 nil（防混比）。
    static func cosine(_ a: [Float], _ b: [Float]) -> Double? {
        guard a.count == b.count, !a.isEmpty else { return nil }
        var dot: Float = 0
        for i in a.indices { dot += a[i] * b[i] }
        guard dot.isFinite else { return nil }
        return Double(max(-1, min(1, dot)))
    }

    static func blob(from vector: [Float]) -> Data {
        vector.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func vector(from blob: Data) -> [Float]? {
        guard blob.count >= 4, blob.count % 4 == 0 else { return nil }
        let count = blob.count / 4
        var vector = [Float](repeating: 0, count: count)
        _ = vector.withUnsafeMutableBytes { blob.copyBytes(to: $0) }
        return vector
    }

    static func textHash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 按段落/句读切块：每块 <= maxLength 字，块间保留 overlap 字上下文，
    /// 避免知识点被切在块边界丢失。中文 BERT 序列上限 512 token，
    /// 360 字一块留足余量。
    static func chunks(of text: String, maxLength: Int = 360, overlap: Int = 60) -> [String] {
        let cleaned = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        if cleaned.count <= maxLength { return [cleaned] }

        let chars = Array(cleaned)
        var result: [String] = []
        var start = 0
        while start < chars.count {
            var end = min(start + maxLength, chars.count)
            if end < chars.count {
                // 优先在后 1/3 区间找句读/换行断开
                let floor = start + maxLength * 2 / 3
                var cut = end
                while cut > floor {
                    let c = chars[cut - 1]
                    if c == "。" || c == "；" || c == "\n" || c == "！" || c == "？" {
                        break
                    }
                    cut -= 1
                }
                if cut > floor { end = cut }
            }
            let piece = String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { result.append(piece) }
            if end >= chars.count { break }
            start = max(start + 1, end - overlap)
        }
        return result
    }
}

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false
    func resume(_ continuation: CheckedContinuation<Bool, Never>, with value: Bool) {
        lock.lock()
        let shouldResume = !resumed
        resumed = true
        lock.unlock()
        if shouldResume { continuation.resume(returning: value) }
    }
}

// MARK: - 增量建索引

struct EmbeddingSource {
    let kind: String      // "page" / "mistake"
    let sourceId: String
    let text: String
}

/// 后台低优先级增量索引：启动/数据变更/打开检索页时对账，
/// 只重算新增或文本变化（hash 不同）或模型切换的分块，
/// 删除已不存在来源的孤儿向量。进度可见、可取消，不卡 UI。
@MainActor
final class EmbeddingIndexer: ObservableObject {
    static let shared = EmbeddingIndexer()

    @Published private(set) var isIndexing = false
    @Published private(set) var progressDone = 0
    @Published private(set) var progressTotal = 0
    @Published private(set) var statusText = "端侧语义索引尚未建立"

    private var workTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var needsRerun = false
    private weak var database: AppDatabase?

    private init() {}

    /// 防抖调度：导入/连续编辑产生多次数据变更时只跑一轮。
    func schedule(database: AppDatabase, delaySeconds: Double = 2) {
        self.database = database
        if isIndexing {
            needsRerun = true
            return
        }
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            if delaySeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            }
            guard !Task.isCancelled, let self, let db = self.database else { return }
            self.start(database: db)
        }
    }

    func startNow(database: AppDatabase) {
        self.database = database
        debounceTask?.cancel()
        if isIndexing {
            needsRerun = true
            return
        }
        start(database: database)
    }

    func cancel() {
        workTask?.cancel()
        workTask = nil
        isIndexing = false
        needsRerun = false
        statusText = "已取消建索引，下次打开检索或数据变更时自动继续"
    }

    private func start(database: AppDatabase) {
        isIndexing = true
        progressDone = 0
        progressTotal = 0
        statusText = "正在准备本机语义模型…"
        workTask = Task.detached(priority: .utility) { [weak self] in
            await Self.reconcile(database: database, indexer: self)
        }
    }

    fileprivate func updateProgress(done: Int, total: Int, status: String? = nil) {
        progressDone = done
        progressTotal = total
        if let status { statusText = status }
    }

    fileprivate func finish(status: String) {
        isIndexing = false
        workTask = nil
        statusText = status
        if needsRerun, let db = database {
            needsRerun = false
            schedule(database: db, delaySeconds: 1)
        }
    }

    private static func reconcile(database: AppDatabase, indexer: EmbeddingIndexer?) async {
        guard let writer = database.dbWriter else {
            await indexer?.finish(status: "数据库不可用，端侧语义暂不能建索引（关键词检索不受影响）")
            return
        }
        let engine = OnDeviceEmbeddingEngine.shared
        // 建索引可多等资产下载；超时仍不可用则降级静态句向量
        let backend = await engine.prepare(timeoutSeconds: 30)
        guard backend != .unavailable else {
            await indexer?.finish(status: "本机语义模型不可用，已降级为全文关键词检索")
            return
        }
        let modelId = engine.modelId

        // 收集全部来源文本
        var sources: [EmbeddingSource] = []
        do {
            try await writer.read { db in
                let pageRows = try Row.fetchAll(db, sql: """
                    SELECT p.id AS id, p.ocrText AS ocr, p.correctedText AS corrected,
                           p.latexText AS latex, m.title AS title, m.chapter AS chapter,
                           m.subjectRaw AS subject
                    FROM material_pages p JOIN materials m ON m.id = p.materialId
                    """)
                for row in pageRows {
                    let corrected: String = row["corrected"] ?? ""
                    let ocr: String = row["ocr"] ?? ""
                    let body = corrected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ocr : corrected
                    let parts = [row["subject"] as String? ?? "", row["title"] as String? ?? "",
                                 row["chapter"] as String? ?? "", body, row["latex"] as String? ?? ""]
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    let text = parts.joined(separator: "\n")
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        sources.append(EmbeddingSource(kind: "page", sourceId: row["id"] ?? "", text: text))
                    }
                }
                let mistakeRows = try Row.fetchAll(db, sql: """
                    SELECT id, subjectRaw, chapter, questionText, questionLatex,
                           explanationText, reflection, correctAnswer, knowledgePointsJSON, tagsJSON
                    FROM mistakes
                    """)
                for row in mistakeRows {
                    let parts = [row["subjectRaw"] as String? ?? "", row["chapter"] as String? ?? "",
                                 row["knowledgePointsJSON"] as String? ?? "",
                                 row["questionText"] as String? ?? "",
                                 row["questionLatex"] as String? ?? "",
                                 row["explanationText"] as String? ?? "",
                                 row["reflection"] as String? ?? "",
                                 row["correctAnswer"] as String? ?? "",
                                 row["tagsJSON"] as String? ?? ""]
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    let text = parts.joined(separator: "\n")
                    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        sources.append(EmbeddingSource(kind: "mistake", sourceId: row["id"] ?? "", text: text))
                    }
                }
            }
        } catch {
            await indexer?.finish(status: "读取资料失败，端侧语义索引未更新（关键词检索不受影响）")
            return
        }

        // 期望分块
        struct Desired {
            let key: String
            let kind: String
            let sourceId: String
            let chunkIndex: Int
            let text: String
            let hash: String
        }
        var desired: [String: Desired] = [:]
        for source in sources where !source.sourceId.isEmpty {
            for (index, piece) in OnDeviceEmbeddingEngine.chunks(of: source.text).enumerated() {
                let key = "\(source.kind)|\(source.sourceId)|\(index)"
                desired[key] = Desired(key: key, kind: source.kind, sourceId: source.sourceId,
                                       chunkIndex: index, text: piece,
                                       hash: OnDeviceEmbeddingEngine.textHash(piece))
            }
        }

        // 已有分块
        var existing: [String: (hash: String, modelId: String)] = [:]
        do {
            try await writer.read { db in
                let rows = try Row.fetchAll(db, sql: """
                    SELECT sourceKind, sourceId, chunkIndex, textHash, modelId FROM embedding_chunks
                    """)
                for row in rows {
                    let key = "\(row["sourceKind"] as String? ?? "")|\(row["sourceId"] as String? ?? "")|\(row["chunkIndex"] as Int? ?? 0)"
                    existing[key] = (row["textHash"] ?? "", row["modelId"] ?? "")
                }
            }
        } catch {
            await indexer?.finish(status: "语义索引表不可用，已降级为全文关键词检索")
            return
        }

        let staleKeys = existing.keys.filter { key in
            guard let want = desired[key], let have = existing[key] else { return true }
            return have.hash != want.hash || have.modelId != modelId
        }
        let toEmbed = desired.values.filter { item in
            guard let have = existing[item.key] else { return true }
            return have.hash != item.hash || have.modelId != modelId
        }.sorted { $0.key < $1.key }

        if toEmbed.isEmpty && staleKeys.isEmpty {
            await indexer?.finish(status: "端侧语义索引已就绪（\(desired.count) 个分块 · \(backend.displayName) · 离线可用）")
            return
        }

        await indexer?.updateProgress(done: 0, total: toEmbed.count,
                                      status: "正在本机建立语义索引（不联网、不扣费）…")
        var done = 0
        var failed = 0
        // 先删过期/孤儿，再逐块算向量分批写入；取消时已写部分保留，下轮续算
        do {
            try await writer.write { db in
                for key in staleKeys {
                    let parts = key.split(separator: "|", maxSplits: 2).map(String.init)
                    guard parts.count == 3, let idx = Int(parts[2]) else { continue }
                    try db.execute(sql: """
                        DELETE FROM embedding_chunks
                        WHERE sourceKind = ? AND sourceId = ? AND chunkIndex = ?
                        """, arguments: [parts[0], parts[1], idx])
                }
            }
        } catch {
            await indexer?.finish(status: "清理旧语义索引失败，已降级为全文关键词检索")
            return
        }

        var batch: [(Desired, [Float])] = []
        func flush() {
            guard !batch.isEmpty else { return }
            let items = batch
            batch = []
            try? writer.write { db in
                for (item, vector) in items {
                    try db.execute(sql: """
                        INSERT OR REPLACE INTO embedding_chunks
                        (id, sourceKind, sourceId, chunkIndex, chunkText, textHash, modelId, dimension, vector, updatedAt)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """, arguments: [item.key, item.kind, item.sourceId, item.chunkIndex,
                                         item.text, item.hash, modelId, vector.count,
                                         OnDeviceEmbeddingEngine.blob(from: vector), Date()])
                }
            }
        }

        for item in toEmbed {
            if Task.isCancelled {
                flush()
                await indexer?.finish(status: "已取消建索引（已完成 \(done)/\(toEmbed.count)），下次自动继续")
                return
            }
            if let vector = engine.embed(item.text) {
                batch.append((item, vector))
                if batch.count >= 20 { flush() }
            } else {
                failed += 1
            }
            done += 1
            if done % 10 == 0 || done == toEmbed.count {
                await indexer?.updateProgress(done: done, total: toEmbed.count)
            }
        }
        flush()
        let failNote = failed > 0 ? "，\(failed) 块未能生成向量（仍可关键词命中）" : ""
        await indexer?.finish(status: "端侧语义索引已就绪（\(desired.count) 个分块 · \(backend.displayName) · 离线可用）\(failNote)")
    }
}
