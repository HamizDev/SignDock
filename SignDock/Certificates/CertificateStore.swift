import Foundation
import Combine
import Security
import RorkSign

struct StoredCertificate: Codable, Identifiable, Sendable {
    /// SHA-256 of the DER certificate; importing the same certificate updates one record.
    let id: String
    var name: String
    let certificateDER: Data
    var chainDER: [Data]
    let dates: CertificateDates?
    let importedAt: Date
    var retainsPrivateKey: Bool
    var check: CertificateCheckResult?
}

struct StoredProfile: Codable, Identifiable, Sendable {
    let id: String
    var name: String
    let applicationID: String
    let expiry: Date
    let teamIDs: [String]
    let deviceCount: Int
    let data: Data
    let importedAt: Date

    init(data: Data, name: String? = nil, importedAt: Date = Date()) throws {
        let metadata = try ProfileMetadata(data)
        guard !metadata.uuid.isEmpty, !metadata.teamIDs.isEmpty, !metadata.certificates.isEmpty else {
            throw CertificateStoreError.invalidProfile
        }
        id = metadata.uuid
        self.name = name ?? metadata.name
        applicationID = metadata.applicationID
        expiry = metadata.expiration
        teamIDs = metadata.teamIDs
        deviceCount = metadata.devices.count
        self.data = data
        self.importedAt = importedAt
    }

    func matches(bundleID: String, certificateDER: Data, deviceUDID: String? = nil) -> Bool {
        guard let metadata = try? ProfileMetadata(data), metadata.allows(bundle: bundleID, certificate: certificateDER) else { return false }
        guard let deviceUDID, !deviceUDID.isEmpty else { return true }
        // A profile for all devices has no UDID array. This is still only a preview;
        // the signing engine authenticates the CMS and validates entitlements.
        if metadata.devices.contains(where: { $0.caseInsensitiveCompare(deviceUDID) == .orderedSame }) { return true }
        return Self.provisionsAllDevices(data)
    }

    var bundlePattern: String {
        guard let dot = applicationID.firstIndex(of: ".") else { return applicationID }
        return String(applicationID[applicationID.index(after: dot)...])
    }

    private static func provisionsAllDevices(_ data: Data) -> Bool {
        guard let start = data.range(of: Data("<?xml".utf8)) ?? data.range(of: Data("<plist".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound), options: [], format: nil),
              let values = plist as? [String: Any] else { return false }
        return values["ProvisionsAllDevices"] as? Bool == true
    }
}

enum CertificateStoreError: LocalizedError {
    case unavailable, invalidIdentity, identityRequired, invalidName, tooMany, tooLarge, invalidProfile
    case missingProfile(String), incompatibleProfile(String), teamMismatch, unusableCertificate

    var errorDescription: String? {
        switch self {
        case .unavailable: return certificateText("证书库尚未成功读取，请解锁设备后重新载入。", "The certificate vault could not be read. Unlock the device and reload it.")
        case .invalidIdentity: return certificateText("无法读取单个 P12 身份，请检查文件和密码。", "Cannot open a single P12 identity. Check the file and password.")
        case .identityRequired: return certificateText("请重新导入此证书的 P12 并输入密码。", "Reimport this certificate's P12 and enter its password.")
        case .invalidName: return certificateText("名称需要 1–100 个字符。", "The name must contain 1–100 characters.")
        case .tooMany: return certificateText("证书库已达到 32 个身份或 128 份描述文件的上限。", "The vault limit is 32 identities and 128 profiles.")
        case .tooLarge: return certificateText("文件超出证书库容量限制。P12 最大 100 KB，单份描述文件最大 1 MB，证书库总计 8 MB。", "Vault capacity exceeded: P12 up to 100 KB, profile up to 1 MB, total vault up to 8 MB.")
        case .invalidProfile: return certificateText("描述文件缺少有效的团队、证书或标识。", "The profile is missing its team, certificates, or identifier.")
        case .missingProfile(let bundle): return certificateText("没有适用于此组件的描述文件：", "No matching profile for component: ") + bundle
        case .incompatibleProfile(let bundle): return certificateText("选择的描述文件与组件、证书或设备不匹配：", "The selected profile does not match the component, certificate, or device: ") + bundle
        case .teamMismatch: return certificateText("各组件的描述文件必须属于同一团队。", "Component profiles must belong to the same team.")
        case .unusableCertificate: return certificateText("证书已过期、尚未生效或撤销校验失败，请更换证书。", "The certificate is expired, not yet valid, or has a recorded revocation. Select another identity.")
        }
    }
}

