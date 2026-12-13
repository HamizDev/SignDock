import SwiftUI
import UniformTypeIdentifiers

struct CertificatesView: View {
    @ObservedObject var store: CertificateStore
    var credentials: TeamCredentials?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var importSource: CertificateImportSource?
    @State private var pickedFile: CertificateImportFile?
    @State private var reading = false
    @State private var importedProfileID: String?
    @State private var pendingIdentity: IdentityImport?
    @State private var errorMessage = ""
    @State private var showingError = false

    private struct IdentityImport: Identifiable {
        let id = UUID()
        let bytes: Data
        var profiles: [Data] = []
    }

    var body: some View {
        List {
            if !store.isAvailable {
                Section {
                    Label(certificateText("证书库暂不可用", "Certificate vault unavailable"), systemImage: "lock.fill")
                    Text(store.message).font(.footnote).foregroundStyle(.secondary)
                    Button(certificateText("重新载入", "Reload vault")) { store.reload() }
                        .dockActionStyle()
                        .accessibilityIdentifier("certificates.reload")
                }
            }
            Section {
                DockGlassGroup(spacing: 12) {
                    VStack(spacing: 12) {
                        Button { importSource = .identity } label: {
                            Label(certificateText("导入 P12 证书", "Import P12 identity"), systemImage: "person.badge.key.fill")
                                .frame(maxWidth: .infinity)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .dockActionStyle(.primary)
                        .accessibilityIdentifier("certificates.import-identity")
                        Button { importSource = .profile } label: {
                            Label(certificateText("导入描述文件", "Import provisioning profile"), systemImage: "doc.badge.plus")
                                .frame(maxWidth: .infinity)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .dockActionStyle()
                        .accessibilityIdentifier("certificates.import-profile")
                    }
                }
                Button { importSource = .folder } label: {
                    Label(certificateText("从文件夹导入", "Import from folder"), systemImage: "folder")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("certificates.import-folder")
                if reading { ProgressView(certificateText("正在读取文件…", "Reading file…")) }
            } footer: {
                Text(certificateText("也可选择证书 ZIP。文件置灰时，从它所在的文件夹导入。",
                    "Certificate ZIPs are supported. If a file is dimmed, import it from its folder."))
            }
            .disabled(!store.isAvailable || reading)

            Section(certificateText("签名证书", "Signing identities")) {
                if store.identities.isEmpty {
                    ContentUnavailableView(certificateText("添加你的证书", "Add your signing identity"),
                        systemImage: "person.badge.key.fill",
                        description: Text(certificateText("导入 .p12 后，可选择仅本次使用或保存在设备钥匙串。", "Import a .p12 for this session, or save it in this device's Keychain.")))
                }
                ForEach(store.identities) { certificate in
                    NavigationLink {
                        CertificateDetailView(store: store, identityID: certificate.id, credentials: credentials)
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: certificate.id == store.selectedIdentityID ? "checkmark.seal.fill" : "seal")
                                .foregroundStyle(certificate.id == store.selectedIdentityID ? Color.accentColor : Color.secondary)
                                .font(.title2)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(certificate.name)
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let expiration = certificate.dates?.notAfter {
                                    Text(certificateText("到期：", "Expires: ") + expiration.formatted(date: .abbreviated, time: .omitted))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Text(certificateText(certificate.retainsPrivateKey ? "已保存私钥" : "未保存私钥",
                                                     certificate.retainsPrivateKey ? "Private key saved" : "Private key not saved"))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("certificates.identity")
                    .accessibilityValue(certificate.id == store.selectedIdentityID
                        ? certificateText("默认签名证书", "Default signing identity") : "")
                }
            }
            Section(certificateText("描述文件", "Provisioning profiles")) {
                if store.profiles.isEmpty {
                    Text(certificateText("主应用及每个扩展都可以选择各自的描述文件。", "Choose a provisioning profile for the app and for each extension."))
                        .foregroundStyle(.secondary)
                }
                ForEach(store.profiles) { profile in
                    NavigationLink {
                        CertificateProfileDetailView(store: store, profileID: profile.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(profile.name).fixedSize(horizontal: false, vertical: true)
                            Text(profile.applicationID).font(.caption.monospaced()).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(profile.expiry, style: .date).font(.caption2)
                                .foregroundStyle(profile.expiry > Date() ? Color.secondary : Color.red)
                        }
                    }
                }
            }
            Section {
                Text(certificateText("P12、密码和描述文件仅保存在此设备的钥匙串。未选择保存的私钥会在退出进程后释放。", "P12 files, passwords, and profiles stay in this device's Keychain. Unsaved private keys are released when the app process exits."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(certificateText("证书", "Certificates"))
        .accessibilityIdentifier("screen.certificates")
        .sheet(item: $importSource, onDismiss: readSelection) { source in
            if source == .folder {
                CertificateFolderBrowser { file in
                    pickedFile = file
                    importSource = nil
                }
                .dockSheetPresentation()
            } else {
                CertificateDocumentPicker(source: source) { url in
                    pickedFile = url.map { CertificateImportFile(url: $0, folder: nil) }
                    importSource = nil
                }
            }
        }
        .sheet(item: $pendingIdentity) { input in
            CertificateImportView(store: store, p12: input.bytes, profiles: input.profiles)
                .dockSheetPresentation()
        }
        .navigationDestination(item: $importedProfileID) { id in
            CertificateProfileDetailView(store: store, profileID: id)
        }
        .alert(certificateText("无法导入", "Import failed"), isPresented: $showingError) {
            Button(certificateText("好", "OK"), role: .cancel) {}
        } message: { Text(errorMessage) }
    }

    // Wait for the picker to finish dismissing before presenting the password form.
    private func readSelection() {
        guard let file = pickedFile else { return }
        pickedFile = nil
        reading = true
        Task {
            defer { reading = false }
            do {
                let input = try await Task.detached(priority: .userInitiated) { try file.read() }.value
                switch input.kind {
                case .identity: pendingIdentity = IdentityImport(bytes: input.bytes)
                case .profile: importedProfileID = try store.importProfile(input.bytes)
                case .archive:
                    let bytes = input.bytes
                    let archive = try await Task.detached(priority: .userInitiated) { try CertificateBundle(data: bytes) }.value
                    if let p12 = archive.p12 { pendingIdentity = IdentityImport(bytes: p12, profiles: archive.profiles) }
                    else { try store.importProfiles(archive.profiles) }
                }
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
            }
        }
    }
}

private struct CertificateImportView: View {
    @ObservedObject var store: CertificateStore
    let p12: Data
    let profiles: [Data]
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var password = ""
    @State private var retain = false
    @State private var error = ""

    var body: some View {
        NavigationStack {
            Form {
                Section(certificateText("导入身份", "Import identity")) {
                    TextField(certificateText("备注名称（可选）", "Name (optional)"), text: $name)
                    SecureField(certificateText("P12 密码", "P12 password"), text: $password)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Toggle(certificateText("保存在此设备钥匙串", "Save in this device's Keychain"), isOn: $retain)
                    if !profiles.isEmpty { Text("同时导入 ZIP 中的 \(profiles.count) 份描述文件").font(.footnote) }
                }
                Section {
                    Text(certificateText("关闭保存后，本次仍可签名；重新打开 App 可能需要再次导入 P12 和密码。", "With saving disabled, you can sign during this session. You may need to import the P12 and password again after reopening the app."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle(certificateText("导入证书", "Import certificate"))
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("screen.certificate-import")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(certificateText("取消", "Cancel")) { password = ""; dismiss() }
                        .accessibilityIdentifier("certificate-import.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(certificateText("导入", "Import")) {
                        do {
                            try store.importIdentity(p12: p12, password: password, name: name, retain: retain, profiles: profiles)
                            password = ""
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                    .disabled(!store.isAvailable)
                    .accessibilityIdentifier("certificate-import.confirm")
                }
            }
        }
        .onDisappear { password = "" }
    }
}

private struct CertificateDetailView: View {
    @ObservedObject var store: CertificateStore
    let identityID: String
    var credentials: TeamCredentials?
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var proposedName = ""
    @State private var deleting = false
    @State private var forgetting = false
    @State private var error = ""

    private var certificate: StoredCertificate? { store.identities.first { $0.id == identityID } }

    var body: some View {
        Form {
            if let certificate {
                Section(certificateText("签名身份", "Signing identity")) {
                    Text(certificate.name).font(.headline).fixedSize(horizontal: false, vertical: true)
                    DockDetailValue(title: certificateText("SHA-256 指纹", "SHA-256 fingerprint"),
                                    value: certificate.id, monospaced: true)
                    if let dates = certificate.dates {
                        DockDetailValue(title: certificateText("生效时间", "Valid from"), value: dates.notBefore.formatted(date: .abbreviated, time: .omitted))
                        DockDetailValue(title: certificateText("到期时间", "Expires"), value: dates.notAfter.formatted(date: .abbreviated, time: .omitted))
                    }
                    if store.selectedIdentityID == identityID {
                        Label(certificateText("默认签名证书", "Default signing identity"), systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.tint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    DockGlassGroup(spacing: 12) {
                        VStack(spacing: 12) {
                            if store.selectedIdentityID != identityID {
                                Button { perform { try store.selectIdentity(identityID) } } label: {
                                    Label(certificateText("设为默认", "Set as default"), systemImage: "checkmark.circle")
                                        .frame(maxWidth: .infinity)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .dockActionStyle(.primary)
                                .accessibilityIdentifier("certificate.make-default")
                            }
                            Button { proposedName = certificate.name; renaming = true } label: {
                                Label(certificateText("修改备注名称", "Rename"), systemImage: "pencil")
                                    .frame(maxWidth: .infinity)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .dockActionStyle()
                            .accessibilityIdentifier("certificate.rename")
                        }
                    }
                }
                CertificateCapabilityLinks(certificate: certificate, profiles: store.profiles)
                Section(certificateText("私钥", "Private key")) {
                    Text(keyStatus(certificate)).fixedSize(horizontal: false, vertical: true)
                    if store.hasMaterial(identityID: identityID) {
                        NavigationLink {
                            CertificateExportView(store: store, identityID: identityID)
                        } label: {
                            Label(certificateText("导出加密 P12", "Export encrypted P12"), systemImage: "square.and.arrow.up")
                        }
                        Button(role: .destructive) { forgetting = true } label: {
                            Label(certificateText("移除此设备上的私钥", "Remove private key from this device"), systemImage: "minus.circle")
                                .frame(maxWidth: .infinity)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .dockActionStyle()
                        .accessibilityIdentifier("certificate.remove-private-key")
                        .confirmationDialog(certificateText("移除已保存及本次会话的私钥？", "Remove the saved and current-session private key?"), isPresented: $forgetting, titleVisibility: .visible) {
                            Button(certificateText("移除私钥", "Remove private key"), role: .destructive) { perform { try store.forgetPrivateKey(identityID) } }
                        }
                    }
                }
                Section(certificateText("证书状态", "Certificate status")) {
                    if let check = certificate.check {
                        DockDetailValue(title: certificateText("撤销校验", "Revocation check"), value: trustText(check.trust))
                        DockDetailValue(title: certificateText("当前 Apple 团队", "Current Apple team"), value: accountText(check.account))
                        DockDetailValue(title: certificateText("检测时间", "Checked"), value: check.checkedAt.formatted(date: .abbreviated, time: .shortened))
                    } else {
                        Text(certificateText("尚未检测", "Not checked yet")).foregroundStyle(.secondary)
                    }
                    Button {
                        Task { await store.checkStatus(identityID: identityID, credentials: credentials) }
                    } label: {
                        HStack(spacing: 8) {
                            Label(certificateText("检测撤销状态", "Check revocation status"), systemImage: "checkmark.shield")
                                .fixedSize(horizontal: false, vertical: true)
                            if store.checkingIDs.contains(identityID) { ProgressView() }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .dockActionStyle()
                    .disabled(store.checkingIDs.contains(identityID))
                    .accessibilityIdentifier("certificate.check-status")
                    Text(certificateText("通过系统信任服务查询 OCSP / CRL。网络失败、证书链不完整或当前团队中未找到，都不会被当作“已吊销”。结果仅代表检测时刻。", "Uses system trust services with OCSP / CRL. Network failures, incomplete chains, and absence from the current team are never treated as revocation. Results apply to the time checked."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Button(role: .destructive) { deleting = true } label: {
                        Label(certificateText("删除此证书", "Delete certificate"), systemImage: "trash")
                            .frame(maxWidth: .infinity)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .dockActionStyle()
                    .accessibilityIdentifier("certificate.delete")
                    .confirmationDialog(certificateText("从 SignDock 删除此证书及其私钥？", "Delete this identity and its private key from SignDock?"), isPresented: $deleting, titleVisibility: .visible) {
                        Button(certificateText("删除", "Delete"), role: .destructive) { perform { try store.removeIdentity(identityID); dismiss() } }
                    }
                }
            }
            if !store.message.isEmpty { Section { Text(store.message).foregroundStyle(.secondary) } }
            if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle(certificateText("证书详情", "Certificate details"))
        .accessibilityIdentifier("screen.certificate-details")
        .alert(certificateText("修改名称", "Rename certificate"), isPresented: $renaming) {
            TextField(certificateText("名称", "Name"), text: $proposedName)
            Button(certificateText("保存", "Save")) { perform { try store.renameIdentity(identityID, name: proposedName) } }
            Button(certificateText("取消", "Cancel"), role: .cancel) {}
        }
    }

    private func perform(_ action: () throws -> Void) { do { try action(); error = "" } catch { self.error = error.localizedDescription } }
    private func keyStatus(_ certificate: StoredCertificate) -> String {
        if certificate.retainsPrivateKey { return certificateText("已保存在设备钥匙串，不随 iCloud 同步。", "Saved in this device's Keychain, without iCloud sync.") }
        if store.hasMaterial(identityID: identityID) { return certificateText("仅本次会话可用。", "Available for this session only.") }
        return certificateText("尚无私钥，签名前请重新导入对应 P12。", "No private key is available. Reimport its P12 before signing.")
    }
    private func trustText(_ state: CertificateTrustState) -> String {
        switch state {
        case .unchecked: return certificateText("尚未检测", "Not checked")
        case .good: return certificateText("校验通过", "Check passed")
        case .revoked: return certificateText("证书链已吊销", "Certificate chain revoked")
        case .expired: return certificateText("已过期", "Expired")
        case .notYetValid: return certificateText("尚未生效", "Not yet valid")
        case .unknown: return certificateText("无法确认", "Could not confirm")
        }
    }
    private func accountText(_ state: CertificateAccountState) -> String {
        switch state {
        case .notChecked: return certificateText("未配置 API Key", "API key not configured")
        case .present: return certificateText("已找到匹配证书", "Matching certificate found")
        case .inactive: return certificateText("记录未启用", "Record is inactive")
        case .absent: return certificateText("此团队中未找到", "Not found in this team")
        case .unavailable: return certificateText("暂时无法查询", "Query unavailable")
        }
    }
}

private struct CertificateProfileDetailView: View {
    @ObservedObject var store: CertificateStore
    let profileID: String
    @Environment(\.dismiss) private var dismiss
    @State private var deleting = false
    @State private var exporting = false
    @State private var error = ""

    private var profile: StoredProfile? { store.profiles.first { $0.id == profileID } }

    var body: some View {
        Form {
            if let profile {
                Section {
                    NavigationLink {
                        CertificateCapabilitiesView(profile: profile)
                    } label: {
                        Label(certificateText("签名能力", "Signing capabilities"), systemImage: "checklist")
                    }
                    .accessibilityIdentifier("profile.capabilities")
                }
                Section(certificateText("描述文件", "Provisioning profile")) {
                    Text(profile.name).font(.headline).fixedSize(horizontal: false, vertical: true)
                    DockDetailValue(title: certificateText("应用标识", "Application identifier"), value: profile.applicationID, monospaced: true)
                    DockDetailValue(title: "UUID", value: profile.id, monospaced: true)
                    DockDetailValue(title: certificateText("团队", "Team"), value: profile.teamIDs.joined(separator: ", "), monospaced: true)
                    DockDetailValue(title: certificateText("到期时间", "Expires"), value: profile.expiry.formatted(date: .abbreviated, time: .omitted))
                    DockDetailValue(title: certificateText("已登记设备数", "Registered devices"), value: String(profile.deviceCount))
                }
                Section(certificateText("关联证书", "Associated identities")) {
                    let metadata = try? ProfileMetadata(profile.data)
                    let matching = store.identities.filter { metadata?.certificates.contains($0.certificateDER) == true }
                    if matching.isEmpty { Text(certificateText("尚未导入匹配证书", "No matching identity imported")) }
                    ForEach(matching) { Text($0.name) }
                }
                Section {
                    DockGlassGroup(spacing: 12) {
                        VStack(spacing: 12) {
                            Button { exporting = true } label: {
                                Label(certificateText("导出描述文件", "Export profile"), systemImage: "square.and.arrow.up")
                                    .frame(maxWidth: .infinity)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .dockActionStyle(.primary)
                            .accessibilityIdentifier("profile.export")
                            Button(role: .destructive) { deleting = true } label: {
                                Label(certificateText("删除描述文件", "Delete profile"), systemImage: "trash")
                                    .frame(maxWidth: .infinity)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .dockActionStyle()
                            .accessibilityIdentifier("profile.delete")
                            .confirmationDialog(certificateText("从 SignDock 删除此描述文件？", "Delete this profile from SignDock?"), isPresented: $deleting, titleVisibility: .visible) {
                                Button(certificateText("删除", "Delete"), role: .destructive) {
                                    do { try store.removeProfile(profileID); dismiss() } catch { self.error = error.localizedDescription }
                                }
                            }
                        }
                    }
                }
                Section {
                    Text(certificateText("这里显示文件元数据；签名时会再次验证组件、证书和授权。最终安装授权由 iOS 检查。", "This is a metadata preview. Signing rechecks the components, identity, and entitlements. iOS makes the final installation authorization decision."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle(certificateText("描述文件详情", "Profile details"))
        .accessibilityIdentifier("screen.profile-details")
        .fileExporter(isPresented: $exporting, document: CertificateProfileDocument(data: profile?.data ?? Data()),
                      contentType: .data, defaultFilename: "SignDock-Profile.mobileprovision") { result in
            if case .failure(let error) = result { self.error = error.localizedDescription }
        }
    }
}

private struct CertificateProfileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
