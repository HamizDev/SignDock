import Foundation
import Security

/// Display metadata only. Cryptographic trust is evaluated separately by Security.
struct CertificateDates: Codable, Equatable, Sendable {
    let notBefore: Date
    let notAfter: Date

    init(notBefore: Date, notAfter: Date) {
        self.notBefore = notBefore
        self.notAfter = notAfter
    }

    init?(der: Data) {
        guard der.count <= 100_000,
              let certificate = try? DERReader.children(in: der, expectedTag: 0x30),
              let tbs = certificate.first, tbs.tag == 0x30,
              let fields = try? DERReader.children(in: tbs.encoded, expectedTag: 0x30) else { return nil }
        let offset = fields.first?.tag == 0xa0 ? 1 : 0
        guard fields.count > offset + 3,
              fields[offset + 3].tag == 0x30,
              let validity = try? DERReader.children(in: fields[offset + 3].encoded, expectedTag: 0x30),
              validity.count == 2,
              let start = Self.date(validity[0]), let end = Self.date(validity[1]), start <= end else { return nil }
        notBefore = start
        notAfter = end
    }

    private static func date(_ node: DERReader.Node) -> Date? {
        guard let text = String(data: node.value, encoding: .ascii) else { return nil }
        let full: String
        switch node.tag {
        case 0x17:
            guard text.count == 13, text.last == "Z", let year = Int(text.prefix(2)) else { return nil }
            full = (year >= 50 ? "19" : "20") + text
        case 0x18:
            guard text.count == 15, text.last == "Z" else { return nil }
            full = text
        default: return nil
        }
        guard full.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss'Z'"
        formatter.isLenient = false
        guard let date = formatter.date(from: full), formatter.string(from: date) == full else { return nil }
        return date
    }
}

private enum DERReader {
    struct Node { let tag: UInt8; let value: Data; let encoded: Data }
    enum Invalid: Error { case encoding }

    static func children(in data: Data, expectedTag: UInt8) throws -> [Node] {
        let bytes = [UInt8](data)
        var offset = 0
        let root = try read(bytes, offset: &offset)
        guard root.tag == expectedTag, offset == bytes.count else { throw Invalid.encoding }
        let value = [UInt8](root.value)
        offset = 0
        var nodes: [Node] = []
        while offset < value.count {
            guard nodes.count < 256 else { throw Invalid.encoding }
            nodes.append(try read(value, offset: &offset))
        }
        return nodes
    }

    private static func read(_ bytes: [UInt8], offset: inout Int) throws -> Node {
        let start = offset
        guard offset + 2 <= bytes.count else { throw Invalid.encoding }
        let tag = bytes[offset]
        guard tag & 0x1f != 0x1f else { throw Invalid.encoding }
        offset += 1
        let marker = bytes[offset]
        offset += 1
        var count = Int(marker)
        if marker & 0x80 != 0 {
            let octets = Int(marker & 0x7f)
            guard (1...4).contains(octets), offset + octets <= bytes.count, bytes[offset] != 0 else { throw Invalid.encoding }
            count = 0
            for _ in 0..<octets { count = count * 256 + Int(bytes[offset]); offset += 1 }
            guard count >= 128 else { throw Invalid.encoding }
        }
        guard count <= bytes.count - offset else { throw Invalid.encoding }
        let value = Data(bytes[offset..<offset + count])
        offset += count
        return Node(tag: tag, value: value, encoded: Data(bytes[start..<offset]))
    }
}

enum CertificateTrustState: String, Codable, Sendable {
    case unchecked, good, revoked, expired, notYetValid, unknown
}

enum CertificateAccountState: String, Codable, Sendable {
    case notChecked, present, inactive, absent, unavailable
}

struct CertificateCheckResult: Codable, Equatable, Sendable {
    let trust: CertificateTrustState
    let account: CertificateAccountState
    let checkedAt: Date
    /// Security result code only. Never persist a server response or credential.
    let trustErrorCode: Int?
}

enum CertificateStatusRules {
    static func trust(success: Bool, errorCode: Int?, dates: CertificateDates?, now: Date = Date()) -> CertificateTrustState {
        if errorCode == Int(errSecCertificateRevoked) { return .revoked }
        if let dates {
            if dates.notAfter <= now { return .expired }
            if dates.notBefore > now { return .notYetValid }
        }
        if success { return .good }
        return .unknown
    }
}
