import Foundation
import ZIPFoundation

struct LocalFileItem: Identifiable, Sendable {
    let url: URL
    let directory: Bool
    let size: Int
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

struct LocalFileTools: Sendable {
    let root: URL
    private static let maximumBytes = 2_000_000_000

    init(root: URL = URL.documentsDirectory.appendingPathComponent("文件", isDirectory: true)) {
        self.root = root
    }

    func list(_ folder: URL, search: String = "") throws -> [LocalFileItem] {
        if folder == root { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        let directory = try checked(folder)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let manager = FileManager.default
        let files: [URL]
        if search.isEmpty {
            files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        } else {
            guard let enumerator = manager.enumerator(at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles) else {
                throw DockError.invalid("无法搜索这个文件夹。")
            }
            var found: [URL] = []
            var inspected = 0
            for case let url as URL in enumerator {
                try Task.checkCancellation()
                inspected += 1
                guard inspected <= 50_000 else { throw DockError.invalid("请缩小搜索范围到一个子目录。") }
                if url.lastPathComponent.localizedStandardContains(search) { found.append(url) }
            }
            files = found
        }
        return files.compactMap { url in
            guard let info = try? url.resourceValues(forKeys: keys),
                  info.isSymbolicLink != true, info.isDirectory == true || info.isRegularFile == true else { return nil }
            return LocalFileItem(url: url, directory: info.isDirectory == true, size: info.fileSize ?? 0)
        }.sorted {
            if $0.directory != $1.directory { return $0.directory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func importFile(_ source: URL, into folder: URL) throws {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let info = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size <= Self.maximumBytes else { throw DockError.invalid("请选择不超过 2 GB 的文件。") }
        let target = try path(named: source.lastPathComponent, in: folder)
        try FileManager.default.copyItem(at: source, to: target)
    }

    func makeFolder(_ name: String, in parent: URL) throws {
        try FileManager.default.createDirectory(at: path(named: name, in: parent), withIntermediateDirectories: false)
    }

    func rename(_ item: LocalFileItem, to name: String) throws {
        if name == item.name { return }
        try FileManager.default.moveItem(at: checked(item.url), to: path(named: name, in: item.url.deletingLastPathComponent()))
    }

    func duplicate(_ item: LocalFileItem, into folder: URL, move: Bool = false) throws {
        let source = try checked(item.url)
        let destination = try checked(folder)
        guard !destination.pathComponents.starts(with: source.pathComponents) else {
            throw DockError.invalid("请选择另一个文件夹。")
        }
        let file = try path(named: item.name, in: destination)
        if move { try FileManager.default.moveItem(at: source, to: file) }
        else { try FileManager.default.copyItem(at: source, to: file) }
    }

    func remove(_ item: LocalFileItem) throws {
        let url = try checked(item.url)
        guard url != root.standardizedFileURL.resolvingSymlinksInPath() else { throw DockError.invalid("请选择要删除的子目录。") }
        try FileManager.default.removeItem(at: url)
    }

    func archive(_ item: LocalFileItem) throws {
        let source = try checked(item.url)
        let target = try path(named: item.name + ".zip", in: item.url.deletingLastPathComponent())
        let staged = target.deletingLastPathComponent().appendingPathComponent(".zip-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staged) }
        let archive = try Archive(url: staged, accessMode: .create)
        try archive.addEntry(with: source.lastPathComponent, fileURL: source, compressionMethod: .deflate)
        if item.directory {
            guard let files = FileManager.default.enumerator(at: source, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey]) else {
                throw DockError.invalid("无法压缩这个文件夹。")
            }
            var total = 0
            var count = 0
            for case let file as URL in files {
                try Task.checkCancellation()
                let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey])
                let size = values.isRegularFile == true ? values.fileSize ?? Self.maximumBytes + 1 : 0
                guard values.isSymbolicLink != true, values.isDirectory == true || values.isRegularFile == true,
                      count < 100_000, size >= 0, size <= Self.maximumBytes - total else {
                    throw DockError.invalid("文件夹包含链接，或超出压缩大小限制。")
                }
                count += 1; total += size
                let entry = file.pathComponents.dropFirst(source.pathComponents.count - 1).joined(separator: "/")
                _ = try Self.archivePath(entry)
                try archive.addEntry(with: entry, fileURL: file, compressionMethod: .deflate)
            }
        }
        try FileManager.default.moveItem(at: staged, to: target)
    }

    func extract(_ item: LocalFileItem) throws {
        let archive = try Archive(url: checked(item.url), accessMode: .read)
        let folder = item.url.deletingLastPathComponent()
        let output = try path(named: item.url.deletingPathExtension().lastPathComponent + " 解压", in: folder)
        let staging = folder.appendingPathComponent(".unzip-" + UUID().uuidString, isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        var seen = Set<String>()
        var total: UInt64 = 0
        for entry in archive {
            try Task.checkCancellation()
            let path = try Self.archivePath(entry.path)
            guard seen.count < 100_000, entry.type != .symlink,
                  seen.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted,
                  entry.uncompressedSize <= UInt64(Self.maximumBytes) - total else {
                throw DockError.invalid("压缩包包含链接、同名文件或超出解压限制。")
            }
            total += entry.uncompressedSize
            let url = staging.appendingPathComponent(path, isDirectory: entry.type == .directory)
            if entry.type == .directory {
                try manager.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard manager.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                var written: UInt64 = 0
                let checksum = try archive.extract(entry) { chunk in
                    try Task.checkCancellation()
                    guard UInt64(chunk.count) <= entry.uncompressedSize - written else { throw CocoaError(.fileReadCorruptFile) }
                    try handle.write(contentsOf: chunk)
                    written += UInt64(chunk.count)
                }
                guard written == entry.uncompressedSize, checksum == entry.checksum else { throw CocoaError(.fileReadCorruptFile) }
            }
        }
        try manager.moveItem(at: staging, to: output)
    }

    func checked(_ url: URL) throws -> URL {
        let base = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let result = url.resolvingSymlinksInPath().standardizedFileURL
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey])
        guard result.pathComponents.starts(with: base), values.isSymbolicLink != true,
              values.isDirectory == true || values.isRegularFile == true else { throw DockError.invalid("文件不在当前管理目录。") }
        return result
    }

    private func path(named name: String, in folder: URL) throws -> URL {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.hasPrefix("."), !name.isEmpty, name.utf8.count <= 240, !name.contains("/"), !name.contains("\\"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else { throw DockError.invalid("文件名包含不支持的字符。") }
        let url = try checked(folder).appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
        return url
    }

    static func archivePath(_ path: String) throws -> String {
        let normalized = path.hasSuffix("/") ? String(path.dropLast()) : path
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: false)
        guard normalized.utf8.count <= 2048, !normalized.contains("\\"), !normalized.contains("\0"),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw DockError.invalid("压缩包中出现无效路径。")
        }
        return normalized
    }

    static func hexBytes(_ value: String) throws -> Data {
        let bytes = Array(value.utf8.filter { ![9, 10, 13, 32].contains($0) })
        guard bytes.count % 2 == 0, bytes.count <= 8192 else {
            throw DockError.invalid("请输入偶数个十六进制字符，总大小不超过 4 KB。")
        }
        var data = Data()
        for offset in stride(from: 0, to: bytes.count, by: 2) {
            let hex = String(decoding: bytes[offset...offset + 1], as: UTF8.self)
            guard let byte = UInt8(hex, radix: 16), hex.allSatisfy(\.isHexDigit) else {
                throw DockError.invalid("请输入 0–9 和 A–F。")
            }
            data.append(byte)
        }
        return data
    }
}
