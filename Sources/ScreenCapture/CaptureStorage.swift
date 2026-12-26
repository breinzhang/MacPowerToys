import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import MacPowerToysCore
import UniformTypeIdentifiers

public enum CaptureStorageError: String, LocalizedError, Equatable {
    case directoryUnavailable = "保存目录失效或不可写，请在设置中重新选择。"
    case encodingFailed = "截图编码失败，请重试。"
    case writeFailed = "截图写入失败，请检查磁盘空间与目录权限。"

    public var errorDescription: String? { rawValue }
}

public final class CaptureDirectoryAccess: Sendable {
    public let url: URL
    private let scoped: Bool

    init(_ url: URL) throws {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
        try CaptureStorage.checkWritableDirectory(url)
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
}

public enum CaptureStorage {
    public static var defaultDirectoryURL: URL {
        URL.picturesDirectory.appending(path: "MacPowerToys")
    }

    public static func displayPath(for preferences: ScreenCapturePreferencesRecord) -> String {
        preferences.saveDirectoryDisplayPath ?? defaultDirectoryURL.path
    }

    public static func resolveDirectory(_ preferences: ScreenCapturePreferencesRecord) throws -> CaptureDirectoryAccess {
        if let bookmark = preferences.saveDirectoryBookmarkBase64 {
            var stale = false
            guard let data = Data(base64Encoded: bookmark),
                  let url = try? URL(
                      resolvingBookmarkData: data,
                      options: [.withSecurityScope, .withoutUI, .withoutMounting],
                      bookmarkDataIsStale: &stale
                  ), !stale,
                  preferences.saveDirectoryDisplayPath == nil || url.path == preferences.saveDirectoryDisplayPath
            else {
                throw CaptureStorageError.directoryUnavailable
            }
            return try CaptureDirectoryAccess(url)
        }
        guard preferences.saveDirectoryDisplayPath == nil else {
            throw CaptureStorageError.directoryUnavailable
        }
        let url = defaultDirectoryURL
        do {
            try FileManager.default.createDirectory(
                at: url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o755]
            )
        } catch {
            throw CaptureStorageError.directoryUnavailable
        }
        return try CaptureDirectoryAccess(url)
    }

    @MainActor
    public static func chooseDirectory() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "选择"
        return panel.runModal() == .OK ? panel.url : nil
    }

    public static func createBookmark(for url: URL) throws -> String {
        try checkWritableDirectory(url)
        return try url.bookmarkData(options: .withSecurityScope).base64EncodedString()
    }

    public static func checkWritableDirectory(_ url: URL) throws {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_DIRECTORY)
        guard fd >= 0 else { throw CaptureStorageError.directoryUnavailable }
        defer { close(fd) }
        guard access(url.path, W_OK | X_OK) == 0 else { throw CaptureStorageError.directoryUnavailable }
    }

    public static func encode(
        _ image: CGImage,
        format: ScreenCapturePreferencesRecord.ImageFormat,
        jpegQuality: Double = 0.9
    ) throws -> Data {
        let data = NSMutableData()
        let utType: UTType = format == .png ? .png : .jpeg
        guard let destination = CGImageDestinationCreateWithData(data, utType.identifier as CFString, 1, nil) else {
            throw CaptureStorageError.encodingFailed
        }
        var properties: [CFString: Any] = [:]
        if format == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = max(0.1, min(1.0, jpegQuality))
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw CaptureStorageError.encodingFailed
        }
        return data as Data
    }

    public static func filenameStem(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return "Screenshot_" + formatter.string(from: date)
    }

    public static func save(
        _ image: CGImage,
        preferences: ScreenCapturePreferencesRecord,
        date: Date = .now
    ) throws -> URL {
        let access = try resolveDirectory(preferences)
        return try save(
            image,
            to: access.url,
            format: preferences.imageFormat,
            jpegQuality: preferences.jpegQuality,
            date: date
        )
    }

    public static func save(
        _ image: CGImage,
        to directory: URL,
        format: ScreenCapturePreferencesRecord.ImageFormat,
        jpegQuality: Double = 0.9,
        date: Date = .now
    ) throws -> URL {
        try checkWritableDirectory(directory)
        let data = try encode(image, format: format, jpegQuality: jpegQuality)
        let ext = format == .png ? "png" : "jpg"
        let stem = filenameStem(for: date)
        let tempURL = directory.appending(path: ".\(UUID().uuidString).\(ext).tmp")
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard fd >= 0 else { throw CaptureStorageError.writeFailed }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            unlink(tempURL.path)
            throw CaptureStorageError.writeFailed
        }

        for index in 0...9999 {
            let suffix = index == 0 ? "" : "-\(index)"
            let targetURL = directory.appending(path: "\(stem)\(suffix).\(ext)")
            if renamex_np(tempURL.path, targetURL.path, UInt32(RENAME_EXCL)) == 0 {
                return targetURL
            }
            if errno != EEXIST { break }
        }
        unlink(tempURL.path)
        throw CaptureStorageError.writeFailed
    }

    @MainActor
    @discardableResult
    public static func copyToPasteboard(_ image: CGImage) -> Bool {
        guard let pngData = try? encode(image, format: .png) else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setData(pngData, forType: .png)
        if let tiffData = NSBitmapImageRep(cgImage: image).tiffRepresentation {
            item.setData(tiffData, forType: .tiff)
        }
        return pasteboard.writeObjects([item])
    }

    public static func cropIndependent(_ image: CGImage, to rect: CGRect) -> CGImage? {
        guard let cropped = image.cropping(to: rect) else { return nil }
        let colorSpace = cropped.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: cropped.width,
            height: cropped.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            return cropped
        }
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
        return context.makeImage() ?? cropped
    }
}
