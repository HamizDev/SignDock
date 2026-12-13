import Foundation

enum SourceURLPolicy {
    static func validate(_ url: URL) throws -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              url.absoluteString.utf8.count <= 8_192 else {
            throw DockError.invalid(String(localized: "Use an HTTPS URL without a username, password or fragment.", table: "Library"))
        }
        parts.scheme = "https"
        parts.host = host.lowercased()
        if parts.port == 443 { parts.port = nil }
        guard let absolute = parts.url else { throw DockError.invalid("Invalid HTTPS URL.") }
        return absolute
    }

    static func resolve(_ value: String, relativeTo baseURL: URL) throws -> URL {
        guard let url = URL(string: value, relativeTo: baseURL)?.absoluteURL else {
            throw DockError.invalid(String(localized: "The source contains an invalid download URL.", table: "Library"))
        }
        return try validate(url)
    }

    /// Do not display bearer-like query parameters in lists or errors.
    static func display(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return "HTTPS" }
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        return parts.string ?? "HTTPS"
    }
}

struct SourceRelease: Codable, Identifiable, Sendable, Equatable {
    var id: String { version + "|" + (buildVersion ?? "") + "|" + downloadURL.absoluteString }
    let version: String
    let buildVersion: String?
    let downloadURL: URL
    let size: Int64?
    let sha256: String?
    let minimumOSVersion: String?
    let releaseDescription: String?
}

struct SourceApplication: Codable, Identifiable, Sendable, Equatable {
    var id: String { bundleIdentifier }
    let name: String
    let bundleIdentifier: String
    let developerName: String?
    let subtitle: String?
    let appDescription: String?
    let releases: [SourceRelease]
}

struct SourceRecord: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    let url: URL
    let name: String
    let identifier: String?
    let apps: [SourceApplication]
    let refreshedAt: Date
    var gitHubAssets: [GitHubReleaseAsset]? = nil
}

enum SourceCatalog {
    static let maximumBytes: Int64 = 4_000_000

    private struct Feed: Decodable {
        let name: String
        let identifier: String?
        let apps: [App]
    }

    private struct App: Decodable {
        let name: String
        let bundleIdentifier: String
        let developerName: String?
        let subtitle: String?
        let localizedDescription: String?
        let versions: [Release]?
        let downloadURL: String?
        let version: String?
        let buildVersion: String?
        let size: Int64?
        let sha256: String?
        let minOSVersion: String?
    }

    private struct Release: Decodable {
        let version: String
        let buildVersion: String?
        let downloadURL: String
        let size: Int64?
        let sha256: String?
        let minOSVersion: String?
        let localizedDescription: String?
    }

    static func parse(_ data: Data, url: URL, id: UUID = UUID(), now: Date = Date(), downloadBaseURL: URL? = nil) throws -> SourceRecord {
        let base = try SourceURLPolicy.validate(url)
        let downloadBase = try SourceURLPolicy.validate(downloadBaseURL ?? base)
        guard data.count <= maximumBytes else {
            throw DockError.invalid(String(localized: "The software source is larger than 4 MB.", table: "Library"))
        }
        let feed: Feed
        do { feed = try JSONDecoder().decode(Feed.self, from: data) }
        catch { throw DockError.invalid(String(localized: "This is not a supported AltStore-style JSON source.", table: "Library")) }
        guard !feed.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              feed.name.count <= 256, feed.identifier.map({ $0.count <= 512 }) ?? true,
              feed.apps.count <= 5_000 else {
            throw DockError.invalid(String(localized: "The source has invalid metadata or too many applications.", table: "Library"))
        }
        var seenBundles = Set<String>()
        let apps = try feed.apps.map { app in
            guard !app.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, app.name.count <= 256,
                  IPAEditor.validBundle(app.bundleIdentifier), seenBundles.insert(app.bundleIdentifier).inserted,
                  (app.developerName?.count ?? 0) <= 512, (app.subtitle?.count ?? 0) <= 1_024,
                  (app.localizedDescription?.count ?? 0) <= 32_000 else {
                throw DockError.invalid(String(localized: "The source has invalid or duplicate application entries.", table: "Library"))
            }
            let versions: [Release]
            if let modern = app.versions, !modern.isEmpty {
                versions = modern
            } else if let legacyURL = app.downloadURL, let legacyVersion = app.version {
                versions = [.init(version: legacyVersion, buildVersion: app.buildVersion, downloadURL: legacyURL,
                                  size: app.size, sha256: app.sha256, minOSVersion: app.minOSVersion, localizedDescription: nil)]
            } else {
                // Listings without downloadable releases remain visible but have no download action.
                versions = []
            }
            guard versions.count <= 200 else {
                throw DockError.invalid(String(localized: "An application contains too many release entries.", table: "Library"))
            }
            var seenReleases = Set<String>()
            let releases: [SourceRelease] = try versions.map { version in
                guard !version.version.isEmpty, version.version.count <= 128,
                      (version.buildVersion?.count ?? 0) <= 128,
                      (version.minOSVersion?.count ?? 0) <= 32,
                      (version.localizedDescription?.count ?? 0) <= 32_000,
                      version.size.map({ $0 > 0 && $0 <= LibraryPolicy.maximumIPABytes }) ?? true else {
                    throw DockError.invalid(String(localized: "The source has invalid release metadata.", table: "Library"))
                }
                let download = try SourceURLPolicy.resolve(version.downloadURL, relativeTo: downloadBase)
                // This app accepts IPA sources, not notarized marketplace ADP manifests.
                guard download.pathExtension.lowercased() != "json" else {
                    throw DockError.invalid(String(localized: "Marketplace ADP sources are not IPA sources.", table: "Library"))
                }
                let release = SourceRelease(version: version.version, buildVersion: version.buildVersion,
                                            downloadURL: download, size: version.size,
                                            sha256: try version.sha256.map(LibraryPolicy.normalizeSHA256),
                                            minimumOSVersion: version.minOSVersion,
                                            releaseDescription: version.localizedDescription)
                guard seenReleases.insert(release.id).inserted else {
                    throw DockError.invalid(String(localized: "The source contains duplicate releases.", table: "Library"))
                }
                return release
            }
            return SourceApplication(name: app.name, bundleIdentifier: app.bundleIdentifier,
                                     developerName: app.developerName, subtitle: app.subtitle,
                                     appDescription: app.localizedDescription, releases: releases)
        }
        return SourceRecord(id: id, url: base, name: feed.name, identifier: feed.identifier, apps: apps, refreshedAt: now)
    }
}
