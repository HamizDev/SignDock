import CryptoKit
import XCTest
@testable import SignDock

final class DeveloperAPIRequestTests: XCTestCase {
    func testPreviewChoosesWildcardAndExplicitRegistrationWhileLeavingUnknownPermissionsVisible() async throws {
        let der = Data([19, 26, 71])
        let selected = StoredCertificate(id: der.fingerprint, name: "Test identity", certificateDER: der, chainDER: [],
            dates: nil, importedAt: Date(), retainsPrivateKey: true, check: nil)
        let date = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let json = """
        {"data":[{"id":"cert","type":"certificates","attributes":{"certificateType":"DEVELOPMENT","certificateContent":"\(der.base64EncodedString())","expirationDate":"\(date)","activated":true}}]}
        """
        let api = makeAPI { request in
            XCTAssertEqual(request.httpMethod, "GET", "Preview should never write to the team account")
            return Data((request.url?.path == "/v1/certificates" ? json : #"{"data":[]}"#).utf8)
        }
        let device = try JSONDecoder().decode(Resource.self, from: Data(
            #"{"id":"device-test","type":"devices","attributes":{"platform":"IOS","status":"ENABLED","udid":"00000000-0000000000000000"}}"#.utf8))
        func target(_ name: String, values: [String: Any]) throws -> AppSigningTarget {
            let bytes = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
            let original = IPAInfo.Component(path: "Payload/\(name).app/Info.plist", bundle: "com.example." + name)
            return AppSigningTarget(report: .init(component: original, contents: bytes, associatedBundle: nil,
                embeddedProfile: nil, issue: nil), bundle: original.bundle, associatedBundle: nil)
        }
        let plain = try target("normal", values: [:])
        let push = try target("push", values: ["aps-environment": "development"])
        let manual = try target("shared", values: ["com.apple.security.application-groups": ["group.test.example"]])
        let plan = try await AutomaticProvisioning(api: api).preview(targets: [plain, push, manual], local: [],
            identity: selected, device: device, overrides: [:])
        XCTAssertEqual(plan.components[0].registration?.identifier, "com.example.*")
        XCTAssertEqual(plan.components[1].registration?.identifier, "com.example.push")
        XCTAssertEqual(plan.components[1].registration?.enable, [.push])
        XCTAssertTrue(plan.components[2].issue?.contains("com.apple.security.application-groups") == true)
        XCTAssertFalse(plan.canProceed)
    }

    func testCapabilityCreationOnlySendsTheSelectedAllowedCapability() async throws {
        let api = makeAPI { request in
            XCTAssertEqual(request.url?.path, "/v1/bundleIdCapabilities")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(try Self.attributes(in: request, type: "bundleIdCapabilities"), ["capabilityType": "PUSH_NOTIFICATIONS"])
            return Data(#"{"data":{"id":"capability-test","type":"bundleIdCapabilities","attributes":{"capabilityType":"PUSH_NOTIFICATIONS"}}}"#.utf8)
        }
        try await api.enableCapability(.push, bundleID: "app-test")
    }
    func testDevelopmentCertificateRequestSendsCSRToApple() async throws {
        let csr = "-----BEGIN CERTIFICATE REQUEST-----\nTest request only\n-----END CERTIFICATE REQUEST-----"
        let api = makeAPI { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.appstoreconnect.apple.com/v1/certificates")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
            let attributes = try Self.attributes(in: request, type: "certificates")
            XCTAssertEqual(attributes, ["certificateType": "DEVELOPMENT", "csrContent": csr])
            return Data(#"{"data":{"id":"certificate-test","type":"certificates","attributes":{"certificateType":"DEVELOPMENT"}}}"#.utf8)
        }
        let response = try await api.createDevelopmentCertificate(csr: csr)
        XCTAssertEqual(response.id, "certificate-test")
    }

    func testDeviceRegistrationUsesIOSPlatform() async throws {
        let udid = "00000000-1234567890ABCDEF"
        let api = makeAPI { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.appstoreconnect.apple.com/v1/devices")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(try Self.attributes(in: request, type: "devices"),
                           ["platform": "IOS", "udid": udid, "name": "Fixture"])
            return Data(#"{"data":{"id":"device-test","type":"devices","attributes":{"platform":"IOS","status":"ENABLED"}}}"#.utf8)
        }
        let device = try await api.registerDevice(name: "Fixture", udid: udid)
        XCTAssertEqual(device.id, "device-test")
    }

    private func makeAPI(_ handler: @escaping (URLRequest) throws -> Data) -> AppleAPI {
        AppleRequestStub.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AppleRequestStub.self]
        let credentials = TeamCredentials(keyID: "TESTKEY000", issuerID: UUID().uuidString,
            pem: P256.Signing.PrivateKey().pemRepresentation)
        return AppleAPI(credentials: credentials, configuration: configuration)
    }

    private static func attributes(in request: URLRequest, type: String) throws -> [String: String] {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&buffer, maxLength: 4096)
                if count == 0 { break }
                guard count > 0, body.count <= 32_768 else { throw CocoaError(.fileReadCorruptFile) }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let data = try XCTUnwrap(json["data"] as? [String: Any])
        XCTAssertEqual(data["type"] as? String, type)
        return try XCTUnwrap(data["attributes"] as? [String: String])
    }
}

private final class AppleRequestStub: URLProtocol {
    static var handler: ((URLRequest) throws -> Data)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let body = try XCTUnwrap(Self.handler)(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
