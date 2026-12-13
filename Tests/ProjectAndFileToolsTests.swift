import XCTest
import ZIPFoundation
@testable import SignDock

final class ProjectAndFileToolsTests: XCTestCase {
    func testPublicGitHubReleaseSourceChecksAssetTypeAndDownloadOrigin() throws {
        let url = try XCTUnwrap(URL(string: "https://github.com/example/Fixture/releases"))
        let repo = try XCTUnwrap(GitHubReleaseCatalog(url))
        XCTAssertEqual(repo.endpoint.path, "/repos/example/Fixture/releases")
        XCTAssertNil(GitHubReleaseCatalog(try XCTUnwrap(URL(string: "https://example.test/example/Fixture/releases"))))
        let hash = String(repeating: "a", count: 64)
        let json = """
        [{"tag_name":"v1","body":"Fixture notes","draft":false,"assets":[
         {"id":11,"name":"Fixture.ipa","state":"uploaded","size":128,"digest":"sha256:\(hash)",
          "browser_download_url":"https://github.com/example/Fixture/releases/download/v1/Fixture.ipa"},
         {"id":12,"name":"Different.tipa","state":"uploaded","size":128,
          "browser_download_url":"https://github.com/example/Other/releases/download/v1/Different.tipa"},
         {"id":13,"name":"Source.zip","state":"uploaded","size":128,
          "browser_download_url":"https://github.com/example/Fixture/releases/download/v1/Source.zip"}]}]
        """
        let source = try repo.parse(Data(json.utf8), source: url, id: UUID())
        let asset = try XCTUnwrap(source.gitHubAssets?.first)
        XCTAssertEqual(source.gitHubAssets?.count, 1)
        XCTAssertEqual(asset.sha256, hash)
        XCTAssertEqual(asset.tag, "v1")
    }

    func testCertificateZipRoundTripAndRejectsUnrelatedArchive() throws {
        let payload = Data([1, 2, 3])
        let archive = try CertificateBundle.backup(p12: payload, profiles: [])
        XCTAssertEqual(try CertificateBundle(data: archive).p12, payload)
        XCTAssertThrowsError(try CertificateBundle(data: Data("not a zip".utf8)))
    }
    func testProjectUpdateKeepsOverridesAndMovesThemToTheNewComponentPath() throws {
        func info(_ path: String, version: String) -> IPAInfo {
            IPAInfo(filename: "Fixture.ipa", name: "Fixture", bundle: "com.example.app", version: version,
                build: version, minimumOS: "17.0", components: [.init(path: "Main/Info.plist", bundle: "com.example.app"),
                    .init(path: path, bundle: "com.example.app.widget")], size: 128)
        }
        let original = info("Original/Info.plist", version: "1")
        var draft = WorkspaceDraft(original)
        draft.name = "My edit"
        draft.build = "77"
        draft.componentOverrides["Original/Info.plist"] = "com.example.app.changed"
        draft.profileOverrides["com.example.app.changed"] = "test-profile"
        let next = draft.updating(from: original, to: info("New/Info.plist", version: "2"))
        XCTAssertEqual(next.name, "My edit")
        XCTAssertEqual(next.version, "2")
        XCTAssertEqual(next.build, "77")
        XCTAssertEqual(next.componentOverrides, ["New/Info.plist": "com.example.app.changed"])
        XCTAssertEqual(next.profileOverrides, draft.profileOverrides)
        let project = WorkspaceProject(itemID: UUID(), info: original, draft: next)
        let index = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: index) }
        let state = WorkspaceProjects(entries: [project], currentID: project.id)
        try state.save(to: index)
        XCTAssertEqual(try WorkspaceProjects.load(from: index), state)
    }

    func testExistingProjectLibraryRecordKeepsItsLinkOptions() throws {
        let json = """
        {"id":"7BA0BF9A-306C-4E18-A903-137F0F0A432A","fileName":"Library.dylib","sha256":"test",
         "componentBundle":"com.example.app.share","enabled":false,"weak":true}
        """
        let library = try JSONDecoder().decode(ProjectLibrary.self, from: Data(json.utf8))
        XCTAssertNil(library.packageName)
        XCTAssertEqual(library.componentBundle, "com.example.app.share")
        XCTAssertFalse(library.enabled)
        XCTAssertTrue(library.weak)
    }

    func testZipRoundTripAndUnsafePaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let tools = LocalFileTools(root: root)
        _ = try tools.list(root)
        try tools.makeFolder("Documents", in: root)
        let dir = root.appendingPathComponent("Documents", isDirectory: true)
        try Data("hello".utf8).write(to: dir.appendingPathComponent("hello.txt"))
        let parent = try XCTUnwrap(tools.list(root).first)
        try tools.archive(parent)
        let zip = try XCTUnwrap(tools.list(root).first { $0.url.pathExtension == "zip" })
        try tools.extract(zip)
        let unpacked = root.appendingPathComponent("Documents 解压/Documents/hello.txt")
        XCTAssertEqual(try Data(contentsOf: unpacked), Data("hello".utf8))
        XCTAssertEqual(try tools.list(root, search: "hello").count, 2)
        for path in ["../outside.txt", "dir/../file", "/absolute", "dir//nested", "dir\\file"] {
            XCTAssertThrowsError(try LocalFileTools.archivePath(path))
        }
        XCTAssertThrowsError(try tools.duplicate(parent, into: dir, move: true))
    }

    func testHexEditingPreservesBytesAndRejectsInvalidInput() throws {
        XCTAssertEqual(try LocalFileTools.hexBytes("FE ed\n00 1a"), Data([254, 237, 0, 26]))
        for value in ["9", "g1", "+1", String(repeating: "00", count: 4097)] {
            XCTAssertThrowsError(try LocalFileTools.hexBytes(value))
        }
    }

    func testDeviceRegistrationNormalizesAndMatchesTheSameUDID() throws {
        let registration = try DeviceRegistration(name: "Test device", udid: " 00000000-0123456789abcdef\n")
        XCTAssertEqual(registration.udid, "00000000-0123456789ABCDEF")
        let json = """
        {"id":"device-1","type":"devices","attributes":{"name":"Existing","udid":"00000000-0123456789abcdef","platform":"IOS","status":"ENABLED"}}
        """
        let enabled = try JSONDecoder().decode(Resource.self, from: Data(json.utf8))
        XCTAssertEqual(try registration.match(in: [enabled])?.id, "device-1")
        let disabled = try JSONDecoder().decode(Resource.self, from: Data(json.replacingOccurrences(of: "ENABLED", with: "DISABLED").utf8))
        XCTAssertThrowsError(try registration.match(in: [disabled]))
        XCTAssertThrowsError(try DeviceRegistration(name: "Test device", udid: "identifierForVendor"))
    }
}
