# Product roadmap

SignDock combines conventional on-device signing with official developer resource management. Feature reference: https://www.sign.lc/ (LCSign). Independently implemented, not a clone.

## Build 2: IPA workspace and manual resource workflow
- Local IPA import, root/nested component metadata, main name/ID/version/build editing, copy-on-write archive export.
- Optional encrypted device-only P12 and password retention; manual profile import/export; certificate and ID metadata compatibility checks.
- Target Bundle ID handoff to the existing P8 provisioning flow. No secret upload.
- This is not an IPA signer. Exported edits invalidate the original signature.

## Planned
1. Audit suitable licensed on-device signing engines; verify Mach-O/CMS/DER/resource seals and profile reconciliation. Use only app packages the user is authorized to modify. Sign extensions individually with matching authorization and test installation on a registered device.
2. Persistent workspace library, icons, localized metadata and per-extension ID mapping; matching profiles and multiple identities.
3. Capability diff/confirmation and officially supported capabilities only; App Groups/associated services must respect the user's actual entitlements.
4. Supported install handoff, task progress, share integration and shortcuts.
5. Basic sandbox-local file manager and safe archive handling.
6. Do not implement bypassing iOS trust, DRM removal, arbitrary injection, or access to other apps' protected data.
