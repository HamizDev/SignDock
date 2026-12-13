import Foundation

struct GitHubReleaseAsset: Codable, Identifiable, Sendable, Equatable {
    let id: Int64
    let fileName: String
    let tag: String
    let notes: String?
    let size: Int64
    let sha256: String?
    let url: URL
}

struct GitHubReleaseCatalog: Sendable {
    let owner: String
    let repository: String

    init?(_ url: URL) {
        guard url.host == "github.com", url.port == nil else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count == 2 || parts.count == 3 && parts[2] == "releases",
              parts[0].range(of: "^[A-Za-z0-9][A-Za-z0-9-]{0,38}$", options: .regularExpression) != nil,
              parts[1].range(of: "^[A-Za-z0-9_.-]{1,100}$", options: .regularExpression) != nil,
              parts[1] != ".", parts[1] != ".." else { return nil }
        owner = parts[0]
        repository = parts[1]
    }

    var title: String { owner + "/" + repository }
    var endpoint: URL {
        // Both URL path components were limited to GitHub repository characters.
        URL(string: "https://api.github.com/repos/\(title)/releases?per_page=20")!
    }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let id: Int64
            let name: String
            let size: Int64
            let state: String
            let browserDownloadUrl: URL
            let digest: String?
        }
        let tagName: String
        let body: String?
        let draft: Bool
        let assets: [Asset]
    }

    func parse(_ data: Data, source: URL, id: UUID) throws -> SourceRecord {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let releases = try decoder.decode([Release].self, from: data)
        var ids = Set<Int64>()
        var assets: [GitHubReleaseAsset] = []
        for release in releases.prefix(20) where !release.draft {
            for asset in release.assets where asset.state == "uploaded" {
                let ext = (asset.name as NSString).pathExtension.lowercased()
                guard ext == "ipa" || ext == "tipa",
                      asset.size > 0, asset.size <= LibraryPolicy.maximumIPABytes,
                      let url = try? SourceURLPolicy.validate(asset.browserDownloadUrl),
                      url.host == "github.com",
                      url.path.lowercased().hasPrefix("/" + title.lowercased() + "/releases/download/"),
                      ids.insert(asset.id).inserted else { continue }
                let hash: String?
                if let digest = asset.digest {
                    guard digest.hasPrefix("sha256:"), let value = try? LibraryPolicy.normalizeSHA256(String(digest.dropFirst(7))) else { continue }
                    hash = value
                } else { hash = nil }
                let notes = release.body.map { String($0.prefix(3_000)) }
                assets.append(.init(id: asset.id, fileName: String(asset.name.prefix(256)), tag: String(release.tagName.prefix(128)),
                    notes: notes, size: asset.size, sha256: hash, url: url))
                if assets.count == 120 { break }
            }
            if assets.count == 120 { break }
        }
        return SourceRecord(id: id, url: source, name: title, identifier: "github:" + title.lowercased(),
                            apps: [], refreshedAt: Date(), gitHubAssets: assets)
    }
}
