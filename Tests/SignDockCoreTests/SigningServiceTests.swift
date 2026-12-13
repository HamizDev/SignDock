import Foundation
import CryptoKit
import XCTest
import RorkSign
import ZIPFoundation
@testable import SignDockCore

/// All credentials and profiles in these tests are generated solely for this
/// process. They are not Apple credentials, never touch Keychain, and cannot
/// authorize installation on an iPhone. Tests prove local signing integrity.
final class SigningServiceTests: XCTestCase {
    func testProfileSelectionPrefersWildcardForOrdinaryAppAndValidatesRequestedValues() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let original = try IPAEditor.inspect(fixture.input).components[0]
        func target(_ values: [String: Any]) throws -> AppSigningTarget {
            let bytes = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
            return AppSigningTarget(report: .init(component: original, contents: bytes, associatedBundle: nil,
                embeddedProfile: nil, issue: nil), bundle: original.bundle, associatedBundle: nil)
        }
        let wildcard = try fixture.profile(bundle: "com.example.*")
        let explicit = try fixture.profile(bundle: original.bundle)
        let candidates = [AssessedProfiles.Candidate(data: explicit, name: "Exact"),
                          AssessedProfiles.Candidate(data: wildcard, name: "Wildcard")]
        let plain = try target([:])
        let ordinary = AssessedProfiles.select(targets: [plain], local: candidates, certificate: fixture.material.certificate, udid: nil, overrides: [:])
        XCTAssertEqual(ordinary.accepted[plain.bundle], wildcard)
        let selected = AssessedProfiles.select(targets: [plain], local: candidates, certificate: fixture.material.certificate, udid: nil,
            overrides: [plain.bundle: try ProfileMetadata(explicit).uuid])
        XCTAssertEqual(selected.accepted[plain.bundle], explicit)
        let push = try target(["aps-environment": "production"])
        XCTAssertEqual(push.capabilities, [.push])
        let unauthorized = AssessedProfiles.select(targets: [push], local: candidates, certificate: fixture.material.certificate, udid: nil, overrides: [:])
        XCTAssertTrue(unauthorized.accepted.isEmpty)
        XCTAssertTrue(unauthorized.explanation[push.bundle]?.contains("aps-environment") == true)
        let correct = try fixture.profile(bundle: original.bundle, extraEntitlements: ["aps-environment": "development"])
        let verified = AssessedProfiles.select(targets: [push], local: candidates + [.init(data: correct, name: nil)],
                                               certificate: fixture.material.certificate, udid: nil, overrides: [:])
        XCTAssertEqual(verified.accepted[push.bundle], correct)
        let manual = try target(["com.apple.security.application-groups": ["group.example.demo"]])
        XCTAssertEqual(manual.manualKeys, ["com.apple.security.application-groups"])
    }

    func testImportReadsOriginalEntitlementsFromTheAppAndExtension() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let archive = try Archive(url: fixture.input, accessMode: .update)
        let main = ["aps-environment": "production"]
        let extensionRequest = ["com.apple.developer.associated-domains": ["applinks:example.test"]]
        for (path, requests) in [("Payload/Main.app/Entitlements.plist", main as [String: Any]),
                                 ("Payload/Main.app/PlugIns/Share.appex/Entitlements.plist", extensionRequest as [String: Any])] {
            let data = try PropertyListSerialization.data(fromPropertyList: requests, format: .xml, options: 0)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { offset, size in
                data.subdata(in: Int(offset)..<Int(offset) + size)
            }
        }
        let info = try IPAEditor.inspect(fixture.input)
        let reports = try IPAEntitlementReport.inspect(fixture.input, info: info)
        XCTAssertEqual(reports.map(\.component.bundle), [Fixture.mainID, Fixture.extensionID])
        XCTAssertEqual(reports.first?.values["aps-environment"] as? String, "production")
        XCTAssertEqual(reports.last?.values["com.apple.developer.associated-domains"] as? [String], ["applinks:example.test"])
        XCTAssertTrue(reports.allSatisfy { $0.issue == nil })
    }

    func testUserLibraryLinksToSelectedComponentAndGetsItsOwnSignature() async throws {
        let fixture = try Fixture(codeOffset: 0x400)
        defer { fixture.remove() }
        let input = try Archive(url: fixture.input, accessMode: .read)
        let helper = try fixture.read(input, "Payload/Main.app/Frameworks/Helper.framework/Helper")
        let library = fixture.root.appendingPathComponent("Library.dylib")
        try helper.write(to: library)
        var request = fixture.request(profiles: try fixture.profiles())
        request.libraries = [SigningLibrary(file: library, componentPath: "Payload/Main.app/PlugIns/Share.appex/Info.plist",
            sha256: helper.fingerprint, weak: true)]
        _ = try await SigningService.sign(request, progress: { _ in })
        let output = try Archive(url: fixture.output, accessMode: .read)
        let extensionPath = "Payload/Main.app/PlugIns/Share.appex/"
        let dylib = try fixture.read(output, extensionPath + "SignDockLibraries/Library.dylib")
        try MachOSigningVerification.verify(dylib, bundleURL: nil, expectedCertificate: fixture.material.certificate)
        let extensionImage = try fixture.read(output, extensionPath + "Share")
        XCTAssertTrue(try RorkSigner.dylibLoadCommands(in: extensionImage).contains(
            .init(path: "@loader_path/SignDockLibraries/Library.dylib", weak: true)))
        let root = try fixture.read(output, "Payload/Main.app/Main")
        XCTAssertFalse(try RorkSigner.dylibLoadCommands(in: root).contains { $0.path.contains("SignDockLibraries") })
    }

    func testZipPluginsKeepFrameworkAndResourcesAndSignForSelectedComponents() async throws {
        let fixture = try Fixture(codeOffset: 0x400)
        defer { fixture.remove() }
        let source = try Archive(url: fixture.input, accessMode: .read)
        let library = try fixture.read(source, "Payload/Main.app/Frameworks/Helper.framework/Helper")
        let zip = fixture.root.appendingPathComponent("Plugins.zip")
        let archive = try Archive(url: zip, accessMode: .create)
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "com.example.fixture.plugin", "CFBundlePackageType": "FMWK", "CFBundleExecutable": "Extra"
        ], format: .binary, options: 0)
        let assetData = Data("test resource".utf8)
        for (path, data) in [("Plugins/Extra.framework/Info.plist", plist),
                             ("Plugins/Extra.framework/Extra", library),
                             ("Plugins/Colors.bundle/theme.txt", assetData)] {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { offset, count in
                data.subdata(in: Int(offset)..<(Int(offset) + count))
            }
        }
        var request = fixture.request(profiles: try fixture.profiles())
        request.libraries = try PluginArchive.withAssets(at: zip) { files, package in
            XCTAssertEqual(package, "Plugins.zip")
            XCTAssertEqual(Set(files.map(\.lastPathComponent)), ["Extra.framework", "Colors.bundle"])
            return try files.map { file in
                let local = fixture.root.appendingPathComponent(file.lastPathComponent)
                try FileManager.default.copyItem(at: file, to: local)
                let asset = try PluginAsset(local)
                let component = asset.kind == .framework ? "Payload/Main.app/PlugIns/Share.appex/Info.plist" : "Payload/Main.app/Info.plist"
                return SigningLibrary(file: local, componentPath: component, sha256: asset.checksum, weak: false)
            }
        }
        _ = try await SigningService.sign(request, progress: { _ in })
        let signed = try Archive(url: fixture.output, accessMode: .read)
        XCTAssertEqual(try fixture.read(signed, "Payload/Main.app/Colors.bundle/theme.txt"), assetData)
        let framework = try fixture.read(signed, "Payload/Main.app/Frameworks/Extra.framework/Extra")
        XCTAssertFalse(try RorkSigner.readEmbeddedCodeSignatures(in: framework).isEmpty)
        let share = try fixture.read(signed, "Payload/Main.app/PlugIns/Share.appex/Share")
        XCTAssertTrue(try RorkSigner.dylibLoadCommands(in: share).contains(
            .init(path: "@loader_path/../../Frameworks/Extra.framework/Extra", weak: false)))
        let main = try fixture.read(signed, "Payload/Main.app/Main")
        XCTAssertFalse(try RorkSigner.dylibLoadCommands(in: main).contains { $0.path.contains("Extra.framework") })
    }

    func testDebPluginImportAcceptsGzipXZAndZstandard() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        // The same GNU tar containing one text resource, generated with standard tools.
        let fixtures = [
            "gz": "H4sIAAAAAAACA9PT98lMKkosqtR3y6woKS1K1UsqzUvJSdVPg3JLKkoYKAQGQGBmYgKmgQCdNjAwNkewQeKGJqbmxgwKBgx0AKXFJYlFCgoMIxQEZ6bnueQnZysU5JSm62bmKZSkFpcoFKUW55cWJadyMYyCUTAKRsEoGJ4AAOA8J/MACAAA",
            "xz": "/Td6WFoAAATm1rRGAgAhARYAAAB0L+Wj4Af/AHFdABcLxggxhaaq5MaMsCG7i07+8WIiFMCNuRy5O8ThGzjGeJ8PbPXNEMPeD2YaSsn/uvxlj2X3w1Ze59kaatrF3+kl2RL0L5yJMQeKbyGGfi0Hpzi/RR8XofxG9X+cE6QfIFW149SpCygqeINqYesN4LMgAAAAAAW0XmXNop9VAAGNAYAQAAAg72StscRn+wIAAAAABFla",
            "zst": "KLUv/QRYlQMAAoYVG3Bp28BELiCy2Hus/nAuARAEjFigWVbxP/eCDAfIZJtpucgtGZkGlF4YuEiYAlMUcYh7cOs7XloDJfjdSv9/pQj/f9ywAuWSYI2c3OZGDaixxyJ6QCcJAOgO/I8OKA5AcoABtBrgWLkMcZIo2RwD0NxHlw=="
        ]
        func member(_ name: String, _ bytes: Data) -> Data {
            let paddedName = name.padding(toLength: 16, withPad: " ", startingAt: 0)
            let size = String(bytes.count).padding(toLength: 10, withPad: " ", startingAt: 0)
            var data = Data((paddedName + String(repeating: " ", count: 32) + size + "\u{60}\n").utf8)
            data.append(bytes)
            if !bytes.count.isMultiple(of: 2) { data.append(0x0a) }
            return data
        }
        for (kind, fixture) in fixtures.sorted(by: { $0.key < $1.key }) {
            let contents = try XCTUnwrap(Data(base64Encoded: fixture))
            var deb = Data("!<arch>\n".utf8)
            deb.append(member("debian-binary", Data("2.0\n".utf8)))
            deb.append(member("control.tar", Data("unneeded package metadata".utf8)))
            deb.append(member("data.tar." + kind, contents))
            let file = root.appendingPathComponent(kind + ".deb")
            try deb.write(to: file)
            try PluginArchive.withAssets(at: file) { files, package in
                XCTAssertEqual(package, kind + ".deb")
                let bundle = try XCTUnwrap(files.first)
                XCTAssertEqual(bundle.lastPathComponent, "Fixture.bundle")
                XCTAssertEqual(try String(contentsOf: bundle.appendingPathComponent("fixture.txt"), encoding: .utf8),
                               "SignDock plug-in test resource\n")
            }
        }
    }

    func testPluginZipRejectsParentPathsBeforeImporting() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        defer { try? FileManager.default.removeItem(at: file) }
        let zip = try Archive(url: file, accessMode: .create)
        let content = Data("invalid member".utf8)
        try zip.addEntry(with: "Folder/../Bad.dylib", type: .file, uncompressedSize: Int64(content.count)) { offset, count in
            content.subdata(in: Int(offset)..<(Int(offset) + count))
        }
        XCTAssertThrowsError(try PluginArchive.withAssets(at: file) { _, _ in XCTFail("Invalid archive reached import.") })
    }

    func testLibraryThatConsumesSignatureSpaceLeavesNoPartialIPA() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let input = try Archive(url: fixture.input, accessMode: .read)
        let dylib = try fixture.read(input, "Payload/Main.app/Frameworks/Helper.framework/Helper")
        let library = fixture.root.appendingPathComponent("Library.dylib")
        try dylib.write(to: library)
        let original = try Data(contentsOf: fixture.input)
        var request = fixture.request(profiles: try fixture.profiles())
        request.libraries = [SigningLibrary(file: library, componentPath: "Payload/Main.app/PlugIns/Share.appex/Info.plist",
            sha256: dylib.fingerprint, weak: true)]
        await assertFails(request)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.output.path))
        XCTAssertEqual(try Data(contentsOf: fixture.input), original)
    }
    func testDevelopmentCertificateRequestCanBeRecoveredAndUsedToSign() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let csr = try DevelopmentCertificateRequest(commonName: "SignDock CSR Fixture")
        let restored = try DevelopmentCertificateRequest(commonName: "SignDock CSR Fixture", privateKeyPKCS8: csr.privateKeyPKCS8)
        XCTAssertEqual(restored.publicKeyFingerprint, csr.publicKeyFingerprint)
        XCTAssertEqual(restored.pemRepresentation, csr.pemRepresentation)
        let certificate = try fixture.issueLocalTestCertificate(restored.pemRepresentation)
        XCTAssertThrowsError(try restored.makeSigningIdentity(certificateDER: fixture.material.certificate))
        let identity = try restored.makeSigningIdentity(certificateDER: certificate)
        let password = UUID().uuidString
        let p12 = try identity.pkcs12Representation(password: password)
        let material = SavedIdentity(pkcs12: p12, password: password, certificate: certificate)
        let mainProfile = try fixture.profile(bundle: Fixture.mainID, developerCertificate: certificate)
        let extensionProfile = try fixture.profile(bundle: Fixture.extensionID, developerCertificate: certificate)
        let result = try await SigningService.sign(fixture.request(profiles: [Fixture.mainID: mainProfile,
            Fixture.extensionID: extensionProfile], identity: material), progress: { _ in })
        XCTAssertEqual(result.bundle, Fixture.mainID)
    }
    func testPackagingUsesCanonicalFileURLsAcrossDirectoryAliases() throws {
        let fm = FileManager.default
        let workspace = fm.temporaryDirectory.appendingPathComponent("SignDock-Packaging-Test-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: workspace) }
        let root = workspace.appendingPathComponent("ActualArchive", isDirectory: true)
        let payload = root.appendingPathComponent("Payload", isDirectory: true)
        try fm.createDirectory(at: payload, withIntermediateDirectories: true)
        let expected = Data("path alias regression".utf8)
        try expected.write(to: payload.appendingPathComponent("resource.txt"))
        let alias = workspace.appendingPathComponent("MuchLongerAliasForTheArchive", isDirectory: true)
        try fm.createSymbolicLink(at: alias, withDestinationURL: root)
        let output = workspace.appendingPathComponent("Output.ipa")
        try SigningService.package(alias, to: output, progress: { _ in })
        let archive = try Archive(url: output, accessMode: .read)
        let entry = try XCTUnwrap(archive["Payload/resource.txt"])
        var data = Data()
        XCTAssertEqual(try archive.extract(entry) { data.append($0) }, entry.checksum)
        XCTAssertEqual(data, expected)
        XCTAssertEqual(Set(archive.map(\.path)), ["Payload/", "Payload/resource.txt"])
    }

    func testSignsMainAppExtensionAndFrameworkWithoutChangingOriginal() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let original = try Data(contentsOf: fixture.input)
        let mainProfile = try fixture.profile(bundle: Fixture.mainID)
        let extensionProfile = try fixture.profile(bundle: Fixture.extensionID)
        let result = try await SigningService.sign(fixture.request(profiles: [Fixture.mainID: mainProfile,
            Fixture.extensionID: extensionProfile]), progress: { _ in })
        XCTAssertEqual(result.bundle, Fixture.mainID)
        XCTAssertEqual(Set(result.components.map(\.bundle)), [Fixture.mainID, Fixture.extensionID])
        XCTAssertEqual(try Data(contentsOf: fixture.input), original)
        let output = try Archive(url: fixture.output, accessMode: .read)
        XCTAssertEqual(try fixture.read(output, "Payload/Main.app/embedded.mobileprovision"), mainProfile)
        XCTAssertEqual(try fixture.read(output, "Payload/Main.app/PlugIns/Share.appex/embedded.mobileprovision"), extensionProfile)
        for path in ["Payload/Main.app/Main", "Payload/Main.app/PlugIns/Share.appex/Share",
                     "Payload/Main.app/Frameworks/Helper.framework/Helper"] {
            let code = try fixture.read(output, path)
            let signatures = try RorkSigner.readEmbeddedCodeSignatures(in: code)
            XCTAssertEqual(signatures.count, 1)
            let signature = try XCTUnwrap(signatures.first)
            let cms = try XCTUnwrap(signature.firstSlot(0x10000))
            let directory = try XCTUnwrap(signature.firstSlot(0))
            // An independent OpenSSL implementation verifies the generated CMS.
            let cmsURL = fixture.root.appendingPathComponent(UUID().uuidString + ".cms")
            let contentURL = fixture.root.appendingPathComponent(UUID().uuidString + ".bin")
            try Data(cms.data.dropFirst(8)).write(to: cmsURL)
            try directory.data.write(to: contentURL)
            try fixture.run(["cms", "-verify", "-binary", "-inform", "DER", "-in", cmsURL.path,
                             "-content", contentURL.path, "-noverify", "-out", "/dev/null"])
        }
        XCTAssertFalse(output.contains { $0.path.hasSuffix(".p12") || $0.path.hasSuffix(".pem") })
    }

    func testMissingExtensionProfileFailsWithoutPublishingOutput() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let profiles = [Fixture.mainID: try fixture.profile(bundle: Fixture.mainID)]
        await assertFails(fixture.request(profiles: profiles))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.output.path))
    }

    func testLegacyAppIDPrefixIsKeptSeparateFromTeamIdentifier() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let legacyPrefix = "OLDPREFIX1"
        let profiles = [Fixture.mainID: try fixture.profile(bundle: Fixture.mainID, prefix: legacyPrefix),
            Fixture.extensionID: try fixture.profile(bundle: Fixture.extensionID, prefix: legacyPrefix)]
        _ = try await SigningService.sign(fixture.request(profiles: profiles), progress: { _ in })
        let archive = try Archive(url: fixture.output, accessMode: .read)
        let request = try SigningEntitlements.read(from: fixture.read(archive, "Payload/Main.app/Main"))
        XCTAssertEqual(request["application-identifier"] as? String, legacyPrefix + "." + Fixture.mainID)
        XCTAssertEqual(request["com.apple.developer.team-identifier"] as? String, Fixture.team)
        XCTAssertEqual(try fixture.read(archive, "Payload/Main.app/embedded.mobileprovision"), profiles[Fixture.mainID])
    }

    func testWrongBundleExpiredProfileAndDeviceMismatchAreRejected() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let extensionProfile = try fixture.profile(bundle: Fixture.extensionID)
        for main in [try fixture.profile(bundle: "com.example.wrong"),
                     try fixture.profile(bundle: Fixture.mainID, expired: true),
                     try fixture.profile(bundle: Fixture.mainID, devices: ["DEVICE-A"])] {
            let request = fixture.request(profiles: [Fixture.mainID: main, Fixture.extensionID: extensionProfile], udid: "DEVICE-B")
            await assertFails(request)
            XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.output.path))
        }
    }

    func testChangedIdentityRecordAndWrongP12PasswordAreRejected() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let profiles = try fixture.profiles()
        let wrongCertificate = SavedIdentity(pkcs12: fixture.material.pkcs12, password: fixture.material.password, certificate: Data([1]))
        await assertFails(fixture.request(profiles: profiles, identity: wrongCertificate))
        let wrongPassword = SavedIdentity(pkcs12: fixture.material.pkcs12, password: "incorrect", certificate: fixture.material.certificate)
        await assertFails(fixture.request(profiles: profiles, identity: wrongPassword))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.output.path))
    }

    func testCMSIntegrityRejectsChangedPayloadAndUnsignedXML() throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let good = try fixture.profile(bundle: Fixture.mainID)
        let originalText = Data(Fixture.mainID.utf8)
        var changed = good
        let range = try XCTUnwrap(changed.range(of: originalText))
        changed[range.lowerBound] = UInt8(ascii: "x")
        XCTAssertThrowsError(try ProfileEnvelope.verifiedPropertyList(changed))
        XCTAssertThrowsError(try ProfileEnvelope.verifiedPropertyList(Data("<?xml version=\"1.0\"?><plist><dict/></plist>".utf8)))
        XCTAssertThrowsError(try ProfileEnvelope.verifiedPropertyList(Data([0x30, 0x80, 0x30, 0x80])))
        XCTAssertEqual(try ProfileEnvelope.verifiedPropertyList(good)["TeamIdentifier"] as? [String], [Fixture.team])
    }

    func testBERIndefiniteLengthCMSProfileIsSupported() throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let profile = try fixture.profile(bundle: Fixture.mainID, streamingCMS: true)
        XCTAssertEqual(try ProfileEnvelope.verifiedPropertyList(profile)["TeamIdentifier"] as? [String], [Fixture.team])
    }

    func testEntitlementNarrowingPreservesRequestedGroupsAndRejectsMissingCapabilities() throws {
        let allowed: [String: Any] = ["application-identifier": "NEWTEAM.*", "com.apple.developer.team-identifier": "NEWTEAM",
            "keychain-access-groups": ["NEWTEAM.*"], "get-task-allow": false,
            "com.apple.security.application-groups": ["group.allowed", "group.extra"]]
        let original: [String: Any] = ["application-identifier": "OLDTEAM.com.old.app", "keychain-access-groups": ["OLDTEAM.com.old.app"],
            "com.apple.security.application-groups": ["group.allowed"]]
        let result = try SigningEntitlements.prepare(original: original, allowed: allowed, bundleID: "com.new.app", teamID: "NEWTEAM", associatedBundleID: nil)
        XCTAssertEqual(result["keychain-access-groups"] as? [String], ["NEWTEAM.com.new.app"])
        XCTAssertEqual(result["com.apple.security.application-groups"] as? [String], ["group.allowed"])
        XCTAssertThrowsError(try SigningEntitlements.prepare(original: ["com.apple.developer.networking.networkextension": ["packet-tunnel-provider"]],
            allowed: allowed, bundleID: "com.new.app", teamID: "NEWTEAM", associatedBundleID: nil))
        XCTAssertFalse(SigningEntitlements.allows(["group.unauthorized"], by: ["group.allowed"]))
        XCTAssertFalse(SigningEntitlements.allows(true, by: 1))
    }

    func testPathTraversalIsRejectedBeforeSigning() throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let archive = try Archive(url: fixture.input, accessMode: .update)
        let bytes = Data("unsafe".utf8)
        try archive.addEntry(with: "../outside.txt", type: .file, uncompressedSize: Int64(bytes.count)) { offset, count in
            bytes.subdata(in: Int(offset)..<Int(offset) + count)
        }
        XCTAssertThrowsError(try IPAEditor.inspect(fixture.input))
    }

    func testEncryptedExecutableIsRejected() throws {
        var data = Fixture.executable()
        Fixture.writeWord(2, at: 16, to: &data)
        Fixture.writeWord(176, at: 20, to: &data)
        Fixture.writeWord(0x2c, at: 184, to: &data)
        Fixture.writeWord(24, at: 188, to: &data)
        Fixture.writeWord(1, at: 200, to: &data)
        XCTAssertThrowsError(try MachOSigningVerification.requireUnencrypted(data))
    }

    func testSymlinkArchiveEntryIsRejected() throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let archive = try Archive(url: fixture.input, accessMode: .update)
        let target = Data("../../outside".utf8)
        try archive.addEntry(with: "Payload/Main.app/link", type: .symlink, uncompressedSize: Int64(target.count)) { offset, size in
            target.subdata(in: Int(offset)..<Int(offset) + size)
        }
        XCTAssertThrowsError(try IPAEditor.inspect(fixture.input))
    }

    func testOutputFileIsNeverOverwritten() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let sentinel = Data("keep existing output".utf8)
        try sentinel.write(to: fixture.output)
        await assertFails(fixture.request(profiles: try fixture.profiles()))
        XCTAssertEqual(try Data(contentsOf: fixture.output), sentinel)
    }

    func testCancellationProducesNoOutput() async throws {
        let fixture = try Fixture(); defer { fixture.remove() }
        let request = fixture.request(profiles: try fixture.profiles())
        let task = Task { try await SigningService.sign(request, progress: { _ in }) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled signing must not finish successfully.") }
        catch is CancellationError { }
        catch { XCTFail("Expected CancellationError, got \(error)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.output.path))
    }

    private func assertFails(_ request: LocalSigningRequest, file: StaticString = #filePath, line: UInt = #line) async {
        do { _ = try await SigningService.sign(request, progress: { _ in }); XCTFail("Expected rejection", file: file, line: line) }
        catch { }
    }
}

private final class Fixture {
    static let mainID = "com.example.signdocktest"
    static let extensionID = mainID + ".share"
    static let team = "TESTTEAM01"
    let root: URL
    let input: URL
    let output: URL
    let material: SavedIdentity
    private let certificateURL: URL
    private let keyURL: URL

    init(codeOffset: Int = 0x100) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SignDock-CI-" + UUID().uuidString, isDirectory: true)
        input = root.appendingPathComponent("Input.ipa"); output = root.appendingPathComponent("Output.ipa")
        certificateURL = root.appendingPathComponent("synthetic-cert.pem"); keyURL = root.appendingPathComponent("synthetic-key.pem")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let config = root.appendingPathComponent("openssl.cnf")
        try """
        [req]
        distinguished_name = dn
        x509_extensions = ext
        prompt = no
        [dn]
        CN = SignDock Synthetic CI Identity
        OU = TESTTEAM01
        [ext]
        basicConstraints = critical,CA:false
        keyUsage = critical,digitalSignature
        extendedKeyUsage = codeSigning
        """.write(to: config, atomically: true, encoding: .utf8)
        try Self.command(["req", "-new", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", keyURL.path,
                          "-out", certificateURL.path, "-config", config.path, "-days", "1", "-sha256"])
        let identity = try SigningIdentity(certificatePEM: String(contentsOf: certificateURL, encoding: .utf8),
            privateKeyPEM: String(contentsOf: keyURL, encoding: .utf8))
        let p12 = try identity.pkcs12Representation(password: "synthetic-test-only")
        material = SavedIdentity(pkcs12: p12, password: "synthetic-test-only", certificate: identity.certificateDER)
        let archive = try Archive(url: input, accessMode: .create)
        for (path, id, executable) in [("Payload/Main.app", Self.mainID, "Main"),
                                     ("Payload/Main.app/PlugIns/Share.appex", Self.extensionID, "Share"),
                                     ("Payload/Main.app/Frameworks/Helper.framework", "com.example.helper", "Helper")] {
            let plist: [String: Any] = ["CFBundleIdentifier": id, "CFBundleExecutable": executable,
                "CFBundleName": executable, "CFBundleDisplayName": executable, "CFBundleShortVersionString": "1.0",
                "CFBundleVersion": "1", "MinimumOSVersion": "17.0", "CFBundlePackageType": path.hasSuffix("framework") ? "FMWK" : "APPL"]
            try add(try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
                    path: path + "/Info.plist", archive: archive)
            var code = Self.executable(codeOffset: codeOffset)
            if path.hasSuffix("framework") { Self.writeWord(6, at: 12, to: &code) }
            try add(code, path: path + "/" + executable, archive: archive)
        }
        try add(Data("resource sealed by the parent".utf8), path: "Payload/Main.app/resource.txt", archive: archive)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func profile(bundle: String, expired: Bool = false, devices: [String]? = nil, streamingCMS: Bool = false,
                 prefix: String = Fixture.team, developerCertificate: Data? = nil, extraEntitlements: [String: Any] = [:]) throws -> Data {
        var entitlements: [String: Any] = ["application-identifier": prefix + "." + bundle,
            "com.apple.developer.team-identifier": Self.team, "get-task-allow": true, "keychain-access-groups": [prefix + ".*"]]
        entitlements.merge(extraEntitlements) { _, value in value }
        var plist: [String: Any] = ["Name": "Synthetic CI ONLY", "UUID": UUID().uuidString,
            "CreationDate": Date().addingTimeInterval(-3600), "ExpirationDate": Date().addingTimeInterval(expired ? -60 : 3600),
            "TeamIdentifier": [Self.team], "ApplicationIdentifierPrefix": [prefix],
            "DeveloperCertificates": [developerCertificate ?? material.certificate], "ProvisionsAllDevices": devices == nil,
            "Entitlements": entitlements]
        if let devices { plist["ProvisionedDevices"] = devices }
        let input = root.appendingPathComponent(UUID().uuidString + ".plist")
        let output = root.appendingPathComponent(UUID().uuidString + ".mobileprovision")
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: input)
        var args = ["cms", "-sign", "-binary", "-in", input.path, "-signer", certificateURL.path, "-inkey", keyURL.path,
                    "-outform", "DER", "-out", output.path, "-nodetach", "-md", "sha256"]
        if streamingCMS { args.append("-stream") }
        try run(args)
        return try Data(contentsOf: output)
    }

    func issueLocalTestCertificate(_ pem: String) throws -> Data {
        let input = root.appendingPathComponent("test-request.csr")
        let output = root.appendingPathComponent("test-issued.der")
        try pem.write(to: input, atomically: true, encoding: .utf8)
        try run(["req", "-in", input.path, "-noout", "-verify"])
        try run(["x509", "-req", "-in", input.path, "-CA", certificateURL.path, "-CAkey", keyURL.path,
            "-set_serial", "101", "-days", "1", "-sha256", "-outform", "DER", "-out", output.path])
        return try Data(contentsOf: output)
    }

    func profiles() throws -> [String: Data] {
        [Self.mainID: try profile(bundle: Self.mainID), Self.extensionID: try profile(bundle: Self.extensionID)]
    }

    func request(profiles: [String: Data], udid: String? = nil, identity: SavedIdentity? = nil) -> LocalSigningRequest {
        LocalSigningRequest(inputURL: input, outputURL: output, identity: identity ?? material, profiles: profiles, deviceUDID: udid)
    }

    func read(_ archive: Archive, _ path: String) throws -> Data {
        let entry = try XCTUnwrap(archive[path])
        var data = Data()
        let crc = try archive.extract(entry) { data.append($0) }
        XCTAssertEqual(crc, entry.checksum)
        return data
    }

    private func add(_ data: Data, path: String, archive: Archive) throws {
        try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), permissions: 0o755) { offset, size in
            data.subdata(in: Int(offset)..<Int(offset) + size)
        }
    }

    func run(_ args: [String]) throws { try Self.command(args) }
    private static func command(_ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.arguments = args
        let output = Pipe(); process.standardOutput = output; process.standardError = output
        try process.run()
        let diagnostic = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "SignDockSyntheticFixture", code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: String(decoding: diagnostic, as: UTF8.self)])
        }
    }

    /// Minimal 64-bit Mach-O with a __TEXT section and spare load-command room.
    /// It is a synthetic signing input, not an executable app for device testing.
    static func executable(codeOffset: Int = 0x100) -> Data {
        let length = codeOffset + 0x30
        var data = Data(repeating: 0, count: length)
        let words: [(Int, UInt32)] = [(0, 0xfeedfacf), (4, 0x0100000c), (12, 2), (16, 1), (20, 152),
            (32, 0x19), (36, 152), (64, 0x1000), (80, UInt32(length)), (88, 7), (92, 5), (96, 1),
            (136, UInt32(codeOffset)), (144, 0x20), (152, UInt32(codeOffset)), (156, 2), (168, 0x80000400)]
        for (offset, value) in words {
            writeWord(value, at: offset, to: &data)
        }
        for (offset, name) in [(40, "__TEXT"), (104, "__text"), (120, "__TEXT")] {
            data.replaceSubrange(offset..<(offset + name.utf8.count), with: name.utf8)
        }
        return data
    }

    static func writeWord(_ value: UInt32, at offset: Int, to data: inout Data) {
        for i in 0..<4 { data[offset + i] = UInt8((value >> (i * 8)) & 0xff) }
    }
}
