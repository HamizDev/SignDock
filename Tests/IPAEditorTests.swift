import XCTest
import ZIPFoundation
@testable import SignDock

final class IPAEditorTests: XCTestCase {
    private let mainPath = "Payload/Fixture.app/Info.plist"
    private let watchPath = "Payload/Fixture.app/Watch/Companion.app/Info.plist"
    private let extensionPath = "Payload/Fixture.app/Watch/Companion.app/PlugIns/Watch.appex/Info.plist"

    func testPackagesAnAppDirectoryAndAddsIconVariantsOnlyToOutput() throws {
        let temporary = try directory()
        defer { try? FileManager.default.removeItem(at: temporary) }
        let app = temporary.appendingPathComponent("Fixture.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: false)
        let original = ["CFBundleIdentifier": "com.example.fixture", "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0"]
        let bytes = try PropertyListSerialization.data(fromPropertyList: original, format: .xml, options: 0)
        try bytes.write(to: app.appendingPathComponent("Info.plist"))
        let input = temporary.appendingPathComponent("Original.ipa")
        try IPAEditor.packageAppFolder(app, output: input)
        let icon = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGMINt8DAAInAUfE6kmZAAAAAElFTkSuQmCC"))
        let output = temporary.appendingPathComponent("Edited.ipa")
        _ = try IPAEditor.edit(input, output: output, bundle: "com.example.fixture", name: "Icon Test", version: "1.0",
            build: "1", icon: IPAIcon.prepare(icon))
        let archive = try Archive(url: output, accessMode: .read)
        let names = archive.map(\.path).filter { $0.contains("SignDockIcon-") }
        XCTAssertEqual(names.count, 4)
        let changed = try plist(output, path: mainPath)
        XCTAssertNotNil(changed["CFBundleIcons~ipad"])
        XCTAssertNotNil(changed["CFBundleIcons"])
        XCTAssertNil(try plist(input, path: mainPath)["CFBundleIcons"])
        XCTAssertEqual(try Data(contentsOf: app.appendingPathComponent("Info.plist")), bytes)
    }

    func testExplicitWatchMappingsRewriteReferencesOnceAndKeepInput() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try fixture(in: directory)
        let original = try Data(contentsOf: source)
        let output = directory.appendingPathComponent("Edited.ipa")
        let result = try IPAEditor.edit(source, output: output, bundle: "com.example.rebranded", name: "Changed",
            version: "2.0", build: "20", componentBundles: [watchPath: "com.example.rebranded.wrist",
                extensionPath: "com.example.rebranded.wrist.extension"])
        XCTAssertEqual(result.bundle, "com.example.rebranded")
        let watch = try plist(output, path: watchPath)
        XCTAssertEqual(watch["CFBundleIdentifier"] as? String, "com.example.rebranded.wrist")
        XCTAssertEqual(watch["WKCompanionAppBundleIdentifier"] as? String, "com.example.rebranded")
        let ext = try plist(output, path: extensionPath)
        let configuration = try XCTUnwrap(ext["NSExtension"] as? [String: Any])
        let attributes = try XCTUnwrap(configuration["NSExtensionAttributes"] as? [String: Any])
        XCTAssertEqual(attributes["WKAppBundleIdentifier"] as? String, "com.example.rebranded.wrist")
        XCTAssertEqual(ext["CFBundleVersion"] as? String, "20")
        XCTAssertEqual(watch["CFBundleShortVersionString"] as? String, "2.0")
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testChangingToAChildOfTheOldBundleDoesNotDoubleApplyPrefix() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try fixture(in: directory)
        let output = directory.appendingPathComponent("Child.ipa")
        _ = try IPAEditor.edit(source, output: output, bundle: "com.example.fixture.new", name: "Changed", version: "1", build: "2")
        let watch = try plist(output, path: watchPath)
        XCTAssertEqual(watch["WKCompanionAppBundleIdentifier"] as? String, "com.example.fixture.new")
        let ext = try plist(output, path: extensionPath)
        let configuration = try XCTUnwrap(ext["NSExtension"] as? [String: Any])
        let attributes = try XCTUnwrap(configuration["NSExtensionAttributes"] as? [String: Any])
        XCTAssertEqual(attributes["WKAppBundleIdentifier"] as? String, "com.example.fixture.new.watch")
    }

