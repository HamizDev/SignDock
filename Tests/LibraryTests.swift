import XCTest
import ZIPFoundation
@testable import SignDock

final class LibraryCatalogTests: XCTestCase {
    private let sourceURL = URL(string: "https://example.com/catalog/apps.json")!

    func testModernSourceAndRelativeDownload() throws {
        let json = #"{"name":"Test","identifier":"test.source","apps":[{"name":"Demo","bundleIdentifier":"com.example.demo","versions":[{"version":"1.2","buildVersion":"12","downloadURL":"demo.ipa","size":1024,"sha256":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}]}]}"#
        let source = try SourceCatalog.parse(Data(json.utf8), url: sourceURL)
        XCTAssertEqual(source.apps.count, 1)
        let release = try XCTUnwrap(source.apps.first?.releases.first)
        XCTAssertEqual(release.downloadURL.absoluteString, "https://example.com/catalog/demo.ipa")
        XCTAssertEqual(release.sha256, String(repeating: "a", count: 64))
        XCTAssertEqual(release.buildVersion, "12")
    }

    func testRedirectedFeedKeepsOriginalURLAndResolvesAgainstResponse() throws {
        let json = #"{"name":"Test","apps":[{"name":"Demo","bundleIdentifier":"com.example.demo","version":"1","downloadURL":"demo.ipa"}]}"#
        let source = try SourceCatalog.parse(Data(json.utf8), url: sourceURL,
                                             downloadBaseURL: URL(string: "https://cdn.example.com/releases/feed.json")!)
        XCTAssertEqual(source.url, sourceURL)
        XCTAssertEqual(source.apps.first?.releases.first?.downloadURL.absoluteString, "https://cdn.example.com/releases/demo.ipa")
    }

    func testLegacySourceIsSupported() throws {
        let json = #"{"name":"Legacy","apps":[{"name":"Demo","bundleIdentifier":"com.example.demo","version":"1.0","downloadURL":"https://example.com/demo.ipa","size":900}]}"#
        let source = try SourceCatalog.parse(Data(json.utf8), url: sourceURL)
        XCTAssertEqual(source.apps.first?.releases.first?.version, "1.0")
        XCTAssertNil(source.apps.first?.releases.first?.sha256)
    }

    func testUnsafeURLsAreRejected() {
        for text in ["http://example.com/feed.json", "file:///tmp/feed.json", "https://user:password@example.com/feed.json", "https://example.com/feed.json#fragment"] {
            XCTAssertThrowsError(try SourceURLPolicy.validate(URL(string: text)!))
        }
        XCTAssertThrowsError(try SourceURLPolicy.resolve("javascript:alert(1)", relativeTo: sourceURL))
        XCTAssertNoThrow(try SourceURLPolicy.validate(URL(string: "https://example.com/feed?token=abc")!))
        XCTAssertEqual(SourceURLPolicy.display(URL(string: "https://example.com/feed?token=private")!), "https://example.com/feed")
    }

    func testDuplicateBundlesAreRejected() {
        let app = #"{"name":"Demo","bundleIdentifier":"com.example.demo","version":"1","downloadURL":"https://example.com/demo.ipa"}"#
        let json = "{\"name\":\"Duplicate\",\"apps\":[" + app + "," + app + "]}"
        XCTAssertThrowsError(try SourceCatalog.parse(Data(json.utf8), url: sourceURL))
    }

    func testMalformedHashAndOversizedFeedAreRejected() {
        let json = #"{"name":"Test","apps":[{"name":"Demo","bundleIdentifier":"com.example.demo","version":"1","downloadURL":"https://example.com/demo.ipa","sha256":"oops"}]}"#
        XCTAssertThrowsError(try SourceCatalog.parse(Data(json.utf8), url: sourceURL))
        XCTAssertThrowsError(try SourceCatalog.parse(Data(repeating: 32, count: Int(SourceCatalog.maximumBytes) + 1), url: sourceURL))
    }

    func testFilenamesCannotEscapeLibrary() {
        for name in ["../evil", "a/b", "a\\b", ".hidden", "x:y", "", "\n"] {
            XCTAssertThrowsError(try LibraryPolicy.fileName(name))
        }
        XCTAssertEqual(try LibraryPolicy.fileName(" 演示应用.ipa "), "演示应用.ipa")
    }
}

@MainActor
final class LibraryPersistenceTests: XCTestCase {
    private func fixture(in root: URL) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("Fixture.ipa")
        let archive = try Archive(url: url, accessMode: .create)
        let plist: [String: Any] = ["CFBundleIdentifier": "com.example.fixture", "CFBundleName": "Fixture",
                                    "CFBundleDisplayName": "Fixture", "CFBundleShortVersionString": "1.2",
                                    "CFBundleVersion": "3", "CFBundleExecutable": "Fixture"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try archive.addEntry(with: "Payload/Fixture.app/Info.plist", type: .file, uncompressedSize: Int64(data.count)) { offset, size in
            let start = Int(offset)
            return data.subdata(in: start..<min(start + size, data.count))
        }
        return url
    }

