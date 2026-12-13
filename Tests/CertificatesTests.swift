import XCTest
import Security
@testable import SignDock

final class CertificateRulesTests: XCTestCase {
    func testCapabilitiesPreserveUnknownKeysTypesAndSearchableValues() throws {
        let extra: [String: Any] = [
            "aps-environment": "production", "get-task-allow": false,
            "com.apple.security.application-groups": ["group.test.one", "group.test.two"],
            "keychain-access-groups": ["TESTTEAM01.*"],
            "example.unknown": ["nested": 42], "example.number": 1, "example.blob": Data([42])
        ]
        let metadata = try ProfileMetadata(CertificateFixture.profile(bundle: "com.example.app", extra: extra))
        let entries = CertificateCapability.entries(metadata)
        XCTAssertEqual(Set(entries.map(\.id)), Set(extra.keys).union(["application-identifier"]))
        XCTAssertEqual(entries.first { $0.id == "get-task-allow" }?.flag, false)
        XCTAssertNil(entries.first { $0.id == "example.number" }?.flag)
        XCTAssertEqual(entries.first { $0.id == "example.number" }?.value, "1")
        XCTAssertTrue(entries.contains { $0.id == "example.blob" && $0.matches("Kg==") })
        XCTAssertTrue(entries.contains { $0.id == "example.unknown" && $0.matches("nested") && $0.matches("42") })
        XCTAssertTrue(entries.contains { $0.matches("GROUP.TEST.TWO") && $0.matches("group.test.one") })
        XCTAssertTrue(entries.contains { $0.matches("keychain-access-groups") && $0.matches("TESTTEAM01.*") })
        XCTAssertTrue(entries.contains { !$0.detail.isEmpty && $0.matches("production") })
    }

    func testCapabilitiesAreScopedToDistinctProfilesWithTheExactLeaf() throws {
        var cert = CertificateFixture.record
        cert.chainDER = [cert.certificateDER, Data([8]), Data([8])]
        XCTAssertEqual(cert.importedChain, [cert.certificateDER, Data([8])])
        let current = try StoredProfile(data: CertificateFixture.profile(bundle: "com.example.app", id: "current",
            extra: ["aps-environment": "development"]))
        let past = try StoredProfile(data: CertificateFixture.profile(bundle: "com.example.app", expiry: Date().addingTimeInterval(-1_000), id: "past"))
        let other = try StoredProfile(data: CertificateFixture.profile(bundle: "com.example.app", certificate: Data([8]), id: "other"))
        let linked = cert.linkedProfiles(in: [past, other, current])
        XCTAssertEqual(linked.map(\.id), ["current", "past"])
        XCTAssertTrue(try ProfileMetadata(current.data).entitlementKeys.contains("aps-environment"))
        XCTAssertFalse(try ProfileMetadata(past.data).entitlementKeys.contains("aps-environment"))
    }

    func testRealVaultRoundTripUsesHostKeychainEntitlements() throws {
        let account = "signdock-keychain-test-" + UUID().uuidString
        let payload = Data(UUID().uuidString.utf8)
        defer { try? Vault.remove(account) }

        XCTAssertNil(try Vault.load(account))
        try Vault.save(payload, name: account)
        XCTAssertEqual(try Vault.load(account), payload)
        try Vault.remove(account)
        XCTAssertNil(try Vault.load(account))
    }

    func testRevocationRequiresExplicitRevokedResult() {
        XCTAssertEqual(CertificateStatusRules.trust(success: false, errorCode: Int(errSecCertificateRevoked), dates: nil), .revoked)
        XCTAssertEqual(CertificateStatusRules.trust(success: false, errorCode: Int(errSecTrustNotAvailable), dates: nil), .unknown)
        XCTAssertEqual(CertificateStatusRules.trust(success: false, errorCode: nil, dates: nil), .unknown)
        XCTAssertEqual(CertificateStatusRules.trust(success: true, errorCode: nil, dates: nil), .good)
    }

