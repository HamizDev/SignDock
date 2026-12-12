import Foundation

struct TransferProgress: Sendable {
    let received: Int64
    let expected: Int64?
    var fraction: Double? {
        guard let expected, expected > 0 else { return nil }
        return min(1, Double(received) / Double(expected))
    }
}

/// Each transfer has its own ephemeral session. No cookies, stored credentials,
/// custom trust exceptions or HTTP downgrade redirects are accepted.
/// URLSession streams to disk; the delegate enforces limits even when the
/// server omits or lies about Content-Length.
final class BoundedDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let limit: Int64
    private let resourceTimeout: TimeInterval
    private let progress: @Sendable (TransferProgress) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var cancelled = false
    private var rejection: Error?
    private var resultURL: URL?
    private var remoteURL: URL?
    // URLSession invokes these delegate-only fields on a serial operation queue.
    private var redirects = 0
    private var lastProgressTime = Date.distantPast

    init(limit: Int64, resourceTimeout: TimeInterval = 3_600,
         progress: @escaping @Sendable (TransferProgress) -> Void = { _ in }) {
        self.limit = limit
        self.resourceTimeout = resourceTimeout
        self.progress = progress
    }

    var responseURL: URL? {
        lock.lock()
        defer { lock.unlock() }
        return remoteURL
    }

    func fetch(_ url: URL) async throws -> URL {
        let target = try SourceURLPolicy.validate(url)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                guard !cancelled else {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                guard self.continuation == nil, self.session == nil else {
                    lock.unlock()
                    continuation.resume(throwing: DockError.invalid("Transfer is already running."))
                    return
                }
                self.continuation = continuation
                let configuration = URLSessionConfiguration.ephemeral
                configuration.urlCache = nil
                configuration.httpCookieStorage = nil
                configuration.httpShouldSetCookies = false
                configuration.urlCredentialStorage = nil
                configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
                configuration.timeoutIntervalForRequest = 45
                configuration.timeoutIntervalForResource = resourceTimeout
                let queue = OperationQueue()
                queue.maxConcurrentOperationCount = 1
                let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
                let task = session.downloadTask(with: target)
                self.session = session
                self.task = task
                lock.unlock()
                task.resume()
            }
        } onCancel: { self.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let active = task
        lock.unlock()
        active?.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard redirects <= 5, let url = request.url, (try? SourceURLPolicy.validate(url)) != nil else {
            reject(DockError.invalid(String(localized: "The download redirected to an unsupported URL.", table: "Library")))
            completionHandler(nil)
            task.cancel()
            return
        }
        var clean = request
        clean.setValue(nil, forHTTPHeaderField: "Authorization")
        clean.setValue(nil, forHTTPHeaderField: "Cookie")
        completionHandler(clean)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            reject(DockError.invalid(String(localized: "Download failed with HTTP \(http.statusCode).", table: "Library")))
            downloadTask.cancel()
            return
        }
        guard totalBytesWritten <= limit, totalBytesExpectedToWrite <= limit else {
            reject(DockError.invalid(String(localized: "The download exceeds the allowed file size.", table: "Library")))
            downloadTask.cancel()
            return
        }
        let now = Date()
        if now.timeIntervalSince(lastProgressTime) >= 0.15 {
            progress(.init(received: totalBytesWritten, expected: totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil))
            lastProgressTime = now
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard let http = downloadTask.response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let finalURL = http.url, (try? SourceURLPolicy.validate(finalURL)) != nil else {
                throw DockError.invalid(String(localized: "The server did not return a successful HTTPS response.", table: "Library"))
            }
            let size = Int64(try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            guard size > 0, size <= limit else {
                throw DockError.invalid(String(localized: "The download is empty or exceeds the allowed file size.", table: "Library"))
            }
            let destination = FileManager.default.temporaryDirectory.appendingPathComponent("SignDock-download-" + UUID().uuidString)
            try FileManager.default.moveItem(at: location, to: destination)
            lock.lock()
            resultURL = destination
            remoteURL = finalURL
            lock.unlock()
            progress(.init(received: size, expected: size))
        } catch { reject(error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let result = resultURL
        resultURL = nil
        let networkFailure: Error? = error.map { error -> Error in
            let code = (error as NSError).code
            if code == NSURLErrorCancelled { return CancellationError() }
            return DockError.invalid(String(localized: "Network transfer failed (\(code)).", table: "Library"))
        }
        let failure: Error? = cancelled ? CancellationError() : (rejection ?? networkFailure)
        self.task = nil
        self.session = nil
        lock.unlock()
        session.finishTasksAndInvalidate()
        if let failure {
            if let result { try? FileManager.default.removeItem(at: result) }
            continuation?.resume(throwing: failure)
        } else if let result {
            continuation?.resume(returning: result)
        } else {
            continuation?.resume(throwing: DockError.invalid(String(localized: "The server returned no downloadable file.", table: "Library")))
        }
    }

    private func reject(_ error: Error) {
        lock.lock()
        if rejection == nil { rejection = error }
        lock.unlock()
    }
}
