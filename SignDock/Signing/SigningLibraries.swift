import Foundation
import RorkSign

/// A user-supplied library, framework, or resource bundle and its component.
struct SigningLibrary: Sendable {
    let file: URL
    let componentPath: String
    let sha256: String
    let weak: Bool
}

enum SigningLibraries {
    static let maximumCount = 32
    static let maximumSize = 64_000_000

    static func validate(_ file: URL) throws -> Data {
        let size = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard size.isRegularFile == true, size.isSymbolicLink != true, let count = size.fileSize,
              count > 0, count <= maximumSize else { throw DockError.invalid("请选择不超过 64 MB 的可读 dylib 文件。") }
        let bytes = try Data(contentsOf: file)
        guard bytes.count == count else {
            throw DockError.invalid("动态库内容已变化。请重新导入并核对。")
        }
        try MachOSigningVerification.requireDynamicLibrary(bytes)
        return bytes
    }

    static func insert(_ libraries: [SigningLibrary], executables: [String: URL],
                       componentIDs: Set<String>) throws -> [String: [MachODylibLoadCommand]] {
        guard libraries.count <= maximumCount else { throw DockError.invalid("单个项目最多可同时添加 32 个插件。") }
        let manager = FileManager.default
        var links: [String: [MachODylibLoadCommand]] = [:]
        var destinations = Set<String>()
        for library in libraries {
            try Task.checkCancellation()
            let name = library.file.lastPathComponent
            guard let executable = executables[library.componentPath] else {
                throw DockError.invalid("请选择 \(name) 的目标组件。")
            }
            let plugin = try PluginAsset(library.file)
            guard plugin.checksum == library.sha256 else {
                throw DockError.invalid("\(name) 的内容已变化，请重新导入。")
            }
            if plugin.kind == .framework, let identifier = plugin.identifier, componentIDs.contains(identifier) {
                throw DockError.invalid("\(name) 的 Bundle ID 与应用组件冲突。")
            }
            let bundle = executable.deletingLastPathComponent()
            let destination: URL
            let installName: String?
            switch plugin.kind {
            case .dylib:
                destination = bundle.appendingPathComponent("SignDockLibraries", isDirectory: true).appendingPathComponent(name)
                installName = "@loader_path/SignDockLibraries/" + name
            case .framework:
                let (app, relative) = try enclosingApplication(of: bundle)
                destination = app.appendingPathComponent("Frameworks", isDirectory: true).appendingPathComponent(name, isDirectory: true)
                installName = plugin.executable.map { "@loader_path/" + relative + "Frameworks/" + name + "/" + $0 }
            case .resources:
                destination = bundle.appendingPathComponent(name, isDirectory: true)
                installName = nil
            }
            guard destinations.insert(destination.path.precomposedStringWithCanonicalMapping.lowercased()).inserted,
                  !manager.fileExists(atPath: destination.path) else {
                throw DockError.invalid("目标组件中已有同名插件 \(name)。")
            }
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: library.file, to: destination)
            guard let installName else { continue }

            let image = try Data(contentsOf: executable)
            try MachOSigningVerification.requireUnencrypted(image)
            guard try !RorkSigner.dylibLoadCommands(in: image).contains(where: { $0.path == installName }) else {
                throw DockError.invalid("目标组件已经引用 \(name)。")
            }
            let modified = try RorkSigner.injectDylibLoadCommand(into: image, path: installName, weak: library.weak)
            let mode = try manager.attributesOfItem(atPath: executable.path)[.posixPermissions]
            try modified.write(to: executable, options: .atomic)
            if let mode { try manager.setAttributes([.posixPermissions: mode], ofItemAtPath: executable.path) }
            let binary = plugin.kind == .dylib ? destination : destination.appendingPathComponent(plugin.executable ?? "")
            try manager.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: binary.path)
            links[library.componentPath, default: []].append(.init(path: installName, weak: library.weak))
        }
        return links
    }

    /// iOS extensions link to frameworks embedded in their containing app.
    private static func enclosingApplication(of bundle: URL) throws -> (app: URL, relative: String) {
        var directory = bundle
        var relative = ""
        while directory.pathExtension.lowercased() != "app" {
            let parent = directory.deletingLastPathComponent()
            guard parent.pathComponents.count < directory.pathComponents.count else {
                throw DockError.invalid("找不到目标组件所在的 App。")
            }
            directory = parent
            relative += "../"
        }
        return (directory, relative)
    }
}
