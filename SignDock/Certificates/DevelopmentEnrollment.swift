import Foundation
import Security
import RorkSign

/// Retained in the device-only Keychain until the issued identity is in the
/// certificate vault. A timed-out Apple request can be reconciled by public key.
struct PendingDevelopmentCertificate: Codable, Sendable {
    let name: String
    let privateKey: Data

    init(name: String, request: DevelopmentCertificateRequest) {
        self.name = name
        privateKey = request.privateKeyPKCS8
    }

    func restoreRequest() throws -> DevelopmentCertificateRequest {
        try DevelopmentCertificateRequest(commonName: name, privateKeyPKCS8: privateKey)
    }

    static func accountKey(issuerID: String) -> String {
        "pending-development." + issuerID.lowercased()
    }

    static func load(issuerID: String) throws -> Self? {
        guard let data = try Vault.load(accountKey(issuerID: issuerID)) else { return nil }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func save(issuerID: String) throws {
        try Vault.save(JSONEncoder().encode(self), name: Self.accountKey(issuerID: issuerID))
    }

    static func restoreIdentity(request: DevelopmentCertificateRequest, from certificates: [Resource]) -> SigningIdentity? {
        for resource in certificates.filter(\.isActiveDevelopmentCertificate).sorted(by: {
            ($0.expiry ?? .distantPast) > ($1.expiry ?? .distantPast)
        }) {
            guard let der = resource.certificate, der.count <= 100_000 else { continue }
            if let identity = try? request.makeSigningIdentity(certificateDER: der) { return identity }
        }
        return nil
    }

    static func pack(_ identity: SigningIdentity) throws -> SavedIdentity {
        var random = Data(count: 32)
        let result = random.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard result == errSecSuccess else { throw DockError.keychain(result) }
        let password = random.base64EncodedString()
        return SavedIdentity(pkcs12: try identity.pkcs12Representation(password: password),
            password: password, certificate: identity.certificateDER)
    }
}

struct DeviceRegistration: Sendable {
    let name: String
    let udid: String

    init(name: String, udid: String) throws {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.udid = udid.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !self.name.isEmpty, self.name.count <= 100,
              self.udid.range(of: "^(?:[0-9A-F]{40}|[0-9A-F]{8}-[0-9A-F]{16})$", options: .regularExpression) != nil else {
            throw DockError.invalid(certificateText("请输入设备名称和有效的 UDID。可从 Finder 或 Xcode 复制 UDID。",
                "Enter a device name and a valid UDID. You can copy its UDID from Finder or Xcode."))
        }
    }

    func match(in devices: [Resource]) throws -> Resource? {
        let matches = devices.filter { $0.attributes.udid?.caseInsensitiveCompare(udid) == .orderedSame }
        guard matches.count <= 1 else {
            throw DockError.invalid(certificateText("Apple 返回了重复的设备记录。", "Apple returned duplicate device records."))
        }
        if let device = matches.first, !device.isEnabledIOSDevice {
            throw DockError.invalid(certificateText("这个 UDID 已登记，但设备未启用或不是 iOS 设备。",
                "This UDID is already registered to a disabled or non-iOS device."))
        }
        return matches.first
    }
}
