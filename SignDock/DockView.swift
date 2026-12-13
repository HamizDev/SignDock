import SwiftUI
import UniformTypeIdentifiers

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
    @ObservedObject var state: SignDockState
    @ObservedObject private var model: DockModel
    @ObservedObject private var certificates: CertificateStore
    @State private var importingKey = false
    @State private var pem = ""
    @State private var keyID = ""
    @State private var issuerID = ""
    @State private var localError = ""
    @State private var confirming = false
    @State private var exporting = false
    @State private var document: ProfileDocument?
    @AppStorage("liveSigningProgress") private var liveActivities = true
    @AppStorage("appearance.accent") private var accent = DockAccent.indigo

    init(state: SignDockState) {
        self.state = state
        self.model = state.provisioning
        self.certificates = state.certificates
    }

    var body: some View {
        navigation
        .tint(accent.color)
        .sheet(isPresented: $state.showProvisioning) {
            NavigationStack {
                provisioning
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button { state.showProvisioning = false } label: { Label("关闭", systemImage: "xmark") }
                                .labelStyle(.iconOnly)
                        }
                    }
            }
            .dockSheetPresentation()
        }
        .onChange(of: certificates.selectedIdentityID) { state.syncIdentity() }
        .onChange(of: model.result?.uuid) { saveGeneratedProfile() }
        .task { state.syncIdentity(); saveGeneratedProfile() }
        .fileImporter(isPresented: $importingKey, allowedContentTypes: [.data]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0, size <= 16_384 else { throw DockError.invalid("P8 文件大小无效。") }
                let data = try Data(contentsOf: url)
                guard data.count <= 16_384, let text = String(data: data, encoding: .utf8) else { throw DockError.invalid("P8 文件无效。") }
                pem = text
                let basename = url.deletingPathExtension().lastPathComponent
                if basename.hasPrefix("AuthKey_") { keyID = String(basename.dropFirst(8)) }
            } catch { localError = error.localizedDescription }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: UTType(filenameExtension: "mobileprovision") ?? .data,
                      defaultFilename: "SignDock.mobileprovision") { result in
            if case .failure(let error) = result { localError = error.localizedDescription }
            document = nil
        }
        .alert("SignDock", isPresented: Binding(get: { !localError.isEmpty }, set: { if !$0 { localError = "" } })) {
            Button("好", role: .cancel) { localError = "" }
        } message: { Text(localError) }
    }

    @available(iOS 18.0, *)
    private var sourcesRole: TabRole? {
        if #available(iOS 27.0, *) { return .prominent }
        // On iOS 26 phones the source catalog can use the detached search slot.
        // Search stays inside a source's app list, never on the root TabView.
        if #available(iOS 26.0, *), UIDevice.current.userInterfaceIdiom == .phone { return .search }
        return nil
    }

    @ViewBuilder
    private var navigation: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $state.selection) {
                Tab("工作区", systemImage: "signature", value: DockTab.workspace) { workspacePage }
                Tab("文件", systemImage: "folder", value: DockTab.files) { filesPage }
                Tab("证书", systemImage: "checkmark.seal", value: DockTab.certificates) { certificatesPage }
                Tab("设置", systemImage: "gearshape", value: DockTab.settings) { settingsPage }
                Tab("软件源", systemImage: "square.stack.3d.up", value: DockTab.sources, role: sourcesRole) { sourcesPage }
            }
            .tabViewStyle(.sidebarAdaptable)
        } else {
            TabView(selection: $state.selection) {
                workspacePage.tabItem { Label("工作区", systemImage: "signature") }.tag(DockTab.workspace)
                filesPage.tabItem { Label("文件", systemImage: "folder") }.tag(DockTab.files)
                certificatesPage.tabItem { Label("证书", systemImage: "checkmark.seal") }.tag(DockTab.certificates)
                settingsPage.tabItem { Label("设置", systemImage: "gearshape") }.tag(DockTab.settings)
                sourcesPage.tabItem { Label("软件源", systemImage: "square.stack.3d.up") }.tag(DockTab.sources)
            }
        }
    }

    private var workspacePage: some View {
        NavigationStack {
            WorkspaceView(workspace: state.workspace, certificates: certificates, library: state.library,
                          account: model, onProvision: state.provision)
        }
    }

    private var filesPage: some View {
        NavigationStack {
            IPAFileManagerView(store: state.library,
                onOpen: { url in Task { await state.open(url) } },
                onImportPackage: { url in Task { await state.open(url, importing: true) } },
                onImportPlugin: { url in
                    state.selection = .workspace
                    Task { await state.workspace.importPlugin(url) }
                })
        }
    }

    private var certificatesPage: some View {
        NavigationStack {
            CertificatesView(store: certificates, credentials: model.credentials)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink { developerCenter } label: {
                            Label("开发者管理", systemImage: "person.crop.rectangle")
                                .labelStyle(.iconOnly)
                        }
                        .accessibilityIdentifier("certificates.developer-center")
                    }
                }
        }
    }

    private var sourcesPage: some View {
        NavigationStack {
            SourceManagerView(store: state.sources, library: state.library,
                onOpen: { url in Task { await state.open(url) } },
                onInstall: { url in Task { await state.openForInstall(url) } })
        }
    }

    private var settingsPage: some View { NavigationStack { settings } }

    private func saveGeneratedProfile() {
        guard let data = model.resultData, let metadata = model.result,
              !certificates.profiles.contains(where: { $0.id == metadata.uuid }) else { return }
        do { try certificates.importProfile(data) }
        catch { localError = error.localizedDescription }
    }

    private var status: some View {
        Section {
            if model.busy { ProgressView("正在连接 Apple…") }
            if !model.message.isEmpty { Text(model.message).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private var account: some View {
        Form {
            Section("App Store Connect 团队 API 密钥") {
                Label(model.credentials == nil ? "未配置" : "已保存在本机钥匙串", systemImage: "key")
                TextField("Key ID", text: $keyID).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Issuer ID", text: $issuerID).textInputAutocapitalization(.never).autocorrectionDisabled()
                DockGlassGroup {
                    VStack(alignment: .leading, spacing: 12) {
                        Button(pem.isEmpty ? "导入 .p8" : "P8 已选择") { importingKey = true }
                            .dockActionStyle(.secondary)
                        Button("保存密钥") {
                            if model.saveCredentials(.init(keyID: keyID.trimmingCharacters(in: .whitespacesAndNewlines),
                                                           issuerID: issuerID.trimmingCharacters(in: .whitespacesAndNewlines), pem: pem)) {
                                pem = ""; keyID = ""; issuerID = ""
                            }
                        }
                        .dockActionStyle(.primary)
                        .disabled(pem.isEmpty || keyID.isEmpty || issuerID.isEmpty)
                        Button("测试连接并匹配当前证书") { state.syncIdentity(); Task { await model.refresh() } }
                            .dockActionStyle(.secondary)
                            .disabled(model.credentials == nil)
                    }
                    .padding(.vertical, 4)
                }
                Link("管理团队 API 密钥", destination: URL(string: "https://appstoreconnect.apple.com/access/integrations/api")!)
                if model.credentials != nil { Button("移除本地 API 密钥", role: .destructive) { model.forgetCredentials() } }
            }
            Section {
                Text("手动签名只需要 P12 和匹配的描述文件。团队 API 密钥用于查询 Apple 账号资源、复用或申请描述文件。P12 本身不能代替 API 账号授权。")
            }.font(.footnote)
            status
        }.navigationTitle("Apple 账号").disabled(model.busy)
    }

    private var resources: some View {
        Form {
            Section("Apple 证书与设备") {
                if let selected = certificates.selectedIdentity { LabeledContent("当前本地证书", value: selected.name) }
                Button("刷新账号资源") { state.syncIdentity(); Task { await model.refresh() } }
                    .dockActionStyle(.secondary).disabled(model.credentials == nil)
                NavigationLink {
                    DeviceRegistrationView(model: model)
                } label: {
                    Label("登记设备", systemImage: "iphone.gen3")
                }.disabled(model.credentials == nil)
                if let cert = model.remoteCert {
                    Label("已精确匹配当前证书", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                    Text(cert.title)
                    if let expiry = cert.expiry { LabeledContent("到期", value: expiry.formatted(date: .abbreviated, time: .omitted)) }
                }
                if !model.devices.isEmpty {
                    Picker("目标设备", selection: $model.selectedDevice) {
                        Text("选择设备").tag("")
                        ForEach(model.devices) { Text($0.title + " · " + String(($0.attributes.udid ?? "").suffix(4))).tag($0.id) }
                    }.onChange(of: model.selectedDevice) { model.plan = nil }
                    Button("将此设备用于签名检查") {
                        state.workspace.deviceUDID = model.devices.first { $0.id == model.selectedDevice }?.attributes.udid ?? ""
                    }.dockActionStyle(.primary).disabled(model.selectedDevice.isEmpty)
                }
            }
            status
        }.navigationTitle("账号资源").disabled(model.busy)
    }

    private var provisioning: some View {
        Form {
            Section("目标组件") {
                TextField("com.example.app", text: $model.bundle).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: model.bundle) { model.plan = nil }
                NavigationLink { account } label: { Label("Apple API 账号", systemImage: "person.crop.circle") }
                Picker("签名证书", selection: Binding(get: { certificates.selectedIdentityID ?? "" }, set: { id in
                    do { try certificates.selectIdentity(id); state.syncIdentity() }
                    catch { localError = error.localizedDescription }
                })) {
                    if certificates.selectedIdentityID == nil { Text("选择证书").tag("") }
                    ForEach(certificates.identities) { Text($0.name).tag($0.id) }
                }
                Button("读取团队和设备") { state.syncIdentity(); Task { await model.refresh() } }
                    .disabled(model.credentials == nil)
                Picker("目标设备", selection: $model.selectedDevice) {
                    Text("选择设备").tag("")
                    ForEach(model.devices) { Text($0.title + " · " + String(($0.attributes.udid ?? "").suffix(4))).tag($0.id) }
                }
                .onChange(of: model.selectedDevice) { model.plan = nil }
                NavigationLink { DeviceRegistrationView(model: model) } label: {
                    Label("登记新设备", systemImage: "plus.circle")
                }.disabled(model.credentials == nil)
                Button("预览描述文件操作") { Task { await model.preview() } }
                    .dockActionStyle(.secondary)
                    .disabled(model.busy || model.remoteCert == nil || model.selectedDevice.isEmpty || model.bundle.isEmpty)
                Text("按此组件的 Bundle ID 复用或申请描述文件。申请前先核对目标、设备和证书；现有 App Groups、iCloud 等能力仍需在开发者后台正确配置。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let plan = model.plan {
                Section("操作预览") {
                    DockDetailValue(title: "Bundle ID", value: plan.bundle, monospaced: true)
                    LabeledContent("证书", value: plan.certificate.title)
                    LabeledContent("设备", value: plan.device.title)
                    LabeledContent("类型", value: plan.kind.title)
                    Text(plan.summary)
                    Button(plan.reusable == nil ? "确认并创建" : "复用描述文件") { confirming = true }
                        .dockActionStyle(.primary)
                        .confirmationDialog("执行以上 Apple 账号操作？", isPresented: $confirming, titleVisibility: .visible) {
                            Button("继续") { Task { await model.apply() } }
                            Button("取消", role: .cancel) {}
                        } message: { Text(plan.summary) }
                }
            }
            if let metadata = model.result, let data = model.resultData {
                Section("最近生成的描述文件") {
                    Text(metadata.name).font(.headline)
                    DockDetailValue(title: "App ID", value: metadata.applicationID, monospaced: true)
                    Text("已同步到本机描述文件库，可返回工作区选择。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("导出描述文件") { document = ProfileDocument(data: data); exporting = true }
                        .dockActionStyle(.primary)
                }
            }
            status
        }
        .navigationTitle("自动描述文件")
        .disabled(model.busy)
    }

    private var developerCenter: some View {
        Form {
            Section {
                NavigationLink { account } label: {
                    Label("团队 API 密钥", systemImage: "key")
                }
                LabeledContent("钥匙串", value: model.credentials == nil ? "未配置" : "已配置团队密钥")
            }
            Section("证书、设备和描述文件") {
                NavigationLink { DevelopmentCertificateView(model: model, store: certificates) } label: {
                    Label("申请 Apple Development 证书", systemImage: "checkmark.seal")
                }
                NavigationLink { resources } label: { Label("已登记设备与证书", systemImage: "iphone") }
                NavigationLink { provisioning } label: { Label("注册 App ID 并生成描述文件", systemImage: "doc.badge.gearshape") }
            }
            .disabled(model.credentials == nil)
            if !model.teamCertificates.isEmpty {
                Section("Apple 团队证书") {
                    ForEach(model.teamCertificates) { record in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(record.title).font(.headline)
                            if let type = record.attributes.certificateType { Text(type).font(.caption.monospaced()) }
                            if let expiry = record.expiry {
                                Text(expiry, style: .date).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("开发者管理")
        .accessibilityIdentifier("screen.developer-center")
    }

    private var settings: some View {
        Form {
            Section("账号与安装") {
                NavigationLink { developerCenter } label: { Label("开发者管理", systemImage: "person.crop.circle") }
                NavigationLink { provisioning } label: { Label("自动描述文件", systemImage: "doc.badge.gearshape") }
                NavigationLink { InstallSettingsView() } label: { Label("HTTPS 安装服务", systemImage: "arrow.down.app") }
                    .accessibilityIdentifier("settings.install-service")
            }
            Section("自动化与进度") {
                Toggle("锁屏与灵动岛签名进度", isOn: $liveActivities)
                Text("快捷指令中搜索 SignDock：支持打开工作区、导入 IPA、使用默认身份签名并返回 IPA 文件。签名会打开 App；iOS 可能限制后台执行时间。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                NavigationLink { DockAppearanceView() } label: { Label("外观", systemImage: "paintpalette") }
            }
            Section("关于") {
                LabeledContent("版本", value: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.1") + " (" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—") + ")")
                Text("签名身份和账号密钥保存在本机钥匙串。软件源只在添加或下载时访问；安装服务只接收你确认上传的 IPA。")
                    .font(.footnote).foregroundStyle(.secondary)
                Link("项目与第三方开源许可", destination: URL(string: "https://github.com/HamizDev/SignDock/blob/feat/0.0.1-provisioning/docs/THIRD_PARTY_NOTICES.md")!)
            }
            if !model.logs.isEmpty {
                Section("账号操作记录") { Text(model.logs.joined(separator: "\n\n")).font(.caption).textSelection(.enabled) }
            }
        }
        .accessibilityIdentifier("screen.settings")
        .navigationTitle("设置")
    }
}
