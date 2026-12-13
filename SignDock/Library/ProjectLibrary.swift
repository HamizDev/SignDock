import Foundation

struct ProjectLibrary: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let fileName: String
    let sha256: String
    var componentBundle: String
    var enabled = true
    var weak = false

    private var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("SignDock/ProjectLibraries", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
    }
    var file: URL { directory.appendingPathComponent(fileName) }

    static func copy(_ source: URL, component: String) throws -> Self {
        let name = source.lastPathComponent
        guard name.lowercased().hasSuffix(".dylib"), name.utf8.count <= 180, !name.hasPrefix("."),
              !name.contains("/"), !name.contains("\\"), name.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DockError.invalid("请选择扩展名为 .dylib 的动态库。")
        }
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let data = try SigningLibraries.validate(source)
        let library = Self(id: UUID(), fileName: name, sha256: data.fingerprint, componentBundle: component)
        let fm = FileManager.default
        try fm.createDirectory(at: library.directory, withIntermediateDirectories: true)
        do { try data.write(to: library.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        catch { try? fm.removeItem(at: library.directory); throw error }
        return library
    }

    func removeCopy() { try? FileManager.default.removeItem(at: directory) }
}
