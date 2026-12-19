import Foundation
import UIKit

enum ImageStore {
    private enum ImageStoreError: LocalizedError {
        case imageEncodingFailed
        case invalidFileName

        var errorDescription: String? {
            switch self {
            case .imageEncodingFailed:
                return "无法将图片编码为 JPEG 数据。"
            case .invalidFileName:
                return "文件名无效。"
            }
        }
    }

    static var imagesDirectory: URL {
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)

        let directory = documentsURL.appendingPathComponent("Images", isDirectory: true)

        if !fileManager.fileExists(atPath: directory.path) {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        return directory
    }

    static func save(_ data: Data, fileExtension: String = "jpg") throws -> String {
        let ext = normalizedFileExtension(fileExtension)
        let fileName = "\(UUID().uuidString).\(ext)"
        try write(data: data, fileName: fileName)
        return fileName
    }

    static func save(image: UIImage, quality: CGFloat = 0.85) throws -> String {
        let clampedQuality = max(0, min(1, quality))
        guard let data = image.jpegData(compressionQuality: clampedQuality) else {
            throw ImageStoreError.imageEncodingFailed
        }
        return try save(data, fileExtension: "jpg")
    }

    static func url(for fileName: String) -> URL {
        guard let safeName = safeFileName(fileName) else {
            return imagesDirectory
        }
        return imagesDirectory.appendingPathComponent(safeName, isDirectory: false)
    }

    static func loadData(fileName: String) -> Data? {
        guard let safeName = safeFileName(fileName) else {
            return nil
        }
        let fileURL = imagesDirectory.appendingPathComponent(safeName, isDirectory: false)
        return try? Data(contentsOf: fileURL)
    }

    private static let imageCache = NSCache<NSString, UIImage>()

    static func loadImage(fileName: String) -> UIImage? {
        if let cached = imageCache.object(forKey: fileName as NSString) {
            return cached
        }
        guard let data = loadData(fileName: fileName),
              let image = UIImage(data: data) else {
            return nil
        }
        imageCache.setObject(image, forKey: fileName as NSString)
        return image
    }

    static func delete(fileName: String) {
        guard let safeName = safeFileName(fileName) else {
            return
        }
        imageCache.removeObject(forKey: fileName as NSString)
        let fileURL = imagesDirectory.appendingPathComponent(safeName, isDirectory: false)
        try? FileManager.default.removeItem(at: fileURL)
    }

    static func write(data: Data, fileName: String) throws {
        guard let safeName = safeFileName(fileName) else {
            throw ImageStoreError.invalidFileName
        }
        let fileURL = imagesDirectory.appendingPathComponent(safeName, isDirectory: false)
        try data.write(to: fileURL, options: .atomic)
    }

    static func allFileNames() -> [String] {
        let fileManager = FileManager.default
        let directory = imagesDirectory

        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return urls.compactMap { fileURL in
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true else {
                return nil
            }
            return fileURL.lastPathComponent
        }.sorted()
    }

    private static func safeFileName(_ fileName: String) -> String? {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }

        let lastComponent = URL(fileURLWithPath: fileName).lastPathComponent
        guard !lastComponent.isEmpty,
              lastComponent != ".",
              lastComponent != "..",
              lastComponent != "/" else {
            return nil
        }

        return lastComponent
    }

    private static func normalizedFileExtension(_ fileExtension: String) -> String {
        let trimmed = fileExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutDot = trimmed.hasPrefix(".") ? String(trimmed.dropFirst()) : trimmed
        let sanitized = withoutDot
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
        return sanitized.isEmpty ? "jpg" : sanitized
    }
}
