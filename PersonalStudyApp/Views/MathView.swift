import SwiftUI
import UIKit
import SwiftMath

struct MathFormulaView: UIViewRepresentable {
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