    func testImportRenameDeleteAndPersistencePreserveOriginal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try fixture(in: root)
        let libraryURL = root.appendingPathComponent("library", isDirectory: true)
        let index = root.appendingPathComponent("support/index.json")
        let store = IPALibraryStore(rootURL: libraryURL, indexURL: index)
        let item = try await store.importIPA(at: original)
        XCTAssertEqual(store.items.count, 1)
        XCTAssertEqual(item.bundleIdentifier, "com.example.fixture")
        XCTAssertEqual(item.sha256, try LibraryPolicy.hashFile(at: original))
        let stored = try store.fileURL(for: item)
        XCTAssertNotEqual(stored, original)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        try store.rename(item, to: "Renamed IPA")
        XCTAssertEqual(try store.fileURL(for: item).lastPathComponent, "Renamed IPA.ipa")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stored.path))
        let reloaded = IPALibraryStore(rootURL: libraryURL, indexURL: index)
        XCTAssertEqual(reloaded.items.first?.displayName, "Renamed IPA")
        try reloaded.remove(try XCTUnwrap(reloaded.items.first))
        XCTAssertTrue(reloaded.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    }

    func testMismatchDoesNotPersistPartialIPA() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try fixture(in: root)
        let libraryURL = root.appendingPathComponent("library")
        let store = IPALibraryStore(rootURL: libraryURL, indexURL: root.appendingPathComponent("index.json"))
        do {
            _ = try await store.importIPA(at: original, expectedSHA256: String(repeating: "0", count: 64))
            XCTFail("Mismatched checksum was accepted")
        } catch { XCTAssertTrue(store.items.isEmpty) }
        do {
            _ = try await store.importIPA(at: original, expectedBundleID: "com.other.app")
            XCTFail("Mismatched Bundle ID was accepted")
        } catch { XCTAssertTrue(store.items.isEmpty) }
        do {
            _ = try await store.importIPA(at: original, expectedVersion: "9.9")
            XCTFail("Mismatched version was accepted")
        } catch { XCTAssertTrue(store.items.isEmpty) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: libraryURL.path).count, 0)
    }

    func testSymlinkCannotExposeFileOutsideLibrary() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try fixture(in: root)
        let store = IPALibraryStore(rootURL: root.appendingPathComponent("library"), indexURL: root.appendingPathComponent("index.json"))
        let item = try await store.importIPA(at: original)
        let stored = try store.fileURL(for: item)
        try FileManager.default.removeItem(at: stored)
        try FileManager.default.createSymbolicLink(at: stored, withDestinationURL: original)
        XCTAssertThrowsError(try store.fileURL(for: item))
        try store.remove(item)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    }

    func testCorruptIndexIsNotOverwritten() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try fixture(in: root)
        let index = root.appendingPathComponent("index.json")
        let corrupt = Data("not an index".utf8)
        try corrupt.write(to: index)
        let store = IPALibraryStore(rootURL: root.appendingPathComponent("library"), indexURL: index)
        XCTAssertNotNil(store.lastError)
        do { _ = try await store.importIPA(at: original); XCTFail("Damaged index was overwritten") } catch {}
        XCTAssertEqual(try Data(contentsOf: index), corrupt)
    }

    func testDamagedResourceIsRejectedEvenWhenInfoPlistIsIntact() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let original = try fixture(in: root)
        let marker = Data("SignDock-integrity-resource-fixture".utf8)
        do {
            let archive = try Archive(url: original, accessMode: .update)
            try archive.addEntry(with: "Payload/Fixture.app/resource.bin", type: .file,
                                 uncompressedSize: Int64(marker.count), compressionMethod: .none) { offset, size in
                let start = Int(offset)
                return marker.subdata(in: start..<min(start + size, marker.count))
            }
        }
        var bytes = try Data(contentsOf: original)
        let range = try XCTUnwrap(bytes.range(of: marker))
        bytes[range.lowerBound] ^= 1
        try bytes.write(to: original)
        // Metadata-only inspection cannot see the damage in this resource.
        XCTAssertNoThrow(try IPAEditor.inspect(original))
        let store = IPALibraryStore(rootURL: root.appendingPathComponent("library"), indexURL: root.appendingPathComponent("index.json"))
        do {
            _ = try await store.importIPA(at: original)
            XCTFail("Corrupt resource was persisted")
        } catch { XCTAssertTrue(store.items.isEmpty) }
    }
}
