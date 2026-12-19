import AppKit
import MacPowerToysCore

enum RecordingError: String, LocalizedError {
    case directory = "目录失效或不可写，请重新选择目录。"
    case space = "可用空间不足，未写入的尾段可能丢失。"
    case audio = "音频片段不完整或无法读取，请重试或另存可读部分。"
    case interrupted = "录音中断，尾段可能丢失，请恢复已录部分。"
    case permission = "请在系统设置中允许使用麦克风。"
    case busy = "麦克风正由语音输入或另一录音使用。"
    case inactive = "录音已停用或系统已挂起。"
    var errorDescription: String? { rawValue }
}

final class DirectoryAccess: Sendable {
    let url: URL
    private let scoped: Bool
    init(_ url: URL) throws {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
        try RecordingDirectoryManager.check(url)
    }
    deinit { if scoped { url.stopAccessingSecurityScopedResource() } }
}

public enum RecordingDirectoryManager {
    static func defaultURL(audio: Bool) -> URL {
        (audio ? URL.musicDirectory : URL.documentsDirectory).appending(path: "MacPowerToys")
    }

    static func resolve(_ settings: RecordingPreferencesRecord, audio: Bool) throws -> DirectoryAccess {
        let bookmark = audio ? settings.audioDirectoryBookmarkBase64 : settings.textDirectoryBookmarkBase64
        let path = audio ? settings.audioDirectoryDisplayPath : settings.textDirectoryDisplayPath
        guard let bookmark else {
            guard path == nil else { throw RecordingError.directory }
            let url = defaultURL(audio: audio)
            try check(url.deletingLastPathComponent())
            guard mkdir(url.path, 0o700) == 0 || errno == EEXIST else { throw RecordingError.directory }
            return try DirectoryAccess(url)
        }
        var stale = false
        guard let data = Data(base64Encoded: bookmark),
              let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                 bookmarkDataIsStale: &stale), !stale, url.path == path
        else { throw RecordingError.directory }
        return try DirectoryAccess(url)
    }

    @MainActor static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func bookmark(_ url: URL) throws -> String {
        try check(url)
        return try url.bookmarkData(options: .withSecurityScope).base64EncodedString()
    }

    @discardableResult static func inspect(_ url: URL, directory: Bool) throws -> stat {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | (directory ? O_DIRECTORY : 0))
        guard fd >= 0 else { throw RecordingError.directory }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0,
              directory || (info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1)
        else { throw RecordingError.directory }
        return info
    }

    static func check(_ url: URL, reserve: Int64 = 0) throws {
        try inspect(url, directory: true)
        guard access(url.path, W_OK | X_OK) == 0 else { throw RecordingError.directory }
        var fs = statfs()
        guard statfs(url.path, &fs) == 0, Int64(fs.f_bavail) * Int64(fs.f_bsize) > reserve
        else { throw RecordingError.space }
    }

    static func commit(_ temp: URL, in directory: URL, name: String, ext: String) throws -> URL {
        try inspect(temp, directory: false)
        try check(directory)
        guard !name.contains("/"), !name.isEmpty else { throw RecordingError.directory }
        for index in 1...10000 {
            try Task.checkCancellation()
            let suffix = index == 1 ? "" : " (\(index))"
            let url = directory.appending(path: "\(name)\(suffix).\(ext)")
            if renamex_np(temp.path, url.path, UInt32(RENAME_EXCL)) == 0 { return url }
            if errno != EEXIST { break }
        }
        throw RecordingError.directory
    }

    static func save(_ text: String, name: String, in directory: URL) throws -> URL {
        try check(directory)
        let temp = directory.appending(path: ".\(UUID()).txt")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY, 0o600)
        guard fd >= 0 else { throw RecordingError.directory }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: Data(text.utf8))
            try handle.synchronize()
            try handle.close()
            return try commit(temp, in: directory, name: name, ext: "txt")
        } catch {
            unlink(temp.path)
            throw error
        }
    }
}
