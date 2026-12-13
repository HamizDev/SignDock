import Foundation

struct WorkspaceDraft: Codable, Equatable, Sendable {
    var name: String
    var bundle: String
    var version: String
    var build: String
    var componentOverrides: [String: String] = [:]
    var profileOverrides: [String: String] = [:]
    var deviceUDID: String = ""
    var icon: Data?
    var libraries: [ProjectLibrary]?

    init(_ info: IPAInfo) {
        name = info.name
        bundle = info.bundle
        version = info.version
        build = info.build
    }

    /// Carry user edits forward by original component identifier, rather than
    /// by ZIP path. A newer version may rename its app or extension directory.
    func updating(from old: IPAInfo, to new: IPAInfo) -> Self {
        var next = self
        if name == old.name { next.name = new.name }
        if version == old.version { next.version = new.version }
        if build == old.build { next.build = new.build }
        next.componentOverrides = [:]
        for component in new.components.dropFirst() {
            if let previous = old.components.dropFirst().first(where: { $0.bundle == component.bundle }),
               let override = componentOverrides[previous.path] {
                next.componentOverrides[component.path] = override
            }
        }
        return next
    }
}

struct WorkspaceProject: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var itemID: UUID
    let originalBundle: String
    var draft: WorkspaceDraft
    var updatedAt: Date

    init(itemID: UUID, info: IPAInfo, draft: WorkspaceDraft) {
        id = UUID()
        self.itemID = itemID
        originalBundle = info.bundle
        self.draft = draft
        updatedAt = Date()
    }
}

struct WorkspaceProjects: Codable, Equatable {
    var entries: [WorkspaceProject] = []
    var currentID: UUID?

    static func load(from url: URL) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return .init() }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 24_000_000 else { throw DockError.invalid("项目索引的大小无效。") }
        let state = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard Set(state.entries.map(\.id)).count == state.entries.count,
              state.currentID == nil || state.entries.contains(where: { $0.id == state.currentID }) else {
            throw DockError.invalid("无法读取项目索引。")
        }
        return state
    }

    func save(to url: URL) throws {
        let data = try JSONEncoder().encode(self)
        guard data.count <= 24_000_000 else { throw DockError.invalid("项目配置已超过存储上限。") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