func certificateText(_ chinese: String, _ english: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("zh") == true ? chinese : english
}

/// A single Keychain value is the transaction boundary: a failed write never publishes
/// half an import, deletion, or migration, and cannot leave orphaned private-key items.
@MainActor
final class CertificateStore: ObservableObject {
    @Published private(set) var identities: [StoredCertificate] = []
    @Published private(set) var profiles: [StoredProfile] = []
    @Published private(set) var selectedIdentityID: String?
    @Published private(set) var isAvailable = false
    @Published private(set) var checkingIDs = Set<String>()
    @Published private(set) var message = ""

    nonisolated static let keychainName = "certificates.v1"

    struct Persistence {
        var load: () throws -> Data?
        var save: (Data) throws -> Void
        static var keychain: Self {
            .init(load: { try Vault.load(CertificateStore.keychainName) },
                  save: { try Vault.save($0, name: CertificateStore.keychainName) })
        }
    }

    private struct State: Codable {
        var version = 1
        var identities: [StoredCertificate] = []
        var profiles: [StoredProfile] = []
        var selectedIdentityID: String?
        var retained: [String: SavedIdentity] = [:]
        var migratedLegacy = false
    }

    private var state = State()
    private var sessionIdentities: [String: SavedIdentity] = [:]
    private let persistence: Persistence
    private let migrateLegacy: Bool

    init(persistence: Persistence = .keychain, migrateLegacy: Bool = true) {
        self.persistence = persistence
        self.migrateLegacy = migrateLegacy
        reload()
    }

    var selectedIdentity: StoredCertificate? { identities.first { $0.id == selectedIdentityID } }

    func reload() {
        guard checkingIDs.isEmpty else { return }
        do {
            let loaded: State
            if let data = try persistence.load() {
                guard data.count <= 8_000_000 else { throw CertificateStoreError.tooLarge }
                loaded = try JSONDecoder().decode(State.self, from: data)
                try validate(loaded)
            } else { loaded = State() }
            state = loaded
            publish()
            isAvailable = true
            if migrateLegacy && !state.migratedLegacy { try importLegacy() }
            // A prior process may have committed migration but failed during legacy cleanup.
            if migrateLegacy && state.migratedLegacy { try Vault.remove("manualIdentity") }
            message = ""
        } catch {
            // Never replace an unreadable Keychain record with an empty collection.
            isAvailable = false
            message = error.localizedDescription
        }
    }

    @discardableResult
    func importIdentity(p12: Data, password: String, name: String = "", retain: Bool, profiles bundledProfiles: [Data] = []) throws -> String {
        try requireAvailable()
        guard !p12.isEmpty, p12.count <= 100_000 else { throw CertificateStoreError.tooLarge }
        let inspected = try Self.inspect(p12: p12, password: password)
        let id = inspected.der.fingerprint
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { try validateName(title) }
        var next = state
        let existing = next.identities.first { $0.id == id }
        let material = SavedIdentity(pkcs12: p12, password: password, certificate: inspected.der)
        let record = StoredCertificate(id: id, name: title.isEmpty ? (existing?.name ?? inspected.name) : title,
            certificateDER: inspected.der, chainDER: inspected.chain, dates: CertificateDates(der: inspected.der),
            importedAt: existing?.importedAt ?? Date(), retainsPrivateKey: retain, check: existing?.check)
        next.identities.removeAll { $0.id == id }
        next.identities.append(record)
        if retain { next.retained[id] = material } else { next.retained.removeValue(forKey: id) }
        next.selectedIdentityID = id
        try addProfiles(bundledProfiles, into: &next)
        try commit(next)
        // An unsaved identity remains available until this process exits or the user clears it.
        sessionIdentities[id] = material
        return id
    }

