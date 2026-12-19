import SwiftUI
import UIKit
import SwiftMath

/// 公式规范化与降级判定（阶段1·稳定性）：
/// SwiftMath 不支持的环境（矩阵/方程组/对齐等）或括号不配平时，
/// 回退显示可读原文 + 提示，绝不空白。化学箭头/条件做文本规范化。
enum FormulaNormalizer {
    private static let unsupportedEnvironments = [
        "pmatrix", "bmatrix", "vmatrix", "Vmatrix", "Bmatrix", "matrix",
        "cases", "align", "aligned", "array", "tabular", "split",
        "gather", "multline", "eqnarray", "chemfig"
    ]

    static func needsFallback(_ latex: String) -> Bool {
        let t = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return true }
        for env in unsupportedEnvironments {
            if t.contains("\\begin{\(env)}") { return true }
        }
        // 花括号不配平（含转义）大概率渲染空白，直接降级
        var depth = 0
        var previous: Character = " "
        for ch in t {
            if ch == "{" && previous != "\\" { depth += 1 }
            if ch == "}" && previous != "\\" { depth -= 1 }
            if depth < 0 { return true }
            previous = ch
        }
        return depth != 0
    }

    /// 把 LaTeX 转成可读文本：化学箭头/条件、可逆号、分式、上下标、希腊字母等基础规范化
    static func readableText(_ latex: String) -> String {
        var t = latex
        // 化学式包裹 \\ce{...} 去壳
        t = t.replacingOccurrences(of: "\\ce{", with: "")
        // 带条件的箭头：\xrightarrow{点燃} -> --点燃-->
        while let range = t.range(of: "\\xrightarrow{"),
              let close = t[range.upperBound...].firstIndex(of: "}") {
            let condition = String(t[range.upperBound..<close])
            t.replaceSubrange(range.lowerBound...close, with: "--\(condition)-->")
        }
        while let range = t.range(of: "\\xleftarrow{"),
              let close = t[range.upperBound...].firstIndex(of: "}") {
            let condition = String(t[range.upperBound..<close])
            t.replaceSubrange(range.lowerBound...close, with: "<--\(condition)--")
        }
        let replacements: [(String, String)] = [
            ("\\rightleftharpoons", " ⇌ "), ("\\rightleftarrows", " ⇌ "),
            ("\\longrightarrow", " → "), ("\\rightarrow", " → "),
            ("\\leftarrow", " ← "), ("\\Rightarrow", " ⇒ "),
            ("\\Leftrightarrow", " ⇔ "), ("\\implies", " ⇒ "),
            ("\\cdot", "·"), ("\\times", "×"), ("\\div", "÷"),
            ("\\pm", "±"), ("\\mp", "∓"), ("\\leq", "≤"), ("\\geq", "≥"),
            ("\\neq", "≠"), ("\\approx", "≈"), ("\\equiv", "≡"),
            ("\\infty", "∞"), ("\\pi", "π"), ("\\alpha", "α"),
            ("\\beta", "β"), ("\\gamma", "γ"), ("\\theta", "θ"),
            ("\\lambda", "λ"), ("\\mu", "μ"), ("\\omega", "ω"),
            ("\\Delta", "Δ"), ("\\sum", "Σ"), ("\\prod", "Π"),
            ("\\int", "∫"), ("\\lim", "lim"), ("\\sin", "sin"),
            ("\\cos", "cos"), ("\\tan", "tan"), ("\\log", "log"),
            ("\\ln", "ln"), ("\\sqrt", "√"), ("\\cap", "∩"),
            ("\\cup", "∪"), ("\\in", "∈"), ("\\notin", "∉"),
            ("\\subset", "⊂"), ("\\emptyset", "∅"), ("\\perp", "⊥"),
            ("\\parallel", "∥"), ("\\angle", "∠"), ("\\triangle", "△"),
            ("\\circ", "°"), ("\\%", "%"), ("\\$", "$"),
            ("\\,", " "), ("\\;", " "), ("\\quad", "  "),
            ("\\\\", "；")
        ]
        for pair in replacements {
            t = t.replacingOccurrences(of: pair.0, with: pair.1)
        }
        // 分式 \\frac{a}{b} -> (a)/(b)（循环处理嵌套，防死循环上限 20 次）
        for _ in 0..<20 {
            guard let range = t.range(of: "\\frac{") else { break }
            guard let first = bracedContent(in: t, from: range.upperBound) else { break }
            let afterFirst = t.index(after: first.closeIndex)
            guard afterFirst < t.endIndex, t[afterFirst] == "{",
                  let second = bracedContent(in: t, from: t.index(after: afterFirst)) else { break }
            t.replaceSubrange(range.lowerBound...second.closeIndex,
                              with: "(\(first.content))/(\(second.content))")
        }
        // 上下标：x^{2} -> x²（简单数字/符号转上标），其余保留 ^(...) 形式；x_{i} -> x_i
        t = convertScripts(t, marker: "^", table: superscriptTable)
        t = convertScripts(t, marker: "_", table: subscriptTable)
        // 环境壳与残留命令清理
        for env in unsupportedEnvironments + ["equation", "displaymath"] {
            t = t.replacingOccurrences(of: "\\begin{\(env)}", with: "[")
            t = t.replacingOccurrences(of: "\\end{\(env)}", with: "]")
        }
        t = t.replacingOccurrences(of: "&", with: "，")
        t = t.replacingOccurrences(of: "\\left", with: "")
        t = t.replacingOccurrences(of: "\\right", with: "")
        t = t.replacingOccurrences(of: "\\text{", with: "")
        t = t.replacingOccurrences(of: "\\mathrm{", with: "")
        t = t.replacingOccurrences(of: "{", with: "")
        t = t.replacingOccurrences(of: "}", with: "")
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let superscriptTable: [Character: String] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
        "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        "+": "⁺", "-": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ"
    ]

    private static let subscriptTable: [Character: String] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
        "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
        "+": "₊", "-": "₋", "=": "₌", "(": "₍", ")": "₎"
    ]

    private static func bracedContent(in text: String, from start: String.Index)
        -> (content: String, closeIndex: String.Index)? {
        var depth = 1
        var idx = start
        while idx < text.endIndex {
            let ch = text[idx]
            if ch == "{" { depth += 1 }
            if ch == "}" {
                depth -= 1
                if depth == 0 {
                    return (String(text[start..<idx]), idx)
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }

    private static func convertScripts(_ text: String, marker: Character,
                                       table: [Character: String]) -> String {
        var t = text
        var searchOffset = 0
        for _ in 0..<60 {
            guard searchOffset < t.count else { break }
            let searchStart = t.index(t.startIndex, offsetBy: searchOffset)
            guard let markerIndex = t[searchStart...].firstIndex(of: marker) else { break }
            let after = t.index(after: markerIndex)
            guard after < t.endIndex else { break }
            if t[after] == "{", let braced = bracedContent(in: t, from: t.index(after: after)) {
                let content = braced.content
                if !content.isEmpty && content.allSatisfy({ table[$0] != nil }) {
                    let converted = content.map { table[$0] ?? String($0) }.joined()
                    let markerOffset = t.distance(from: t.startIndex, to: markerIndex)
                    t.replaceSubrange(markerIndex...braced.closeIndex, with: converted)
                    searchOffset = markerOffset + converted.count
                } else {
                    // 无法转上/下标：保留 marker(content) 形式，跳过继续处理后面
                    let replacement = "\(marker)(\(content))"
                    let markerOffset = t.distance(from: t.startIndex, to: markerIndex)
                    t.replaceSubrange(markerIndex...braced.closeIndex, with: replacement)
                    searchOffset = markerOffset + replacement.count
                }
            } else {
                let ch = t[after]
                if let converted = table[ch] {
                    let markerOffset = t.distance(from: t.startIndex, to: markerIndex)
                    t.replaceSubrange(markerIndex...after, with: converted)
                    searchOffset = markerOffset + converted.count
                } else {
                    // 非表中字符：保留原样，跳过这个 marker 继续处理后面
                    searchOffset = t.distance(from: t.startIndex, to: after) + 1
                }
            }
        }
        return t
    }
}

struct MathFormulaView: View {
    var latex: String
    var fontSize: CGFloat = 20

    var body: some View {
        if FormulaNormalizer.needsFallback(latex) {
            VStack(alignment: .leading, spacing: 2) {
                Text(FormulaNormalizer.readableText(latex))
                    .font(.system(size: fontSize))
                    .fixedSize(horizontal: false, vertical: true)
                Text("公式降级显示（原文：\(latex)）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        } else {
            MathFormulaRepresentable(latex: latex, fontSize: fontSize)
        }
    }
}

private struct MathFormulaRepresentable: UIViewRepresentable {
    var latex: String
    var fontSize: CGFloat = 20

    func makeUIView(context: Context) -> MTMathUILabel {
        let label = MTMathUILabel()
        label.labelMode = .text
        label.textAlignment = .left
        label.textColor = .label
        label.backgroundColor = .clear
        label.isUserInteractionEnabled = false
        label.latex = latex
        label.fontSize = fontSize
        return label
    }

    func updateUIView(_ uiView: MTMathUILabel, context: Context) {
        uiView.latex = latex
        uiView.fontSize = fontSize
        uiView.textColor = .label
        uiView.labelMode = .text
        uiView.textAlignment = .left
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MTMathUILabel, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        uiView.preferredMaxLayoutWidth = width
        let size = uiView.sizeThatFits(CGSize(width: width, height: 1_000_000))
        return CGSize(width: min(size.width, width), height: max(size.height, fontSize * 1.2))
    }
}

struct LatexTextView: View {
    var text: String
    var fontSize: CGFloat = 17

    private enum Segment {
        case text(String)
        case math(String)
    }

    private enum Token {
        case text(String)
        case space
        case newline
        case math(String)
    }

    var body: some View {
        let hasDollar = text.contains("$")
        if !hasDollar {
            if text.contains("\\") {
                ScrollView(.horizontal, showsIndicators: false) {
                    MathFormulaView(latex: text, fontSize: fontSize + 3)
                }
            } else {
                Text(text)
                    .font(.system(size: fontSize))
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            let items = makeTokens(from: parseSegments(text))
            FlowLayout(lineSpacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, token in
                    switch token {
                    case .text(let value):
                        Text(value).font(.system(size: fontSize))
                    case .space:
                        Text(" ").font(.system(size: fontSize))
                    case .newline:
                        Color.clear
                            .frame(width: 0, height: 1)
                            .flowLineBreak()
                    case .math(let value):
                        MathFormulaView(latex: value, fontSize: fontSize)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func parseSegments(_ input: String) -> [Segment] {
        var result: [Segment] = []
        var plain = ""
        var index = input.startIndex

        func flushPlain() {
            if !plain.isEmpty {
                result.append(.text(plain))
                plain = ""
            }
        }

        while index < input.endIndex {
            if input[index] == "$" {
                let next = input.index(after: index)

                if next < input.endIndex && input[next] == "$" {
                    let start = input.index(after: next)
                    if let range = input[start...].range(of: "$$") {
                        flushPlain()
                        result.append(.math(String(input[start..<range.lowerBound])))
                        index = range.upperBound
                        continue
                    }
                } else {
                    let start = next
                    if start < input.endIndex, let end = input[start...].firstIndex(of: "$") {
                        flushPlain()
                        result.append(.math(String(input[start..<end])))
                        index = input.index(after: end)
                        continue
                    }
                }
            }

            plain.append(input[index])
            index = input.index(after: index)
        }

        flushPlain()
        return result
    }

    private func makeTokens(from segments: [Segment]) -> [Token] {
        var output: [Token] = []
        for segment in segments {
            switch segment {
            case .text(let value):
                output.append(contentsOf: tokenizePlain(value))
            case .math(let value):
                output.append(.math(value))
            }
        }
        return output
    }

    private func tokenizePlain(_ input: String) -> [Token] {
        var output: [Token] = []
        var word = ""

        func flushWord() {
            if !word.isEmpty {
                output.append(.text(word))
                word = ""
            }
        }

        for character in input {
            if character == "\n" {
                flushWord()
                output.append(.newline)
            } else if character == " " {
                flushWord()
                output.append(.space)
            } else if isCJK(character) {
                flushWord()
                output.append(.text(String(character)))
            } else if character.isASCII && isWordCharacter(character) {
                word.append(character)
            } else {
                flushWord()
                output.append(.text(String(character)))
            }
        }

        flushWord()
        return output
    }

    private func isWordCharacter(_ character: Character) -> Bool {
        if character.isLetter || character.isNumber {
            return true
        }
        return "._+-=<>()[]{}^,;:!?/\\|&*%#@~'\"".contains(character)
    }

    private func isCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        let value = scalar.value
        return (0x4E00...0x9FFF).contains(value)
            || (0x3400...0x4DBF).contains(value)
            || (0x3040...0x30FF).contains(value)
            || (0xAC00...0xD7AF).contains(value)
            || (0xF900...0xFAFF).contains(value)
    }
}

struct FlowLayout: Layout {
    var lineSpacing: CGFloat = 6

    struct LineBreakKey: LayoutValueKey {
        static let defaultValue = false
    }

    private struct Row {
        var indices: [Int] = []
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 300
        let rows = makeRows(subviews: subviews, maxWidth: maxWidth)
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * lineSpacing
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: min(maxWidth, width), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = proposal.width ?? (bounds.width > 0 ? bounds.width : 300)
        let rows = makeRows(subviews: subviews, maxWidth: maxWidth)
        var y = bounds.minY

        for row in rows {
            var x = bounds.minX
            for (offset, index) in row.indices.enumerated() {
                let size = row.sizes[offset]
                subviews[index].place(
                    at: CGPoint(x: x, y: y),
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
                x += size.width
            }
            y += row.height + lineSpacing
        }
    }

    private func makeRows(subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()

        for index in subviews.indices {
            let subview = subviews[index]
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let isLineBreak = subview[LineBreakKey.self]

            if isLineBreak {
                row.indices.append(index)
                row.sizes.append(size)
                row.width += size.width
                row.height = max(row.height, size.height)
                rows.append(row)
                row = Row()
            } else {
                if !row.indices.isEmpty && row.width + size.width > maxWidth {
                    rows.append(row)
                    row = Row()
                }
                row.indices.append(index)
                row.sizes.append(size)
                row.width += size.width
                row.height = max(row.height, size.height)
            }
        }

        if !row.indices.isEmpty {
            rows.append(row)
        }

        return rows
    }
}

extension View {
    func flowLineBreak() -> some View {
        layoutValue(key: FlowLayout.LineBreakKey.self, value: true)
    }
}