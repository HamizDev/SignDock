import Foundation

/// Apple's versioned DER entitlement representation in a Mach-O signature.
enum DEREntitlements {
    static func decode(_ data: Data) throws -> [String: Any] {
        guard data.count >= 8, data.count <= 4_000_000 else { throw invalid() }
        var parser = Reader(bytes: Array(data.dropFirst(8)))
        let wrapper = try parser.next(in: parser.bytes.indices)
        guard wrapper.tag == 0x70, parser.offset == parser.bytes.count else { throw invalid() }
        parser.offset = wrapper.contents.lowerBound
        let version = try parser.next(in: wrapper.contents)
        guard version.tag == 0x02, parser.bytes[version.contents].elementsEqual([1]) else { throw invalid() }
        let object = try parser.next(in: wrapper.contents)
        guard object.tag == 0xb0, parser.offset == wrapper.contents.upperBound else { throw invalid() }
        return try parser.dictionary(object, depth: 0)
    }

    private static func invalid() -> DockError { .invalid("发现损坏或暂不支持的 DER 权限格式，无法安全保留原始权限。") }

    private struct Node {
        let tag: UInt8
        let contents: Range<Int>
    }

    private struct Reader {
        let bytes: [UInt8]
        var offset = 0
        var nodes = 0

        mutating func next(in parent: Range<Int>) throws -> Node {
            guard parent.contains(offset), parent.upperBound - offset >= 2, nodes < 80_000 else { throw invalid() }
            nodes += 1
            let tag = bytes[offset]
            let first = Int(bytes[offset + 1])
            offset += 2
            var length = first
            if first >= 128 {
                let count = first & 0x7f
                guard count > 0, count <= 4, count <= parent.upperBound - offset,
                      bytes[offset] != 0 else { throw invalid() }
                length = 0
                for _ in 0..<count {
                    length = (length << 8) | Int(bytes[offset])
                    offset += 1
                }
                guard length >= 128 else { throw invalid() }
            }
            guard length <= parent.upperBound - offset else { throw invalid() }
            let contents = offset..<(offset + length)
            offset = contents.upperBound
            return Node(tag: tag, contents: contents)
        }

        mutating func dictionary(_ node: Node, depth: Int) throws -> [String: Any] {
            guard depth < 32 else { throw invalid() }
            offset = node.contents.lowerBound
            var output: [String: Any] = [:]
            while offset < node.contents.upperBound {
                let member = try next(in: node.contents)
                guard member.tag == 0x30 else { throw invalid() }
                offset = member.contents.lowerBound
                let keyNode = try next(in: member.contents)
                let key = try string(keyNode)
                let valueNode = try next(in: member.contents)
                guard offset == member.contents.upperBound, output[key] == nil else { throw invalid() }
                output[key] = try value(valueNode, depth: depth + 1)
            }
            return output
        }

        private func string(_ node: Node) throws -> String {
            guard node.tag == 0x0c, let string = String(bytes: bytes[node.contents], encoding: .utf8) else { throw invalid() }
            return string
        }

        private mutating func value(_ node: Node, depth: Int) throws -> Any {
            guard depth < 32 else { throw invalid() }
            let encoded = bytes[node.contents]
            switch node.tag {
            case 0x0c: return try string(node)
            case 0x01:
                guard encoded.count == 1, let val = encoded.first, val == 0 || val == 0xff else { throw invalid() }
                return val == 0xff
            case 0x02:
                guard let first = encoded.first, first < 0x80, encoded.count <= 8,
                      encoded.count == 1 || first != 0 || encoded[encoded.startIndex + 1] >= 0x80 else { throw invalid() }
                return encoded.reduce(Int64(0)) { ($0 << 8) | Int64($1) }
            case 0x30:
                offset = node.contents.lowerBound
                var array: [Any] = []
                while offset < node.contents.upperBound {
                    let child = try next(in: node.contents)
                    array.append(try value(child, depth: depth + 1))
                }
                return array
            case 0xb0: return try dictionary(node, depth: depth)
            default: throw invalid()
            }
        }
    }
}
