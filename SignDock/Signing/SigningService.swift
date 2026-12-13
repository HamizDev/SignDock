import Foundation
import RorkSign
import ZIPFoundation

struct LocalSigningRequest: Sendable {
    let inputURL: URL
    let outputURL: URL
    let identity: SavedIdentity
    /// Every app and extension must have an explicit entry, even when several
    /// entries intentionally use the same wildcard profile.
    let profiles: [String: Data]
    let deviceUDID: String?
    var libraries: [SigningLibrary] = []
}

struct SigningProgress: Sendable {
    let fraction: Double
    let message: String
}

enum SigningService {
    private static let maxExpandedBytes: UInt64 = 4_000_000_000
    private static let maxCodeBytes = 512_000_000

    /// CPU/file work runs outside the main actor. Cancellation propagates to the
    /// worker and is checked between archive entries and signing stages. A single
    /// engine Mach-O operation cannot be interrupted in the middle of a write.
    static func sign(_ request: LocalSigningRequest,
                     progress: @escaping @Sendable (SigningProgress) -> Void) async throws -> IPAInfo {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) { try perform(request, progress: progress) }
        return try await withTaskCancellationHandler(operation: {
            try await worker.value
        }, onCancel: { worker.cancel() })
    }

    private static func perform(_ request: LocalSigningRequest,
                                progress: @escaping @Sendable (SigningProgress) -> Void) throws -> IPAInfo {
        let fm = FileManager.default
        try Task.checkCancellation()
        guard request.inputURL.isFileURL, request.outputURL.isFileURL,
              request.inputURL.resolvingSymlinksInPath().standardizedFileURL != request.outputURL.resolvingSymlinksInPath().standardizedFileURL,
              !fm.fileExists(atPath: request.outputURL.path) else {
            throw DockError.invalid("签名结果必须保存为新的本地 IPA 文件，不能覆盖原包。")
        }
        progress(.init(fraction: 0.02, message: "检查 IPA 与签名凭据"))
        let inputInfo = try IPAEditor.inspect(request.inputURL)
        let componentIDs = inputInfo.components.map(\.bundle)
        guard Set(componentIDs).count == componentIDs.count else {
            throw DockError.invalid("IPA 中存在重复的应用或扩展 Bundle ID。")
        }
        let inputArchive = try Archive(url: request.inputURL, accessMode: .read)
        let expandedSize = try validateArchive(inputArchive)
        let importedIdentity = try SigningIdentity(pkcs12Data: request.identity.pkcs12, password: request.identity.password)
        guard importedIdentity.certificateDER == request.identity.certificate else {
            throw DockError.invalid("P12 中的证书与所选证书记录不同，请重新导入。")
        }
        let certificate = try RorkSigner.checkCertificate(importedIdentity.certificateDER)
        guard certificate.isValid(), !certificate.isCertificateAuthority,
              !certificate.hasKeyUsageExtension || certificate.keyUsage.contains(.digitalSignature) else {
            throw DockError.invalid("签名证书已过期、尚未生效或不允许数字签名。")
        }
        var materials: [String: ProfileMaterial] = [:]
        for id in componentIDs {
            guard let bytes = request.profiles[id] else {
                throw DockError.invalid("\(id) 缺少独立分配的描述文件。")
            }
            materials[id] = try ProfileMaterial(data: bytes, bundleID: id,
                certificate: importedIdentity.certificateDER, deviceUDID: request.deviceUDID)
        }
        guard let rootMaterial = materials[inputInfo.bundle],
              Set(materials.values.map(\.team)).count == 1 else {
            throw DockError.invalid("主应用及所有扩展必须属于同一个开发者团队。")
        }
        let identity = try importedIdentity.withTeamIdentifier(rootMaterial.team)

        let workspace = fm.temporaryDirectory.appendingPathComponent("SignDock-Signing-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workspace) }
        #if os(iOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: workspace.path)
        #endif
        if let available = try? workspace.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           available > 0, UInt64(available) < expandedSize * 2 + UInt64(inputInfo.size) {
            throw DockError.invalid("可用存储空间不足，需要容纳解压内容和新的 IPA。")
        }
        let contents = workspace.appendingPathComponent("Archive", isDirectory: true)
        try fm.createDirectory(at: contents, withIntermediateDirectories: true)
        try extract(inputArchive, to: contents, totalBytes: expandedSize, progress: progress)
        try Task.checkCancellation()

        var entitlements: [String: String] = [:]
        var bundleExecutables: [URL: URL] = [:]
        var executablePaths: [String: URL] = [:]
        for component in inputInfo.components {
            let infoURL = contents.appendingPathComponent(component.path)
            let bundleURL = infoURL.deletingLastPathComponent()
            let plist = try dictionary(at: infoURL)
            guard let executableName = plist["CFBundleExecutable"] as? String,
                  isPlainFilename(executableName), let material = materials[component.bundle] else {
                throw DockError.invalid("\(component.bundle) 缺少有效的可执行文件信息。")
            }
            let executable = bundleURL.appendingPathComponent(executableName)
            let bytes = try codeData(at: executable)
            try MachOSigningVerification.requireUnencrypted(bytes)
            var requested = try SigningEntitlements.read(from: bytes)
            let bundledRequest = bundleURL.appendingPathComponent("Entitlements.plist")
            if requested.isEmpty, fm.fileExists(atPath: bundledRequest.path) {
                requested = try dictionary(at: bundledRequest)
            }
            let attributes = (plist["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
            let associated = attributes?["WKAppBundleIdentifier"] as? String ??
                plist["WKCompanionAppBundleIdentifier"] as? String ?? inputInfo.bundle
            let prepared = try SigningEntitlements.prepare(original: requested, allowed: material.entitlements,
                bundleID: component.bundle, teamID: material.team, associatedBundleID: associated,
                appIdentifierPrefix: material.appIdentifierPrefix,
                associatedAppIdentifierPrefix: materials[associated]?.appIdentifierPrefix)
            let xml = try PropertyListSerialization.data(fromPropertyList: prepared, format: .xml, options: 0)
            entitlements[component.bundle] = String(decoding: xml, as: UTF8.self)
            bundleExecutables[executable] = bundleURL
            executablePaths[component.path] = executable
            // Keep the verified CMS bytes unchanged. The engine's generic profile
            // helper assumes App ID Prefix == Team ID, which is not true for some
            // legitimate older accounts. SignDock has already checked the real
            // prefix, certificate and bundle authorization above.
            try material.data.write(to: bundleURL.appendingPathComponent("embedded.mobileprovision"), options: .atomic)
        }
        let rootBundle = contents.appendingPathComponent(inputInfo.components[0].path).deletingLastPathComponent()
        let addedLinks = try SigningLibraries.insert(request.libraries, executables: executablePaths, componentIDs: Set(componentIDs))
        let codeCount = try countCodeFiles(under: rootBundle)
        progress(.init(fraction: 0.28, message: "按组件签名"))
        var signedCount = 0
        let diagnostics = SigningDiagnostics(eventHandler: { _, message in
            // Use engine events only as counters; never expose raw paths or key material.
            if message.hasPrefix("signedCode=") || message.hasPrefix("cachedCode=") {
                signedCount += 1
                progress(.init(fraction: 0.28 + 0.40 * min(1, Double(signedCount) / Double(max(1, codeCount))),
                    message: "已签名 \(signedCount) / \(codeCount) 个可执行文件"))
            }
        })
        let options = BundleSigningOptions(entitlementsByBundleIdentifier: entitlements,
            embedProvisioningProfiles: true, codeDirectoryHashingMode: .sha256Only, diagnostics: diagnostics)
        let signed = try RorkSigner.signBundleWithIdentity(at: rootBundle, identity: identity, options: options)
        try Task.checkCancellation()
        guard signed.signedCode.count == codeCount,
              Set(bundleExecutables.keys).isSubset(of: Set(signed.signedCode)) else {
            throw DockError.invalid("签名引擎未处理所有应用组件或可执行文件。")
        }
        progress(.init(fraction: 0.70, message: "验证签名和资源封印"))
        let resourceChecks = try RorkSigner.verifyCodeResourcesRecursively(forBundleAt: rootBundle)
        guard !resourceChecks.isEmpty, resourceChecks.count == signed.sealedBundles.count,
              resourceChecks.allSatisfy(\.isValid) else {
            throw DockError.invalid("签名后的资源封印验证失败。")
        }
        // Frameworks and other executable bundles have external special slots too.
        for bundle in signed.sealedBundles {
            let plistURL = bundle.appendingPathComponent("Info.plist")
            if let plist = try? dictionary(at: plistURL), let name = plist["CFBundleExecutable"] as? String,
               isPlainFilename(name) {
                bundleExecutables[bundle.appendingPathComponent(name)] = bundle
            }
        }
        for (index, executable) in signed.signedCode.enumerated() {
            try Task.checkCancellation()
            let data = try codeData(at: executable)
            try MachOSigningVerification.verify(data, bundleURL: bundleExecutables[executable], expectedCertificate: importedIdentity.certificateDER)
            progress(.init(fraction: 0.70 + 0.10 * Double(index + 1) / Double(max(1, signed.signedCode.count)),
                message: "验证签名 \(index + 1) / \(signed.signedCode.count)"))
        }
        for component in inputInfo.components {
            let embedded = contents.appendingPathComponent(component.path).deletingLastPathComponent().appendingPathComponent("embedded.mobileprovision")
            guard try Data(contentsOf: embedded) == materials[component.bundle]?.data else {
                throw DockError.invalid("\(component.bundle) 的描述文件嵌入验证失败。")
            }
            let componentBundle = embedded.deletingLastPathComponent()
            guard let executable = bundleExecutables.first(where: { $0.value == componentBundle })?.key,
                  let expectedXML = entitlements[component.bundle],
                  let expected = try PropertyListSerialization.propertyList(from: Data(expectedXML.utf8), options: [], format: nil) as? [String: Any],
                  NSDictionary(dictionary: try SigningEntitlements.read(from: codeData(at: executable))).isEqual(to: expected) else {
                throw DockError.invalid("\(component.bundle) 的签名权限与签名前的授权计划不同。")
            }
            if let links = addedLinks[component.path] {
                let actual = try RorkSigner.dylibLoadCommands(in: codeData(at: executable))
                guard links.allSatisfy({ actual.contains($0) }) else { throw DockError.invalid("动态库链接校验失败。") }
            }
        }
        let stage = workspace.appendingPathComponent("Signed.ipa")
        try package(contents, to: stage, progress: progress)
        let verified = try IPAEditor.inspect(stage)
        guard verified.bundle == inputInfo.bundle, verified.version == inputInfo.version,
              verified.build == inputInfo.build, Set(verified.components.map(\.bundle)) == Set(componentIDs) else {
            throw DockError.invalid("签名包中的应用信息与签名前不一致。")
        }
        try Task.checkCancellation()
        try fm.createDirectory(at: request.outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: stage, to: request.outputURL)
        progress(.init(fraction: 1, message: "签名完成，已通过本地完整性验证"))
        return IPAInfo(filename: request.outputURL.lastPathComponent, name: verified.name, bundle: verified.bundle,
            version: verified.version, build: verified.build, minimumOS: verified.minimumOS,
            components: verified.components, size: verified.size)
    }

    struct ProfileMaterial {
        let data: Data
        let team: String
        let appIdentifierPrefix: String
        let entitlements: [String: Any]

        init(data: Data, bundleID: String, certificate: Data, deviceUDID: String?) throws {
            let plist = try ProfileEnvelope.verifiedPropertyList(data)
            guard let expiry = plist["ExpirationDate"] as? Date, expiry > Date(),
                  let created = plist["CreationDate"] as? Date, created <= Date(),
                  let teams = plist["TeamIdentifier"] as? [String], teams.count == 1,
                  let entitlements = plist["Entitlements"] as? [String: Any],
                  let allowedCertificates = plist["DeveloperCertificates"] as? [Data], allowedCertificates.contains(certificate),
                  let applicationID = entitlements["application-identifier"] as? String,
                  let dot = applicationID.firstIndex(of: "."), dot > applicationID.startIndex,
                  let prefixes = plist["ApplicationIdentifierPrefix"] as? [String],
                  prefixes.contains(String(applicationID[..<dot])),
                  SigningEntitlements.allows(String(applicationID[..<dot]) + "." + bundleID, by: applicationID) else {
                throw DockError.invalid("\(bundleID)：描述文件已过期、尚未生效，或其证书 / Bundle ID 不匹配。")
            }
            let devices = plist["ProvisionedDevices"] as? [String] ?? []
            let allDevices = plist["ProvisionsAllDevices"] as? Bool ?? false
            guard allDevices || !devices.isEmpty else {
                throw DockError.invalid("\(bundleID)：此描述文件不能用于设备侧安装，请使用开发或 Ad Hoc 描述文件。")
            }
            if let deviceUDID, !deviceUDID.isEmpty, !allDevices,
               !devices.contains(where: { $0.caseInsensitiveCompare(deviceUDID) == .orderedSame }) {
                throw DockError.invalid("\(bundleID)：所选设备的 UDID 不在描述文件中。")
            }
            self.data = data; team = teams[0]; self.entitlements = entitlements
            appIdentifierPrefix = String(applicationID[..<dot])
        }
    }

    private static func validateArchive(_ archive: Archive) throws -> UInt64 {
        var sizes: UInt64 = 0
        var kinds: [String: Bool] = [:]
        for entry in archive {
            try Task.checkCancellation()
            let path = entry.path.hasSuffix("/") ? String(entry.path.dropLast()) : entry.path
            let canonical = path.precomposedStringWithCanonicalMapping.lowercased()
            guard kinds.count < 150_000, entry.type == .file || entry.type == .directory,
                  entry.uncompressedSize <= maxExpandedBytes,
                  sizes <= maxExpandedBytes - entry.uncompressedSize else {
                throw DockError.invalid("IPA 展开后超过 4 GB，或包含不支持的文件类型。")
            }
            guard kinds.updateValue(entry.type == .directory, forKey: canonical) == nil else {
                throw DockError.invalid("IPA 包含重复路径。")
            }
            sizes += entry.uncompressedSize
        }
        for path in kinds.keys {
            var prefix = ""
            for part in path.split(separator: "/").dropLast() {
                prefix = prefix.isEmpty ? String(part) : prefix + "/" + part
                guard kinds[prefix] != false else { throw DockError.invalid("IPA 路径穿过普通文件。") }
            }
        }
        return sizes
    }

    private static func extract(_ archive: Archive, to root: URL, totalBytes: UInt64,
                                progress: @Sendable (SigningProgress) -> Void) throws {
        var completed: UInt64 = 0
        for entry in archive {
            try Task.checkCancellation()
            let destination = root.appendingPathComponent(entry.path)
            if entry.type == .directory {
                try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            } else {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                let crc = try archive.extract(entry, to: destination)
                guard crc == entry.checksum else { throw DockError.invalid("IPA 文件校验失败，压缩包可能损坏。") }
            }
            completed += entry.uncompressedSize
            progress(.init(fraction: 0.05 + 0.20 * Double(completed) / Double(max(1, totalBytes)), message: "解压并校验 IPA"))
        }
    }

    static func package(_ root: URL, to output: URL,
                        progress: @Sendable (SigningProgress) -> Void) throws {
        // Foundation may enumerate /private/var URLs when the temporary root was
        // expressed as /var. Deriving a relative name by character count mixes
        // those aliases and can point ZIPFoundation at a nonexistent Payload.
        // Compare canonical path components and read each enumerated file URL
        // directly; archive entry names are a separate, validated value.
        let canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let rootComponents = canonicalRoot.pathComponents
        let files = try descendants(canonicalRoot)
        let archive = try Archive(url: output, accessMode: .create)
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let canonicalFile = file.resolvingSymlinksInPath().standardizedFileURL
            let components = canonicalFile.pathComponents
            guard components.count > rootComponents.count, components.starts(with: rootComponents) else {
                throw DockError.invalid("打包路径超出签名工作目录。")
            }
            let relative = components.dropFirst(rootComponents.count).joined(separator: "/")
            try archive.addEntry(with: relative, fileURL: canonicalFile, compressionMethod: .deflate)
            progress(.init(fraction: 0.81 + 0.18 * Double(index + 1) / Double(max(1, files.count)), message: "打包已签名 IPA"))
        }
    }

    private static func descendants(_ root: URL) throws -> [URL] {
        var traversalError: Error?
        guard let enumerator = FileManager.default.enumerator(at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
            errorHandler: { _, error in traversalError = error; return false }) else {
            throw DockError.invalid("无法读取签名工作目录。")
        }
        var result: [URL] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true, values.isRegularFile == true || values.isDirectory == true else {
                throw DockError.invalid("签名工作目录出现不支持的文件。")
            }
            result.append(url)
        }
        if let traversalError { throw traversalError }
        return result.sorted { $0.path < $1.path }
    }

    private static func countCodeFiles(under root: URL) throws -> Int {
        var result = 0
        for file in try descendants(root) {
            try Task.checkCancellation()
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let handle = try FileHandle(forReadingFrom: file)
            let prefix = try handle.read(upToCount: 4) ?? Data()
            try handle.close()
            guard MachOSigningVerification.isMachO(prefix) else { continue }
            try MachOSigningVerification.requireUnencrypted(codeData(at: file))
            result += 1
        }
        return result
    }

    private static func codeData(at url: URL) throws -> Data {
        let size = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard size.isRegularFile == true, let count = size.fileSize, count > 0, count <= maxCodeBytes else {
            throw DockError.invalid("可执行文件缺失或超过当前 512 MB 上限。")
        }
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    private static func dictionary(at url: URL) throws -> [String: Any] {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4_000_000,
              let value = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), options: [], format: nil) as? [String: Any] else {
            throw DockError.invalid("应用属性列表缺失或损坏。")
        }
        return value
    }

    private static func isPlainFilename(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\\") && !value.contains("\0")
    }
}
