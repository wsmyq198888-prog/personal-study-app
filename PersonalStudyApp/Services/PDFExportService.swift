// PersonalStudyApp/Services/PDFExportService.swift
import Foundation
import UIKit
import SwiftMath

// MARK: - 错误

enum PDFExportError: LocalizedError {
    case cancelled
    case empty
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled:
            return "导出已取消"
        case .empty:
            return "没有符合条件的记录，无法导出"
        case .failed(let reason):
            return reason.isEmpty ? "导出失败，请稍后重试" : "导出失败：\(reason)"
        }
    }
}

// MARK: - 文档结构

struct PDFDocumentSpec {
    var title: String
    var subtitle: String
    var fileName: String
    var sections: [PDFSection]
}

struct PDFSection {
    var heading: String
    var items: [PDFItem]
}

struct PDFItem {
    var title: String
    var meta: String
    var bodyLines: [(label: String, text: String)]
    var image: UIImage?
}

// MARK: - 内部预处理模型

private struct PreparedSection {
    var heading: String
    var items: [PreparedItem]
}

private struct PreparedItem {
    var title: String
    var meta: String
    var lines: [PreparedLine]
    var image: UIImage?
}

private struct PreparedLine {
    var label: String
    var text: String?
    var mathImage: UIImage?
}

// MARK: - 打印友好配色（白底深色，不受深色模式影响）

private enum PDFPalette {
    static let text = UIColor(white: 0.10, alpha: 1)
    static let secondary = UIColor(white: 0.42, alpha: 1)
    static let rule = UIColor(white: 0.85, alpha: 1)
    static let accent = UIColor(red: 0.17, green: 0.36, blue: 0.72, alpha: 1)
}

// MARK: - 服务

enum PDFExportService {

    static let pageSize = CGSize(width: 595, height: 842)
    static let pageMargin: CGFloat = 42
    static var contentWidth: CGFloat { pageSize.width - pageMargin * 2 }