    func testLeafDatesAreIndependentFromNetworkFailures() {
        let now = Date(timeIntervalSince1970: 1_000)
        let expired = CertificateDates(notBefore: now.addingTimeInterval(-100), notAfter: now)
        let future = CertificateDates(notBefore: now.addingTimeInterval(1), notAfter: now.addingTimeInterval(100))
        let valid = CertificateDates(notBefore: now.addingTimeInterval(-1), notAfter: now.addingTimeInterval(100))
        XCTAssertEqual(CertificateStatusRules.trust(success: false, errorCode: nil, dates: expired, now: now), .expired)
        XCTAssertEqual(CertificateStatusRules.trust(success: false, errorCode: nil, dates: future, now: now), .notYetValid)
        XCTAssertEqual(CertificateStatusRules.trust(success: false, errorCode: Int(errSecCertificateExpired), dates: valid, now: now), .unknown)
    }

    func testDERValidityReadsX509FieldsAndRejectsTruncation() throws {
        let dates = try XCTUnwrap(CertificateDates(der: CertificateFixture.der))
        let formatter = ISO8601DateFormatter()
        XCTAssertEqual(dates.notBefore, formatter.date(from: "2026-12-12T13:41:55Z"))
        XCTAssertEqual(dates.notAfter, formatter.date(from: "2036-12-09T13:41:55Z"))
        XCTAssertNil(CertificateDates(der: CertificateFixture.der.dropLast()))
        XCTAssertNil(CertificateDates(der: Data([0x30, 0x80, 0, 0])))
        XCTAssertNil(CertificateDates(der: Data([0x30, 0x84, 0xff, 0xff, 0xff, 0xff])))
    }
}

@MainActor
final class CertificateStoreTests: XCTestCase {
    func testCorruptVaultCannotBeOverwritten() async throws {
        let backing = Backing(Data("broken JSON".utf8))
        let store = CertificateStore(persistence: backing.persistence, migrateLegacy: false)
        XCTAssertFalse(store.isAvailable)
        XCTAssertThrowsError(try store.importProfile(CertificateFixture.profile(bundle: "com.example.app")))
        XCTAssertEqual(backing.writes, 0)
        XCTAssertEqual(backing.data, Data("broken JSON".utf8))
    }

    func testFailedWriteDoesNotPublishRenameOrDeletion() async throws {
        let seed = CertificateFixture.record
        let backing = try seeded(identities: [seed])
        let store = CertificateStore(persistence: backing.persistence, migrateLegacy: false)
        let original = backing.data
        backing.fail = true
        XCTAssertThrowsError(try store.renameIdentity(seed.id, name: "Changed"))
        XCTAssertEqual(store.identities.first?.name, seed.name)
        XCTAssertThrowsError(try store.removeIdentity(seed.id))
        XCTAssertEqual(store.selectedIdentityID, seed.id)
        XCTAssertEqual(store.identities.count, 1)
        XCTAssertEqual(backing.data, original)
    }

    func testFailedImportDoesNotPublishProfile() async throws {
        let backing = Backing(nil)
        let store = CertificateStore(persistence: backing.persistence, migrateLegacy: false)
        backing.fail = true
        XCTAssertThrowsError(try store.importProfile(CertificateFixture.profile(bundle: "com.example.app")))
        XCTAssertTrue(store.profiles.isEmpty)
        XCTAssertNil(backing.data)
    }

