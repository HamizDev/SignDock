import Foundation
import Combine

@MainActor
final class SourceStore: ObservableObject {
    @Published private(set) var sources: [SourceRecord] = []
    @Published private(set) var refreshingIDs = Set<UUID>()
    @Published private(set) var adding = false
    @Published private(set) var downloadingName: String?
    @Published private(set) var downloadProgress: TransferProgress?
    @Published private(set) var lastError: String?

    private let indexURL: URL
    private var available = false
    private var activeDownload: BoundedDownload?
    private var verificationTask: Task<LibraryItem, Error>?
    private var downloadID: UUID?
    private var cancelledDownload = false

    init(indexURL: URL? = nil) {
        self.indexURL = indexURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SignDock", isDirectory: true).appendingPathComponent("software-sources.json")
        do {
            try FileManager.default.createDirectory(at: self.indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: self.indexURL.path) {
                let size = try self.indexURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 32_000_000 else { throw DockError.invalid("Source index is too large.") }
                let decoded = try JSONDecoder().decode([SourceRecord].self, from: Data(contentsOf: self.indexURL))
                guard decoded.count <= 50, Set(decoded.map(\.id)).count == decoded.count else {
                    throw DockError.invalid("Source index is invalid.")
                }
                for source in decoded {
                    _ = try SourceURLPolicy.validate(source.url)
                    for release in source.apps.flatMap(\.releases) { _ = try SourceURLPolicy.validate(release.downloadURL) }
                    for release in source.gitHubAssets ?? [] { _ = try SourceURLPolicy.validate(release.url) }
                }
                sources = decoded
            }
            available = true
        } catch { lastError = error.localizedDescription }
    }

    @discardableResult
    func add(_ input: String) async throws -> SourceRecord {
        try requireAvailable()
        guard !adding, sources.count < 50,
              let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw DockError.invalid(String(localized: "Enter a source URL. You can save up to 50 sources.", table: "Library"))
        }
        let checked = try SourceURLPolicy.validate(url)
        guard !sources.contains(where: { $0.url == checked }) else {
            throw DockError.invalid(String(localized: "This source has already been added.", table: "Library"))
        }
        adding = true
        defer { adding = false }
        let source = try await fetchSource(url: checked, id: UUID())
        let next = sources + [source]
        try persist(next)
        sources = next
        lastError = nil
        return source
    }

    func refresh(_ source: SourceRecord) async throws {
        try requireAvailable()
        guard !refreshingIDs.contains(source.id), sources.contains(where: { $0.id == source.id }) else { return }
        refreshingIDs.insert(source.id)
        defer { refreshingIDs.remove(source.id) }
        let updated = try await fetchSource(url: source.url, id: source.id)
        guard source.identifier == updated.identifier else {
            throw DockError.invalid(String(localized: "The source identifier changed. Remove and add it again after reviewing the URL.", table: "Library"))
        }
        guard let index = sources.firstIndex(where: { $0.id == source.id }) else { return }
        var next = sources
        next[index] = updated
        try persist(next)
        sources = next
        lastError = nil
    }

    func remove(_ source: SourceRecord) throws {
        try requireAvailable()
        let next = sources.filter { $0.id != source.id }
        try persist(next)
        sources = next
    }

    @discardableResult
    func download(_ release: SourceRelease, app: SourceApplication, source: SourceRecord,
                  library: IPALibraryStore) async throws -> LibraryItem {
        guard let current = sources.first(where: { $0.id == source.id }),
              current.apps.contains(where: { $0.id == app.id && $0.releases.contains(release) }) else {
            throw DockError.invalid(String(localized: "This release is no longer in the saved source. Refresh the source.", table: "Library"))
        }
        return try await downloadIPA(at: release.downloadURL, name: app.name, source: source, size: release.size, hash: release.sha256,
                                     library: library, bundle: app.bundleIdentifier, version: release.version, build: release.buildVersion)
    }

    func downloadGitHubAsset(_ asset: GitHubReleaseAsset, source: SourceRecord, library: IPALibraryStore) async throws -> LibraryItem {
        guard sources.first(where: { $0.id == source.id })?.gitHubAssets?.contains(asset) == true else {
            throw DockError.invalid("发布附件已变化，请刷新软件源。")
        }
        return try await downloadIPA(at: asset.url, name: asset.fileName, source: source, size: asset.size, hash: asset.sha256, library: library)
    }

    private func downloadIPA(at url: URL, name: String, source: SourceRecord, size: Int64?, hash: String?,
                             library: IPALibraryStore, bundle: String? = nil, version: String? = nil, build: String? = nil) async throws -> LibraryItem {
        guard downloadingName == nil else {
            throw DockError.invalid(String(localized: "Another download is already running.", table: "Library"))
        }
        downloadingName = name
        let id = UUID()
        downloadID = id
        cancelledDownload = false
        downloadProgress = .init(received: 0, expected: size)
        let operation = BoundedDownload(limit: size ?? LibraryPolicy.maximumIPABytes) { [weak self] progress in
            Task { @MainActor in
                guard let self, self.downloadID == id else { return }
                self.downloadProgress = progress
            }
        }
        activeDownload = operation
        defer {
            activeDownload = nil
            verificationTask = nil
            downloadID = nil
            downloadingName = nil
            downloadProgress = nil
        }
        let local = try await operation.fetch(url)
        defer { try? FileManager.default.removeItem(at: local) }
        try Task.checkCancellation()
        guard !cancelledDownload else { throw CancellationError() }
        let actualSize = Int64(try local.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        guard size.map({ $0 == actualSize }) ?? true else {
            throw DockError.invalid(String(localized: "The downloaded size does not match the source.", table: "Library"))
        }
        // IPA inspection, SHA-256 verification and persistence run off the main
        // thread in the library. The original file is never launched.
        let verify = Task { @MainActor in
            try await library.importIPA(at: local, sourceURL: source.url, expectedSHA256: hash,
                                        expectedBundleID: bundle, expectedVersion: version, expectedBuild: build)
        }
        verificationTask = verify
        return try await withTaskCancellationHandler { try await verify.value } onCancel: { verify.cancel() }
    }

    func cancelDownload() {
        cancelledDownload = true
        activeDownload?.cancel()
        verificationTask?.cancel()
    }

    private func fetchSource(url: URL, id: UUID) async throws -> SourceRecord {
        let github = GitHubReleaseCatalog(url)
        let transfer = BoundedDownload(limit: SourceCatalog.maximumBytes, resourceTimeout: 90)
        let downloaded = try await transfer.fetch(github?.endpoint ?? url)
        let base = transfer.responseURL ?? url
        defer { try? FileManager.default.removeItem(at: downloaded) }
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            let bytes = try Data(contentsOf: downloaded)
            try Task.checkCancellation()
            if let github { return try github.parse(bytes, source: url, id: id) }
            return try SourceCatalog.parse(bytes, url: url, id: id, downloadBaseURL: base)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    private func requireAvailable() throws {
        guard available else { throw DockError.invalid(lastError ?? String(localized: "Software sources are unavailable.", table: "Library")) }
    }

    private func persist(_ next: [SourceRecord]) throws {
        let data = try JSONEncoder().encode(next)
        guard data.count <= 32_000_000 else {
            throw DockError.invalid(String(localized: "The saved sources exceed the metadata storage limit.", table: "Library"))
        }
        try data.write(to: indexURL, options: [.atomic, .completeFileProtection])
    }
}