    private static let pdfDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日"
        return f
    }()

    /// 生成 PDF。
    ///
    /// 说明：为了把 `$...$` 公式渲染成图片，内部会创建 `MTMathUILabel` 等 UIKit 视图，
    /// 因此本方法在主 actor（主线程）上执行。方法为 async，每处理完一条 item 会
    /// `await Task.yield()` 让出主线程，调用方可据此刷新进度与 UI。
    /// - 前半段进度（0 ~ 0.5）：预渲染公式图与准备文本；
    /// - 后半段进度（0.5 ~ 1.0）：同步绘制 PDF（绘制本身很快，不能再 await）。
    @MainActor
    static func render(spec: PDFDocumentSpec,
                       progress: @escaping (Double) -> Void,
                       isCancelled: @escaping () -> Bool) async throws -> URL {

        let itemCount = spec.sections.reduce(0) { $0 + $1.items.count }
        guard itemCount > 0 else { throw PDFExportError.empty }
        if isCancelled() { throw PDFExportError.cancelled }

        // 1. 预渲染阶段
        var preparedSections: [PreparedSection] = []
        preparedSections.reserveCapacity(spec.sections.count)
        var finished = 0
        let totalForProgress = max(itemCount, 1)

        for section in spec.sections {
            if isCancelled() { throw PDFExportError.cancelled }
            var items: [PreparedItem] = []
            items.reserveCapacity(section.items.count)
            for item in section.items {
                if isCancelled() { throw PDFExportError.cancelled }
                items.append(prepare(item))
                finished += 1
                progress(min(0.5 * Double(finished) / Double(totalForProgress), 0.5))
                await Task.yield()
            }
            preparedSections.append(PreparedSection(heading: section.heading, items: items))
        }

        if isCancelled() { throw PDFExportError.cancelled }

        // 2. 同步绘制阶段
        let dateText = pdfDateFormatter.string(from: Date())
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: spec.title]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize), format: format)

        var cancelledDuringDraw = false
        let data = renderer.pdfData { context in
            let builder = PDFPageBuilder(context: context,
                                         headerTitle: spec.title,
                                         dateText: dateText,
                                         totalItems: itemCount,
                                         progress: progress,
                                         isCancelled: isCancelled)
            cancelledDuringDraw = builder.draw(title: spec.title,
                                               subtitle: spec.subtitle,
                                               sections: preparedSections)
        }

        if cancelledDuringDraw || isCancelled() { throw PDFExportError.cancelled }
        guard !data.isEmpty else { throw PDFExportError.failed("生成的 PDF 数据为空") }

        // 3. 写入临时目录
        let fileName = sanitizedFileName(spec.fileName)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
            try data.write(to: url, options: .atomic)
        } catch {
            throw PDFExportError.failed(chineseErrorMessage(error))
        }

        progress(1.0)
        return url
    }

    // MARK: - 文件名校验

    private static func sanitizedFileName(_ name: String) -> String {
        var base = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty { base = "导出文档" }
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        base = base.components(separatedBy: invalid).joined(separator: "-")
        if !base.lowercased().hasSuffix(".pdf") { base += ".pdf" }
        return base
    }

    // MARK: - 预处理

    @MainActor
    private static func prepare(_ item: PDFItem) -> PreparedItem {
        var lines: [PreparedLine] = []
        lines.reserveCapacity(item.bodyLines.count)
        for raw in item.bodyLines {
            if let latex = pureFormula(in: raw.text),
               let image = renderMathImage(latex: latex, maxWidth: contentWidth) {
                lines.append(PreparedLine(label: raw.label, text: nil, mathImage: image))
            } else {
                let plain = stripMathMarkers(raw.text)
                if !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append(PreparedLine(label: raw.label, text: plain, mathImage: nil))
                }
            }
        }
        return PreparedItem(title: stripMathMarkers(item.title),
                            meta: stripMathMarkers(item.meta),
                            lines: lines,
                            image: item.image)
    }

    /// 整段是否就是一条纯公式（`$...$` 或 `$$...$$`）
    private static func pureFormula(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 2 else { return nil }

        if trimmed.hasPrefix("$$"), trimmed.hasSuffix("$$"), trimmed.count > 4 {
            let inner = String(trimmed.dropFirst(2).dropLast(2))
            if !inner.contains("$"),
               !inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return inner
            }
        }
        if trimmed.hasPrefix("$"), trimmed.hasSuffix("$") {
            let inner = String(trimmed.dropFirst().dropLast())
            if !inner.contains("$"),
               !inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return inner
            }
        }
        return nil
    }

    /// 行内公式的务实处理：去掉 `$` 直接显示原文
    private static func stripMathMarkers(_ text: String) -> String {
        guard text.contains("$") else { return text }
        return text
            .replacingOccurrences(of: "$$", with: "")
            .replacingOccurrences(of: "$", with: "")
    }

    // MARK: - 公式渲染

    @MainActor
    private static func renderMathImage(latex: String, maxWidth: CGFloat) -> UIImage? {
        let source = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, maxWidth > 10 else { return nil }

        let label = MTMathUILabel()
        label.latex = source
        label.fontSize = 15
        label.textColor = .black
        label.labelMode = .text
        label.preferredMaxLayoutWidth = maxWidth
        label.backgroundColor = .clear

        var measured = label.sizeThatFits(CGSize(width: maxWidth, height: CGFloat.greatestFiniteMagnitude))
        if !measured.width.isFinite || !measured.height.isFinite || measured.width <= 1 || measured.height <= 1 {
            measured = CGSize(width: maxWidth, height: 24)
        }
        let width = min(max(measured.width, 12), maxWidth)
        let height = min(max(measured.height, 12), 420)

        label.frame = CGRect(x: 0, y: 0, width: width, height: height)
        label.setNeedsLayout()
        label.layoutIfNeeded()

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 2
        format.opaque = false

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        let image = renderer.image { ctx in
            label.layer.render(in: ctx.cgContext)
        }
        return image
    }
}

// MARK: - PDF 页面构建器

private final class PDFPageBuilder {

    private let context: UIGraphicsPDFRendererContext
    private let headerTitle: String
    private let dateText: String
    private let totalItems: Int
    private let progress: (Double) -> Void
    private let isCancelled: () -> Bool

    private let pageHeight: CGFloat = 842
    private let margin: CGFloat = 42
    private let contentWidth: CGFloat = 595 - 42 * 2
    private let topLimit: CGFloat = 64
    private let bottomLimit: CGFloat = 842 - 42 - 24

    private var pageNumber = 0
    private var cursorY: CGFloat = 64
    private var finishedItems = 0
    private var cancelled = false

    init(context: UIGraphicsPDFRendererContext,
         headerTitle: String,
         dateText: String,
         totalItems: Int,
         progress: @escaping (Double) -> Void,
         isCancelled: @escaping () -> Bool) {
        self.context = context
        self.headerTitle = headerTitle
        self.dateText = dateText
        self.totalItems = totalItems
        self.progress = progress
        self.isCancelled = isCancelled
    }

    var wasCancelled: Bool { cancelled }

    /// 返回是否因取消而中断
    func draw(title: String, subtitle: String, sections: [PreparedSection]) -> Bool {
        beginPage()
        drawCover(title: title, subtitle: subtitle)

        for section in sections where !section.items.isEmpty {
            if isCancelled() {
                cancelled = true
                return true
            }
            drawSectionHeading(section.heading)
            for item in section.items {
                if isCancelled() {
                    cancelled = true
                    return true
                }
                drawItem(item)
                finishedItems += 1
                if totalItems > 0 {
                    progress(0.5 + 0.5 * Double(finishedItems) / Double(totalItems))
                }
            }
        }
        return false
    }