    @discardableResult
    func importProfile(_ data: Data, name: String? = nil) throws -> String {
        try requireAvailable()
        guard data.count <= 1_000_000 else { throw CertificateStoreError.tooLarge }
        if let name { try validateName(name) }
        let profile = try StoredProfile(data: data, name: name)
        var next = state
        next.profiles.removeAll { $0.id == profile.id }
        next.profiles.append(profile)
        try commit(next)
        return profile.id
    }

    func importProfiles(_ files: [Data]) throws {
        try requireAvailable()
        var next = state
        try addProfiles(files, into: &next)
        try commit(next)
    }

    private func addProfiles(_ files: [Data], into next: inout State) throws {
        guard files.count <= 128 else { throw CertificateStoreError.tooMany }
        for file in files {
            guard file.count <= 1_000_000 else { throw CertificateStoreError.tooLarge }
            let profile = try StoredProfile(data: file)
            next.profiles.removeAll { $0.id == profile.id }
            next.profiles.append(profile)
        }
    }

    func selectIdentity(_ id: String) throws {
        try requireAvailable()
        guard state.identities.contains(where: { $0.id == id }) else { throw CertificateStoreError.identityRequired }
        var next = state
        next.selectedIdentityID = id
        try commit(next)
    }

    func renameIdentity(_ id: String, name: String) throws {
        try requireAvailable()
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try validateName(title)
        var next = state
        guard let index = next.identities.firstIndex(where: { $0.id == id }) else { throw CertificateStoreError.identityRequired }
        next.identities[index].name = title
        try commit(next)
    }

    func removeIdentity(_ id: String) throws {
        try requireAvailable()
        var next = state
        next.identities.removeAll { $0.id == id }
        next.retained.removeValue(forKey: id)
        if next.selectedIdentityID == id { next.selectedIdentityID = next.identities.first?.id }
        try commit(next)
        sessionIdentities.removeValue(forKey: id)
    }

    func forgetPrivateKey(_ id: String) throws {
        try requireAvailable()
        var next = state
        guard let index = next.identities.firstIndex(where: { $0.id == id }) else { throw CertificateStoreError.identityRequired }
        next.retained.removeValue(forKey: id)
        next.identities[index].retainsPrivateKey = false
        try commit(next)
        sessionIdentities.removeValue(forKey: id)
    }

    func removeProfile(_ id: String) throws {
        try requireAvailable()
        var next = state
        next.profiles.removeAll { $0.id == id }
        try commit(next)
    }

    func hasMaterial(identityID: String) -> Bool {
        isAvailable && (state.retained[identityID] != nil || sessionIdentities[identityID] != nil)
    }

    func material(identityID: String) throws -> SavedIdentity {
        let material = try storedCredential(identityID: identityID)
        guard let record = identities.first(where: { $0.id == identityID }) else { throw CertificateStoreError.identityRequired }
        let current = CertificateStatusRules.trust(success: false, errorCode: nil, dates: record.dates)
        guard current != .expired, current != .notYetValid, record.check?.trust != .revoked else {
            throw CertificateStoreError.unusableCertificate
        }
        return material
    }

    func storedCredential(identityID: String) throws -> SavedIdentity {
        try requireAvailable()
        guard let record = identities.first(where: { $0.id == identityID }),
              let material = sessionIdentities[identityID] ?? state.retained[identityID],
              material.certificate == record.certificateDER else { throw CertificateStoreError.identityRequired }
        return material
    }

    /// Deterministic suggestions; each component can override the chosen profile in the signing screen.
    func matchingProfiles(bundleID: String, identityID: String, deviceUDID: String? = nil) -> [StoredProfile] {
        guard let record = identities.first(where: { $0.id == identityID }) else { return [] }
        return profiles.filter { $0.matches(bundleID: bundleID, certificateDER: record.certificateDER, deviceUDID: deviceUDID) }
            .sorted {
                let lhsExact = $0.bundlePattern == bundleID
                let rhsExact = $1.bundlePattern == bundleID
                if lhsExact != rhsExact { return lhsExact }
                if $0.expiry != $1.expiry { return $0.expiry > $1.expiry }
                return $0.id < $1.id
            }
    }

