import Foundation
import CryptoKit
import Security

/// Reads the actual CMS eContent, rather than searching arbitrary bytes for XML.
/// This verifies payload integrity against the embedded signer. It deliberately
/// does not claim that the signer is an Apple provisioning authority or that the
/// profile is currently installable; iOS makes that trust decision at install.
enum ProfileEnvelope {
    static func verifiedPropertyList(_ data: Data) throws -> [String: Any] {
        let envelope = try contentAndDetachedSignature(data)
        try verifyIntegrity(envelope.signature, content: envelope.content)
        guard let dictionary = try PropertyListSerialization.propertyList(
            from: envelope.content, options: [], format: nil
        ) as? [String: Any] else {
            throw DockError.invalid("描述文件的 CMS 内容不是有效的属性列表。")
        }
        return dictionary
    }

    private static let signedDataOID = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x02])
    private static let dataOID = Data([0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x01])

    /// Apple's CMS containers may use BER indefinite lengths. Decode bounded BER
    /// and re-encode only CMS containers as DER; signed attribute bytes retain
    /// their order. Removing unsigned eContent does not alter signed attributes.
    static func contentAndDetachedSignature(_ data: Data) throws -> (content: Data, signature: Data) {
        guard !data.isEmpty, data.count <= 8_000_000 else { throw malformed() }
        var reader = Reader(bytes: [UInt8](data))
        let outer = try reader.node(depth: 0)
        guard reader.offset == reader.bytes.count, outer.tag == 0x30,
              outer.children.count == 2,
              outer.children[0].tag == 0x06, outer.children[0].value == signedDataOID,
              outer.children[1].tag == 0xa0, outer.children[1].children.count == 1 else { throw malformed() }
        let signed = outer.children[1].children[0]
        guard signed.tag == 0x30, signed.children.count >= 4,
              signed.children[0].tag == 0x02, signed.children[1].tag == 0x31 else { throw malformed() }
        let contentInfo = signed.children[2]
        guard contentInfo.tag == 0x30, contentInfo.children.count == 2,
              contentInfo.children[0].tag == 0x06, contentInfo.children[0].value == dataOID,
              contentInfo.children[1].tag == 0xa0, contentInfo.children[1].children.count == 1 else { throw malformed() }
        let content = try octets(contentInfo.children[1].children[0])
        guard !content.isEmpty else { throw malformed() }
        var detachedFields = signed.children
        detachedFields[2] = Node(tag: 0x30, children: [contentInfo.children[0]])
        let detached = Node(tag: 0x30, children: [outer.children[0],
            Node(tag: 0xa0, children: [Node(tag: 0x30, children: detachedFields)])])
        return (content, detached.der)
    }

    private static func octets(_ node: Node) throws -> Data {
        if node.tag == 0x04 { return node.value }
        guard node.tag == 0x24 else { throw malformed() }
        return try node.children.reduce(into: Data()) { $0.append(try octets($1)) }
    }

    /// A cryptographic check only. Apple trust policy and revocation remain
    /// separate from the SHA-1/SHA-2 CMS integrity check performed here.
    static func verifyIntegrity(_ detached: Data, content: Data, expectedCertificate: Data? = nil) throws {
        var reader = Reader(bytes: [UInt8](detached))
        let root = try reader.node(depth: 0)
        guard root.tag == 0x30, root.children.count == 2,
              root.children[0].value == signedDataOID, root.children[1].tag == 0xa0,
              root.children[1].children.count == 1,
              root.children[1].children[0].tag == 0x30,
              root.children[1].children[0].children.count >= 4 else { throw malformed() }
        let fields = root.children[1].children[0].children
        guard let certificateSet = fields.dropFirst(3).first(where: { $0.tag == 0xa0 }),
              let signers = fields.last, signers.tag == 0x31, signers.children.count == 1 else { throw malformed() }
        let signer = signers.children[0]
        guard signer.tag == 0x30, signer.children.count >= 6 else { throw malformed() }
        let parts = signer.children
        let sid = parts[1]
        guard sid.tag == 0x30, sid.children.count == 2,
              sid.children[0].tag == 0x30, sid.children[1].tag == 0x02,
              parts[2].tag == 0x30, parts[2].children.first?.tag == 0x06,
              parts[3].tag == 0xa0,
              parts[4].tag == 0x30, parts[4].children.first?.tag == 0x06,
              parts[5].tag == 0x04 else { throw malformed() }
        let candidates = certificateSet.children.filter { certificate in
            guard certificate.tag == 0x30, let body = certificate.children.first, body.tag == 0x30 else { return false }
            let offset = body.children.first?.tag == 0xa0 ? 1 : 0
            guard body.children.count > offset + 2 else { return false }
            return body.children[offset].der == sid.children[1].der &&
                body.children[offset + 2].der == sid.children[0].der
        }
        guard candidates.count == 1,
              let certificate = SecCertificateCreateWithData(nil, candidates[0].der as CFData),
              let publicKey = SecCertificateCopyKey(certificate) else { throw malformed() }
        if let expectedCertificate, candidates[0].der != expectedCertificate {
            throw DockError.invalid("CMS 签名证书与所选证书不一致。")
        }
        let digestOID = parts[2].children[0].value
        let sha1 = Data([0x2b, 0x0e, 0x03, 0x02, 0x1a])
        let sha256 = Data([0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01])
        let sha384 = Data([0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x02])
        let sha512 = Data([0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x03])
        let hash: Data
        let rsa: SecKeyAlgorithm
        let ec: SecKeyAlgorithm
        let rsaSuffix: UInt8
        let ecSuffix: UInt8
        switch digestOID {
        case sha1:
            hash = Data(Insecure.SHA1.hash(data: content)); rsa = .rsaSignatureMessagePKCS1v15SHA1
            ec = .ecdsaSignatureMessageX962SHA1; rsaSuffix = 5; ecSuffix = 1
        case sha256:
            hash = Data(SHA256.hash(data: content)); rsa = .rsaSignatureMessagePKCS1v15SHA256
            ec = .ecdsaSignatureMessageX962SHA256; rsaSuffix = 11; ecSuffix = 2
        case sha384:
            hash = Data(SHA384.hash(data: content)); rsa = .rsaSignatureMessagePKCS1v15SHA384
            ec = .ecdsaSignatureMessageX962SHA384; rsaSuffix = 12; ecSuffix = 3
        case sha512:
            hash = Data(SHA512.hash(data: content)); rsa = .rsaSignatureMessagePKCS1v15SHA512
            ec = .ecdsaSignatureMessageX962SHA512; rsaSuffix = 13; ecSuffix = 4
        default: throw DockError.invalid("描述文件使用了不支持的 CMS 摘要算法。")
        }
        let signatureOID = parts[4].children[0].value
        let rsaPrefix: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01]
        let expectedEC = digestOID == sha1 ? Data([0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x01]) :
            Data([0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, ecSuffix])
        let algorithm: SecKeyAlgorithm
        if signatureOID == Data(rsaPrefix + [1]) || signatureOID == Data(rsaPrefix + [rsaSuffix]) {
            algorithm = rsa
        } else if signatureOID == expectedEC {
            algorithm = ec
        } else { throw DockError.invalid("描述文件使用了不支持的 CMS 签名算法。") }
        var attributes: [Data: Node] = [:]
        for attribute in parts[3].children {
            guard attribute.tag == 0x30, attribute.children.count == 2,
                  attribute.children[0].tag == 0x06, attribute.children[1].tag == 0x31,
                  attributes[attribute.children[0].value] == nil else { throw malformed() }
            attributes[attribute.children[0].value] = attribute.children[1]
        }
        let attributePrefix: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09]
        guard let type = attributes[Data(attributePrefix + [3])], type.children.count == 1,
              type.children[0].tag == 0x06, type.children[0].value == dataOID,
              let digest = attributes[Data(attributePrefix + [4])], digest.children.count == 1,
              digest.children[0].tag == 0x04, digest.children[0].value == hash,
              SecKeyIsAlgorithmSupported(publicKey, .verify, algorithm),
              SecKeyVerifySignature(publicKey, algorithm,
                  Node(tag: 0x31, children: parts[3].children).der as CFData,
                  parts[5].value as CFData, nil) else {
            throw DockError.invalid("描述文件 CMS 完整性验证失败；文件可能损坏或已被修改。")
        }
    }

    static func malformed() -> DockError {
        .invalid("描述文件缺少完整的 CMS 签名，或其编码不受支持。请重新从 Apple 下载描述文件。")
    }

    struct Node {
        let tag: UInt8
        var value = Data()
        var children: [Node] = []
        var der: Data {
            let body = tag & 0x20 != 0 ? children.reduce(into: Data()) { $0.append($1.der) } : value
            var length = Data()
            if body.count < 128 {
                length.append(UInt8(body.count))
            } else {
                var count = body.count
                var parts: [UInt8] = []
                while count > 0 { parts.insert(UInt8(count & 255), at: 0); count >>= 8 }
                length.append(0x80 | UInt8(parts.count))
                length.append(contentsOf: parts)
            }
            return Data([tag]) + length + body
        }
    }

    private struct Reader {
        let bytes: [UInt8]
        var offset = 0
        var nodes = 0

        mutating func node(depth: Int) throws -> Node {
            guard depth <= 32, nodes < 20_000, offset + 2 <= bytes.count else { throw malformed() }
            nodes += 1
            let tag = bytes[offset]; offset += 1
            guard tag != 0, tag & 0x1f != 0x1f else { throw malformed() }
            let firstLength = bytes[offset]; offset += 1
            if firstLength == 0x80 {
                guard tag & 0x20 != 0 else { throw malformed() }
                var children: [Node] = []
                while true {
                    guard offset + 2 <= bytes.count else { throw malformed() }
                    if bytes[offset] == 0, bytes[offset + 1] == 0 { offset += 2; break }
                    children.append(try node(depth: depth + 1))
                }
                return Node(tag: tag, children: children)
            }
            var length = Int(firstLength)
            if firstLength & 0x80 != 0 {
                let count = Int(firstLength & 0x7f)
                guard count > 0, count <= 4, offset + count <= bytes.count else { throw malformed() }
                length = 0
                for _ in 0..<count { length = (length << 8) | Int(bytes[offset]); offset += 1 }
            }
            guard length <= bytes.count - offset else { throw malformed() }
            let end = offset + length
            if tag & 0x20 != 0 {
                var children: [Node] = []
                while offset < end { children.append(try node(depth: depth + 1)) }
                guard offset == end else { throw malformed() }
                return Node(tag: tag, children: children)
            }
            let value = Data(bytes[offset..<end]); offset = end
            return Node(tag: tag, value: value)
        }
    }
}
