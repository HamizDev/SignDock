import Foundation
import Combine
import CryptoKit
import ZIPFoundation

struct LibraryItem: Codable, Identifiable, Sendable, Equatable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case original, edited, signed
    }

    let id: UUID
    var displayName: String
    var fileName: String
    let bundleIdentifier: String
    let version: String
    let build: String
    let size: Int64
    let importedAt: Date
    let kind: Kind
    let sha256: String
    let sourceURL: URL?
    let matchedSourceChecksum: Bool
}

enum LibraryPolicy {
    static let maximumIPABytes: Int64 = 2_000_000_000
    static let maximumIndexBytes = 8_000_000

    static func fileName(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = value.lowercased().hasSuffix(".ipa") ? String(value.dropLast(4)) : value
        guard !base.isEmpty, !base.hasPrefix("."), base.utf8.count <= 180,
              !base.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              !base.contains("/"), !base.contains("\\"), !base.contains(":") else {
            throw DockError.invalid(String(localized: "Use a name without slashes, colons or control characters.", table: "Library"))
        }
        return base + ".ipa"
    }

    static func initialFileName(_ input: String) -> String {
        (try? fileName(input)) ?? "Application.ipa"
    }

    static func normalizeSHA256(_ value: String) throws -> String {
        let hash = value.lowercased()
        guard hash.count == 64, hash.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw DockError.invalid(String(localized: "The source contains an invalid SHA-256 checksum.", table: "Library"))
        }
        return hash
    }

    static func hashFile(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func verifyArchive(at url: URL) throws {
        let archive = try Archive(url: url, accessMode: .read)
        let maximumUnpacked: UInt64 = 8_000_000_000
        var total: UInt64 = 0
        for entry in archive {
            guard entry.uncompressedSize <= maximumUnpacked - total else {
                throw DockError.invalid(String(localized: "The IPA expands beyond the 8 GB limit.", table: "Library"))
            }
            total += entry.uncompressedSize
        }
        for entry in archive where entry.type == .file {
            try Task.checkCancellation()
            var written: UInt64 = 0
            let crc = try archive.extract(entry) { chunk in
                try Task.checkCancellation()
                guard UInt64(chunk.count) <= entry.uncompressedSize - written else {
                    throw DockError.invalid(String(localized: "An IPA entry exceeds its declared size.", table: "Library"))
                }
                written += UInt64(chunk.count)
            }
            guard written == entry.uncompressedSize, crc == entry.checksum else {
                throw DockError.invalid(String(localized: "An IPA entry failed its CRC integrity check.", table: "Library"))
            }
        }
    }
}

