import SwiftUI
import UniformTypeIdentifiers

private enum ImportKind { case p8, p12, profile }

struct ProfileDocument: FileDocument {
    static let readableContentTypes: [UTType] = [UTType(filenameExtension: "mobileprovision") ?? .data]
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw DockError.invalid("Missing file.") }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct DockView: View {
    @ObservedObject var model: DockModel
    @State private var importKind: ImportKind = .p8
    @State private var importing = false
    @State private var selection = 0
    @State private var retainIdentity = false
    @State private var exporting = false
    @State private var document: ProfileDocument?
    @State private var pem = ""
    @State private var keyID = ""
    @State private var issuerID = ""
    @State private var p12: Data?
    @State private var password = ""
    @State private var confirming = false
    @State private var localError = ""

    var body: some View {
        TabView(selection: $selection) {
            NavigationStack { WorkspaceView(model: model, selection: $selection) }
                .tabItem { Label("Apps", systemImage: "square.stack") }.tag(0)
            NavigationStack { account }
                .tabItem { Label("Account", systemImage: "person.crop.circle") }.tag(1)
            NavigationStack { resources }
                .tabItem { Label("Resources", systemImage: "rectangle.stack") }.tag(2)
            NavigationStack { provisioning }
                .tabItem { Label("Profiles", systemImage: "checkmark.seal") }.tag(3)
            NavigationStack { diagnostics }
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag(4)
        }
        .tint(.indigo)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
            do {
                guard let url = try result.get().first else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0, size <= 8_000_000 else { throw DockError.invalid("Unsupported file size.") }
                let data = try Data(contentsOf: url)
                guard data.count <= 8_000_000 else { throw DockError.invalid("Unsupported file size.") }
                switch importKind {
                case .p8:
                    guard let text = String(data: data, encoding: .utf8) else { throw DockError.invalid("Invalid P8 file.") }
                    pem = text
                    let basename = url.deletingPathExtension().lastPathComponent
                    if basename.hasPrefix("AuthKey_") { keyID = String(basename.dropFirst(8)) }
                case .p12: p12 = data; password = ""
                case .profile: model.importProfile(data)
                }
            } catch { localError = error.localizedDescription }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: UTType(filenameExtension: "mobileprovision") ?? .data, defaultFilename: "SignDock.mobileprovision") { result in
            if case .failure(let error) = result { localError = error.localizedDescription }
            document = nil
        }
        .alert("SignDock", isPresented: Binding(get: { !localError.isEmpty }, set: { if !$0 { localError = "" } })) {
            Button("OK", role: .cancel) { localError = "" }
        } message: { Text(localError) }
    }

    private func choose(_ kind: ImportKind) {
        importKind = kind
        importing = true
    }

    private var status: some View {
        Section {
            if model.busy { ProgressView("Working with Apple…") }
            if !model.message.isEmpty { Text(model.message).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private var account: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.seal.fill").font(.system(size: 40)).foregroundStyle(.indigo)
                    VStack(alignment: .leading) {
                        Text("SignDock").font(.title2.bold())
                        Text("Provisioning workspace").font(.subheadline).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 8)
            }
            Section("Team API key") {
                Label(model.credentials == nil ? "Not configured" : "Saved in Keychain", systemImage: model.credentials == nil ? "key" : "checkmark.circle")
                TextField("Key ID", text: $keyID).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Issuer ID", text: $issuerID).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button { choose(.p8) } label: { Label(pem.isEmpty ? "Import .p8" : "P8 selected", systemImage: "doc.badge.plus") }
                Button("Save team credentials") {
                    model.saveCredentials(.init(keyID: keyID.trimmingCharacters(in: .whitespacesAndNewlines), issuerID: issuerID.trimmingCharacters(in: .whitespacesAndNewlines), pem: pem))
                    if model.credentials != nil { pem = ""; keyID = ""; issuerID = "" }
                }.disabled(pem.isEmpty || keyID.isEmpty || issuerID.isEmpty || model.busy)
                Button("Test connection") { Task { await model.refresh() } }.disabled(model.credentials == nil || model.busy)
                Link("Manage team API keys", destination: URL(string: "https://appstoreconnect.apple.com/access/integrations/api")!)
                if model.credentials != nil {
                    Button("Forget local API key", role: .destructive) { model.forgetCredentials() }.disabled(model.busy)
                }
            }
            Section("Signing identity") {
                if let cert = model.localCert {
                    Label(cert.name, systemImage: "checkmark.circle")
                    Text("SHA-256: " + cert.data.fingerprint.prefix(16) + "…").font(.caption.monospaced())
                }
                Button { choose(.p12) } label: { Label(p12 == nil ? "Import existing .p12" : "P12 selected", systemImage: "key.viewfinder") }
                if let p12 {
                    SecureField("P12 password", text: $password)
                    Toggle("Keep P12 and password on this device", isOn: $retainIdentity)
                    Button("Inspect and match certificate") {
                        model.importCertificate(p12, password: password, retain: retainIdentity)
                        self.p12 = nil
                        password = ""
                    }
                }
                if model.retainedIdentity {
                    Label("P12 retained in Keychain", systemImage: "lock.shield")
                    Button("Forget saved P12", role: .destructive) { model.forgetManualIdentity() }
                }
                Text("P12 retention is optional, device-only and not synced. Keep your original credentials.").font(.caption).foregroundStyle(.secondary)
            }
            status
        }
        .navigationTitle("Account")
        .disabled(model.busy)
    }

    private var resources: some View {
        Form {
            Section("Existing profile") {
                Button { choose(.profile) } label: { Label("Import .mobileprovision", systemImage: "doc.badge.plus") }
                if let p = model.importedProfile {
                    Text(p.name).font(.headline)
                    Text(p.applicationID).font(.caption.monospaced())
                    LabeledContent("Expires", value: p.expiration.formatted(date: .abbreviated, time: .omitted))
                    LabeledContent("Registered devices", value: String(p.devices.count))
                    LabeledContent("Entitlements", value: String(p.entitlementKeys.count))
                    DisclosureGroup("Entitlement keys") {
                        ForEach(p.entitlementKeys, id: \.self) { Text($0).font(.caption.monospaced()) }
                    }
                }
                if let data = model.importedProfileData {
                    Button { document = ProfileDocument(data: data); exporting = true } label: {
                        Label("Export imported profile", systemImage: "square.and.arrow.up")
                    }
                    Button("Remove imported profile", role: .destructive) { model.forgetImportedProfile() }
                }
                Text("Imported profile information is a metadata preview, not a verification of its CMS signature.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Apple resources") {
                Button("Refresh certificates and devices") { Task { await model.refresh() } }
                    .disabled(model.credentials == nil || model.busy)
                if let cert = model.remoteCert {
                    Label("Exact certificate match", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    Text(cert.title)
                    if let expiry = cert.expiry { LabeledContent("Expires", value: expiry.formatted(date: .abbreviated, time: .omitted)) }
                    LabeledContent("Profile type", value: (try? ProvisionKind.from(certificate: cert).title) ?? "Unsupported")
                } else {
                    Text("No verified certificate match yet.").foregroundStyle(.secondary)
                }
                if !model.devices.isEmpty {
                    Picker("Target device", selection: $model.selectedDevice) {
                        Text("Select a device").tag("")
                        ForEach(model.devices) { d in
                            Text(d.title + " · " + String((d.attributes.udid ?? "").suffix(4))).tag(d.id)
                        }
                    }.onChange(of: model.selectedDevice) { _ in model.plan = nil }
                }
            }
            status
        }
        .navigationTitle("Resources")
        .disabled(model.busy)
    }

    private var provisioning: some View {
        Form {
            Section("Target") {
                TextField("com.example.app", text: $model.bundle)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: model.bundle) { _ in model.plan = nil }
                Button("Preview provisioning") { Task { await model.preview() } }
                    .disabled(model.busy || model.remoteCert == nil || model.selectedDevice.isEmpty || model.bundle.isEmpty)
                Text("Only explicit IDs. No resources are created until you approve. Capabilities are not changed in this version.").font(.caption).foregroundStyle(.secondary)
            }
            if let p = model.plan {
                Section("Review") {
                    LabeledContent("Bundle ID", value: p.bundle)
                    LabeledContent("Certificate", value: p.certificate.title)
                    LabeledContent("Device", value: p.device.title)
                    LabeledContent("Profile", value: p.kind.title)
                    Text(p.summary)
                    Button(p.reusable == nil ? "Approve and create" : "Reuse profile") { confirming = true }
                        .buttonStyle(.borderedProminent).disabled(model.busy)
                }
            }
            if let r = model.result, let data = model.resultData {
                Section("Last validated profile") {
                    Text(r.name).font(.headline)
                    Text(r.applicationID).font(.caption.monospaced())
                    LabeledContent("Expires", value: r.expiration.formatted(date: .abbreviated, time: .omitted))
                    Button { document = ProfileDocument(data: data); exporting = true } label: {
                        Label("Export mobileprovision", systemImage: "square.and.arrow.up")
                    }
                    Button("Remove cached profile", role: .destructive) { model.clearLastProfile() }
                }
            }
            status
        }
        .navigationTitle("Profiles")
        .disabled(model.busy)
        .confirmationDialog("Approve Apple resource changes?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Continue") { Task { await model.apply() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(model.plan?.summary ?? "") }
    }

    private var diagnostics: some View {
        Form {
            Section("Version") {
                LabeledContent("SignDock", value: "0.0.2 (2)")
                Text("IPA editor and provisioning preview · Re-signing and installation are not implemented.").foregroundStyle(.secondary)
            }
            Section("Privacy") {
                Label("Device-only Keychain", systemImage: "lock.shield")
                Label("Official Apple API only", systemImage: "network")
                Text("No automatic deletion, revocation or capability changes. P12 retention is opt-in and device-only.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Session activity") {
                if model.logs.isEmpty { Text("No activity yet.").foregroundStyle(.secondary) }
                ForEach(Array(model.logs.enumerated()), id: \.offset) { item in
                    Text(item.element).font(.footnote)
                }
            }
        }
        .navigationTitle("Settings")
    }
}
