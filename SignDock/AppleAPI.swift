import Foundation

struct Resource: Decodable, Identifiable, Sendable {
    struct Attributes: Decodable, Sendable {
        let name: String?
        let identifier: String?
        let platform: String?
        let displayName: String?
        let certificateType: String?
        let certificateContent: String?
        let expirationDate: String?
        let activated: Bool?
        let udid: String?
        let status: String?
        let deviceClass: String?
        let profileType: String?
        let profileState: String?
        let profileContent: String?
        let capabilityType: String?
    }
    let id: String
    let type: String
    let attributes: Attributes

    var title: String { attributes.displayName ?? attributes.name ?? attributes.identifier ?? id }
    var certificate: Data? { attributes.certificateContent.flatMap { Data(base64Encoded: $0) } }
    var profile: Data? { attributes.profileContent.flatMap { Data(base64Encoded: $0) } }
    var isActiveDevelopmentCertificate: Bool {
        type == "certificates" && ["DEVELOPMENT", "IOS_DEVELOPMENT"].contains(attributes.certificateType ?? "") &&
        attributes.activated != false && (expiry ?? .distantPast) > Date()
    }
    var isEnabledIOSDevice: Bool {
        attributes.status == "ENABLED" && attributes.udid != nil &&
        (attributes.platform == "IOS" || ["IPHONE", "IPAD", "IPOD"].contains(attributes.deviceClass ?? ""))
    }
    var expiry: Date? {
        guard let date = attributes.expirationDate else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: date) ?? ISO8601DateFormatter().date(from: date)
    }
}

private struct Envelope<T: Decodable>: Decodable {
    struct Links: Decodable { let next: String? }
    let data: T
    let links: Links?
}

private struct APIErrors: Decodable {
    struct Item: Decodable { let code: String? }
    let errors: [Item]
}

