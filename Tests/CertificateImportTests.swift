import XCTest
import UniformTypeIdentifiers
@testable import SignDock

final class CertificateImportTests: XCTestCase {
    func testBothFilePickersPermitExplicitAndGenericTypes() {
        for source in [CertificateImportSource.identity, .profile] {
            XCTAssertTrue(source.contentTypes.contains(.item))
            XCTAssertTrue(source.contentTypes.contains(.pkcs12))
            XCTAssertTrue(source.contentTypes.contains(.data))
            for ext in ["mobileprovision", "provisionprofile"] {
                if let profile = UTType(filenameExtension: ext) {
                    XCTAssertTrue(source.contentTypes.contains(profile))
                }
            }
        }
        XCTAssertEqual(CertificateImportSource.folder.contentTypes, [.folder])
    }

    func testFileKindsAndUnrelatedExtensions() {
        func kind(_ name: String) -> CertificateFileKind? {
            CertificateFileKind(url: URL(fileURLWithPath: name))
        }
        for name in ["签名.p12", "account.P12", "test.PfX"] { XCTAssertEqual(kind(name), .identity) }
        for name in ["开发.mobileprovision", "prod.PROVISIONPROFILE"] { XCTAssertEqual(kind(name), .profile) }
        XCTAssertEqual(kind("test.p12.zip"), .archive)
        for name in ["my.mobileconfig", "other.cer", "secret.p8", "unknown"] { XCTAssertNil(kind(name)) }
    }

    func testCoordinatedFolderReadOnlyListsRegularImmediateFiles() throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let cert = root.appendingPathComponent("A.P12")
        let profile = root.appendingPathComponent("B.mobileprovision")
        let sub = root.appendingPathComponent("sub.p12")
        let sample = Data([1, 2, 3, 4])
        try sample.write(to: cert)
        try sample.write(to: profile)
        try sample.write(to: root.appendingPathComponent("skip.txt"))
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        try sample.write(to: sub.appendingPathComponent("skip.pfx"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.p12"), withDestinationURL: cert)
        let files = try CertificateImportFile.entries(in: root)
        XCTAssertEqual(files.map { $0.url.lastPathComponent }, ["A.P12", "B.mobileprovision"])
        let input = try XCTUnwrap(files.first).read()
        XCTAssertEqual(input.kind, .identity)
        XCTAssertEqual(input.bytes, sample)
        XCTAssertEqual(try XCTUnwrap(files.last).read().kind, .profile)
        XCTAssertEqual(try Data(contentsOf: cert), sample)
        XCTAssertEqual(try Data(contentsOf: profile), sample)
    }

    func testSizeBoundsAndCopyLifetime() throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        for (ext, limit) in [("pfx", 100_000), ("mobileprovision", 1_000_000)] {
            let url = root.appendingPathComponent("picked." + ext)
            let file = CertificateImportFile(url: url, folder: root)
            try Data().write(to: url)
            XCTAssertThrowsError(try file.read())
            try Data(repeating: 0, count: limit + 1).write(to: url)
            XCTAssertThrowsError(try file.read())
            try Data(repeating: 1, count: limit).write(to: url)
            let result = try CertificateImportFile(url: url, folder: nil).read()
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            XCTAssertEqual(result.bytes, Data(repeating: 1, count: limit))
        }
    }

    private func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
}