    // MARK: 页面

    private func beginPage() {
        context.beginPage()
        pageNumber += 1
        cursorY = topLimit
        drawHeader()
        drawFooter()
    }

    private func drawHeader() {
        let font = UIFont.systemFont(ofSize: 8.5, weight: .medium)
        _ = drawText(headerTitle,
                     font: font,
                     color: PDFPalette.secondary,
                     x: margin,
                     y: 26,
                     width: contentWidth - 130)
        _ = drawText(dateText,
                     font: font,
                     color: PDFPalette.secondary,
                     x: margin + contentWidth - 130,
                     y: 26,
                     width: 130,
                     alignment: .right)
        PDFPalette.rule.setFill()
        UIBezierPath(rect: CGRect(x: margin, y: 44, width: contentWidth, height: 0.75)).fill()
    }

    private func drawFooter() {
        _ = drawText("第 \(pageNumber) 页",
                     font: .systemFont(ofSize: 8.5, weight: .regular),
                     color: PDFPalette.secondary,
                     x: margin,
                     y: pageHeight - 32,
                     width: contentWidth,
                     alignment: .center)
    }

    private func drawCover(title: String, subtitle: String) {
        cursorY += 12
        cursorY += drawText(title,
                            font: .systemFont(ofSize: 24, weight: .bold),
                            color: PDFPalette.text,
                            x: margin,
                            y: cursorY,
                            width: contentWidth)
        cursorY += 8
        if !subtitle.isEmpty {
            cursorY += drawText(subtitle,
                                font: .systemFont(ofSize: 12, weight: .regular),
                                color: PDFPalette.secondary,
                                x: margin,
                                y: cursorY,
                                width: contentWidth)
            cursorY += 6
        }
        cursorY += drawText("生成日期：\(dateText)",
                            font: .systemFont(ofSize: 9.5, weight: .regular),
                            color: PDFPalette.secondary,
                            x: margin,
                            y: cursorY,
                            width: contentWidth)
        cursorY += 12
        PDFPalette.rule.setFill()
        UIBezierPath(rect: CGRect(x: margin, y: cursorY, width: contentWidth, height: 0.75)).fill()
        cursorY += 16
    }

    private func ensureSpace(_ height: CGFloat) {
        if cursorY + height > bottomLimit {
            beginPage()
        }
    }

    // MARK: 分节标题

    private func drawSectionHeading(_ heading: String) {
        ensureSpace(46)
        cursorY += 10
        PDFPalette.accent.setFill()
        UIBezierPath(roundedRect: CGRect(x: margin, y: cursorY + 2, width: 3.5, height: 15),
                     cornerRadius: 1.5).fill()
        let textHeight = drawText(heading,
                                  font: .systemFont(ofSize: 14, weight: .bold),
                                  color: PDFPalette.text,
                                  x: margin + 10,
                                  y: cursorY,
                                  width: contentWidth - 10)
        cursorY += max(textHeight, 16) + 10
    }

    // MARK: 条目

    private func drawItem(_ item: PreparedItem) {
        ensureSpace(34)

        drawAttributed(NSAttributedString(string: item.title,
                                          attributes: [.font: UIFont.systemFont(ofSize: 12.5, weight: .semibold),
                                                       .foregroundColor: PDFPalette.text]),
                       spacingAfter: 3)

        if !item.meta.isEmpty {
            drawAttributed(NSAttributedString(string: item.meta,
                                              attributes: [.font: UIFont.systemFont(ofSize: 9, weight: .regular),
                                                           .foregroundColor: PDFPalette.secondary]),
                           spacingAfter: 5)
        }

        for line in item.lines {
            if let image = line.mathImage {
                drawMath(image, label: line.label)
            } else if let text = line.text, !text.isEmpty {
                drawBodyLine(label: line.label, text: text)
            }
        }

        if let image = item.image {
            drawImage(image)
        }

        cursorY += 4
        drawSeparator()
        cursorY += 8
    }

    private func drawSeparator() {
        PDFPalette.rule.setFill()
        UIBezierPath(rect: CGRect(x: margin, y: cursorY, width: contentWidth, height: 0.6)).fill()
    }

    private func drawBodyLine(label: String, text: String) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.lineSpacing = 1.5

