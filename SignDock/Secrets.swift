import Foundation
import CryptoKit
import Security

enum DockError: LocalizedError {
    case invalid(String)
    case keychain(OSStatus)
    case api(Int, String)
    var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        case .keychain(let status): return "Keychain error (\(status))"
        case .api(let status, let code): return "Apple API HTTP \(status) · \(code)"
        }
    }
}

struct TeamCredentials: Codable {
    let keyID: String
    let issuerID: String
    let pem: String

    func validate() throws {
        guard keyID.range(of: "^[A-Za-z0-9]{10}$", options: .regularExpression) != nil,
              UUID(uuidString: issuerID) != nil else {
            throw DockError.invalid("Invalid Key ID or Issuer ID.")
        }
        _ = try P256.Signing.PrivateKey(pemRepresentation: pem)
    }

    func token(now: Date = Date()) throws -> String {
        try validate()
        let key = try P256.Signing.PrivateKey(pemRepresentation: pem)
        let seconds = Int(now.timeIntervalSince1970)
        let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID, "typ": "JWT"], options: [.sortedKeys])
        let payload = try JSONSerialization.data(withJSONObject: ["iss": issuerID, "iat": seconds, "exp": seconds + 120, "aud": "appstoreconnect-v1"], options: [.sortedKeys])
        let unsigned = header.base64URL + "." + payload.base64URL
        let signature = try key.signature(for: Data(unsigned.utf8)).rawRepresentation
        return unsigned + "." + signature.base64URL
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    var fingerprint: String {
        SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined()
    }
}

enum Vault {
    static let service = "com.hamizdev.signdock.local"
    static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: name,
         kSecAttrSynchronizable as String: false]
    }

    static func save(_ data: Data, name: String) throws {
        let q = query(name)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw DockError.keychain(status) }
        var item = q
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw DockError.keychain(added) }
    }

    static func load(_ name: String) throws -> Data? {
        var q = query(name)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw DockError.keychain(status) }
        return data
    }

    static func remove(_ name: String) throws {
        let status = SecItemDelete(query(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw DockError.keychain(status) }
    }
}

struct LocalCertificate {
    let data: Data
    var name: String {
        guard let cert = SecCertificateCreateWithData(nil, data as CFData) else { return "Unknown" }
        return SecCertificateCopySubjectSummary(cert) as String? ?? "Certificate"
    }

    static func inspect(p12: Data, password: String) throws -> LocalCertificate {
        var raw: CFArray?
        let status = SecPKCS12Import(p12 as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &raw)
        guard status == errSecSuccess, let items = raw as? [[String: Any]], items.count == 1,
              let value = items[0][kSecImportItemIdentity as String],
              CFGetTypeID(value as CFTypeRef) == SecIdentityGetTypeID() else {
            throw DockError.invalid("Cannot open a single P12 identity. Check the file and password.")
        }
        let identity = value as! SecIdentity
        var privateKey: SecKey?
        var cert: SecCertificate?
        guard SecIdentityCopyPrivateKey(identity, &privateKey) == errSecSuccess, privateKey != nil,
              SecIdentityCopyCertificate(identity, &cert) == errSecSuccess, let cert else {
            throw DockError.invalid("P12 does not contain a usable signing identity.")
        }
        return LocalCertificate(data: SecCertificateCopyData(cert) as Data)
    }
}

struct ProfileMetadata {
    let name: String
    let uuid: String
    let applicationID: String
    let teamIDs: [String]
    let expiration: Date
    let devices: [String]
    let certificates: [Data]
    let entitlements: [String: Any]
    var entitlementKeys: [String] { entitlements.keys.sorted() }
    let development: Bool

    // Metadata preview only; this does not authenticate a CMS signature.
    init(_ data: Data) throws {
        guard data.count <= 8_000_000,
              let start = data.range(of: Data("<?xml".utf8)) ?? data.range(of: Data("<plist".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let p = try PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound), options: [], format: nil) as? [String: Any],
              let ent = p["Entitlements"] as? [String: Any],
              let app = ent["application-identifier"] as? String,
              let expiry = p["ExpirationDate"] as? Date,
              let id = p["UUID"] as? String else {
            throw DockError.invalid("Unsupported or invalid profile metadata.")
        }
        name = p["Name"] as? String ?? "Profile"
        uuid = id
        applicationID = app
        expiration = expiry
        teamIDs = p["TeamIdentifier"] as? [String] ?? []
        devices = p["ProvisionedDevices"] as? [String] ?? []
        certificates = p["DeveloperCertificates"] as? [Data] ?? []
        entitlements = ent
        development = ent["get-task-allow"] as? Bool ?? false
    }

    func matches(bundle: String, cert: Data, udid: String, development: Bool, expectedTeam: [String]) -> Bool {
        guard let separator = applicationID.firstIndex(of: ".") else { return false }
        let actual = String(applicationID[applicationID.index(after: separator)...])
        return actual == bundle && expiration > Date() &&
            certificates.contains(cert) &&
            devices.contains(where: { $0.caseInsensitiveCompare(udid) == .orderedSame }) &&
            self.development == development &&
            (expectedTeam.isEmpty || !Set(teamIDs).isDisjoint(with: expectedTeam))
    }
}


struct SavedIdentity: Codable, Sendable {
    let pkcs12: Data
    let password: String
    let certificate: Data
}

extension ProfileMetadata {
    // Metadata compatibility only. Does not establish installation authorization.
    func allows(bundle: String, certificate: Data) -> Bool {
        guard let separator = applicationID.firstIndex(of: "."), expiration > Date(),
              certificates.contains(certificate), IPAEditor.validBundle(bundle) else { return false }
        let pattern = String(applicationID[applicationID.index(after: separator)...])
        if pattern == "*" { return true }
        if pattern.hasSuffix(".*") { return bundle.hasPrefix(String(pattern.dropLast())) }
        return pattern == bundle
    }
}
