import Foundation
import ZIPFoundation

struct IPAEntitlementReport: Sendable {
    let component: IPAInfo.Component
    let contents: Data?
    let associatedBundle: String?
    let embeddedProfile: Data?
    let issue: String?

    var values: [String: Any] {
        guard let contents else { return [:] }
        return (try? PropertyListSerialization.propertyList(from: contents, options: [], format: nil) as? [String: Any]) ?? [:]
    }

    static func inspect(_ url: URL, info: IPAInfo) throws -> [Self] {
        let archive = try Archive(url: url, accessMode: .read)
        return try info.components.map { component in
            try Task.checkCancellation()
            do {
                let plist = try IPAEditor.read(archive, path: component.path)
                guard let executable = plist["CFBundleExecutable"] as? String,
                      !executable.isEmpty, executable != ".", executable != "..",
                      !executable.contains("/"), !executable.contains("\\"), !executable.contains("\0") else {
                    throw DockError.invalid("应用缺少可读取的可执行文件。")
                }
                let directory = (component.path as NSString).deletingLastPathComponent
                let executableBytes = try read(archive, directory + "/" + executable, limit: 512_000_000)
                try MachOSigningVerification.requireUnencrypted(executableBytes)
                var request = try SigningEntitlements.read(from: executableBytes)
                if request.isEmpty, archive[directory + "/Entitlements.plist"] != nil {
                    request = try IPAEditor.read(archive, path: directory + "/Entitlements.plist")
                }
                let attributes = (plist["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
                let associated = attributes?["WKAppBundleIdentifier"] as? String ??
                    plist["WKCompanionAppBundleIdentifier"] as? String ?? info.bundle
                let profile = try? read(archive, directory + "/embedded.mobileprovision", limit: 1_000_000)
                let data = try PropertyListSerialization.data(fromPropertyList: request, format: .binary, options: 0)
                return Self(component: component, contents: data, associatedBundle: associated, embeddedProfile: profile, issue: nil)
            } catch is CancellationError { throw CancellationError() }
            catch {
                return Self(component: component, contents: nil, associatedBundle: nil, embeddedProfile: nil, issue: error.localizedDescription)
            }
        }
    }

    private static func read(_ archive: Archive, _ path: String, limit: UInt64) throws -> Data {
        guard let entry = archive[path], entry.type == .file, entry.uncompressedSize <= limit,
              entry.uncompressedSize > 0 else { throw DockError.invalid("无法读取组件中的 \(URL(fileURLWithPath: path).lastPathComponent)。") }
        var data = Data()
        let crc = try archive.extract(entry) { chunk in
            try Task.checkCancellation()
            guard UInt64(chunk.count) <= entry.uncompressedSize - UInt64(data.count) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            data.append(chunk)
        }
        guard crc == entry.checksum, UInt64(data.count) == entry.uncompressedSize else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }
}

enum AppleAppCapability: String, Sendable, CaseIterable {
    case push = "PUSH_NOTIFICATIONS"
    case associatedDomains = "ASSOCIATED_DOMAINS"
    case gameCenter = "GAME_CENTER"
    case healthKit = "HEALTHKIT"
    case homeKit = "HOMEKIT"
    case wifiInformation = "ACCESS_WIFI_INFORMATION"
    case autofill = "AUTOFILL_CREDENTIAL_PROVIDER"
    case multipath = "MULTIPATH"

    var title: String {
        switch self {
        case .push: "推送通知"
        case .associatedDomains: "关联域名"
        case .gameCenter: "Game Center"
        case .healthKit: "HealthKit"
        case .homeKit: "HomeKit"
        case .wifiInformation: "Wi-Fi 信息"
        case .autofill: "自动填充凭证"
        case .multipath: "Multipath"
        }
    }

    init?(entitlement: String) {
        switch entitlement {
        case "aps-environment": self = .push
        case "com.apple.developer.associated-domains": self = .associatedDomains
        case "com.apple.developer.game-center": self = .gameCenter
        case "com.apple.developer.healthkit": self = .healthKit
        case "com.apple.developer.homekit": self = .homeKit
        case "com.apple.developer.networking.wifi-info": self = .wifiInformation
        case "com.apple.developer.authentication-services.autofill-credential-provider": self = .autofill
        case "com.apple.developer.networking.multipath": self = .multipath
        default: return nil
        }
    }
}

struct AppSigningTarget: Sendable {
    let report: IPAEntitlementReport
    let bundle: String
    let associatedBundle: String?

    var ordinary: Bool {
        report.contents != nil && additionalKeys.isEmpty
    }

    var additionalKeys: [String] {
        let values = report.values
        let applicationID = values["application-identifier"] as? String
        var keys = Set(values.keys).subtracting(SigningEntitlements.managedKeys)
        if let groups = values["keychain-access-groups"] as? [String],
           groups.contains(where: { $0 != applicationID && $0 != "com.apple.token" }) {
            keys.insert("keychain-access-groups")
        }
        return keys.sorted()
    }

    var capabilities: [AppleAppCapability] {
        Array(Set(additionalKeys.compactMap { AppleAppCapability(entitlement: $0) })).sorted { $0.rawValue < $1.rawValue }
    }

    /// Some entitlements need issuer-specific resources or Apple approval.
    /// A compatible, already-issued profile may still supply those permissions.
    var manualKeys: [String] { additionalKeys.filter { AppleAppCapability(entitlement: $0) == nil } }

    func validate(_ data: Data, certificate: Data, udid: String?, associatedPrefix: String? = nil) throws -> SigningService.ProfileMaterial {
        guard report.contents != nil else {
            throw DockError.invalid("\(bundle)：\(report.issue ?? "无法解析原始权限。")")
        }
        let profile = try SigningService.ProfileMaterial(data: data, bundleID: bundle, certificate: certificate, deviceUDID: udid)
        _ = try SigningEntitlements.prepare(original: report.values, allowed: profile.entitlements, bundleID: bundle,
            teamID: profile.team, associatedBundleID: associatedBundle, appIdentifierPrefix: profile.appIdentifierPrefix,
            associatedAppIdentifierPrefix: associatedPrefix)
        return profile
    }

    static func match(pattern: String, bundle: String) -> Bool {
        SigningEntitlements.allows(bundle, by: pattern)
    }

    static func wildcardNamespace(for bundle: String) -> String? {
        guard IPAEditor.validBundle(bundle), let last = bundle.lastIndex(of: ".") else { return nil }
        return String(bundle[...last]) + "*"
    }
}

struct AssessedProfiles: Sendable {
    let accepted: [String: Data]
    let profileNames: [String: String]
    let explanation: [String: String]

    struct Candidate: Sendable {
        let data: Data
        var name: String?
    }

    static func select(targets: [AppSigningTarget], local: [Candidate], certificate: Data,
                       udid: String?, overrides: [String: String]) -> Self {
        var picks: [String: Data] = [:], names: [String: String] = [:], notes: [String: String] = [:]
        var materials: [String: SigningService.ProfileMaterial] = [:]
        let listed = local.compactMap { try? StoredProfileForAssessment(data: $0.data, name: $0.name) }
        for target in targets {
            if Task.isCancelled { break }
            if let issue = target.report.issue { notes[target.bundle] = issue; continue }
            let embedded = target.report.embeddedProfile.flatMap { try? StoredProfileForAssessment(data: $0) }
            var candidates = listed
            if let embedded, !candidates.contains(where: { $0.id == embedded.id }) { candidates.append(embedded) }
            let override = overrides[target.bundle]
            candidates = candidates.filter {
                (override == nil || override == "" || $0.id == override) && $0.metadata.expiration > Date() &&
                    $0.metadata.certificates.contains(certificate) &&
                    AppSigningTarget.match(pattern: $0.pattern, bundle: target.bundle)
            }.sorted(by: { lhs, rhs in
                let a = lhs.pattern.contains("*"), b = rhs.pattern.contains("*")
                if a != b { return target.ordinary ? a : !a }
                if lhs.metadata.expiration != rhs.metadata.expiration { return lhs.metadata.expiration > rhs.metadata.expiration }
                return lhs.id < rhs.id
            })
            for candidate in candidates {
                do {
                    let associatedPrefix = target.associatedBundle.flatMap { materials[$0]?.appIdentifierPrefix }
                    let material = try target.validate(candidate.data, certificate: certificate, udid: udid, associatedPrefix: associatedPrefix)
                    if let previous = materials.values.first, previous.team != material.team {
                        throw DockError.invalid("\(target.bundle)：该描述文件与其他组件的开发团队不同。")
                    }
                    materials[target.bundle] = material
                    picks[target.bundle] = candidate.data
                    names[target.bundle] = candidate.name + (candidate.pattern.contains("*") ? " · 通配符" : "")
                    notes.removeValue(forKey: target.bundle)
                    break
                } catch { if notes[target.bundle] == nil { notes[target.bundle] = error.localizedDescription } }
            }
            if picks[target.bundle] == nil, notes[target.bundle] == nil {
                notes[target.bundle] = override == nil ? "没有满足此组件的描述文件。" : "手动选定的描述文件已失效或不匹配。"
            }
        }
        for target in targets {
            if let data = picks[target.bundle],
               let related = target.associatedBundle,
               let prefix = materials[related]?.appIdentifierPrefix {
                do { _ = try target.validate(data, certificate: certificate, udid: udid, associatedPrefix: prefix) }
                catch {
                    picks.removeValue(forKey: target.bundle)
                    names.removeValue(forKey: target.bundle)
                    notes[target.bundle] = error.localizedDescription
                }
            }
        }
        return Self(accepted: picks, profileNames: names, explanation: notes)
    }
}

private struct StoredProfileForAssessment {
    let data: Data
    let name: String
    let metadata: ProfileMetadata

    var id: String { metadata.uuid }
    var pattern: String { metadata.applicationID.split(separator: ".", maxSplits: 1).last.map(String.init) ?? "" }

    init(data: Data, name: String? = nil) throws {
        self.data = data
        metadata = try ProfileMetadata(data)
        self.name = name ?? metadata.name
    }
}