    func testExactProfileWinsAndOverrideIsValidated() async throws {
        let certificate = CertificateFixture.record
        let backing = try seeded(identities: [certificate])
        let store = CertificateStore(persistence: backing.persistence, migrateLegacy: false)
        let wildcard = CertificateFixture.profile(bundle: "com.example.*", expiry: Date().addingTimeInterval(7_200), id: "wildcard")
        let exact = CertificateFixture.profile(bundle: "com.example.app", id: "exact")
        try store.importProfile(wildcard)
        try store.importProfile(exact)
        let result = try store.profileData(for: ["com.example.app"], identityID: certificate.id)
        XCTAssertEqual(result["com.example.app"], exact)
        XCTAssertEqual(try store.profileData(for: ["com.example.app"], identityID: certificate.id,
            overrides: ["com.example.app": "wildcard"])["com.example.app"], wildcard)
        XCTAssertThrowsError(try store.profileData(for: ["com.example.app"], identityID: certificate.id,
            overrides: ["com.example.app": "missing"]))
    }

    func testProfilesRejectWrongCertificateExpiredDeviceAndPrefixCollision() async throws {
        let certificate = CertificateFixture.record
        let store = CertificateStore(persistence: try seeded(identities: [certificate]).persistence, migrateLegacy: false)
        try store.importProfile(CertificateFixture.profile(bundle: "com.example.*", id: "valid"))
        try store.importProfile(CertificateFixture.profile(bundle: "com.example.app", expiry: Date().addingTimeInterval(-10), id: "expired"))
        try store.importProfile(CertificateFixture.profile(bundle: "com.example.app", certificate: Data([1, 2, 3]), id: "wrong"))
        XCTAssertEqual(store.matchingProfiles(bundleID: "com.example.app", identityID: certificate.id).map(\.id), ["valid"])
        XCTAssertTrue(store.matchingProfiles(bundleID: "com.exampleevil.app", identityID: certificate.id).isEmpty)
        XCTAssertThrowsError(try store.profileData(for: ["com.example.app"], identityID: certificate.id, deviceUDID: "wrong-device"))
        XCTAssertNoThrow(try store.profileData(for: ["com.example.app"], identityID: certificate.id, deviceUDID: "TEST-DEVICE"))
    }

    func testDifferentTeamsCannotBeMixedAcrossComponents() async throws {
        let certificate = CertificateFixture.record
        let store = CertificateStore(persistence: try seeded(identities: [certificate]).persistence, migrateLegacy: false)
        try store.importProfile(CertificateFixture.profile(bundle: "com.example.app", team: "TEAM-A", id: "main"))
        try store.importProfile(CertificateFixture.profile(bundle: "com.example.app.widget", team: "TEAM-B", id: "widget"))
        XCTAssertThrowsError(try store.profileData(for: ["com.example.app", "com.example.app.widget"], identityID: certificate.id)) { error in
            guard case CertificateStoreError.teamMismatch = error else { XCTFail("Expected team mismatch, received \(error)"); return }
        }
    }

    func testPublicOnlyIdentityRequiresReimportForSigning() async throws {
        let certificate = CertificateFixture.record
        let store = CertificateStore(persistence: try seeded(identities: [certificate]).persistence, migrateLegacy: false)
        XCTAssertFalse(store.hasMaterial(identityID: certificate.id))
        XCTAssertThrowsError(try store.material(identityID: certificate.id))
    }

    private func seeded(identities: [StoredCertificate]) throws -> Backing {
        struct Seed: Encodable {
            let version = 1
            let identities: [StoredCertificate]
            let profiles: [StoredProfile] = []
            let selectedIdentityID: String?
            let retained: [String: SavedIdentity] = [:]
            let migratedLegacy = true
        }
        return try Backing(JSONEncoder().encode(Seed(identities: identities, selectedIdentityID: identities.first?.id)))
    }

    private final class Backing {
        var data: Data?
        var fail = false
        var writes = 0
        init(_ data: Data?) { self.data = data }
        var persistence: CertificateStore.Persistence {
            .init(load: { self.data }, save: { bytes in
                self.writes += 1
                if self.fail { throw CocoaError(.fileWriteNoPermission) }
                self.data = bytes
            })
        }
    }
}

