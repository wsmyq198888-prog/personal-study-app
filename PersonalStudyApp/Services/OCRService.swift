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

enum OCRService {
    static func recognize(image: UIImage) async -> String {
        guard let cgImage = image.cgImage else { return "" }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)

        return await withCheckedContinuation { continuation in
            // 防 perform 抛错与 completion 双回调导致 continuation 重复 resume 崩溃
            let lock = NSLock()
            var resumed = false
            func resumeOnce(_ value: String) {
                lock.lock()
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume { continuation.resume(returning: value) }
            }
            let request = VNRecognizeTextRequest { request, error in
                if error != nil {
                    resumeOnce("")
                    return
                }
                guard let observations = request.results as? [VNRecognizedTextObservation], !observations.isEmpty else {
                    resumeOnce("")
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

                let text = lines.map { line -> String in
                    line.sorted { $0.boundingBox.origin.x < $1.boundingBox.origin.x }
                        .compactMap { $0.topCandidates(1).first?.string }
                        .joined(separator: " ")
                }.joined(separator: "\n")

                resumeOnce(text)
            }

            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.usesLanguageCorrection = true

            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
                    try handler.perform([request])
                } catch {
                    resumeOnce("")
                }
            }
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