enum ProvisionKind: String, CaseIterable, Identifiable, Sendable {
    case development = "IOS_APP_DEVELOPMENT"
    case adhoc = "IOS_APP_ADHOC"
    var id: String { rawValue }
    var title: String { self == .development ? "Development" : "Ad Hoc" }
    static func from(certificate: Resource) throws -> ProvisionKind {
        switch certificate.attributes.certificateType {
        case "DEVELOPMENT", "IOS_DEVELOPMENT": return .development
        case "DISTRIBUTION", "IOS_DISTRIBUTION": return .adhoc
        default: throw DockError.invalid("This certificate is not an iOS development or distribution certificate.")
        }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class AppleAPI {
    private let credentials: TeamCredentials
    private let session: URLSession
    private let host = "api.appstoreconnect.apple.com"
    init(credentials: TeamCredentials, configuration: URLSessionConfiguration = .ephemeral) {
        self.credentials = credentials
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }

    private func endpoint(_ path: String, _ query: [URLQueryItem] = []) throws -> URL {
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        c.path = "/v1/" + path
        c.queryItems = query.isEmpty ? nil : query
        guard let url = c.url else { throw DockError.invalid("Invalid API path.") }
        return url
    }

    private func request<T: Decodable>(_ type: T.Type, url: URL, body: [String: Any]? = nil) async throws -> T {
        guard url.scheme == "https", url.host == host, url.port == nil, url.user == nil,
              url.password == nil, url.path.hasPrefix("/v1/") else {
            throw DockError.invalid("Rejected unexpected Apple API URL.")
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + (try credentials.token()), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DockError.invalid("Invalid network response.") }
        guard (200...299).contains(http.statusCode) else {
            let code = (try? JSONDecoder().decode(APIErrors.self, from: data))?.errors.first?.code ?? "REQUEST_FAILED"
            let safe = code.range(of: "^[A-Z0-9_.-]{1,120}$", options: .regularExpression) == nil ? "REQUEST_FAILED" : code
            throw DockError.api(http.statusCode, safe)
        }
        return try JSONDecoder().decode(type, from: data)
    }

    private func list(_ path: String, query: [URLQueryItem] = []) async throws -> [Resource] {
        var next: URL? = try endpoint(path, query + [URLQueryItem(name: "limit", value: "200")])
        var seen = Set<URL>()
        var values: [Resource] = []
        while let url = next {
            guard seen.count < 50, seen.insert(url).inserted else {
                throw DockError.invalid("Unexpected API pagination.")
            }
            let page = try await request(Envelope<[Resource]>.self, url: url)
            values += page.data
            if let link = page.links?.next {
                guard let valid = URL(string: link) else { throw DockError.invalid("Invalid pagination link.") }
                next = valid
            } else { next = nil }
        }
        return values
    }

    func certificates() async throws -> [Resource] {
        try await list("certificates", query: [.init(name: "fields[certificates]", value: "name,displayName,certificateType,certificateContent,expirationDate,activated")])
    }

    func createDevelopmentCertificate(csr: String) async throws -> Resource {
        let body: [String: Any] = ["data": ["type": "certificates",
            "attributes": ["certificateType": "DEVELOPMENT", "csrContent": csr]]]
        return try await request(Envelope<Resource>.self, url: endpoint("certificates"), body: body).data
    }

    func certificate(id: String) async throws -> Resource {
        try await request(Envelope<Resource>.self, url: endpoint("certificates/\(id)")).data
    }

    func devices() async throws -> [Resource] {
        try await list("devices", query: [.init(name: "fields[devices]", value: "name,platform,udid,status,deviceClass")])
    }

    func registerDevice(name: String, udid: String) async throws -> Resource {
        let body: [String: Any] = ["data": ["type": "devices",
            "attributes": ["name": name, "udid": udid, "platform": "IOS"]]]
        return try await request(Envelope<Resource>.self, url: endpoint("devices"), body: body).data
    }

    func bundle(identifier: String) async throws -> Resource? {
        let records = try await list("bundleIds", query: [.init(name: "filter[identifier]", value: identifier)])
        let exact = records.filter { $0.attributes.identifier == identifier }
        guard exact.count <= 1 else { throw DockError.invalid("Ambiguous Bundle ID response.") }
        return exact.first
    }

    func bundleIdentifiers() async throws -> [Resource] {
        try await list("bundleIds", query: [.init(name: "fields[bundleIds]", value: "name,identifier,platform")])
            .filter { ["IOS", "UNIVERSAL"].contains($0.attributes.platform ?? "") }
    }

    func createBundle(identifier: String) async throws -> Resource {
        let name = "SignDock " + identifier.replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "*", with: "Wildcard")
        let body: [String: Any] = ["data": ["type": "bundleIds", "attributes": ["identifier": identifier, "name": String(name.prefix(80)), "platform": "IOS"]]]
        return try await request(Envelope<Resource>.self, url: endpoint("bundleIds"), body: body).data
    }

    func capabilities(bundleID: String) async throws -> Set<String> {
        let records = try await list("bundleIds/\(bundleID)/bundleIdCapabilities",
                                     query: [.init(name: "fields[bundleIdCapabilities]", value: "capabilityType")])
        return Set(records.compactMap(\.attributes.capabilityType))
    }

    func enableCapability(_ capability: AppleAppCapability, bundleID: String) async throws {
        let body: [String: Any] = ["data": [
            "type": "bundleIdCapabilities",
            "attributes": ["capabilityType": capability.rawValue],
            "relationships": ["bundleId": ["data": ["type": "bundleIds", "id": bundleID]]]
        ]]
        let receipt = try await request(Envelope<Resource>.self, url: endpoint("bundleIdCapabilities"), body: body).data
        guard receipt.type == "bundleIdCapabilities", receipt.attributes.capabilityType == capability.rawValue else {
            throw DockError.invalid("Apple 返回了不同的能力记录，请刷新后重试。")
        }
    }

    func profiles(bundleID: String) async throws -> [Resource] {
        try await list("bundleIds/\(bundleID)/profiles", query: [.init(name: "fields[profiles]", value: "name,profileType,profileState,profileContent,expirationDate")])
    }

    func profile(id: String) async throws -> Resource {
        try await request(Envelope<Resource>.self, url: endpoint("profiles/\(id)", [.init(name: "fields[profiles]", value: "name,profileType,profileState,profileContent,expirationDate")])).data
    }

    func createProfile(bundle: Resource, certificate: Resource, device: Resource, kind: ProvisionKind) async throws -> Resource {
        let suffix = UUID().uuidString.prefix(8)
        let name = "SignDock " + String((bundle.attributes.identifier ?? "App").prefix(48)) + " " + kind.title + " " + suffix
        let relations: [String: Any] = [
            "bundleId": ["data": ["type": "bundleIds", "id": bundle.id]],
            "certificates": ["data": [["type": "certificates", "id": certificate.id]]],
            "devices": ["data": [["type": "devices", "id": device.id]]]
        ]
        let body: [String: Any] = ["data": ["type": "profiles", "attributes": ["name": name, "profileType": kind.rawValue], "relationships": relations]]
        return try await request(Envelope<Resource>.self, url: endpoint("profiles"), body: body).data
    }
}
