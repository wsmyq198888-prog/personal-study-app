import Foundation
import UIKit

enum ImageStore {
    private enum ImageStoreError: LocalizedError {
        case imageEncodingFailed
        case invalidFileName
        case durableReadbackFailed

        var errorDescription: String? {
            switch self {
            case .imageEncodingFailed:
                return "无法将图片编码为 JPEG 数据。"
            case .invalidFileName:
                return "文件名无效。"
            case .durableReadbackFailed:
                return "图片写入后回读校验失败，已清理未保存。"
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
        guard let data = image.normalizedOrientation().jpegData(compressionQuality: clampedQuality) else {
            throw ImageStoreError.imageEncodingFailed
        }
        return try save(data, fileExtension: "jpg")
    }

    /// S02 可靠保存：方向修正→全分辨率编码→原子写→fsync落盘→回读校验（字节>0且可解码）。
    /// 任一步失败删除已写文件并抛错，绝不留半成品文件冒充原图。
    static func saveDurable(image: UIImage, quality: CGFloat = 0.92) throws -> String {
        let clampedQuality = max(0, min(1, quality))
        guard let data = image.normalizedOrientation().jpegData(compressionQuality: clampedQuality) else {
            throw ImageStoreError.imageEncodingFailed
        }
        let fileName = "\(UUID().uuidString).jpg"
        try write(data: data, fileName: fileName)
        do {
            let fileURL = url(for: fileName)
            let handle = try FileHandle(forUpdating: fileURL)
            defer { try? handle.close() }
            try handle.synchronize()
            let readback = try Data(contentsOf: fileURL)
            guard readback.count > 0, UIImage(data: readback) != nil else {
                throw ImageStoreError.durableReadbackFailed
            }
        } catch {
            delete(fileName: fileName)
            throw ImageStoreError.durableReadbackFailed
        }
        return fileName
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

extension UIImage {
    /// S02 方向修正：把 EXIF/相机方向烘焙进像素，保存后不再横躺。
    /// 已是正向原样返回；否则按原 size+scale 全分辨率重绘，不缩放不降清晰度。
    func normalizedOrientation() -> UIImage {
        guard imageOrientation != .up else { return self }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            self.draw(in: CGRect(origin: .zero, size: self.size))
        }
    }
}
