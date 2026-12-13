import Foundation
import ZIPFoundation

enum PluginArchive {
    static let maximumExpandedBytes = 256_000_000
    private static let maximumArchiveBytes = 128_000_000
    private static let maximumEntries = 4096

    /// Only the callback uses the extracted files. The original and its
    /// Debian control archive are never used as installation sources.
    static func withAssets<T>(at source: URL, _ consume: ([URL], String?) throws -> T) throws -> T {
        if PluginKind(source) != nil { return try consume([source], nil) }
        let format = source.pathExtension.lowercased()
        guard format == "zip" || format == "deb" else {
            throw DockError.invalid("请选择 .dylib、.framework、.bundle、.zip 或 .deb。")
        }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
              size > 0, size <= maximumArchiveBytes else {
            throw DockError.invalid("请选择不超过 128 MB 的 ZIP 或 DEB 插件包。")
        }
        let manager = FileManager.default
        let temporary = manager.temporaryDirectory.appendingPathComponent("SignDock-Plugin-" + UUID().uuidString, isDirectory: true)
        let root = temporary.appendingPathComponent("Contents", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: temporary) }
        var extraction = Extraction(root: root)
        if format == "zip" {
            try extraction.extractZip(source)
        } else {
            let data = try Data(contentsOf: source, options: .mappedIfSafe)
            guard data.count <= maximumArchiveBytes else { throw invalidDeb() }
            let (payload, format) = try debPayload(data)
            let tar = temporary.appendingPathComponent("data.tar")
            try PluginTarCompression.write(payload, format: format, to: tar)
            try extraction.extractTar(tar)
        }

