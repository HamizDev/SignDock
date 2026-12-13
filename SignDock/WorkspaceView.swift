import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

struct WorkspaceView: View {
    @ObservedObject var workspace: SigningWorkspaceModel
    @ObservedObject var certificates: CertificateStore
    @ObservedObject var library: IPALibraryStore
    @ObservedObject var account: DockModel
    let onProvision: (String) -> Void
    @State private var importing = false
    @State private var updatingProject: WorkspaceProject?
    @State private var showingLink = false
    @State private var photo: PhotosPickerItem?
    @State private var readingIcon = false
    @State private var resetEdits = false
    @State private var deletingProject: WorkspaceProject?
    @State private var installResult = false
    @State private var assessment: AssessedProfiles?
    @State private var showAutomatic = false
    @State private var automaticCompleted = false
    @State private var automaticInstall = false
    @State private var checkingProfiles = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 34)).foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("SignDock").font(.title2.bold())
                        Text("本地签名，井然有序。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 8)
            }
            Section {
                Button { importFile() } label: {
                    Label("导入 IPA", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
                }
                .dockActionStyle(.primary)
                .disabled(workspace.busy || workspace.isAutomating)
                .accessibilityIdentifier("workspace.import-ipa")
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            }
            if workspace.downloading {
                Section("下载安装包") {
                    ProgressView(value: workspace.transferProgress?.fraction)
                    if let progress = workspace.transferProgress {
                        Text(ByteCountFormatter.string(fromByteCount: progress.received, countStyle: .file))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button("取消下载", role: .cancel) { workspace.cancelDownload() }
                }
            }
            if !workspace.projects.entries.isEmpty { savedProjects }
            if let info = workspace.info {
                metadata(info).disabled(workspace.busy || workspace.isAutomating)
                signingIdentity.disabled(workspace.busy || workspace.isAutomating)
                componentProfiles.disabled(workspace.busy || workspace.isAutomating)
                Section {
                    NavigationLink {
                        ProjectLibrariesView(workspace: workspace)
                    } label: {
                        Label("插件与动态库 (\(workspace.libraries.filter(\.enabled).count))", systemImage: "puzzlepiece")
                    }
                    .accessibilityIdentifier("workspace.plugins")
                    .disabled(workspace.busy || workspace.isAutomating || workspace.projects.currentID == nil)
                }
                Section("处理") {
                    if workspace.busy && !workspace.downloading {
                        ProgressView(value: workspace.progress) { Text(workspace.phase.isEmpty ? "正在处理…" : workspace.phase) }
                        if workspace.canCancel {
                            Button("取消签名", role: .cancel) { workspace.cancel() }.dockActionStyle(.secondary)
                        }
                    } else if !workspace.busy {
                        DockGlassGroup {
                            VStack(alignment: .leading, spacing: 12) {
                                Button { prepareSigning(install: false) } label: {
                                    Label(offerProvisioning ? "自动配签并签名" : "签名并校验 IPA", systemImage: "signature")
                                }
                                .dockActionStyle(.primary)
                                .disabled(certificates.selectedIdentityID == nil || workspace.isAutomating || checkingProfiles)
                                Button {
                                    signAndInstall()
                                } label: { Label("签名并安装", systemImage: "arrow.down.app") }
                                .dockActionStyle()
                                .disabled(certificates.selectedIdentityID == nil || workspace.isAutomating || checkingProfiles)
                                Button("只保存编辑后的 IPA") { Task { await workspace.exportEdited(library: library) } }
                                    .dockActionStyle(.secondary).disabled(workspace.isAutomating)
                            }
                            .padding(.vertical, 4)
                        }
                        Text("所有操作都生成新文件。只编辑的 IPA 需要签名后才能安装。")
                            .font(.caption).foregroundStyle(.secondary)
                        if workspace.libraries.contains(where: \.enabled) {
                            Text("已启用的插件会打入签名后的 IPA。只保存编辑时输出名称、标识、版本和图标。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Section {
                    if workspace.busy && !workspace.downloading {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text(workspace.phase).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                    } else if !workspace.busy {
                        ContentUnavailableView("从一个 IPA 开始", systemImage: "doc.zipper",
                                               description: Text("导入文件，选择签名身份，并为 App 和扩展匹配描述文件。"))
                    }
                }
            }
            if let item = workspace.result, let info = workspace.resultInfo {
                SigningResultSection(item: item, info: info, library: library)
            }
            if !workspace.message.isEmpty {
                Section { Text(workspace.message).font(.footnote).textSelection(.enabled) }
            }
            if let error = workspace.projectsError { Section { Text(error).font(.footnote) } }
        }
        .accessibilityIdentifier("screen.workspace")
        .navigationTitle("工作区")
        .task { await workspace.restore(library: library) }
        .task(id: assessmentKey) {
            let result = await workspace.inspectProfiles(certificates: certificates)
            if !Task.isCancelled { assessment = result }
        }
        .onChange(of: scenePhase) { if scenePhase != .active { workspace.flushDraft() } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("导入 IPA、TIPA 或 .app", systemImage: "doc.badge.plus") { importFile() }
                    Button("输入链接", systemImage: "link") { openLink() }
                } label: { Label("添加项目", systemImage: "plus") }
                .disabled(workspace.busy || workspace.isAutomating)
                .accessibilityIdentifier("workspace.add")
            }
        }
        .navigationDestination(isPresented: $installResult) {
            if let item = workspace.result, let info = workspace.resultInfo,
               let file = try? library.fileURL(for: item) {
                InstallView(file: file, info: info, hash: item.sha256, promptToInstall: true)
            }
        }
        .onChange(of: workspace.name) { invalidate() }
        .onChange(of: workspace.bundle) { invalidate() }
        .onChange(of: workspace.version) { invalidate() }
        .onChange(of: workspace.build) { invalidate() }
        .onChange(of: workspace.deviceUDID) { invalidate() }
        .onChange(of: workspace.componentOverrides) { invalidate() }
        .onChange(of: workspace.profileOverrides) { invalidate() }
        .onChange(of: workspace.icon) { invalidate() }
        .onChange(of: workspace.libraries) { invalidate() }
        .onChange(of: certificates.selectedIdentityID) { invalidate() }
        .fileImporter(isPresented: $importing, allowedContentTypes: Self.importTypes) { result in
            let target = updatingProject?.id
            updatingProject = nil
            switch result {
            case .success(let url): Task { await workspace.open(url, library: library, importing: true, updateProject: target) }
            case .failure(let error): workspace.message = error.localizedDescription
            }
        }
        .sheet(isPresented: $showingLink) {
            let current = updatingProject
            WorkspaceLinkView(project: current) { url in
                Task { await workspace.downloadIPA(url, library: library, updateProject: current?.id) }
            }
        }
        .sheet(isPresented: $showAutomatic, onDismiss: completeAutomaticSigning) {
            AutomaticSigningView(workspace: workspace, certificates: certificates, account: account) {
                automaticCompleted = true
            }
        }
        .task(id: photo) { await setIcon() }
        .confirmationDialog("还原此项目的编辑？", isPresented: $resetEdits, titleVisibility: .visible) {
            Button("还原原始名称、标识和图标", role: .destructive) { workspace.resetDraft() }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("签名并安装 \(workspace.name)？", isPresented: $workspace.confirmingInstall, titleVisibility: .visible) {
            Button("签名并安装") { signAndInstall() }
                .disabled(certificates.selectedIdentityID == nil)
            Button("检查签名设置", role: .cancel) {}
        } message: {
            Text(certificates.selectedIdentity.map { "将使用 \($0.name) 和匹配的描述文件。" } ?? "请先选择签名证书。")
        }
        .confirmationDialog("移除此项目？", isPresented: Binding(get: { deletingProject != nil }, set: { if !$0 { deletingProject = nil } }),
                            titleVisibility: .visible, presenting: deletingProject) { project in
            Button("移除项目", role: .destructive) {
                workspace.removeProject(project)
                deletingProject = nil
            }
            Button("取消", role: .cancel) { deletingProject = nil }
        } message: { _ in Text("原 IPA 保留在文件库。") }
    }

    static var importTypes: [UTType] {
        let known = ["ipa", "tipa", "app"].compactMap { UTType(filenameExtension: $0) }
        return Array(Set(known + [.folder, .item]))
    }

    private func signAndInstall() {
        prepareSigning(install: true)
    }

    private var offerProvisioning: Bool {
        guard let assessment, account.credentials != nil else { return false }
        return assessment.accepted.count < workspace.signingTargets.count
    }

    private var assessmentKey: [String] {
        [workspace.source?.absoluteString ?? "", certificates.selectedIdentityID ?? "", workspace.deviceUDID]
        + workspace.mappedComponents.map(\.bundle)
        + workspace.profileOverrides.sorted(by: { $0.key < $1.key }).map { $0.key + ":" + $0.value }
        + certificates.profiles.map { $0.id + "/" + $0.importedAt.timeIntervalSinceReferenceDate.description }
    }

    private func prepareSigning(install: Bool) {
        guard !checkingProfiles, !workspace.busy else { return }
        checkingProfiles = true
        Task {
            defer { checkingProfiles = false }
            let input = assessmentKey
            let current = await workspace.inspectProfiles(certificates: certificates)
            guard input == assessmentKey, let current else { return }
            assessment = current
            if current.accepted.count == workspace.signingTargets.count {
                await runSigning(install: install)
            } else if account.credentials != nil {
                automaticInstall = install
                automaticCompleted = false
                showAutomatic = true
            } else {
                let issues = workspace.signingTargets.compactMap { target in
                    current.explanation[target.bundle].map { "\(target.bundle) · \($0)" }
                }
                workspace.message = issues.joined(separator: "\n") + "\n可以导入匹配的描述文件，或在开发者管理配置团队 API 密钥后自动配签。"
            }
        }
    }

    private func completeAutomaticSigning() {
        guard automaticCompleted else { return }
        automaticCompleted = false
        let install = automaticInstall
        Task { await runSigning(install: install) }
    }

    private func runSigning(install: Bool) async {
        do {
            _ = try await workspace.sign(certificates: certificates, library: library)
            installResult = install
        } catch { workspace.message = error.localizedDescription }
    }

    private func importFile(updating project: WorkspaceProject? = nil) {
        updatingProject = project
        importing = true
    }

    private func openLink(updating project: WorkspaceProject? = nil) {
        updatingProject = project
        showingLink = true
    }

    private var savedProjects: some View {
        Section("项目") {
            ForEach(workspace.projects.entries.sorted { $0.updatedAt > $1.updatedAt }) { project in
                HStack(alignment: .top) {
                    Button {
                        Task { await workspace.reopen(project, library: library) }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Label(project.draft.name.isEmpty ? project.originalBundle : project.draft.name,
                                  systemImage: workspace.projects.currentID == project.id ? "checkmark.circle.fill" : "folder")
                                .font(.headline)
                            Text(project.originalBundle)
                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.borderless)
                    Menu {
                        Button("从文件更新项目", systemImage: "doc.badge.arrow.up") { importFile(updating: project) }
                        Button("从链接更新项目", systemImage: "link") { openLink(updating: project) }
                        Button(role: .destructive) { deletingProject = project } label: { Label("移除项目", systemImage: "trash") }
                    } label: {
                        Label("项目操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                    }
                }
            }
        }
        .disabled(workspace.busy || workspace.isAutomating)
    }

    private func setIcon() async {
        guard let picked = photo, let project = workspace.source else { return }
        readingIcon = true
        defer { if photo == picked { readingIcon = false; photo = nil } }
        do {
            guard let data = try await picked.loadTransferable(type: Data.self) else {
                throw DockError.invalid("无法从相册读取所选图片。")
            }
            let icon = try await Task.detached(priority: .userInitiated) { try IPAIcon.prepare(data) }.value
            guard !Task.isCancelled, photo == picked, workspace.source == project, !workspace.busy else { return }
            workspace.icon = icon
        } catch {
            if !Task.isCancelled { workspace.message = error.localizedDescription }
        }
    }

    private func invalidate() { if !workspace.busy { workspace.clearResult() } }

    private func metadata(_ info: IPAInfo) -> some View {
        Section("App 信息") {
            DockDetailValue(title: "原文件", value: info.filename)
            LabeledContent("大小", value: ByteCountFormatter.string(fromByteCount: info.size, countStyle: .file))
            TextField("显示名称", text: $workspace.name)
            TextField("Bundle ID", text: $workspace.bundle)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField("版本", text: $workspace.version).keyboardType(.numbersAndPunctuation)
            TextField("构建号", text: $workspace.build).keyboardType(.numbersAndPunctuation)
            if let icon = workspace.icon, let image = UIImage(data: icon) {
                Image(uiImage: image).resizable().frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 13))
                    .accessibilityLabel("自定义 App 图标")
            }
            PhotosPicker(selection: $photo, matching: .images) {
                Label("从相册更换 App 图标", systemImage: "photo")
            }
            .disabled(readingIcon)
            if readingIcon { ProgressView("正在准备图标…") }
            if workspace.icon != nil { Button("还原 App 图标") { workspace.icon = nil } }
            Button("还原项目编辑") { resetEdits = true }
            Text("版本和构建号同步到内嵌组件。更改 Bundle ID 可能影响原 App 的推送、共享容器和钥匙串，需要匹配的描述文件。")
                .font(.caption).foregroundStyle(.secondary)
            Button("为主 App 准备描述文件") { onProvision(workspace.bundle) }
                .dockActionStyle(.secondary)
        }
    }

    private var signingIdentity: some View {
        Section("签名身份") {
            if certificates.identities.isEmpty {
                Text("先在“证书”页导入 P12 和描述文件。")
            } else {
                Picker("证书", selection: Binding(get: { certificates.selectedIdentityID ?? "" }, set: { value in
                    do { try certificates.selectIdentity(value) } catch { workspace.message = error.localizedDescription }
                })) {
                    ForEach(certificates.identities) { Text($0.name).tag($0.id) }
                }
                if let identity = certificates.selectedIdentity, !certificates.hasMaterial(identityID: identity.id) {
                    Label("此证书需要重新导入 P12 密码", systemImage: "key").foregroundStyle(.orange)
                }
            }
            TextField("设备 UDID（可选）", text: $workspace.deviceUDID)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Text("填写后检查所有描述文件是否覆盖该设备。不填写时，设备资格由安装时的系统验证。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var componentProfiles: some View {
        Section("App 与扩展的独立描述文件") {
            ForEach(workspace.mappedComponents) { component in
                VStack(alignment: .leading, spacing: 8) {
                    Text(component.path == workspace.info?.components.first?.path ? "主 App" : "内嵌组件")
                        .font(.caption).foregroundStyle(.secondary)
                    if component.path != workspace.info?.components.first?.path {
                        TextField("组件 Bundle ID", text: Binding(get: {
                            workspace.mappedComponents.first(where: { $0.path == component.path })?.bundle ?? ""
                        }, set: { workspace.componentOverrides[component.path] = $0 }))
                        .font(.caption.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled()
                    } else { Text(component.bundle).font(.caption.monospaced()).textSelection(.enabled) }
                    componentPicker(component)
                    if let selected = assessment?.profileNames[component.bundle] {
                        Label(selected, systemImage: "checkmark.seal")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if let issue = assessment?.explanation[component.bundle] {
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if let target = workspace.signingTargets.first(where: { $0.report.component.path == component.path }) {
                        NavigationLink {
                            OriginalEntitlementsView(report: target.report)
                        } label: {
                            Label("查看原始权限", systemImage: "checklist")
                        }
                    }
                    if component.path != workspace.info?.components.first?.path {
                        Button("为此组件准备描述文件") { onProvision(component.bundle) }.font(.caption)
                    }
                }.padding(.vertical, 4)
            }
            Text("每个组件分别匹配证书、团队和授权能力。缺少匹配项时会停止签名，并指出具体组件。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func componentPicker(_ component: IPAInfo.Component) -> some View {
        let identity = certificates.selectedIdentityID ?? ""
        let matches = certificates.matchingProfiles(bundleID: component.bundle, identityID: identity,
                                                    deviceUDID: workspace.deviceUDID.isEmpty ? nil : workspace.deviceUDID)
        let selected = workspace.profileOverrides[component.bundle] ?? ""
        return Picker("描述文件", selection: Binding(get: { selected }, set: { workspace.profileOverrides[component.bundle] = $0.isEmpty ? nil : $0 })) {
            Text(matches.first.map { "自动 · " + $0.name } ?? "没有匹配的描述文件").tag("")
            ForEach(matches) { Text($0.name).tag($0.id) }
            if !selected.isEmpty, !matches.contains(where: { $0.id == selected }) {
                Text("已选描述文件不再匹配").tag(selected)
            }
        }
    }
}

private struct SigningResultSection: View {
    let item: LibraryItem
    let info: IPAInfo
    @ObservedObject var library: IPALibraryStore
    var body: some View {
        Section(item.kind == .signed ? "签名结果" : "编辑结果") {
            if let file = try? library.fileURL(for: item) {
                Label(item.fileName, systemImage: item.kind == .signed ? "checkmark.seal" : "doc.zipper")
                DockGlassGroup {
                    VStack(alignment: .leading, spacing: 12) {
                        if item.kind == .signed {
                            NavigationLink { InstallView(file: file, info: info, hash: item.sha256) } label: {
                                Label("安装到手机", systemImage: "iphone.and.arrow.forward")
                            }.dockActionStyle(.primary)
                        }
                        ShareLink(item: file) { Label("分享 IPA", systemImage: "square.and.arrow.up") }
                            .dockActionStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            } else { Text("文件已移动或删除，请在文件库中检查。") }
        }
    }
}