    func testUnrelatedComponentIDsRequireExplicitValidMapping() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try fixture(in: directory, extensionBundle: "com.unrelated.extension")
        let output = directory.appendingPathComponent("Mapped.ipa")
        XCTAssertThrowsError(try IPAEditor.edit(source, output: output, bundle: "com.example.changed", name: "Changed", version: "1", build: "2"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        let info = try IPAEditor.edit(source, output: output, bundle: "com.example.changed", name: "Changed", version: "1", build: "2",
            componentBundles: [extensionPath: "com.example.changed.watch.extension"])
        XCTAssertTrue(info.components.contains(where: { $0.bundle == "com.example.changed.watch.extension" }))
    }

    func testDuplicateTargetOrUnknownComponentMappingLeavesNoOutput() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try fixture(in: directory)
        for mapping in [[watchPath: "com.example.changed.same", extensionPath: "com.example.changed.same"],
                        ["Payload/Unknown.app/Info.plist": "com.example.changed.unknown"]] {
            let output = directory.appendingPathComponent(UUID().uuidString + ".ipa")
            XCTAssertThrowsError(try IPAEditor.edit(source, output: output, bundle: "com.example.changed", name: "Changed", version: "1", build: "2", componentBundles: mapping))
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        }
    }

    func testCorruptEntryCRCIsRejectedEvenIfPlistStillParses() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try fixture(in: directory)
        var bytes = try Data(contentsOf: source)
        let range = try XCTUnwrap(bytes.range(of: Data("com.example.fixture".utf8)))
        bytes[range.lowerBound] = Character("z").asciiValue!
        try bytes.write(to: source)
        XCTAssertThrowsError(try IPAEditor.inspect(source))
    }

    func testDuplicateCaseNormalizedEntriesAreRejected() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try fixture(in: directory)
        let archive = try Archive(url: source, accessMode: .update)
        let bytes = Data("ignored".utf8)
        try archive.addEntry(with: "payload/fixture.app/info.plist", type: .file, uncompressedSize: Int64(bytes.count)) { offset, size in
            let start = Int(offset)
            return bytes.subdata(in: start..<min(start + size, bytes.count))
        }
        XCTAssertThrowsError(try IPAEditor.inspect(source))
    }

    func testTruncatedArchiveAndOversizedPlistAreRejected() throws {
        let directory = try directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try fixture(in: directory)
        var bytes = try Data(contentsOf: source)
        bytes.removeLast(24)
        let truncated = directory.appendingPathComponent("Truncated.ipa")
        try bytes.write(to: truncated)
        XCTAssertThrowsError(try IPAEditor.inspect(truncated))
        let large = directory.appendingPathComponent("Large.ipa")
        let archive = try Archive(url: large, accessMode: .create)
        try archive.addEntry(with: mainPath, type: .file, uncompressedSize: Int64(4_000_001), compressionMethod: .deflate) { _, size in
            Data(repeating: 32, count: size)
        }
        XCTAssertThrowsError(try IPAEditor.inspect(large))
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SignDock-IPA-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func fixture(in directory: URL, extensionBundle: String = "com.example.fixture.watch.extension") throws -> URL {
        let url = directory.appendingPathComponent("Fixture.ipa")
        let archive = try Archive(url: url, accessMode: .create)
        let entries: [(String, [String: Any])] = [
            (mainPath, ["CFBundleIdentifier": "com.example.fixture", "CFBundleName": "Fixture", "CFBundleDisplayName": "Fixture",
                        "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1"]),
            (watchPath, ["CFBundleIdentifier": "com.example.fixture.watch", "WKCompanionAppBundleIdentifier": "com.example.fixture"]),
            (extensionPath, ["CFBundleIdentifier": extensionBundle,
                "NSExtension": ["NSExtensionAttributes": ["WKAppBundleIdentifier": "com.example.fixture.watch"]]])
        ]
        for (path, plist) in entries {
            let bytes = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: .none) { offset, size in
                let start = Int(offset)
                return bytes.subdata(in: start..<min(start + size, bytes.count))
            }
        }
        return url
    }

    private func plist(_ url: URL, path: String) throws -> [String: Any] {
        let archive = try Archive(url: url, accessMode: .read)
        let entry = try XCTUnwrap(archive[path])
        var bytes = Data()
        _ = try archive.extract(entry) { bytes.append($0) }
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: bytes, options: [], format: nil) as? [String: Any])
    }
}
