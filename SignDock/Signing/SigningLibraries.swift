import Foundation
import RorkSign

/// One user-supplied Mach-O library and the executable that will link it.
/// The path identifies an existing component of the authorized source IPA.
struct SigningLibrary: Sendable {
    let file: URL
    let componentPath: String
    let sha256: String
    let weak: Bool
}

enum SigningLibraries {
    static let maximumSize = 64_000_000

    static func validate(_ file: URL, expectedHash: String? = nil) throws -> Data {
        let size = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard size.isRegularFile == true, size.isSymbolicLink != true, let count = size.fileSize,
              count > 0, count <= maximumSize else { throw DockError.invalid("请选择不超过 64 MB 的可读 dylib 文件。") }
        let bytes = try Data(contentsOf: file)
        guard bytes.count <= maximumSize, expectedHash == nil || bytes.fingerprint == expectedHash else {
            throw DockError.invalid("动态库内容已变化。请重新导入并核对。")
        }
        try MachOSigningVerification.requireDynamicLibrary(bytes)
        return bytes
    }

    static func insert(_ libraries: [SigningLibrary], executables: [String: URL]) throws -> [String: [MachODylibLoadCommand]] {
        guard libraries.count <= 32 else { throw DockError.invalid("单个项目最多可同时链接 32 个动态库。") }
        var links: [String: [MachODylibLoadCommand]] = [:]
        for library in libraries {
            try Task.checkCancellation()
            let name = library.file.lastPathComponent
            guard let executable = executables[library.componentPath],
                  name.lowercased().hasSuffix(".dylib"), name.utf8.count <= 180,
                  !name.hasPrefix("."), !name.contains("\\"), !name.contains("/") else {
                throw DockError.invalid("动态库缺少有效目标或文件名。")
            }

            let data = try validate(library.file, expectedHash: library.sha256)
            let folder = executable.deletingLastPathComponent().appendingPathComponent("SignDockLibraries", isDirectory: true)
            let destination = folder.appendingPathComponent(name)
            let fm = FileManager.default
            guard !fm.fileExists(atPath: destination.path) else { throw DockError.invalid("目标组件中已有同名动态库 \(name)。") }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)

            let image = try Data(contentsOf: executable)
            try MachOSigningVerification.requireUnencrypted(image)
            let installName = "@loader_path/SignDockLibraries/" + name
            guard try !RorkSigner.dylibLoadCommands(in: image).contains(where: { $0.path == installName }) else {
                throw DockError.invalid("目标组件已经引用 \(name)。")
            }
            let modified = try RorkSigner.injectDylibLoadCommand(into: image, path: installName, weak: library.weak)
            try data.write(to: destination, options: .withoutOverwriting)
            let mode = try fm.attributesOfItem(atPath: executable.path)[.posixPermissions]
            try modified.write(to: executable, options: .atomic)
            if let mode { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: executable.path) }
            try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: destination.path)
            links[library.componentPath, default: []].append(.init(path: installName, weak: library.weak))
        }
        return links
    }
}
