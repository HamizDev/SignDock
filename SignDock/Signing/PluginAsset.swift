import Foundation
import CryptoKit

enum PluginKind: String {
    case dylib, framework
    case resources = "bundle"

    init?(_ url: URL) { self.init(rawValue: url.pathExtension.lowercased()) }
}

/// Validates files both on import and on the private copy used for signing.
struct PluginAsset {
    let file: URL
    let kind: PluginKind
    let checksum: String
    let executable: String?
    let identifier: String?

    init(_ file: URL) throws {
        guard let kind = PluginKind(file), Self.safeName(file.lastPathComponent) else {
            throw DockError.invalid("插件文件名或类型无效。")
        }
        self.file = file
        self.kind = kind
        if kind == .dylib {
            checksum = try SigningLibraries.validate(file).fingerprint
            executable = file.lastPathComponent
            identifier = nil
            return
        }

        let files = try Self.bundleFiles(file)
        let info = files.first { $0.path == "Info.plist" }
        var metadata: [String: Any] = [:]
        if let info {
            guard info.size <= 1_000_000,
                  let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: info.url),
                                                                        options: [], format: nil) as? [String: Any] else {
                throw DockError.invalid("\(file.lastPathComponent) 的 Info.plist 无效。")
            }
            metadata = plist
        }
        let executable = metadata["CFBundleExecutable"] as? String
        let identifier = (metadata["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind == .framework {
            guard let executable, Self.safeName(executable), executable == executable.trimmingCharacters(in: .whitespacesAndNewlines),
                  files.contains(where: { $0.path == executable }),
                  let identifier, !identifier.isEmpty, metadata["CFBundlePackageType"] as? String == "FMWK" else {
                throw DockError.invalid("\(file.lastPathComponent) 需要有效的 iOS Framework Info.plist 和可执行文件。")
            }
        } else if executable != nil {
            throw DockError.invalid("\(file.lastPathComponent) 含有可执行文件，请导入 .framework 或 .dylib。")
        }

        self.executable = executable
        self.identifier = identifier
        var hash = SHA256()
        for item in files {
            try Task.checkCancellation()
            let data = try Data(contentsOf: item.url, options: .mappedIfSafe)
            guard data.count == item.size else { throw DockError.invalid("插件文件在读取期间发生变化。") }
            if item.path == executable {
                try MachOSigningVerification.requireDynamicLibrary(data)
            } else if MachOSigningVerification.isMachO(Data(data.prefix(4))) {
                throw DockError.invalid("\(file.lastPathComponent) 含有额外的二进制文件 \(item.path)。请单独导入该动态库。")
            }
            hash.update(data: Data(item.path.utf8))
            hash.update(data: Data([0]))
            hash.update(data: Data(SHA256.hash(data: data)))
        }
        checksum = hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func safeName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 180 && !name.hasPrefix(".") &&
        !name.contains("/") && !name.contains("\\") && name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private struct BundleFile {
        let url: URL
        let path: String
        let size: Int
    }

    private static func bundleFiles(_ root: URL) throws -> [BundleFile] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let rootValues = try root.resourceValues(forKeys: keys)
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
            throw DockError.invalid("请选择实际的 Framework 或资源 Bundle 目录。")
        }
        let canonicalRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let rootComponents = canonicalRoot.pathComponents
        let manager = FileManager.default
        var enumerationError: Error?
        guard let entries = manager.enumerator(at: canonicalRoot, includingPropertiesForKeys: Array(keys),
                                                errorHandler: { _, error in enumerationError = error; return false }) else {
            throw DockError.invalid("无法读取插件目录。")
        }
        var files: [BundleFile] = []
        var names = Set<String>()
        var total = 0
        for case let url as URL in entries {
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: keys)
            let components = url.standardizedFileURL.pathComponents
            let path = components.dropFirst(rootComponents.count).joined(separator: "/")
            guard components.starts(with: rootComponents), entries.level <= 24, !path.isEmpty,
                  path.utf8.count <= 1024, !path.contains("\\"),
                  path.rangeOfCharacter(from: .controlCharacters) == nil, names.count < 4096,
                  names.insert(path.precomposedStringWithCanonicalMapping.lowercased()).inserted,
                  values.isSymbolicLink != true else {
                throw DockError.invalid("插件目录包含链接、重复路径或过多文件。")
            }
            if values.isDirectory == true {
                guard !["app", "appex", "framework", "xpc", "xctest"].contains(url.pathExtension.lowercased()) else {
                    throw DockError.invalid("插件目录包含嵌套应用或可执行组件。")
                }
            } else {
                guard values.isRegularFile == true, let size = values.fileSize,
                      size >= 0, size <= SigningLibraries.maximumSize - total else {
                    throw DockError.invalid("单个插件包最多可包含 64 MB 的文件。")
                }
                total += size
                files.append(BundleFile(url: url, path: path, size: size))
            }
        }
        if let enumerationError { throw enumerationError }
        guard !files.isEmpty else { throw DockError.invalid("插件目录没有可用文件。") }
        return files.sorted { $0.path < $1.path }
    }
}
