import Foundation

struct ProjectLibrary: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let fileName: String
    let sha256: String
    let packageName: String?
    var componentBundle: String
    var enabled = true
    var weak = false

    private var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("SignDock/ProjectLibraries", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }
    var file: URL { directory.appendingPathComponent(fileName) }

    static func importPackage(_ source: URL, component: String, existing: [Self]) throws -> [Self] {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        return try PluginArchive.withAssets(at: source) { files, packageName in
            let manager = FileManager.default
            var added: [Self] = []
            do {
                for file in files {
                    try Task.checkCancellation()
                    let asset = try PluginAsset(file)
                    let name = file.lastPathComponent
                    if (existing + added).contains(where: { $0.fileName == name && $0.sha256 == asset.checksum }) { continue }
                    guard existing.count + added.count < SigningLibraries.maximumCount else {
                        throw DockError.invalid("此项目最多可导入 32 个插件。")
                    }
                    let library = Self(id: UUID(), fileName: name, sha256: asset.checksum,
                                       packageName: packageName, componentBundle: component)
                    added.append(library)
                    try manager.createDirectory(at: library.directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
                    try manager.copyItem(at: file, to: library.file)
                    guard try PluginAsset(library.file).checksum == library.sha256 else {
                        throw DockError.invalid("\(name) 在复制期间发生变化。请重新导入。")
                    }
                }
                guard !added.isEmpty else { throw DockError.invalid("包内的插件已全部添加到当前项目。") }
                return added
            } catch {
                for item in added { item.removeCopy() }
                throw error
            }
        }
    }

    func removeCopy() { try? FileManager.default.removeItem(at: directory) }
}
