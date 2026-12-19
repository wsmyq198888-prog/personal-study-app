import Foundation
import UIKit
import Vision
import VisionKit
import SwiftUI

private extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}

struct OCRResult: Sendable {
    let text: String
    let averageConfidence: Float
    let lowConfidenceLineCount: Int
    let lineCount: Int
    let isEmpty: Bool

    static let empty = OCRResult(
        text: "",
        averageConfidence: 0,
        lowConfidenceLineCount: 0,
        lineCount: 0,
        isEmpty: true
    )
}

enum OCRService {
    private final class ImageBox: @unchecked Sendable {
        let image: UIImage

        init(_ image: UIImage) {
            self.image = image
        }
    }

    static func recognize(image: UIImage) async -> String {
        let result = await recognizeDetailed(image: image)
        return result.text
    }

    static func recognizeDetailed(image: UIImage) async -> OCRResult {
        let imageBox = ImageBox(image)

        return await withCheckedContinuation { (continuation: CheckedContinuation<OCRResult, Never>) in
            // 防 perform 抛错与 completion 双回调导致 continuation 重复 resume 崩溃
            let lock = NSLock()
            var resumed = false
            func resumeOnce(_ value: OCRResult) {
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume { continuation.resume(returning: value) }
            }

            DispatchQueue.global(qos: .userInitiated).async {
                guard let prepared = prepareImageForRecognition(imageBox.image) else {
                    resumeOnce(.empty)
                    return
                }

                let request = VNRecognizeTextRequest { request, error in
                    if error != nil {
                        resumeOnce(.empty)
                        return
                    }
                    guard let observations = request.results as? [VNRecognizedTextObservation], !observations.isEmpty else {
                        resumeOnce(.empty)
                        return
                    }

                    let sortedObservations = observations.sorted { a, b in
                        let dy = a.boundingBox.origin.y - b.boundingBox.origin.y
                        if abs(dy) < 0.01 {
                            return a.boundingBox.origin.x < b.boundingBox.origin.x
                        }
                        return dy > 0
                    }

                    var lines: [[VNRecognizedTextObservation]] = []
                    for observation in sortedObservations {
                        if let lastLine = lines.last,
                           let last = lastLine.last,
                           abs(last.boundingBox.origin.y - observation.boundingBox.origin.y) < 0.01 {
                            lines[lines.count - 1].append(observation)
                        } else {
                            lines.append([observation])
                        }
                    }

                    var lineTexts: [String] = []
                    lineTexts.reserveCapacity(lines.count)

                    var confidenceSum: Float = 0
                    var confidenceCount = 0
                    var lowConfidenceLineCount = 0

                    for line in lines {
                        let sortedLine = line.sorted { $0.boundingBox.origin.x < $1.boundingBox.origin.x }
                        var lineStrings: [String] = []
                        lineStrings.reserveCapacity(sortedLine.count)

                        var lineConfidenceSum: Float = 0
                        var lineConfidenceCount = 0

                        for observation in sortedLine {
                            // topCandidates 可能为空：跳过该 observation，不计入文本与置信度统计
                            guard let candidate = observation.topCandidates(1).first else { continue }

                            lineStrings.append(candidate.string)

                            let confidence = candidate.confidence
                            lineConfidenceSum += confidence
                            lineConfidenceCount += 1
                            confidenceSum += confidence
                            confidenceCount += 1
                        }

                        // 低置信度行口径：一行内仅统计有 topCandidate 的 observation 的 confidence 平均值；
                        // 若该行没有可用候选，则不参与 lowConfidenceLineCount 判断。
                        if lineConfidenceCount > 0 {
                            let lineAverageConfidence = lineConfidenceSum / Float(lineConfidenceCount)
                            if lineAverageConfidence < 0.5 {
                                lowConfidenceLineCount += 1
                            }
                        }

                        lineTexts.append(lineStrings.joined(separator: " "))
                    }

                    let text = lineTexts.joined(separator: "\n")
                    let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedText.isEmpty else {
                        resumeOnce(.empty)
                        return
                    }

                    let averageConfidence = confidenceCount > 0 ? confidenceSum / Float(confidenceCount) : 0
                    let lineCount = text.components(separatedBy: "\n").count

                    let result = OCRResult(
                        text: text,
                        averageConfidence: averageConfidence,
                        lowConfidenceLineCount: lowConfidenceLineCount,
                        lineCount: lineCount,
                        isEmpty: false
                    )
                    resumeOnce(result)
                }

                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans", "en-US"]
                request.usesLanguageCorrection = true

                do {
                    let handler = VNImageRequestHandler(cgImage: prepared.cgImage, orientation: prepared.orientation, options: [:])
                    try handler.perform([request])
                } catch {
                    resumeOnce(.empty)
                }
            }
        }
    }

    private static func prepareImageForRecognition(_ image: UIImage) -> (cgImage: CGImage, orientation: CGImagePropertyOrientation)? {
        guard image.cgImage != nil else { return nil }

        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let maxPixel = max(pixelWidth, pixelHeight)
        guard maxPixel > 0 else { return nil }

        if maxPixel < 1600 {
            let scaleFactor = 1600.0 / maxPixel
            let targetSize = CGSize(
                width: image.size.width * image.scale * scaleFactor,
                height: image.size.height * image.scale * scaleFactor
            )
            guard targetSize.width > 0, targetSize.height > 0 else { return nil }

            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
            let resizedImage = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }

            guard let cgImage = resizedImage.cgImage else { return nil }
            return (cgImage, .up)
        } else {
            guard let cgImage = image.cgImage else { return nil }
            return (cgImage, CGImagePropertyOrientation(image.imageOrientation))
        }
    }
}

struct DocumentScannerView: UIViewControllerRepresentable {
    var onFinish: ([UIImage]) -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onFinish: ([UIImage]) -> Void
        let onCancel: () -> Void

        init(onFinish: @escaping ([UIImage]) -> Void, onCancel: @escaping () -> Void) {
            self.onFinish = onFinish
            self.onCancel = onCancel
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            var images: [UIImage] = []
            for index in 0..<scan.pageCount {
                images.append(scan.imageOfPage(at: index))
            }
            onFinish(images)
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onCancel()
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            onCancel()
        }
    }
}
