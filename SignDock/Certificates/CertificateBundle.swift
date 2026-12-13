import Foundation
import ZIPFoundation

struct CertificateBundle: Sendable {
    let p12: Data?
    let profiles: [Data]

    init(data: Data) throws {
        let archive = try Archive(data: data, accessMode: .read)
        var identities: [Data] = []
        var profiles: [Data] = []
        var names = Set<String>()
        var total: UInt64 = 0
        for entry in archive {
            try Task.checkCancellation()
            let path = try LocalFileTools.archivePath(entry.path)
            guard entry.type != .symlink, names.count < 512,
                  names.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted else {
                throw DockError.invalid("证书 ZIP 包含链接或不支持的重复文件。")
            }
            guard entry.type == .file,
                  let kind = CertificateFileKind(url: URL(fileURLWithPath: path)), kind != .archive else { continue }
            guard entry.uncompressedSize <= UInt64(kind.limit), entry.uncompressedSize <= 8_000_000 - total,
                  entry.uncompressedSize > 0 else { throw CertificateStoreError.tooLarge }
            total += entry.uncompressedSize
            var bytes = Data()
            let crc = try archive.extract(entry) { chunk in
                guard UInt64(chunk.count) <= entry.uncompressedSize - UInt64(bytes.count) else { throw CocoaError(.fileReadCorruptFile) }
                bytes.append(chunk)
            }
            guard crc == entry.checksum, UInt64(bytes.count) == entry.uncompressedSize else { throw CocoaError(.fileReadCorruptFile) }
            if kind == .identity {
                guard identities.isEmpty else { throw DockError.invalid("同一个 ZIP 只支持一张 P12，请解压后逐张导入。") }
                identities.append(bytes)
            } else {
                guard profiles.count < 128 else { throw CertificateStoreError.tooMany }
                profiles.append(bytes)
            }
        }
        guard !identities.isEmpty || !profiles.isEmpty else { throw CertificateFileError.unsupported }
        p12 = identities.first
        self.profiles = profiles
    }

    static func backup(p12: Data, profiles: [StoredProfile]) throws -> Data {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SignDock-Backup-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
            attributes: [.protectionKey: FileProtectionType.complete])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Certificate.zip")
        let archive = try Archive(url: file, accessMode: .create)
        try add(p12, path: "Identity.p12", archive: archive)
        for (index, profile) in profiles.enumerated() {
            try add(profile.data, path: "Profiles/Profile-\(index + 1).mobileprovision", archive: archive)
        }
        let bytes = try Data(contentsOf: file)
        guard bytes.count <= CertificateFileKind.archive.limit else { throw CertificateStoreError.tooLarge }
        return bytes
    }

    private static func add(_ bytes: Data, path: String, archive: Archive) throws {
        try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: .deflate) { offset, count in
            let start = Int(offset)
            return bytes.subdata(in: start..<start + count)
        }
    }
}