/// The index lives outside Documents; only IPA archives are shared with Files.
/// Neither certificate material nor profile/password data belongs in this store.
@MainActor
final class IPALibraryStore: ObservableObject {
    @Published private(set) var items: [LibraryItem] = []
    @Published private(set) var lastError: String?
    let rootURL: URL
    private let indexURL: URL
    private var available = false

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.size } }

    init(rootURL: URL? = nil, indexURL: URL? = nil) {
        let manager = FileManager.default
        self.rootURL = rootURL ?? manager.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("IPAs", isDirectory: true)
        self.indexURL = indexURL ?? manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SignDock", isDirectory: true).appendingPathComponent("ipa-library.json")
        do {
            try manager.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
            try manager.createDirectory(at: self.indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if manager.fileExists(atPath: self.indexURL.path) {
                let size = try self.indexURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= LibraryPolicy.maximumIndexBytes else {
                    throw DockError.invalid(String(localized: "The file library index is too large.", table: "Library"))
                }
                let decoded = try JSONDecoder().decode([LibraryItem].self, from: Data(contentsOf: self.indexURL))
                guard decoded.count <= 10_000, Set(decoded.map(\.id)).count == decoded.count,
                      decoded.allSatisfy({ (try? LibraryPolicy.fileName($0.fileName)) == $0.fileName && $0.size > 0 && $0.size <= LibraryPolicy.maximumIPABytes }) else {
                    throw DockError.invalid(String(localized: "The file library index is invalid.", table: "Library"))
                }
                items = decoded
            }
            // Recover a delete interrupted before the index transaction committed.
            for item in items {
                let original = self.rootURL.appendingPathComponent(item.id.uuidString, isDirectory: true)
                let tombstone = self.rootURL.appendingPathComponent(".delete-" + item.id.uuidString, isDirectory: true)
                if !manager.fileExists(atPath: original.path), manager.fileExists(atPath: tombstone.path) {
                    try manager.moveItem(at: tombstone, to: original)
                }
            }
            available = true
        } catch {
            // Do not overwrite a damaged/unreadable index with an empty one.
            lastError = error.localizedDescription
        }
    }

    func fileURL(for item: LibraryItem) throws -> URL {
        guard let known = items.first(where: { $0.id == item.id }) else {
            throw DockError.invalid(String(localized: "This file is no longer in the library.", table: "Library"))
        }
        let url = try storageURL(for: known)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw DockError.invalid(String(localized: "The IPA file is missing or is not a regular file.", table: "Library"))
        }
        return url
    }

    /// This is also the entry point for the editor and signer. Callers may mark
    /// an output .signed only after the native signing engine verifies it.
    @discardableResult
    func importIPA(at source: URL, kind: LibraryItem.Kind = .original, sourceURL: URL? = nil,
                   expectedSHA256: String? = nil, expectedBundleID: String? = nil,
                   expectedVersion: String? = nil, expectedBuild: String? = nil) async throws -> LibraryItem {
        try requireAvailable()
        guard items.count < 10_000, source.isFileURL else {
            throw DockError.invalid(String(localized: "Select a local IPA file.", table: "Library"))
        }
        let expected = try expectedSHA256.map(LibraryPolicy.normalizeSHA256)
        let root = rootURL
        let id = UUID()
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: true)
        let worker = Task.detached(priority: .userInitiated) {
            let manager = FileManager.default
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isSymbolicLink != true else { throw DockError.invalid("请选择原始文件或 .app 文件夹。") }
            let staging = root.appendingPathComponent(".import-" + id.uuidString, isDirectory: true)
            try manager.createDirectory(at: staging, withIntermediateDirectories: false)
            defer { try? manager.removeItem(at: staging) }
            let temporaryIPA = staging.appendingPathComponent("Import.ipa")
            try Task.checkCancellation()
            if values.isDirectory == true {
                try IPAEditor.packageAppFolder(source, output: temporaryIPA)
            } else {
                guard values.isRegularFile == true,
                      let size = values.fileSize, size > 0, Int64(size) <= LibraryPolicy.maximumIPABytes else {
                    throw DockError.invalid(String(localized: "Select a regular IPA file no larger than 2 GB.", table: "Library"))
                }
                try manager.copyItem(at: source, to: temporaryIPA)
            }
            try Task.checkCancellation()
            // Inspect the copy, so a file-provider change cannot change metadata
            // between validation and persistence.
            let info = try IPAEditor.inspect(temporaryIPA)
            try LibraryPolicy.verifyArchive(at: temporaryIPA)
            guard expectedBundleID.map({ $0 == info.bundle }) ?? true,
                  expectedVersion.map({ $0 == info.version }) ?? true,
                  expectedBuild.map({ $0 == info.build }) ?? true else {
                throw DockError.invalid(String(localized: "The downloaded IPA does not match the source's Bundle ID or version.", table: "Library"))
            }
            let hash = try LibraryPolicy.hashFile(at: temporaryIPA)
            guard expected.map({ $0 == hash }) ?? true else {
                throw DockError.invalid(String(localized: "The downloaded IPA failed the source's SHA-256 check.", table: "Library"))
            }
            let filename = LibraryPolicy.initialFileName(info.name)
            let finalInStaging = staging.appendingPathComponent(filename)
            if temporaryIPA != finalInStaging { try manager.moveItem(at: temporaryIPA, to: finalInStaging) }
            #if os(iOS)
            try manager.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: finalInStaging.path)
            #endif
            try Task.checkCancellation()
            try manager.moveItem(at: staging, to: directory)
            return LibraryItem(id: id, displayName: String(filename.dropLast(4)), fileName: filename,
                               bundleIdentifier: info.bundle, version: info.version, build: info.build,
                               size: info.size, importedAt: Date(), kind: kind, sha256: hash,
                               sourceURL: sourceURL, matchedSourceChecksum: expected != nil)
        }
        do {
            let item = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            let next = [item] + items
            try persist(next)
            items = next
            lastError = nil
            return item
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func rename(_ item: LibraryItem, to name: String) throws {
        try requireAvailable()
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        let old = items[index]
        let filename = try LibraryPolicy.fileName(name)
        guard filename != old.fileName else { return }
        let originalURL = try fileURL(for: old)
        var changed = old
        changed.fileName = filename
        changed.displayName = String(filename.dropLast(4))
        let target = try storageURL(for: changed)
        try FileManager.default.moveItem(at: originalURL, to: target)
        do {
            var next = items
            next[index] = changed
            try persist(next)
            items = next
        } catch {
            try? FileManager.default.moveItem(at: target, to: originalURL)
            throw error
        }
    }

    func remove(_ item: LibraryItem) throws {
        try requireAvailable()
        guard items.contains(where: { $0.id == item.id }) else { return }
        let directory = rootURL.appendingPathComponent(item.id.uuidString, isDirectory: true)
        let tombstone = rootURL.appendingPathComponent(".delete-" + item.id.uuidString, isDirectory: true)
        let exists = FileManager.default.fileExists(atPath: directory.path)
        if exists { try FileManager.default.moveItem(at: directory, to: tombstone) }
        do {
            let next = items.filter { $0.id != item.id }
            try persist(next)
            items = next
            if exists { try? FileManager.default.removeItem(at: tombstone) }
        } catch {
            if exists { try? FileManager.default.moveItem(at: tombstone, to: directory) }
            throw error
        }
    }

    private func storageURL(for item: LibraryItem) throws -> URL {
        guard try LibraryPolicy.fileName(item.fileName) == item.fileName else {
            throw DockError.invalid(String(localized: "Invalid file name.", table: "Library"))
        }
        let url = rootURL.appendingPathComponent(item.id.uuidString, isDirectory: true).appendingPathComponent(item.fileName)
        let rootPath = rootURL.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(rootPath) else {
            throw DockError.invalid(String(localized: "The file is outside the IPA library.", table: "Library"))
        }
        return url
    }

    private func requireAvailable() throws {
        guard available else { throw DockError.invalid(lastError ?? String(localized: "The IPA library is unavailable.", table: "Library")) }
    }

    private func persist(_ next: [LibraryItem]) throws {
        let bytes = try JSONEncoder().encode(next)
        guard bytes.count <= LibraryPolicy.maximumIndexBytes else {
            throw DockError.invalid(String(localized: "The file library index is too large.", table: "Library"))
        }
        try bytes.write(to: indexURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
