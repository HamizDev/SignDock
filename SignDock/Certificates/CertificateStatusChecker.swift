import Foundation
import Security

enum CertificateStatusChecker {
    static func check(certificate: StoredCertificate, credentials: TeamCredentials?) async -> CertificateCheckResult {
        async let trust = evaluateTrust(certificate: certificate)
        async let account = evaluateAccount(der: certificate.certificateDER, credentials: credentials)
        let (trustResult, accountResult) = await (trust, account)
        return CertificateCheckResult(trust: trustResult.0, account: accountResult,
                                      checkedAt: Date(), trustErrorCode: trustResult.1)
    }

    private static func evaluateAccount(der: Data, credentials: TeamCredentials?) async -> CertificateAccountState {
        guard let credentials else { return .notChecked }
        do {
            let records = try await AppleAPI(credentials: credentials).certificates()
            let matches = records.filter { $0.certificate == der }
            // A record missing from this API key's team does NOT establish revocation.
            guard matches.count == 1, let record = matches.first else { return .absent }
            return record.attributes.activated == false ? .inactive : .present
        } catch { return .unavailable }
    }

    private static func evaluateTrust(certificate: StoredCertificate) async -> (CertificateTrustState, Int?) {
        let localState = CertificateStatusRules.trust(success: false, errorCode: nil, dates: certificate.dates)
        if localState == .expired || localState == .notYetValid { return (localState, nil) }
        return await withCheckedContinuation { continuation in
            let receiver = TrustResultReceiver(continuation)
            let queue = DispatchQueue(label: "com.hamizdev.signdock.certificate-trust", qos: .utility)
            // Apple's async evaluation must be invoked from its callback queue.
            queue.async {
                guard let leaf = SecCertificateCreateWithData(nil, certificate.certificateDER as CFData),
                      let revocation = SecPolicyCreateRevocation(kSecRevocationUseAnyAvailableMethod | kSecRevocationRequirePositiveResponse) else {
                    receiver.finish((.unknown, nil)); return
                }
                var certificates = [leaf]
                for bytes in certificate.chainDER where bytes != certificate.certificateDER {
                    if let item = SecCertificateCreateWithData(nil, bytes as CFData) { certificates.append(item) }
                }
                var trust: SecTrust?
                let create = SecTrustCreateWithCertificates(certificates as CFArray,
                    [SecPolicyCreateBasicX509(), revocation] as CFArray, &trust)
                guard create == errSecSuccess, let trust else {
                    receiver.finish((.unknown, Int(create))); return
                }
                let network = SecTrustSetNetworkFetchAllowed(trust, true)
                guard network == errSecSuccess else {
                    receiver.finish((.unknown, Int(network))); return
                }
                let status = SecTrustEvaluateAsyncWithError(trust, queue) { _, valid, error in
                    let code = error.map { Int(CFErrorGetCode($0)) }
                    receiver.finish((CertificateStatusRules.trust(success: valid, errorCode: code,
                                                                  dates: certificate.dates), code))
                }
                if status != errSecSuccess { receiver.finish((.unknown, Int(status))) }
            }
            // Trustd can wait on an unreachable responder. The UI must still return a truthful result.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 25) {
                receiver.finish((.unknown, nil))
            }
        }
    }
}

/// The callback and timeout race; only one is allowed to resume the continuation.
private final class TrustResultReceiver: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(CertificateTrustState, Int?), Never>?
    init(_ continuation: CheckedContinuation<(CertificateTrustState, Int?), Never>) { self.continuation = continuation }
    func finish(_ result: (CertificateTrustState, Int?)) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: result)
    }
}