        let content = NSMutableAttributedString()
        if !label.isEmpty {
            content.append(NSAttributedString(string: "\(label)：",
                                              attributes: [.font: UIFont.systemFont(ofSize: 10.5, weight: .semibold),
                                                           .foregroundColor: PDFPalette.text,
                                                           .paragraphStyle: style]))
        }
        content.append(NSAttributedString(string: text,
                                          attributes: [.font: UIFont.systemFont(ofSize: 10.5, weight: .regular),
                                                       .foregroundColor: PDFPalette.text,
                                                       .paragraphStyle: style]))
        drawAttributed(content, spacingAfter: 4)
    }

    private func drawMath(_ image: UIImage, label: String) {
        if !label.isEmpty {
            cursorY += drawText("\(label)：",
                                font: .systemFont(ofSize: 10.5, weight: .semibold),
                                color: PDFPalette.text,
                                x: margin,
                                y: cursorY,
                                width: contentWidth)
            cursorY += 2
        }

        let size = image.size
        guard size.width > 0, size.height > 0 else { return }

        let maxHeight = bottomLimit - topLimit
        var width = min(size.width, contentWidth)
        var height = width * size.height / size.width
        if height > maxHeight {
            height = maxHeight
            width = height * size.width / size.height
        }
        if cursorY + height > bottomLimit {
            beginPage()
        }
        image.draw(in: CGRect(x: margin, y: cursorY, width: width, height: height))
        cursorY += height + 6
    }

    private func drawImage(_ image: UIImage) {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }

        let maxHeight: CGFloat = 320
        var width = min(size.width, contentWidth)
        var height = width * size.height / size.width
        if height > maxHeight {
            height = maxHeight
            width = height * size.width / size.height
        }

        let availablePageHeight = bottomLimit - topLimit
        if height > availablePageHeight {
            height = availablePageHeight
            width = height * size.width / size.height
        }

        if cursorY + height > bottomLimit {
            beginPage()
        }
        image.draw(in: CGRect(x: margin, y: cursorY, width: width, height: height))
        cursorY += height + 8
    }

    // MARK: 文本绘制

    @discardableResult
    private func drawText(_ text: String,
                          font: UIFont,
                          color: UIColor,
                          x: CGFloat,
                          y: CGFloat,
                          width: CGFloat,
                          alignment: NSTextAlignment = .left) -> CGFloat {
        guard !text.isEmpty else { return 0 }

        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byWordWrapping

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        let nsText = text as NSString
        let bounds = nsText.boundingRect(with: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude),
                                         options: options,
                                         attributes: attributes,
                                         context: nil)
        let height = ceil(bounds.height)
        nsText.draw(with: CGRect(x: x, y: y, width: width, height: height),
                    options: options,
                    attributes: attributes,
                    context: nil)
        return height
    }

    private func drawAttributed(_ attributed: NSAttributedString, spacingAfter: CGFloat) {
        guard attributed.length > 0 else { return }
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        var remaining = attributed
        var loopGuard = 0

        while remaining.length > 0 && loopGuard < 500 {
            loopGuard += 1
            let available = bottomLimit - cursorY
            if available < 16 {
                beginPage()
                continue
            }

            let fullHeight = remaining.boundingRect(with: CGSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude),
                                                    options: options,
                                                    context: nil).height
            if fullHeight <= available {
                remaining.draw(with: CGRect(x: margin, y: cursorY, width: contentWidth, height: ceil(fullHeight)),
                               options: options,
                               context: nil)
                cursorY += ceil(fullHeight) + spacingAfter
                return
            }

            let split = splitIndex(of: remaining, fitting: available)
            if split <= 0 || split >= remaining.length {
                if split >= remaining.length {
                    remaining.draw(with: CGRect(x: margin, y: cursorY, width: contentWidth, height: ceil(fullHeight)),
                                   options: options,
                                   context: nil)
                    cursorY += ceil(fullHeight) + spacingAfter
                    return
                }
                beginPage()
                continue
            }

            let head = remaining.attributedSubstring(from: NSRange(location: 0, length: split))
            let headHeight = head.boundingRect(with: CGSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude),
                                               options: options,
                                               context: nil).height
            head.draw(with: CGRect(x: margin, y: cursorY, width: contentWidth, height: ceil(headHeight)),
                      options: options,
                      context: nil)

            remaining = remaining.attributedSubstring(from: NSRange(location: split, length: remaining.length - split))
            beginPage()
        }
    }

    /// 二分查找在给定高度内能放下的最长前缀长度
    private func splitIndex(of text: NSAttributedString, fitting height: CGFloat) -> Int {
        let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        var low = 1
        var high = text.length
        var best = 0

        while low <= high {
            let mid = (low + high) / 2
            let sub = text.attributedSubstring(from: NSRange(location: 0, length: mid))
            let h = sub.boundingRect(with: CGSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude),
                                     options: options,
                                     context: nil).height
            if h <= height {
                best = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return best
    }
}
