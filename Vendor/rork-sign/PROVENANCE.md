# RorkSign source provenance

SignDock includes the native `RorkSign` library from [rorkai/rork-sign](https://github.com/rorkai/rork-sign).

| Field | Value |
| --- | --- |
| Upstream release | `0.6.6` |
| Upstream commit | `3afffc807c7d4174e5da6d6a2bb217909d89cf1e` |
| Source subtree | `Sources/RorkSign` (37 Swift source files) |
| License | Apache-2.0; upstream `LICENSE` is preserved in this directory |
| Imported resources | None; the native source subtree contains only Swift files |
| Local build change | A native-library-only `Package.swift` with fixed dependencies |

Every file under `Sources/RorkSign` and the root `LICENSE` is copied byte for byte from the commit above. No signing, parsing, cryptographic, networking, or verification implementation has been changed. `SHA256SUMS` records all 38 imported files. `Package.swift`, this provenance record and `SHA256SUMS` are SignDock integration files, not unmodified upstream files.

## Why the package manifest is maintained locally

The release has both a Swift 6.0 manifest and `Package@swift-6.3.swift`. SwiftPM selects the latter with Swift 6.3 and newer, including Xcode 27.2's Swift 6.4 toolchain. That manifest requires `rorkai/swift-crypto` version `4.5.0-rork.1` at commit `f171fca4c1718d685c495350fe9136a3fda6f262`. Its changes from Apple Swift Crypto 4.5.0 are limited to WASI thread-specific storage support and its build/test integration:

- [Rork fork changes from Swift Crypto 4.5.0](https://github.com/rorkai/swift-crypto/compare/4.5.0...4.5.0-rork.1)
- [Upstream RorkSign Swift 6.3 manifest](https://github.com/rorkai/rork-sign/blob/3afffc807c7d4174e5da6d6a2bb217909d89cf1e/Package%40swift-6.3.swift)

SignDock already used Apple Swift Crypto 4.5.2. Replacing it with that older fork would omit upstream fixes for constant-time AES-CBC padding validation, invalid RSA public-key initialization and RSA minimum key-length enforcement. RorkSign calls the affected AES-CBC and RSA APIs while importing identities and verifying CMS signatures. SignDock's iOS and macOS targets do not require WASI support. The local manifest therefore keeps the unmodified native RorkSign sources with **Apple Swift Crypto 4.5.2**:

- [Apple Swift Crypto 4.5.0 to 4.5.2 changes](https://github.com/apple/swift-crypto/compare/4.5.0...4.5.2)
- [AES-CBC padding fix](https://github.com/apple/swift-crypto/commit/c3d9fc89386c07b25e80c5970c910548d6769f2c)
- [RSA initialization double-free fix](https://github.com/apple/swift-crypto/commit/47d3869a7291f085c1fb9fb1e6d3b97a793f45c6)
- [RSA modulus-length fix](https://github.com/apple/swift-crypto/commit/f79a3ffbc03f5e225fd34e70cd27b047f1122881)
- [RSA minimum-length fix](https://github.com/apple/swift-crypto/commit/da9d28d69ebe3894b18376c8f2395c2f37b8448f)

The manifest exposes only the native `RorkSign` library. It omits the CLI, Objective-C facade, browser/WASI products and upstream test targets that SignDock does not link. Native dependencies are pinned to the same versions used by the previous verified SignDock build: Swift Crypto 4.5.2, Swift Log 1.15.1, Swift System 1.8.1 and Swift Zip Archive 0.8.1-rork.4. Swift ASN.1 remains pinned in the consuming project's `Package.resolved`. This directory intentionally has no version-specific alternate manifest.

## Verify the imported files

Run from this directory on macOS:

```sh
shasum -a 256 -c SHA256SUMS
```

For verification against an independent upstream checkout, check out the exact commit above and compare `LICENSE` and every `Sources/RorkSign` file with that checkout. `SHA256SUMS` includes the relative path of every imported file; no archive or generated binary is used as a substitute for source.

## Native build verification

The macOS native core was verified by [GitHub Actions run 48989800601, core-signing job 150681483895](https://github.com/HamizDev/SignDock/actions/runs/48989800601/job/150681483895), at SignDock commit `6013c8e0172d8a500c8e75f82490360f14138021`. The job used `/Applications/Xcode_27.2.app/Contents/Developer` and reported Apple Swift 6.4.2 (`swiftlang-6.4.2.1.9`). It verified all imported-file SHA-256 hashes, resolved the local package graph with six unchanged remote pins, and passed all 14 SigningServiceTests with zero failures under `--force-resolved-versions`.

The root `Package.resolved` was retrieved from the successful job's `SignDock-core-package-lock` artifact (artifact ID `16623412490`; ZIP SHA-256 `5ced308a182711d86450fd16dc3ff1b929a738b775c6ee166e37ec4f8d7c513e`). All six dependency identities, sources, versions and commits were independently compared with the expected pins. Apple Swift Crypto resolved to 4.5.2 at `da9d28d69ebe3894b18376c8f2395c2f37b8448f`. SwiftPM retained a V3 lock without the optional `originHash`; the artifact bytes are preserved exactly rather than synthesizing a value.

This evidence verifies the macOS SignDockCore signing suite and dependency graph. iOS simulator, visual and device-build validation are tracked by their own jobs; no result from those jobs is implied by this core record. The Xcode workspace lock is managed independently from the root SwiftPM lock.

The complete license texts of the shipped dependency graph are included in `docs/THIRD_PARTY_NOTICES.md` and in the application's `ThirdPartyNotices.txt`.
