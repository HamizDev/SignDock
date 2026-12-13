import Foundation
import CoreFoundation
import RorkSign

/// Produces the entitlement request for one app/extension. Requested capabilities
/// must be authorized by that component's profile; incompatible capabilities are
/// surfaced to the user instead of silently disappearing from the signed app.
enum SigningEntitlements {
    static let managedKeys = Set(["application-identifier", "com.apple.developer.team-identifier", "get-task-allow",
                                  "keychain-access-groups", "beta-reports-active"])
    static func prepare(original: [String: Any], allowed: [String: Any], bundleID: String,
                        teamID: String, associatedBundleID: String?, appIdentifierPrefix: String? = nil,
                        associatedAppIdentifierPrefix: String? = nil) throws -> [String: Any] {
        let prefix = appIdentifierPrefix ?? teamID
        let applicationID = prefix + "." + bundleID
        var result: [String: Any] = [
            "application-identifier": applicationID,
            "com.apple.developer.team-identifier": teamID,
            "get-task-allow": allowed["get-task-allow"] as? Bool ?? false
        ]
        guard let appPattern = allowed["application-identifier"], allows(applicationID, by: appPattern),
              let permittedTeam = allowed["com.apple.developer.team-identifier"] as? String,
              permittedTeam == teamID else {
            throw DockError.invalid("\(bundleID)：描述文件的 App ID 或开发者团队不匹配。")
        }

        let oldApplicationID = original["application-identifier"] as? String
        let oldPrefix = oldApplicationID?.split(separator: ".", maxSplits: 1).first.map(String.init)
        var groups: [String] = []
        if original["keychain-access-groups"] != nil && !(original["keychain-access-groups"] is [String]) {
            throw DockError.invalid("\(bundleID)：原始钥匙串访问组的类型无效。")
        }
        for originalGroup in original["keychain-access-groups"] as? [String] ?? [] {
            let group: String
            if originalGroup == oldApplicationID {
                group = applicationID
            } else if let oldPrefix, originalGroup.hasPrefix(oldPrefix + ".") {
                group = prefix + originalGroup.dropFirst(oldPrefix.count)
            } else {
                group = originalGroup
            }
            if !groups.contains(group) { groups.append(group) }
        }
        if groups.isEmpty { groups = [applicationID] }
        guard let permittedGroups = allowed["keychain-access-groups"], allows(groups, by: permittedGroups) else {
            throw DockError.invalid("\(bundleID)：描述文件未授权所需的钥匙串访问组。")
        }
        result["keychain-access-groups"] = groups

        let associated = Set(["associated-application-identifier", "com.apple.developer.associated-application-identifier"])
        let environment = Set(["aps-environment", "com.apple.developer.icloud-container-environment"])
        for key in original.keys.sorted() where !managedKeys.contains(key) {
            guard let requested = original[key] else { continue }
            guard let permitted = allowed[key] else {
                throw DockError.invalid("\(bundleID)：描述文件未授权能力 \(key)。请选择包含该能力的描述文件。")
            }
            let value: Any
            if associated.contains(key), let associatedBundleID {
                value = (associatedAppIdentifierPrefix ?? prefix) + "." + associatedBundleID
            } else if environment.contains(key) {
                // These values describe the new provisioning mode (development
                // or production), so the selected profile is authoritative.
                value = permitted
            } else {
                value = requested
            }
            guard allows(value, by: permitted) else {
                throw DockError.invalid("\(bundleID)：能力 \(key) 的值不在描述文件授权范围内。")
            }
            result[key] = value
        }
        if let beta = allowed["beta-reports-active"] { result["beta-reports-active"] = beta }
        return result
    }

    static func allows(_ requested: Any, by permitted: Any) -> Bool {
        if let string = requested as? String, let pattern = permitted as? String {
            if pattern == "*" || pattern == string { return true }
            return pattern.hasSuffix("*") && !pattern.dropLast().contains("*") && string.hasPrefix(String(pattern.dropLast()))
        }
        if let values = requested as? [Any], let patterns = permitted as? [Any] {
            return values.allSatisfy { value in patterns.contains { allows(value, by: $0) } }
        }
        if let values = requested as? [String: Any], let patterns = permitted as? [String: Any] {
            return values.allSatisfy { key, value in patterns[key].map { allows(value, by: $0) } ?? false }
        }
        if let number = requested as? NSNumber, let permittedNumber = permitted as? NSNumber {
            let isBoolean = CFGetTypeID(number) == CFBooleanGetTypeID()
            guard isBoolean == (CFGetTypeID(permittedNumber) == CFBooleanGetTypeID()) else { return false }
            return number == permittedNumber
        }
        if let data = requested as? Data, let permittedData = permitted as? Data { return data == permittedData }
        return false
    }

    static func read(from executableData: Data) throws -> [String: Any] {
        let signatures = try RorkSigner.readEmbeddedCodeSignatures(in: executableData)
        var result: [String: Any]?
        for signature in signatures {
            let der = try signature.firstSlot(7).map { try DEREntitlements.decode($0.data) }
            let request: [String: Any]
            if let xml = signature.firstSlot(5) {
                guard xml.data.count > 8, xml.data.count <= 4_000_000,
                      let dictionary = try PropertyListSerialization.propertyList(
                        from: xml.data.dropFirst(8), options: [], format: nil
                      ) as? [String: Any] else { throw DockError.invalid("可执行文件的权限数据损坏。") }
                if let der, !NSDictionary(dictionary: dictionary).isEqual(to: der) {
                    throw DockError.invalid("同一组件的 XML 和 DER 权限不一致。")
                }
                request = dictionary
            } else { request = der ?? [:] }
            if let result, !NSDictionary(dictionary: result).isEqual(to: request) {
                throw DockError.invalid("同一可执行文件的不同架构请求了不同权限，无法安全统一签名。")
            }
            result = request
        }
        return result ?? [:]
    }
}