private enum CertificateFixture {
    // Public self-signed TEST ONLY certificate. Its private key was deleted after fixture generation.
    static let der = Data(base64Encoded: "MIIDgTCCAmmgAwIBAgIUA+cDRZha3+iWWPRaVf9TW/5IzNswDQYJKoZIhvcNAQELBQAwUDEbMBkGA1UEAwwSU2lnbkRvY2sgVEVTVCBPTkxZMRMwEQYDVQQLDApURVNUVEVBTTAxMRwwGgYDVQQKDBNTaWduRG9jayBVbml0IFRlc3RzMB4XDTI2MTIxMjEzNDE1NVoXDTM2MTIwOTEzNDE1NVowUDEbMBkGA1UEAwwSU2lnbkRvY2sgVEVTVCBPTkxZMRMwEQYDVQQLDApURVNUVEVBTTAxMRwwGgYDVQQKDBNTaWduRG9jayBVbml0IFRlc3RzMIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA0PhdfrgztPGhSb9vURc66e1FchXYLfBlfMptqCc+f4+9Whr4joCfJQKf6nFtI5UEkqEK2ceviytAPmiOCwbqMVFrPt3DywKGuE766gK/2T7jtWD5YkpssrjEJXu4I7XiyRtJ1E1vz3jCPyaZrfF9ulzhgc9Hie0SPkIACzO03jKNIFImoVx85k/tzsvkNWewpQgmUUdwNh4p3miIJpZBK1GaspKaDyovNPPVkPJxctu0BEi2YOZa4UdisxV3FDp6d6rNHn61clU9QejN0FX07qzWzKexIaFdqgHzDOPISOepUpdWHo9b0CBxs+GL7e/UFp7JAOlp9WLhikniEm1eJwIDAQABo1MwUTAdBgNVHQ4EFgQUtNWOt4FL+WVLzDDM43wSK+C7+fkwHwYDVR0jBBgwFoAUtNWOt4FL+WVLzDDM43wSK+C7+fkwDwYDVR0TAQH/BAUwAwEB/zANBgkqhkiG9w0BAQsFAAOCAQEAqBzHRxvh9RZAiZuTZqxjpwinURONdxHPsBBrpyHN/x3OHSDx0k423WTkOw7T7W/WaK9nn+vSPpuGCgqb00AJ5QL/D/wHcfTsZtxLAjrdB6KRUFQ3X+S/BaajISWT1HC5L5TNMCFm7Axkf9a+GBpOto0LLP4UfBVqqM7cV5Ru5Ia6SUZSBRY2J5boeRmdy9KZDTrRWQl9WkNUOOa4mexSfXsPIaCGVBzwRn+79gLYKMAEbfZQ3KVJk/aUVlL2IsHbxOoQVqoddSwLp21V5GO252QwGDfbdZrDuNTPyqP1PQEvE6/xGDli23fD+yJkYmlEw+/XxxYw3pkfhn8yTzLWrg==")!

    static var record: StoredCertificate {
        StoredCertificate(id: der.fingerprint, name: "Test identity", certificateDER: der, chainDER: [],
            dates: CertificateDates(der: der), importedAt: Date(), retainsPrivateKey: false, check: nil)
    }

    static func profile(bundle: String, team: String = "TESTTEAM01", expiry: Date = Date().addingTimeInterval(3_600),
                        certificate: Data = der, id: String = UUID().uuidString, extra: [String: Any] = [:]) -> Data {
        // Metadata fixture only; intentionally not an Apple-signed provisioning profile.
        var entitlements: [String: Any] = ["application-identifier": team + "." + bundle, "get-task-allow": true]
        entitlements.merge(extra) { _, new in new }
        let values: [String: Any] = ["UUID": id, "Name": id, "TeamIdentifier": [team], "ExpirationDate": expiry,
            "DeveloperCertificates": [certificate], "ProvisionedDevices": ["test-device"],
            "Entitlements": entitlements]
        return try! PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
    }
}
