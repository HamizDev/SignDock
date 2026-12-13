import Foundation
import CryptoKit
import RorkSign

enum MachOSigningVerification {
    static func isMachO(_ prefix: Data) -> Bool {
        guard prefix.count >= 4 else { return false }
        return [0xfeedface, 0xfeedfacf, 0xcefaedfe, 0xcffaedfe, 0xbebafeca, 0xbfbafeca,
                0xcafebabe, 0xcafebabf].contains(word(prefix, 0, little: true))
    }

    static func requireUnencrypted(_ data: Data) throws {
        try inspectEncryption(data, nested: false)
    }

    static func requireDynamicLibrary(_ data: Data) throws {
        try inspectEncryption(data, nested: false, dynamicLibrary: true)
    }

    private static func inspectEncryption(_ data: Data, nested: Bool, dynamicLibrary: Bool = false) throws {
        guard data.count >= 4 else { throw invalid() }
        let bigMagic = word(data, 0, little: false)
        if bigMagic == 0xcafebabe || bigMagic == 0xcafebabf {
            guard !nested, data.count >= 8 else { throw invalid() }
            let count = Int(word(data, 4, little: false))
            let fat64 = bigMagic == 0xcafebabf
            let stride = fat64 ? 32 : 20
            guard count > 0, count <= 32, count <= (data.count - 8) / stride else { throw invalid() }
            var ranges: [Range<Int>] = []
            for i in 0..<count {
                let entry = 8 + i * stride
                let offset = fat64 ? wideWord(data, entry + 8) : UInt64(word(data, entry + 8, little: false))
                let size = fat64 ? wideWord(data, entry + 16) : UInt64(word(data, entry + 12, little: false))
                guard offset >= UInt64(8 + count * stride), offset <= UInt64(data.count), size > 0,
                      size <= UInt64(data.count) - offset else { throw invalid() }
                let range = Int(offset)..<Int(offset + size)
                guard !ranges.contains(where: { $0.overlaps(range) }) else { throw invalid() }
                ranges.append(range)
                try inspectEncryption(data.subdata(in: range), nested: true, dynamicLibrary: dynamicLibrary)
            }
            return
        }
        let magic = word(data, 0, little: true)
        guard magic == 0xfeedface || magic == 0xfeedfacf else { throw invalid() }
        let header = magic == 0xfeedfacf ? 32 : 28
        guard data.count >= header else { throw invalid() }
        if dynamicLibrary, word(data, 12, little: true) != 6 {
            throw DockError.invalid("文件不是 Mach-O 动态库。")
        }
        let count = Int(word(data, 16, little: true))
        let commandBytes = Int(word(data, 20, little: true))
        guard commandBytes <= data.count - header, count <= commandBytes / 8 else { throw invalid() }
        var position = header
        for _ in 0..<count {
            guard position + 8 <= header + commandBytes else { throw invalid() }
            let command = word(data, position, little: true)
            let size = Int(word(data, position + 4, little: true))
            guard size >= 8, size <= header + commandBytes - position else { throw invalid() }
            if command == 0x21 || command == 0x2c {
                guard size >= (command == 0x2c ? 24 : 20) else { throw invalid() }
                guard word(data, position + 16, little: true) == 0 else {
                    throw DockError.invalid("IPA 含有加密的可执行文件，无法重新签名。请使用开发者提供的未加密构建。")
                }
            }
            position += size
        }
        guard position == header + commandBytes else { throw invalid() }
    }

    static func verify(_ data: Data, bundleURL: URL?, expectedCertificate: Data) throws {
        let info = try RorkSigner.inspectMachO(data)
        let signatures = try RorkSigner.readEmbeddedCodeSignatures(in: data)
        let reports = try RorkSigner.checkMachOCodeSignatures(data)
        guard signatures.count == Int(info.architectureCount), reports.count == signatures.count, !reports.isEmpty else { throw invalid() }
        var external: [UInt32: Data] = [:]
        var identifier: String?
        if let bundleURL {
            let infoData = try Data(contentsOf: bundleURL.appendingPathComponent("Info.plist"))
            external[1] = infoData
            external[3] = try Data(contentsOf: bundleURL.appendingPathComponent("_CodeSignature/CodeResources"))
            identifier = (try PropertyListSerialization.propertyList(from: infoData, options: [], format: nil) as? [String: Any])?["CFBundleIdentifier"] as? String
        }
        for signature in signatures {
            guard let report = reports.first(where: { $0.architectureIndex == signature.architectureIndex }),
                  !report.codeDirectories.isEmpty, report.hasCMS, report.cmsSignatureValid,
                  report.codeDirectories.allSatisfy({ directory in
                      directory.codeSlotsValid && directory.declaredCodeSlotCount == directory.expectedCodeSlotCount &&
                          directory.hashAlgorithm == .sha256 && directory.flags & 0x2 == 0 &&
                          (identifier == nil || directory.identifier == identifier)
                  }),
                  let directory = signature.firstSlot(0), let cms = signature.firstSlot(0x10000), cms.data.count > 8 else {
                throw DockError.invalid("生成的可执行文件签名未通过 CMS 或代码页哈希验证。")
            }
            try ProfileEnvelope.verifyIntegrity(Data(cms.data.dropFirst(8)), content: directory.data,
                expectedCertificate: expectedCertificate)
            for slot in signature.slots where slot.slot == 0 || (slot.slot >= 0x1000 && slot.slot < 0x10000) {
                try verifySpecialSlots(slot.data, signature: signature, external: external)
            }
        }
    }

    /// RorkSign's standalone checker has no access to Info.plist / CodeResources.
    /// Validate those external slots and every embedded slot here, rather than
    /// treating the standalone `specialSlotsValid` result as a bundle verdict.
    private static func verifySpecialSlots(_ directory: Data, signature: MachOEmbeddedCodeSignature,
                                          external: [UInt32: Data]) throws {
        guard directory.count >= 44, word(directory, 0, little: false) == 0xfade0c02,
              directory[36] == 32, directory[37] == 2 else { throw invalid() }
        let hashOffset = Int(word(directory, 16, little: false))
        let specialCount = Int(word(directory, 24, little: false))
        guard specialCount <= 64, hashOffset <= directory.count, hashOffset >= specialCount * 32 else { throw invalid() }
        if external[1] != nil { guard specialCount >= 3 else { throw invalid() } }
        if specialCount == 0 { return }
        for index in 1...specialCount {
            let input = external[UInt32(index)] ?? signature.firstSlot(UInt32(index))?.data
            let expected = input.map { Data(SHA256.hash(data: $0)) } ?? Data(repeating: 0, count: 32)
            let start = hashOffset - index * 32
            guard directory.subdata(in: start..<(start + 32)) == expected else {
                throw DockError.invalid("生成的签名未正确保护应用属性、权限或资源封印。")
            }
        }
    }

    private static func word(_ data: Data, _ offset: Int, little: Bool) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        let bytes = (0..<4).map { UInt32(data[offset + $0]) }
        return little ? bytes[0] | bytes[1] << 8 | bytes[2] << 16 | bytes[3] << 24 :
            bytes[0] << 24 | bytes[1] << 16 | bytes[2] << 8 | bytes[3]
    }
    private static func wideWord(_ data: Data, _ offset: Int) -> UInt64 {
        UInt64(word(data, offset, little: false)) << 32 | UInt64(word(data, offset + 4, little: false))
    }
    private static func invalid() -> DockError { .invalid("可执行文件结构或签名验证失败。") }
}
