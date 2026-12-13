import Foundation
import ZIPFoundation

struct IPAInfo: Sendable {
    struct Component: Identifiable, Sendable {
        let path: String
        let bundle: String
        var id: String { path }
    }
    let filename: String
    let name: String
    let bundle: String
    let version: String
    let build: String
    let minimumOS: String
    let components: [Component]
    let size: Int64
}

enum IPAEditor {
    private static let limit = 2_000_000_000
    private static let plistLimit = 4_000_000
    static func validBundle(_ id: String) -> Bool {
        id.count <= 155 && id.range(of: "^[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+$", options: .regularExpression) != nil
    }
    private static func read(_ archive: Archive, path: String) throws -> [String: Any] {
        guard let entry = archive[path], entry.type == .file, entry.uncompressedSize <= plistLimit else {
            throw DockError.invalid("Missing or oversized Info.plist.")
        }
        var data = Data()
        let checksum = try archive.extract(entry) { chunk in
            guard data.count + chunk.count <= plistLimit else { throw DockError.invalid("Oversized plist.") }
            data.append(chunk)
        }
        guard checksum == entry.checksum,
              let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw DockError.invalid("Invalid plist or archive checksum.")
        }
        return plist
    }

    private static func inspectArchive(_ archive: Archive, filename: String, size: Int64) throws -> IPAInfo {
        var seen = Set<String>()
        var plists: [String] = []
        for entry in archive {
            let p = entry.path
            let clean = p.hasSuffix("/") ? String(p.dropLast()) : p
            let parts = clean.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard seen.count < 150_000, p.utf8.count <= 2048, !p.contains("\\"), !p.contains("\0"),
                  !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                  seen.insert(clean.precomposedStringWithCanonicalMapping.lowercased()).inserted else {
                throw DockError.invalid("Archive contains unsafe or duplicate paths.")
            }
            // Never extract arbitrary entries onto the file system. Refuse links in this preview.
            guard entry.type != .symlink else { throw DockError.invalid("Archives containing symbolic links are not supported.") }
            if parts.count >= 3, parts.first == "Payload", parts[1].hasSuffix(".app"),
               parts.last == "Info.plist",
               parts.dropLast().last.map({ $0.hasSuffix(".app") || $0.hasSuffix(".appex") }) == true {
                plists.append(p)
            }
        }
        let roots = plists.filter { $0.split(separator: "/").count == 3 }
        guard roots.count == 1, let root = roots.first, plists.count <= 128 else {
            throw DockError.invalid("IPA must contain exactly one main app and at most 127 embedded components.")
        }
        let info = try read(archive, path: root)
        guard let bundle = info["CFBundleIdentifier"] as? String, validBundle(bundle) else {
            throw DockError.invalid("Missing or invalid main Bundle ID.")
        }
        let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? filename
        var components = [IPAInfo.Component(path: root, bundle: bundle)]
        for path in plists.sorted() where path != root {
            let p = try read(archive, path: path)
            guard let id = p["CFBundleIdentifier"] as? String, validBundle(id) else {
                throw DockError.invalid("An embedded component has an invalid Bundle ID.")
            }
            components.append(.init(path: path, bundle: id))
        }
        return IPAInfo(filename: filename, name: name, bundle: bundle,
                       version: info["CFBundleShortVersionString"] as? String ?? "—",
                       build: info["CFBundleVersion"] as? String ?? "—",
                       minimumOS: info["MinimumOSVersion"] as? String ?? "—",
                       components: components, size: size)
    }

    static func inspect(_ url: URL) throws -> IPAInfo {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= limit else { throw DockError.invalid("Unsupported IPA size (maximum 2 GB).") }
        return try inspectArchive(Archive(url: url, accessMode: .read), filename: url.lastPathComponent, size: Int64(size))
    }

    /// Copy a user-selected iOS .app directory into a new IPA archive without
    /// following links or writing into the bundle.
    static func packageAppFolder(_ root: URL, output: URL) throws {
        let fm = FileManager.default
        let rootInfo = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let appName = root.lastPathComponent
        guard rootInfo.isDirectory == true, rootInfo.isSymbolicLink != true, appName.hasSuffix(".app"),
              !appName.contains("\\"), !appName.contains("\0") else {
            throw DockError.invalid("请选择解包后的 iOS .app 文件夹。")
        }
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        var walkError: Error?
        guard let files = fm.enumerator(at: canonicalRoot, includingPropertiesForKeys: Array(keys),
            errorHandler: { _, error in walkError = error; return false }) else {
            throw DockError.invalid("无法读取 .app 文件夹。")
        }
        let base = canonicalRoot.pathComponents
        let archive = try Archive(url: output, accessMode: .create)
        var total = 0
        var seen = Set<String>()
        for case let file as URL in files {
            try Task.checkCancellation()
            let info = try file.resourceValues(forKeys: keys)
            let parts = file.standardizedFileURL.pathComponents
            guard parts.starts(with: base), parts.count > base.count, info.isSymbolicLink != true,
                  info.isDirectory == true || info.isRegularFile == true else { throw DockError.invalid(".app 包含不受支持的文件。") }
            let entry = "Payload/" + appName + "/" + parts.dropFirst(base.count).joined(separator: "/")
            let size = info.isRegularFile == true ? info.fileSize ?? limit + 1 : 0
            guard seen.count < 150_000, entry.utf8.count <= 2048, !entry.contains("\\"),
                  seen.insert(entry.precomposedStringWithCanonicalMapping.lowercased()).inserted,
                  size >= 0, size <= limit - total else { throw DockError.invalid(".app 包的文件数、路径或大小超出限制。") }
            total += size
            try archive.addEntry(with: entry, fileURL: file, compressionMethod: .deflate)
        }
        if let walkError { throw walkError }
        _ = try inspect(output)
    }

    static func importIPA(_ url: URL, into directory: URL) throws -> (URL, IPAInfo) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let info = try inspect(url)
        let local = directory.appendingPathComponent("Original.ipa")
        try FileManager.default.copyItem(at: url, to: local)
        return (local, try inspectArchive(Archive(url: local, accessMode: .read), filename: info.filename, size: info.size))
    }

    private static func replacement(_ id: String, old: String, new: String) -> String {
        id == old ? new : (id.hasPrefix(old + ".") ? new + id.dropFirst(old.count) : id)
    }

    private static func updateWatchReferences(_ plist: inout [String: Any], mapping: [String: String]) {
        func rewrite(_ value: String) -> String {
            if let exact = mapping[value] { return exact }
            let prefix = mapping.keys.filter { value.hasPrefix($0 + ".") }.max { $0.count < $1.count }
            guard let prefix, let target = mapping[prefix] else { return value }
            return target + value.dropFirst(prefix.count)
        }
        for key in ["WKCompanionAppBundleIdentifier", "WKAppBundleIdentifier"] {
            if let value = plist[key] as? String { plist[key] = rewrite(value) }
        }
        if var ext = plist["NSExtension"] as? [String: Any],
           var attrs = ext["NSExtensionAttributes"] as? [String: Any] {
            for key in ["WKCompanionAppBundleIdentifier", "WKAppBundleIdentifier"] {
                if let value = attrs[key] as? String { attrs[key] = rewrite(value) }
            }
            ext["NSExtensionAttributes"] = attrs
            plist["NSExtension"] = ext
        }
    }

    static func edit(_ source: URL, output: URL, bundle: String, name: String,
                     version: String, build: String, componentBundles: [String: String] = [:],
                     icon: Data? = nil) throws -> IPAInfo {
        let info = try inspect(source)
        guard validBundle(bundle), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.count <= 128, version.range(of: "^[0-9]+(\\.[0-9]+){0,2}$", options: .regularExpression) != nil,
              build.range(of: "^[0-9]+(\\.[0-9]+){0,2}$", options: .regularExpression) != nil,
              version.count <= 32, build.count <= 32 else { throw DockError.invalid("Invalid edited application metadata.") }
        let knownPaths = Set(info.components.dropFirst().map(\.path))
        guard Set(componentBundles.keys).isSubset(of: knownPaths) else {
            throw DockError.invalid("Unknown component mapping.")
        }
        let mapped = info.components.map { componentBundles[$0.path] ?? replacement($0.bundle, old: info.bundle, new: bundle) }
        guard mapped.allSatisfy(validBundle), Set(mapped).count == mapped.count,
              Set(info.components.map(\.bundle)).count == info.components.count else {
            throw DockError.invalid("Conflicting or invalid component identifiers.")
        }
        guard info.components.dropFirst().enumerated().allSatisfy({ index, _ in mapped[index + 1].hasPrefix(bundle + ".") }) else {
            throw DockError.invalid("Each embedded component Bundle ID must start with the main app Bundle ID and a dot.")
        }
        try FileManager.default.copyItem(at: source, to: output)
        do {
            let archive = try Archive(url: output, accessMode: .update)
            let iconName = "SignDockIcon-" + UUID().uuidString
            for (index, component) in info.components.enumerated() {
                try Task.checkCancellation()
                var plist = try read(archive, path: component.path)
                plist["CFBundleIdentifier"] = mapped[index]
                let references = Dictionary(uniqueKeysWithValues: zip(info.components.map(\.bundle), mapped))
                updateWatchReferences(&plist, mapping: references)
                plist["CFBundleShortVersionString"] = version
                plist["CFBundleVersion"] = build
                if index == 0 {
                    plist["CFBundleDisplayName"] = name
                    plist["CFBundleName"] = name
                    if let icon {
                        let directory = (component.path as NSString).deletingLastPathComponent
                        for variant in IPAIcon.variants {
                            let png = try IPAIcon.render(icon, pixels: variant.pixels)
                            try add(png, to: archive, path: directory + "/" + iconName + variant.suffix)
                        }
                        IPAIcon.updatePlist(&plist, icon: iconName)
                    }
                }
                let bytes = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
                guard let entry = archive[component.path] else { throw DockError.invalid("Missing component.") }
                try archive.remove(entry)
                try add(bytes, to: archive, path: component.path)
            }
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        do {
            let verified = try inspect(output)
            guard verified.bundle == bundle, verified.name == name,
                  verified.version == version, verified.build == build,
                  Set(verified.components.map(\.bundle)) == Set(mapped) else {
                throw DockError.invalid("Edited archive verification failed.")
            }
            return verified
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    private static func add(_ bytes: Data, to archive: Archive, path: String) throws {
        try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: .deflate) { position, size in
            let start = Int(position)
            return bytes.subdata(in: start..<min(start + size, bytes.count))
        }
    }
}
