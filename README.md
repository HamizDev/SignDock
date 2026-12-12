# SignDock

Native iOS developer provisioning manager · `com.hamizdev.signdock` · 0.0.2 development.

## First testable scope

- Import a team App Store Connect P8 key; validate and save locally in Keychain.
- Inspect a P12 signing identity and match its exact public certificate against Apple's certificate list. Optional P12/password retention in device-only Keychain, off by default.
- Import, cache and export an existing mobileprovision (metadata checks only).
- Import IPA, inspect main and embedded bundle IDs, edit display name, Bundle ID, version/build; export an edited archive requiring re-signing.
- Send the edited ID to the existing automatic provisioning flow. Check manual profile certificate, expiry and explicit/wildcard identifier match.
- List enabled registered iOS devices, select one explicitly.
- Find an existing explicit Bundle ID, reuse a valid matching development/ad hoc profile, or create an ID/profile after confirmation.
- Export the original Apple-returned mobileprovision; keep the last validated download in Keychain.
- Read-only resource checks and localized diagnostics. No revocation, deletion, or automatic capability mutation.

**Not implemented yet:** on-device IPA signing/installation, IPA signing engine, extension signing, capability changes, device registration, background refresh, shortcuts, final icon. Do not assume these work. This build is a provisioning utility to test with an existing signer.

## Build

Open `SignDock.xcodeproj` in Xcode 16+ (iOS 17+). Select the SignDock scheme and your own team under Signing & Capabilities, then run on a registered iPhone. ZIPFoundation 0.9.20 (MIT) is used for local archive operations; no server needed. For an unsigned simulator build:

    xcodebuild -project SignDock.xcodeproj -scheme SignDock -sdk iphonesimulator -configuration Debug CODE_SIGNING_ALLOWED=NO build

## Test

1. In App Store Connect > Users and Access > Integrations, create a team API key with the minimum role that permits provisioning. Never send secrets to the project or a third party.
2. Import the downloaded P8, enter Key ID / Issuer ID and tap Save / Test. Import your existing P12 and enter its password. By default the app stores only the public certificate. Optionally retain the P12 and password on the device.
3. Optionally import an existing mobileprovision to see its metadata. In Resources, refresh certificates/devices. Check that the certificate is exactly matched and select your registered device.
4. Enter an explicit Bundle ID you control, use the preview to check the proposed changes, then approve. Existing matching active profiles are preferred. If registration or profile creation fails, review Apple's status/code and do not repeatedly create resources.
5. Export the mobileprovision and import it into your existing signer. The P12 itself remains in your possession.
6. In Apps, import a legitimate unencrypted IPA, edit metadata, choose the automatic provisioning flow or check your manual profile, and export the edited archive. Sign it with an existing trusted signer before installing. Old signatures, entitlements, embedded profiles and localized strings are not reconciled in this preview. The original IPA remains unchanged.

The app communicates only with https://api.appstoreconnect.apple.com via an ephemeral session. No token, password, raw profile or device ID is logged or sent elsewhere. Apple API keys may have broad privileges; revoke a key in Apple's portal if compromised. This prototype only parses profile metadata; iOS/Apple signing tools remain responsible for cryptographic verification and actual installation authorization.

References: https://developer.apple.com/documentation/appstoreconnectapi/generating-tokens-for-api-requests ; https://developer.apple.com/documentation/appstoreconnectapi/profiles ; https://developer.apple.com/documentation/appstoreconnectapi/bundle-ids .