    func profileData(for bundleIDs: [String], identityID: String, overrides: [String: String] = [:],
                     deviceUDID: String? = nil) throws -> [String: Data] {
        try requireAvailable()
        guard let certificate = identities.first(where: { $0.id == identityID }) else { throw CertificateStoreError.identityRequired }
        var output: [String: Data] = [:]
        var sharedTeams: Set<String>?
        for bundle in bundleIDs {
            guard IPAEditor.validBundle(bundle) else { throw CertificateStoreError.incompatibleProfile(bundle) }
            let selected: StoredProfile
            if let id = overrides[bundle], !id.isEmpty {
                guard let profile = profiles.first(where: { $0.id == id }),
                      profile.matches(bundleID: bundle, certificateDER: certificate.certificateDER, deviceUDID: deviceUDID) else {
                    throw CertificateStoreError.incompatibleProfile(bundle)
                }
                selected = profile
            } else {
                guard let profile = matchingProfiles(bundleID: bundle, identityID: identityID, deviceUDID: deviceUDID).first else {
                    throw CertificateStoreError.missingProfile(bundle)
                }
                selected = profile
            }
            sharedTeams = sharedTeams.map { $0.intersection(selected.teamIDs) } ?? Set(selected.teamIDs)
            guard sharedTeams?.isEmpty == false else { throw CertificateStoreError.teamMismatch }
            output[bundle] = selected.data
        }
        return output
    }

    func checkStatus(identityID: String, credentials: TeamCredentials?) async {
        guard isAvailable, !checkingIDs.contains(identityID), let record = identities.first(where: { $0.id == identityID }) else { return }
        checkingIDs.insert(identityID)
        defer { checkingIDs.remove(identityID) }
        let result = await CertificateStatusChecker.check(certificate: record, credentials: credentials)
        // The user may remove a record while its network check is in flight.
        guard let index = state.identities.firstIndex(where: { $0.id == identityID }) else { return }
        var next = state
        next.identities[index].check = result
        do { try commit(next); message = "" } catch { message = error.localizedDescription }
    }

    private func requireAvailable() throws {
        guard isAvailable else { throw CertificateStoreError.unavailable }
    }

