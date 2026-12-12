import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceView: View {
    @ObservedObject var workspace: SigningWorkspaceModel
    @ObservedObject var certificates: CertificateStore
    @ObservedObject var library: IPALibraryStore
    let onProvision: (String) -> Void
    @State private var importing = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 34)).foregroundStyle(.indigo)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("SignDock").font(.title2.bold())
                        Text("本地签名，井然有序。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }.padding(.vertical, 8)
            }
            Section {
                Button { importing = true } label: {
                    Label("导入 IPA", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
                }
                .dockActionStyle(.primary)
                .disabled(workspace.busy || workspace.isAutomating)
                .accessibilityIdentifier("workspace.import-ipa")
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            }
            if let info = workspace.info {
                metadata(info).disabled(workspace.busy || workspace.isAutomating)
                signingIdentity.disabled(workspace.busy || workspace.isAutomating)
                componentProfiles.disabled(workspace.busy || workspace.isAutomating)
                Section("处理") {
                    if workspace.busy {
                        ProgressView(value: workspace.progress) { Text(workspace.phase.isEmpty ? "正在处理…" : workspace.phase) }
                        if workspace.canCancel {
                            Button("取消签名", role: .cancel) { workspace.cancel() }.dockActionStyle(.secondary)
                        }
                    } else {
                        DockGlassGroup {
                            VStack(alignment: .leading, spacing: 12) {
                                Button {
                                    Task {
                                        do { _ = try await workspace.sign(certificates: certificates, library: library) }
                                        catch { workspace.message = error.localizedDescription }
                                    }
                                } label: { Label("签名并校验 IPA", systemImage: "signature") }
                                .dockActionStyle(.primary)
                                .disabled(certificates.selectedIdentityID == nil || workspace.isAutomating)
                                Button("只保存编辑后的 IPA") { Task { await workspace.exportEdited(library: library) } }
                                    .dockActionStyle(.secondary).disabled(workspace.isAutomating)
                            }
                            .padding(.vertical, 4)
                        }
                        Text("所有操作都生成新文件。只编辑的 IPA 需要签名后才能安装。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                Section {
                    if workspace.busy {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text(workspace.phase).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                    } else {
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
        }
        .accessibilityIdentifier("screen.workspace")
        .navigationTitle("工作区")
        .onChange(of: workspace.name) { invalidate() }
        .onChange(of: workspace.bundle) { invalidate() }
        .onChange(of: workspace.version) { invalidate() }
        .onChange(of: workspace.build) { invalidate() }
        .onChange(of: workspace.deviceUDID) { invalidate() }
        .onChange(of: workspace.componentOverrides) { invalidate() }
        .onChange(of: workspace.profileOverrides) { invalidate() }
        .onChange(of: certificates.selectedIdentityID) { invalidate() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "ipa") ?? .data]) { result in
            switch result {
            case .success(let url): Task { await workspace.open(url, library: library, importing: true) }
            case .failure(let error): workspace.message = error.localizedDescription
            }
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
