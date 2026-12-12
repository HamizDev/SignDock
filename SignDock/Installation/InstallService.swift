import Foundation
import CryptoKit

struct InstallConfiguration: Codable, Sendable, Equatable {
    var baseURL: String
    var token: String

    func endpoint(_ path: String) throws -> URL {
        guard let base = URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              base.scheme?.lowercased() == "https", let host = base.host, !host.isEmpty,
              base.user == nil, base.password == nil, base.query == nil, base.fragment == nil,
              base.path.isEmpty || base.path == "/",
              token.utf8.count >= 32, token.utf8.count <= 512,
              token.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && $0.value < 127 }) else {
            throw DockError.invalid("请填写 HTTPS 服务地址和至少 32 位的访问令牌。服务地址不能包含路径、密码或查询参数。")
        }
        return base.appendingPathComponent(path)
    }
}

struct InstallTicket: Decodable, Identifiable, Sendable {
    let id: String
    let manifestURL: URL
    let expiresAt: Date

    func validated(for configuration: InstallConfiguration, now: Date = Date()) throws -> InstallTicket {
        let base = try configuration.endpoint("")
        guard id.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil,
              manifestURL.scheme == "https", manifestURL.host == base.host,
              (manifestURL.port ?? 443) == (base.port ?? 443),
              manifestURL.user == nil, manifestURL.password == nil, manifestURL.fragment == nil,
              manifestURL.path == "/install/\(id)/manifest.plist", expiresAt > now,
              expiresAt.timeIntervalSince(now) <= 86_400,
              let parts = URLComponents(url: manifestURL, resolvingAgainstBaseURL: false),
              parts.percentEncodedPath == "/install/\(id)/manifest.plist",
              parts.queryItems?.count == 1, let query = parts.queryItems?.first,
              query.name == "token", let value = query.value,
              value.range(of: "^[A-Za-z0-9_-]{32,128}$", options: .regularExpression) != nil else {
            throw DockError.invalid("安装服务返回了无效或跨站的安装地址。")
        }
        return self
    }

    var installationURL: URL? {
        var parts = URLComponents()
        parts.scheme = "itms-services"
        parts.host = ""
        parts.queryItems = [URLQueryItem(name: "action", value: "download-manifest"),
                            URLQueryItem(name: "url", value: manifestURL.absoluteString)]
        return parts.url
    }
}

enum InstallService {
    static func loadConfiguration() throws -> InstallConfiguration? {
        guard let data = try Vault.load("installation.relay") else { return nil }
        return try JSONDecoder().decode(InstallConfiguration.self, from: data)
    }

    static func saveConfiguration(_ configuration: InstallConfiguration) throws {
        _ = try configuration.endpoint("v1/packages")
        try Vault.save(JSONEncoder().encode(configuration), name: "installation.relay")
    }

    static func upload(file: URL, info: IPAInfo, expectedSHA256: String,
                       configuration: InstallConfiguration) async throws -> InstallTicket {
        let url = try configuration.endpoint("v1/packages")
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 2_000_000_000 else { throw DockError.invalid("安装包大小无效。") }
        let worker = Task.detached(priority: .utility) { () throws -> String in
            let stream = try FileHandle(forReadingFrom: file)
            defer { try? stream.close() }
            var hash = SHA256()
            while let chunk = try stream.read(upToCount: 1_048_576), !chunk.isEmpty {
                try Task.checkCancellation()
                hash.update(data: chunk)
            }
            return hash.finalize().map { String(format: "%02x", $0) }.joined()
        }
        let hash = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        guard hash == expectedSHA256 else { throw DockError.invalid("签名后文件发生变化，请重新签名再安装。") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 900
        request.setValue("Bearer " + configuration.token, forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(String(size), forHTTPHeaderField: "Content-Length")
        let metadata = try JSONSerialization.data(withJSONObject: ["name": info.name, "bundle": info.bundle,
                                                                  "version": info.version, "sha256": hash])
        request.setValue(metadata.base64EncodedString(), forHTTPHeaderField: "X-SignDock-Metadata")
        let data = try await RelayTransfer.upload(request: request, file: file)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(InstallTicket.self, from: data).validated(for: configuration)
    }

    static func delete(_ ticket: InstallTicket, configuration: InstallConfiguration) async throws {
        // Do not reuse a server-provided deletion URL; derive a confined endpoint.
        guard ticket.id.range(of: "^[a-f0-9]{32}$", options: .regularExpression) != nil else { throw DockError.invalid("无效的安装记录。") }
        var request = URLRequest(url: try configuration.endpoint("v1/packages/" + ticket.id))
        request.httpMethod = "DELETE"
        request.setValue("Bearer " + configuration.token, forHTTPHeaderField: "Authorization")
        _ = try await RelayTransfer.upload(request: request, file: nil)
    }
}

/// Streams an upload from disk and bounds the small JSON response. Refuses every redirect.
private final class RelayTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    private var task: URLSessionTask?
    private var session: URLSession?
    private var cancelled = false
    private var body = Data()
    private var response: HTTPURLResponse?
    private var transferError: Error?

    static func upload(request: URLRequest, file: URL?) async throws -> Data {
        let transfer = RelayTransfer()
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                transfer.start(request: request, file: file, continuation: continuation)
            }
        }, onCancel: { transfer.cancel() })
    }

    private func start(request: URLRequest, file: URL?, continuation: CheckedContinuation<Data, Error>) {
        lock.lock()
        if cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
        self.continuation = continuation
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 900
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        self.session = session
        let next: URLSessionTask
        if let file { next = session.uploadTask(with: request, fromFile: file) }
        else { next = session.dataTask(with: request) }
        task = next
        lock.unlock()
        next.resume()
    }

    private func cancel() {
        lock.lock(); cancelled = true; let current = task; lock.unlock()
        current?.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        self.response = response as? HTTPURLResponse
        guard response.expectedContentLength <= 65_536 else {
            transferError = DockError.invalid("安装服务响应过大。")
            completionHandler(.cancel); return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard body.count + data.count <= 65_536 else {
            transferError = DockError.invalid("安装服务响应过大。")
            dataTask.cancel(); return
        }
        body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let wasCancelled = cancelled
        self.task = nil
        self.session = nil
        lock.unlock()
        defer { session.finishTasksAndInvalidate() }
        if wasCancelled { continuation?.resume(throwing: CancellationError()) }
        else if let error = transferError ?? error { continuation?.resume(throwing: error) }
        else if let response, (200...299).contains(response.statusCode) { continuation?.resume(returning: body) }
        else { continuation?.resume(throwing: DockError.invalid("安装服务请求失败（HTTP \(response?.statusCode ?? 0)）。请检查地址、令牌和服务器配额。")) }
    }
}
