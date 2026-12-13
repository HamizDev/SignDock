// swift-tools-version: 6.0
import PackageDescription

// SignDock's native-only package manifest for unmodified RorkSign 0.6.6 sources.
// See PROVENANCE.md for the upstream commit, source hashes and dependency policy.
// In particular, preserve the upstream Apple Swift Crypto 4.5.2 security fixes
// instead of selecting RorkSign's older Swift 6.3/WASI-specific crypto fork.
#if canImport(CryptoKit)
let platformCryptoDependencies: [Target.Dependency] = [
    .product(name: "CryptoExtras", package: "swift-crypto")
]
#else
let platformCryptoDependencies: [Target.Dependency] = [
    .product(name: "Crypto", package: "swift-crypto"),
    .product(name: "CryptoExtras", package: "swift-crypto")
]
#endif

let package = Package(
    name: "rork-sign",
    platforms: [.macOS(.v13), .iOS(.v15)],
    products: [.library(name: "RorkSign", targets: ["RorkSign"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "4.5.2"),
        .package(url: "https://github.com/apple/swift-log.git", exact: "1.15.1"),
        .package(url: "https://github.com/apple/swift-system.git", exact: "1.8.1"),
        .package(url: "https://github.com/rorkai/swift-zip-archive.git", exact: "0.8.1-rork.4")
    ],
    targets: [
        .target(
            name: "RorkSign",
            dependencies: platformCryptoDependencies + [
                .product(name: "Logging", package: "swift-log"),
                .product(name: "SystemPackage", package: "swift-system"),
                .product(name: "ZipArchive", package: "swift-zip-archive")
            ],
            path: "Sources/RorkSign"
        )
    ]
)