        let assets = try candidates(in: root)
        guard assets.count <= SigningLibraries.maximumCount else { throw DockError.invalid("插件包最多包含 32 个插件项目。") }
        guard !assets.isEmpty else { throw DockError.invalid("包内没有找到 .dylib、.framework 或资源 .bundle。") }
        return try consume(assets, source.lastPathComponent)
    }

    private static func candidates(in root: URL) throws -> [URL] {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let entries = manager.enumerator(at: root, includingPropertiesForKeys: keys, options: .skipsHiddenFiles) else {
            throw DockError.invalid("无法读取插件包内容。")
        }
        var files: [URL] = []
        for case let url as URL in entries {
            try Task.checkCancellation()
            let isDirectory = try url.resourceValues(forKeys: Set(keys)).isDirectory == true
            let excluded = url.lastPathComponent == "__MACOSX" || ["app", "appex", "xpc"].contains(url.pathExtension.lowercased())
            if !excluded, let kind = PluginKind(url), isDirectory == (kind != .dylib) {
                files.append(url)
                if isDirectory { entries.skipDescendants() }
            } else if isDirectory && excluded {
                entries.skipDescendants()
            }
        }
        return files.sorted { $0.path < $1.path }
    }

    /// The Debian package is an ar archive. Locate the one supported data member.
    private static func debPayload(_ bytes: Data) throws -> (Data, String) {
        let magic = Data("!<arch>\n".utf8)
        guard bytes.starts(with: magic) else { throw invalidDeb() }
        var offset = magic.count
        var foundVersion = false
        var payload: (Data, String)?
        var members = 0
        while offset < bytes.count {
            members += 1
            guard members <= 64, bytes.count - offset >= 60,
                  bytes[offset + 58] == 0x60, bytes[offset + 59] == 0x0a,
                  let length = Int(String(decoding: bytes[(offset + 48)..<(offset + 58)], as: UTF8.self)
                    .trimmingCharacters(in: .whitespaces)),
                  length >= 0, length <= bytes.count - offset - 60 else { throw invalidDeb() }
            let headerName = String(decoding: bytes[offset..<(offset + 16)], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            let name = headerName.hasSuffix("/") ? String(headerName.dropLast()) : headerName
            let start = offset + 60
            let end = start + length
            let member = bytes[start..<end]
            if name == "debian-binary" {
                guard members == 1, member == Data("2.0\n".utf8) else { throw invalidDeb() }
                foundVersion = true
            } else if name == "data.tar" || name.hasPrefix("data.tar.") {
                guard foundVersion, payload == nil, !member.isEmpty else { throw invalidDeb() }
                payload = (member, name)
            }
            offset = end + (length % 2)
            guard offset <= bytes.count else { throw invalidDeb() }
        }
        guard let payload else { throw invalidDeb() }
        return payload
    }

    private static func invalidDeb() -> DockError { .invalid("DEB 包格式无效，或缺少唯一的 data.tar 成员。") }

    private struct Extraction {
        let root: URL
        private var paths = Set<String>()
        private var size: UInt64 = 0
        private let manager = FileManager.default

        init(root: URL) { self.root = root }

        mutating func extractZip(_ source: URL) throws {
            let zip = try Archive(url: source, accessMode: .read)
            for entry in zip {
                try Task.checkCancellation()
                guard entry.type == .file || entry.type == .directory else {
                    throw DockError.invalid("ZIP 插件包含有链接或其他不支持的条目。")
                }
                let count = entry.uncompressedSize
                let isDirectory = entry.type == .directory
                let destination = try entryURL(entry.path, isDirectory: isDirectory, count: count)
                if !isDirectory, let destination {
                    guard manager.createFile(atPath: destination.path, contents: nil) else { throw invalidEntry() }
                    let handle = try FileHandle(forWritingTo: destination)
                    defer { try? handle.close() }
                    var written: UInt64 = 0
                    let crc = try zip.extract(entry) { chunk in
                        try Task.checkCancellation()
                        guard UInt64(chunk.count) <= count - written else { throw invalidEntry() }
                        try handle.write(contentsOf: chunk)
                        written += UInt64(chunk.count)
                    }
                    guard written == count, crc == entry.checksum else { throw invalidEntry() }
                }
            }
        }

        mutating func extractTar(_ source: URL) throws {
            let tar = try Data(contentsOf: source, options: .mappedIfSafe)
            var offset = 0
            var longName: String?
            while tar.count - offset >= 512 {
                try Task.checkCancellation()
                let block = tar[offset..<(offset + 512)]
                if block.allSatisfy({ $0 == 0 }) {
                    guard longName == nil, tar[offset...].allSatisfy({ $0 == 0 }) else { throw invalidEntry() }
                    return
                }
                let header = Array(block)
                let checksum = header.enumerated().reduce(0) { $0 + ((148..<156).contains($1.offset) ? 32 : Int($1.element)) }
                guard let count = octal(header[124..<136]), count <= tar.count - offset - 512,
                      octal(header[148..<156]) == checksum else { throw invalidEntry() }
                let start = offset + 512
                let body = tar[start..<(start + count)]
                let paddedCount = ((count + 511) / 512) * 512
                guard paddedCount <= tar.count - start else { throw invalidEntry() }
                offset = start + paddedCount

                switch header[156] {
                case 0x4c: // GNU long path
                    guard longName == nil, count <= 1025, let name = tarString(body) else { throw invalidEntry() }
                    longName = name
                case 0x78: // POSIX local extended header
                    guard longName == nil, count <= 65_536 else { throw invalidEntry() }
                    longName = try paxPath(body)
                case 0, 0x30, 0x35:
                    let directory = header[156] == 0x35
                    guard let basename = tarString(header[0..<100]),
                          let prefix = tarString(header[345..<500]) else { throw invalidEntry() }
                    let name = longName ?? (header[257..<263].elementsEqual([117, 115, 116, 97, 114, 0]) && !prefix.isEmpty
                        ? prefix + "/" + basename : basename)
                    longName = nil
                    if let destination = try entryURL(name, isDirectory: directory, count: UInt64(count)), !directory {
                        try body.write(to: destination, options: .withoutOverwriting)
                    }
                default:
                    throw DockError.invalid("DEB 的 TAR 载荷含有链接或不支持的扩展条目。")
                }
            }
            throw invalidEntry()
        }

        private func tarString<C: Collection>(_ bytes: C) -> String? where C.Element == UInt8 {
            String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8)
        }

        private func octal(_ bytes: ArraySlice<UInt8>) -> Int? {
            let value = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces.union(.controlCharacters))
            guard !value.isEmpty, value.allSatisfy({ ("0"..."7").contains($0) }) else { return nil }
            return Int(value, radix: 8)
        }

        private func paxPath(_ bytes: Data) throws -> String? {
            var offset = bytes.startIndex
            var path: String?
            while offset < bytes.endIndex {
                guard let space = bytes[offset...].prefix(9).firstIndex(of: 0x20),
                      let length = Int(String(decoding: bytes[offset..<space], as: UTF8.self)),
                      length > space - offset + 3, length <= bytes.endIndex - offset else { throw invalidEntry() }
                let end = offset + length
                let record = bytes[(space + 1)..<(end - 1)]
                guard bytes[end - 1] == 0x0a, let split = record.firstIndex(of: 0x3d) else { throw invalidEntry() }
                let key = String(decoding: record[..<split], as: UTF8.self)
                guard key != "size", key != "linkpath", !key.hasPrefix("GNU.sparse") else { throw invalidEntry() }
                if key == "path" {
                    guard path == nil, let value = String(bytes: record[(split + 1)...], encoding: .utf8) else { throw invalidEntry() }
                    path = value
                }
                offset = end
            }
            return path
        }

        private mutating func entryURL(_ name: String, isDirectory: Bool, count: UInt64) throws -> URL? {
            var path = name.hasPrefix("./") ? String(name.dropFirst(2)) : name
            if isDirectory, path.hasSuffix("/") { path.removeLast() }
            if isDirectory, count == 0, name == "." || name == "./" { return nil }
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !path.isEmpty, path.utf8.count <= 1024, !path.contains("\\"),
                  path.rangeOfCharacter(from: .controlCharacters) == nil, parts.count <= 24,
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }),
                  !isDirectory || count == 0,
                  count <= UInt64(PluginArchive.maximumExpandedBytes) - size, paths.count < PluginArchive.maximumEntries,
                  paths.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted else {
                throw invalidEntry()
            }
            size += count
            let destination = root.appendingPathComponent(path, isDirectory: isDirectory)
            let parent = isDirectory ? destination : destination.deletingLastPathComponent()
            try manager.createDirectory(at: parent, withIntermediateDirectories: true)
            guard isDirectory || !manager.fileExists(atPath: destination.path) else { throw invalidEntry() }
            return destination
        }

        private func invalidEntry() -> DockError {
            .invalid("插件包含有无效或重复的路径、损坏的文件，或超出解包上限。")
        }
    }
}
