import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceView: View {
    @ObservedObject var model: DockModel
    @Binding var selection: Int
    @State private var workspace: URL?
    @State private var original: URL?
    @State private var info: IPAInfo?
    @State private var output: URL?
    @State private var importing = false
    @State private var busy = false
    @State private var message = ""
    @State private var name = ""
    @State private var bundle = ""
    @State private var version = ""
    @State private var build = ""

    var body: some View {
        Form {
            Section("IPA workspace") {
                Button { importing = true } label: { Label("Import IPA", systemImage: "square.and.arrow.down") }
                if let info {
                    LabeledContent("Original file", value: info.filename)
                    LabeledContent("Archive size", value: ByteCountFormatter.string(fromByteCount: info.size, countStyle: .file))
                    LabeledContent("Original Bundle ID", value: info.bundle)
                    LabeledContent("Minimum OS", value: info.minimumOS)
                    DisclosureGroup("Embedded components") {
                        ForEach(info.components) { item in
                            Text(item.bundle).font(.caption.monospaced())
                        }
                    }
                }
                Text("Files remain on this device. The source IPA is never modified.").font(.caption).foregroundStyle(.secondary)
            }
            if info != nil {
                Section("App metadata") {
                    TextField("Display name", text: $name)
                    TextField("Bundle ID", text: $bundle).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Version", text: $version).textInputAutocapitalization(.never)
                    TextField("Build number", text: $build).textInputAutocapitalization(.never)
                    if let info, bundle != info.bundle {
                        Text("Component IDs under the original prefix will be updated. Localized display names and other embedded identifiers may need additional editing.").font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Use Bundle ID for automatic provisioning") {
                        model.bundle = bundle.trimmingCharacters(in: .whitespacesAndNewlines)
                        model.plan = nil
                        selection = 3
                    }.disabled(!IPAEditor.validBundle(bundle.trimmingCharacters(in: .whitespacesAndNewlines)) || model.busy)
                }
                Section("Manual signing preflight") {
                    if let cert = model.localCert {
                        Label(cert.name, systemImage: "key")
                    } else { Text("Import a P12 in Account.") }
                    if let profile = model.importedProfile {
                        LabeledContent("Profile", value: profile.name)
                        if let cert = model.localCert {
                            let match = profile.allows(bundle: bundle.trimmingCharacters(in: .whitespacesAndNewlines), certificate: cert.data)
                            Label(match ? "Main app metadata matches" : "Profile mismatch or expired", systemImage: match ? "checkmark.circle" : "exclamationmark.triangle")
                                .foregroundStyle(match ? Color.green : Color.orange)
                        }
                    } else { Text("Import a profile in Resources.") }
                    Text("Metadata check only; no CMS signature, device authorization, extension entitlements or installability verification.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Export") {
                    Button("Create edited IPA") { edit() }.disabled(busy)
                    if let output {
                        ShareLink(item: output) { Label("Share edited IPA", systemImage: "square.and.arrow.up") }
                    }
                    Text("Edited packages REQUIRE re-signing. This version does not sign or install apps. Existing signatures and profiles are not updated.").font(.caption).foregroundStyle(.orange)
                    Button("Clear local workspace", role: .destructive) { clear() }
                }
            }
            if busy { ProgressView("Processing IPA…") }
            if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.secondary) }
        }
        .navigationTitle("Apps")
        .disabled(busy)
        .onChange(of: name) { _ in invalidateOutput() }
        .onChange(of: bundle) { _ in invalidateOutput() }
        .onChange(of: version) { _ in invalidateOutput() }
        .onChange(of: build) { _ in invalidateOutput() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data], allowsMultipleSelection: false) { result in
            do {
                guard let url = try result.get().first else { return }
                load(url)
            } catch { message = error.localizedDescription }
        }
    }

    private func invalidateOutput() { output = nil }

    private func clear() {
        if let workspace { try? FileManager.default.removeItem(at: workspace) }
        workspace = nil; original = nil; info = nil; output = nil
        message = ""
    }

    private func load(_ url: URL) {
        busy = true
        message = ""
        Task {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SignDock-" + UUID().uuidString, isDirectory: true)
            do {
                let (local, metadata) = try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
                    return try IPAEditor.importIPA(url, into: directory)
                }.value
                clear()
                workspace = directory; original = local; info = metadata
                name = metadata.name; bundle = metadata.bundle
                version = metadata.version; build = metadata.build
                message = "IPA imported."
            } catch {
                try? FileManager.default.removeItem(at: directory)
                message = error.localizedDescription
            }
            busy = false
        }
    }

    private func edit() {
        guard let workspace, let original else { return }
        let target = workspace.appendingPathComponent("Requires-Resigning-" + UUID().uuidString.prefix(8) + ".ipa")
        let b = bundle.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = name, v = version, k = build
        busy = true; output = nil; message = ""
        Task {
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try IPAEditor.edit(original, output: target, bundle: b, name: n, version: v, build: k)
                }.value
                output = target
                message = "Edited archive verified. Re-sign before installing."
            } catch { message = error.localizedDescription }
            busy = false
        }
    }
}
