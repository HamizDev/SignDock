import CryptoKit
import XCTest
@testable import SignDock

final class DeveloperAPIRequestTests: XCTestCase {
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
