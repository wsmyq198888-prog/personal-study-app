import Foundation
import UIKit
import Network

/// 公式/手写云端转写（整体提升第 4 件，v1.1.3）。
/// 走已有 B.AI 通道与 API 层：带图强制主模型、同图 hash 缓存不重复计费、
/// 月预算闸门、重试退避；失败不降级到轻量模型（轻量模型未必看得懂图），
/// 降级路径是保留本地 Apple Vision OCR 结果，界面上明说。
/// 提示词经 2026-12-19 小样本实测（程序绘制的印刷公式/手写模拟/图形题各 1 张，
/// gemini-3.5-flash，检查点 21/21，模糊段正确标【此处看不清】未编造；
/// 模拟图比真实手写干净，真实准确率待真机盲测，不夸大）。
struct VLMTranscribeResult {
    var text: String
    var usage: AIUsageInfo?
    var cached: Bool
}

enum VLMTranscribeService {
    /// 提示词版本进缓存键（contextId），改提示词时递增，旧缓存自动失效。
    static let promptVersionTag = "vlm-transcribe-v2"
    static let purpose = "vlm-transcribe"

    static let systemPrompt = """
    你是 Sage 的图片转写助手，只做转写，不解题、不讲解、不补全题目没有的内容。
    规则：
    1. 按原图从上到下、从左到右逐行转写，保留题号、小题号、选项（A/B/C/D）和分行结构。
    2. 所有公式、符号、化学式转成 LaTeX：行内公式用 $...$，独立成行的公式用 $$...$$。分式写 \\frac{}{}，根号写 \\sqrt{}，上下标写 ^{} 与 _{}，极限/积分/求和写 \\lim、\\int、\\sum 并带上下限，向量、希腊字母、集合符号用对应 LaTeX 命令。化学式下标同样用 _{}；元素符号和单位直接写字母，不要用 \\text{} 包裹；选项中的分式也写 \\frac{}{}。
    3. 严格区分印刷题干、学生笔迹、教师批注：学生手写推导以【学生笔迹】开头逐行照抄原意转成文字与 LaTeX，保留等号链和箭头；教师批注以【教师批注】开头单独成行；被划掉涂改掉的内容不转写。忠实还原，不得补写缺失条件。
    4. 图形（几何图、函数图像、电路图等）不逐笔描摹，在相应位置用一行【图：……】简述关键元素与图上标注（如顶点字母、边长数字、坐标轴刻度），图上没有标注的数值绝不编造。
    5. 任何看不清、被遮挡、模糊到无法确定的字或符号，一律写【此处看不清】（unknown）占位，绝不根据上下文猜测补全。
    6. 只输出转写正文，不要前言、不要解释、不要 Markdown 代码块围栏，行与行之间不要加空行。
    """

    static let userPrompt = "请转写这张图片的全部内容。"

    /// 单次花费粗估（积分）：按实测用量（输入约 1450 token 含图片、
    /// 输出约 800 token 含思考）套价格表；价格表外模型返回 nil 不瞎估。
    static func estimatedCostCredits(config: AIConfig) -> Int? {
        AIService.estimatedCostCredits(
            model: config.model,
            usage: AIUsageInfo(promptTokens: 1450, completionTokens: 800, estimated: true)
        )
    }

    /// 联网预检：明确无网才返回 false；判断不出（超时）放行，
    /// 真失败由请求错误提示兜底，避免误拦。
    static func isOnline() async -> Bool {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let lock = NSLock()
            var resumed = false
            func resumeOnce(_ value: Bool) {
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume {
                    monitor.pathUpdateHandler = nil
                    monitor.cancel()
                    continuation.resume(returning: value)
                }
            }
            monitor.pathUpdateHandler = { path in
                resumeOnce(path.status == .satisfied)
            }
            monitor.start(queue: DispatchQueue.global(qos: .utility))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.6) {
                resumeOnce(true)
            }
        }
    }

    static func transcribe(image: UIImage, database: AppDatabase) async throws -> VLMTranscribeResult {
        let config = AIConfig.load()
        guard config.isConfigured else { throw AIError.notConfigured }
        guard let imageData = compressedJPEGData(image) else {
            throw AIError.network("图片处理失败，请换一张图片再试")
        }
        let messages = [
            AIChatMessage(role: .system, text: systemPrompt),
            AIChatMessage(role: .user, text: userPrompt, imageData: imageData)
        ]
        var fullText = ""
        var usage: AIUsageInfo?
        var cached = false
        let stream = AIService.streamChat(
            config: config,
            messages: messages,
            purpose: purpose,
            contextId: promptVersionTag,
            useCache: true,
            database: database,
            maxTokens: 3000,
            requestTimeout: 120,
            forceStrongModel: true,
            temperature: 0,
            allowModelFallback: false
        )
        for try await event in stream {
            switch event {
            case .delta(let delta):
                fullText += delta
            case .finished(let finishedUsage, let finishedCached):
                usage = finishedUsage
                cached = finishedCached
            }
        }
        let cleaned = cleanTranscription(fullText)
        guard !cleaned.isEmpty else { throw AIError.emptyResponse }
        return VLMTranscribeResult(text: cleaned, usage: usage, cached: cached)
    }

    /// 防御性清理：万一模型套了代码块围栏或前后空行，剥掉再进校对框。
    static func cleanTranscription(_ raw: String) -> String {
        var lines = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n")
        if let first = lines.first, first.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeFirst()
        }
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 长边压到 1600、质量 0.85：公式小下标要看得清，又不让图片过大拖慢上传。
    /// 同一张图每次压出同一份数据，缓存的同图 hash 才能命中。
    private static func compressedJPEGData(_ image: UIImage) -> Data? {
        let maxSide: CGFloat = 1600
        let size = image.size
        guard size.width > 0, size.height > 0 else {
            return image.jpegData(compressionQuality: 0.85)
        }
        let longest = max(size.width, size.height)
        let scale = min(1, maxSide / longest)
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        let resized = renderer.image { context in
            UIColor.white.setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: newSize))
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }
}
