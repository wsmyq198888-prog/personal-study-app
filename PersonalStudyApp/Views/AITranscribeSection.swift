import SwiftUI
import UIKit

/// 「AI 识别公式与手写」入口（错题录入 / 资料校对共用）。
/// 与本地 OCR 并存：结果先预览对比，确认后才替换或追加，
/// 绝不静默覆盖用户已改的文字；未配置密钥 / 离线 / 失败都中文明说，
/// 并保留本地识别结果。
struct AITranscribeSection: View {
    let image: UIImage?
    /// 校对框当前文字（判断覆盖前是否需要确认；未改动的本地原文由调用方传空串）
    let existingText: String
    /// 本地 OCR 原文（有则可展开对比选用）
    let ocrText: String?
    /// 用 AI 结果替换校对框
    let onReplace: (String) -> Void
    /// 把 AI 结果追加到校对框现有文字之后
    let onAppend: (String) -> Void

    @EnvironmentObject private var database: AppDatabase

    @State private var isRunning = false
    @State private var resultText: String?
    @State private var resultNote: String?
    @State private var errorMessage: String?
    @State private var appliedNote: String?
    @State private var showOverwriteConfirm = false
    @State private var showOCRCompare = false

    private var config: AIConfig { AIConfig.load() }

    private var costCaption: String {
        if let cost = VLMTranscribeService.estimatedCostCredits(config: config) {
            return "公式转 LaTeX、手写逐行转写，看不清会标注不瞎猜。预计约 \(cost) 积分/次，同一张图识别过走缓存不重复花。"
        }
        return "公式转 LaTeX、手写逐行转写，看不清会标注不瞎猜。花费按所用模型计价，同一张图识别过走缓存不重复花。"
    }

    private var unclearCount: Int {
        guard let resultText else { return 0 }
        return resultText.components(separatedBy: "【此处看不清】").count - 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                runTranscribe()
            } label: {
                if isRunning {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("AI 正在识别公式与手写…")
                    }
                } else {
                    Label("AI 识别公式与手写", systemImage: "sparkles")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isRunning || image == nil)

            if image == nil {
                Text("先添加图片，才能用 AI 识别公式与手写。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Text(costCaption)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            if let resultText {
                resultCard(resultText)
            }

            if let appliedNote {
                Label(appliedNote, systemImage: "checkmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.green)
            }

            if let ocrText, !ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(showOCRCompare ? "收起本地识别原文" : "对比本地识别原文") {
                    showOCRCompare.toggle()
                }
                .font(.footnote)
                if showOCRCompare {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("本地识别（离线、免费，公式和手写容易错）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(ocrText)
                            .font(.footnote)
                            .textSelection(.enabled)
                        Button("用本地识别原文") {
                            applyReplace(ocrText)
                        }
                        .font(.footnote)
                        .buttonStyle(.bordered)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        Color(uiColor: .secondarySystemBackground),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
            }
        }
        .padding(.vertical, 4)
        // 换图/裁剪后旧转写结果作废，防把上一张图的结果用到新图上
        .onChange(of: image.map { ObjectIdentifier($0) }) { _, _ in
            resultText = nil
            resultNote = nil
            errorMessage = nil
            appliedNote = nil
        }
        .confirmationDialog(
            "覆盖现在的文字？",
            isPresented: $showOverwriteConfirm,
            titleVisibility: .visible
        ) {
            Button("覆盖，用 AI 结果", role: .destructive) {
                if let resultText { applyReplace(resultText) }
            }
            Button("不覆盖，追加到后面") {
                if let resultText { applyAppend(resultText) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("校对框里已经有文字了。用 AI 结果替换会覆盖你现在的内容，也可以选择追加到后面。")
        }
    }

    @ViewBuilder
    private func resultCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("AI 转写结果（先预览，确认后再用）")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let resultNote {
                    Text(resultNote)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            LatexTextView(text: text, fontSize: 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    Color(uiColor: .secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            if unclearCount > 0 {
                Label(
                    "有 \(unclearCount) 处看不清，已标【此处看不清】，AI 没有瞎猜。用上后请对照原图把这几处补好。",
                    systemImage: "eye.slash"
                )
                .font(.footnote)
                .foregroundStyle(.orange)
            }
            HStack(spacing: 10) {
                Button("用这个结果") {
                    let existing = existingText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if existing.isEmpty || existing == text.trimmingCharacters(in: .whitespacesAndNewlines) {
                        applyReplace(text)
                    } else {
                        showOverwriteConfirm = true
                    }
                }
                .buttonStyle(.borderedProminent)
                Button("不用，保留现在的") {
                    self.resultText = nil
                    resultNote = nil
                }
                .buttonStyle(.bordered)
            }
            .font(.footnote)
        }
    }

    private func applyReplace(_ text: String) {
        onReplace(text)
        resultText = nil
        resultNote = nil
        errorMessage = nil
        appliedNote = "已放进校对框，可以直接改，改完记得保存。"
    }

    private func applyAppend(_ text: String) {
        onAppend(text)
        resultText = nil
        resultNote = nil
        errorMessage = nil
        appliedNote = "已追加到校对框现有文字后面，可以直接改，改完记得保存。"
    }

    private func runTranscribe() {
        guard let image else { return }
        errorMessage = nil
        appliedNote = nil
        guard config.isConfigured else {
            errorMessage = "还没配置 AI 密钥：点「今天」页右上角齿轮进设置，填好 B.AI 密钥后就能用。本地识别不受影响，照常可用。"
            return
        }
        isRunning = true
        Task { @MainActor in
            defer { isRunning = false }
            guard await VLMTranscribeService.isOnline() else {
                errorMessage = "现在没网，AI 识别用不了。已保留本地识别结果，连上网再点一次即可。"
                return
            }
            do {
                let result = try await VLMTranscribeService.transcribe(image: image, database: database)
                resultText = result.text
                if result.cached {
                    resultNote = "缓存命中，未花积分"
                } else if let usage = result.usage,
                          let cost = AIService.estimatedCostCredits(
                            model: usage.modelName.isEmpty ? config.model : usage.modelName,
                            usage: usage
                          ) {
                    resultNote = "本次约 \(cost) 积分"
                } else {
                    resultNote = nil
                }
            } catch is CancellationError {
                // 界面离开等取消，静默
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                errorMessage = "AI 识别没成功：\(message)。已保留本地识别结果，可以稍后再试。"
            }
        }
    }
}