    private func validateName(_ name: String) throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 100 else { throw CertificateStoreError.invalidName }
    }

    private func validate(_ state: State) throws {
        guard state.version == 1 else { throw CertificateStoreError.unavailable }
        guard state.identities.count <= 32, state.profiles.count <= 128 else { throw CertificateStoreError.tooMany }
        guard Set(state.identities.map(\.id)).count == state.identities.count,
              Set(state.profiles.map(\.id)).count == state.profiles.count,
              state.selectedIdentityID == nil || state.identities.contains(where: { $0.id == state.selectedIdentityID }) else {
            throw CertificateStoreError.unavailable
        }
        for record in state.identities {
            try validateName(record.name)
            guard record.id == record.certificateDER.fingerprint,
                  record.retainsPrivateKey == (state.retained[record.id] != nil),
                  record.certificateDER.count <= 100_000,
                  SecCertificateCreateWithData(nil, record.certificateDER as CFData) != nil,
                  record.dates == CertificateDates(der: record.certificateDER),
                  record.chainDER.count <= 32,
                  record.chainDER.allSatisfy({ $0.count <= 100_000 }) else { throw CertificateStoreError.unavailable }
        }
        for profile in state.profiles {
            let parsed = try StoredProfile(data: profile.data)
            guard profile.data.count <= 1_000_000, parsed.id == profile.id,
                  parsed.applicationID == profile.applicationID, parsed.expiry == profile.expiry,
                  parsed.teamIDs == profile.teamIDs, parsed.deviceCount == profile.deviceCount else {
                throw CertificateStoreError.unavailable
            }
        }
        for (id, item) in state.retained {
            guard state.identities.contains(where: { $0.id == id && $0.certificateDER == item.certificate }),
                  item.pkcs12.count <= 100_000 else { throw CertificateStoreError.unavailable }
        }
    }

    private func commit(_ next: State) throws {
        try validate(next)
        let bytes = try JSONEncoder().encode(next)
        guard bytes.count <= 8_000_000 else { throw CertificateStoreError.tooLarge }
        try persistence.save(bytes)
        state = next
        publish()
    }

    private func publish() {
        identities = state.identities
        profiles = state.profiles
        selectedIdentityID = state.selectedIdentityID
    }

    private func importLegacy() throws {
        var next = state
        if let bytes = try Vault.load("manualIdentity") {
            let saved = try JSONDecoder().decode(SavedIdentity.self, from: bytes)
            let inspected = try Self.inspect(p12: saved.pkcs12, password: saved.password)
            guard saved.certificate == inspected.der else { throw CertificateStoreError.invalidIdentity }
            let id = saved.certificate.fingerprint
            if !next.identities.contains(where: { $0.id == id }) {
                next.identities.append(.init(id: id, name: inspected.name, certificateDER: inspected.der,
                    chainDER: inspected.chain, dates: CertificateDates(der: inspected.der), importedAt: Date(),
                    retainsPrivateKey: true, check: nil))
                next.retained[id] = saved
                next.selectedIdentityID = next.selectedIdentityID ?? id
            }
        } else if let der = try Vault.load("certificate"), SecCertificateCreateWithData(nil, der as CFData) != nil {
            let id = der.fingerprint
            if !next.identities.contains(where: { $0.id == id }) {
                next.identities.append(.init(id: id, name: LocalCertificate(data: der).name, certificateDER: der,
                    chainDER: [], dates: CertificateDates(der: der), importedAt: Date(), retainsPrivateKey: false, check: nil))
                next.selectedIdentityID = next.selectedIdentityID ?? id
            }
        }
        for key in ["manualProfile", "lastProfile"] {
            if let data = try Vault.load(key) {
                let profile = try StoredProfile(data: data)
                if !next.profiles.contains(where: { $0.id == profile.id }) { next.profiles.append(profile) }
            }
        }
        next.migratedLegacy = true
        try commit(next)
        // Keep the public legacy certificate/profile caches for the existing account UI.
        // The obsolete private payload is removed only AFTER the new atomic vault succeeds.
        try Vault.remove("manualIdentity")
    }

    private static func inspect(p12: Data, password: String) throws -> (der: Data, chain: [Data], name: String) {
        // Use the same PKCS#12 reader as the signer for recent PBES2 exports.
        // Retain Security's importer for existing Keychain records and inputs.
        if let identity = try? SigningIdentity(pkcs12Data: p12, password: password) {
            let summary = LocalCertificate(data: identity.certificateDER).name
            return (identity.certificateDER, identity.additionalCertificatesDER, normalizedName(summary))
        }
        var raw: CFArray?
        let status = SecPKCS12Import(p12 as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &raw)
        guard status == errSecSuccess, let items = raw as? [[String: Any]], items.count == 1,
              let object = items.first?[kSecImportItemIdentity as String],
              CFGetTypeID(object as CFTypeRef) == SecIdentityGetTypeID() else { throw CertificateStoreError.invalidIdentity }
        let identity = object as! SecIdentity
        var certificate: SecCertificate?
        var key: SecKey?
        guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate,
              SecIdentityCopyPrivateKey(identity, &key) == errSecSuccess, key != nil else { throw CertificateStoreError.invalidIdentity }
        let der = SecCertificateCopyData(certificate) as Data
        let chain = (items.first?[kSecImportItemCertChain as String] as? [SecCertificate] ?? [])
            .map { SecCertificateCopyData($0) as Data }
        let summary = SecCertificateCopySubjectSummary(certificate) as String? ?? "Certificate"
        return (der, chain, normalizedName(summary))
    }

    private static func normalizedName(_ summary: String) -> String {
        let name = String(summary.prefix(100)).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Certificate" : name
    }
}
