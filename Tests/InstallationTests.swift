import XCTest
@testable import SignDock

final class InstallationTests: XCTestCase {
    private let identifier = String(repeating: "a", count: 32)
    private let token = "test_install_token_with_dash-and_underscore_123"
    private let now = Date(timeIntervalSince1970: 1_797_000_000)
    private var configuration: InstallConfiguration {
        InstallConfiguration(baseURL: "https://install.example.test", token: String(repeating: "s", count: 48))
    }

    private func ticket(url: String? = nil, expiry: Date? = nil) throws -> InstallTicket {
        InstallTicket(id: identifier,
            manifestURL: try XCTUnwrap(URL(string: url ?? "https://install.example.test/install/\(identifier)/manifest.plist?token=\(token)")),
            expiresAt: expiry ?? now.addingTimeInterval(900))
    }

    func testAcceptedTicketBindsTheOriginPackageAndExpiry() throws {
        let value = try ticket().validated(for: configuration, now: now)
        XCTAssertEqual(value.id, identifier)
        XCTAssertEqual(value.expiresAt, now.addingTimeInterval(900))
        let explicitTLS = InstallConfiguration(baseURL: "https://install.example.test:443", token: configuration.token)
        XCTAssertNoThrow(try value.validated(for: explicitTLS, now: now))
    }

    func testCrossOriginCredentialsAndWrongResourceAreRejected() throws {
        let route = "/install/\(identifier)/manifest.plist?token=\(token)"
        for url in [
            "https://attacker.example" + route,
            "https://install.example.test.attacker.example" + route,
            "http://install.example.test" + route,
            "https://install.example.test:8443" + route,
            "https://name:password@install.example.test" + route,
            "https://install.example.test" + route + "#fragment",
            "https://install.example.test/install/\(String(repeating: "b", count: 32))/manifest.plist?token=\(token)",
            "https://install.example.test/install/\(identifier)/app.ipa?token=\(token)"
        ] {
            XCTAssertThrowsError(try ticket(url: url).validated(for: configuration, now: now), url)
        }
    }

    func testEncodedPathsAndQueryAmbiguityAreRejected() throws {
        let prefix = "https://install.example.test/install/\(identifier)/"
        for suffix in [
            "%6danifest.plist?token=\(token)",
            "manifest%2eplist?token=\(token)",
            "..%2fmanifest.plist?token=\(token)",
            "manifest.plist?token=\(token)&token=\(token)",
            "manifest.plist?token=\(token)&next=https://attacker.example",
            "manifest.plist?token=short",
            "manifest.plist?token=bad%26value",
            "manifest.plist?token="
        ] {
            XCTAssertThrowsError(try ticket(url: prefix + suffix).validated(for: configuration, now: now), suffix)
        }
    }

    func testExpiredAndUnreasonablyLongTicketsCannotOpenInstaller() throws {
        XCTAssertThrowsError(try ticket(expiry: now).validated(for: configuration, now: now))
        XCTAssertThrowsError(try ticket(expiry: now.addingTimeInterval(-1)).validated(for: configuration, now: now))
        XCTAssertThrowsError(try ticket(expiry: now.addingTimeInterval(86_401)).validated(for: configuration, now: now))
    }

    func testNestedManifestURLIsPreservedAsOneInstallerQueryValue() throws {
        let value = try ticket().validated(for: configuration, now: now)
        let installer = try XCTUnwrap(value.installationURL)
        let parts = try XCTUnwrap(URLComponents(url: installer, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "itms-services")
        XCTAssertEqual(parts.queryItems?.count, 2)
        XCTAssertEqual(parts.queryItems?.first(where: { $0.name == "action" })?.value, "download-manifest")
        XCTAssertEqual(parts.queryItems?.first(where: { $0.name == "url" })?.value, value.manifestURL.absoluteString)
    }

    func testInvalidConfigurationDoesNotConstructAnUploadEndpoint() {
        for base in ["http://install.example.test", "https://install.example.test/private",
                     "https://name:password@install.example.test", "https://install.example.test?token=secret",
                     "https://install.example.test#fragment"] {
            XCTAssertThrowsError(try InstallConfiguration(baseURL: base, token: configuration.token).endpoint("v1/packages"))
        }
        for badToken in ["short", String(repeating: "a", count: 31), String(repeating: "中", count: 32),
                         String(repeating: "a", count: 32) + "\nheader: injection", String(repeating: "a", count: 513)] {
            XCTAssertThrowsError(try InstallConfiguration(baseURL: configuration.baseURL, token: badToken).endpoint("v1/packages"))
        }
        XCTAssertEqual(try configuration.endpoint("v1/packages").absoluteString, "https://install.example.test/v1/packages")
    }
}
