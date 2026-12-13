import SwiftUI

struct InstallView: View {
    let file: URL
    let info: IPAInfo
    let hash: String
    var promptToInstall = false
    @State private var configuration: InstallConfiguration?
    @State private var ticket: InstallTicket?
    @State private var operation: Task<Void, Never>?
    @State private var message = ""
    @State private var confirming = false
    @State private var showSettings = false
    @State private var askedToUpload = false

    var body: some View {
        Form {
            Section("安装到手机") {
                Text(info.name).font(.headline).fixedSize(horizontal: false, vertical: true)
                DockDetailValue(title: "Bundle ID", value: info.bundle, monospaced: true)
                Text("系统会再次验证签名、描述文件和设备资格。安装结果请在桌面确认。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("HTTPS 安装服务") {
                if let configuration { DockDetailValue(title: "上传目的地", value: configuration.baseURL, monospaced: true) }
                Button { showSettings = true } label: {
                    Label("配置我的安装服务", systemImage: "server.rack")
                        .frame(maxWidth: .infinity)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .dockActionStyle()
                .disabled(operation != nil)
                .accessibilityIdentifier("install.configure-service")
                Text("只上传此签名 IPA；不会上传 P12、密码或 API 私钥。安装包内包含签名所需的公开证书和描述文件。链接默认 15 分钟后失效。")
                    .font(.caption).foregroundStyle(.secondary)
                if operation != nil { ProgressView("正在上传安装包…") }
                if let ticket {
                    DockDetailValue(title: "链接有效期", value: ticket.expiresAt.formatted(date: .omitted, time: .shortened))
                }
                DockGlassGroup(spacing: 12) {
                    VStack(spacing: 12) {
                        if operation == nil {
                            Button { confirming = true } label: {
                                Label("上传并准备安装", systemImage: "arrow.up.doc")
                                    .frame(maxWidth: .infinity)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .dockActionStyle(ticket == nil ? .primary : .secondary)
                            .disabled(configuration == nil)
                            .accessibilityIdentifier("install.upload")
                            .confirmationDialog("上传到你的 HTTPS 安装服务？", isPresented: $confirming, titleVisibility: .visible) {
                                Button("上传此 IPA") { upload() }
                                Button("取消", role: .cancel) {}
                            } message: { Text(configuration?.baseURL ?? "") }
                        } else {
                            Button(role: .cancel) { operation?.cancel() } label: {
                                Label("取消上传", systemImage: "xmark.circle")
                                    .frame(maxWidth: .infinity)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .dockActionStyle()
                            .accessibilityIdentifier("install.cancel-upload")
                        }
                        if let ticket {
                            Button { openInstaller(ticket) } label: {
                                Label("交给 iOS 安装", systemImage: "arrow.down.app")
                                    .frame(maxWidth: .infinity)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .dockActionStyle(.primary)
                            .accessibilityIdentifier("install.open-system-installer")
                            Button(role: .destructive) { remove() } label: {
                                Label("立即删除服务器安装包", systemImage: "trash")
                                    .frame(maxWidth: .infinity)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .dockActionStyle()
                            .disabled(operation != nil)
                            .accessibilityIdentifier("install.delete-server-package")
                        }
                    }
                }
            }
            Section {
                ShareLink(item: file) {
                    Label("导出签名 IPA", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .dockActionStyle()
                .accessibilityIdentifier("install.export-ipa")
                if !message.isEmpty { Text(message).font(.footnote) }
            }
        }
        .navigationTitle("安装")
        .accessibilityIdentifier("screen.install")
        .task {
            reload()
            if promptToInstall, configuration != nil, !askedToUpload {
                askedToUpload = true
                confirming = true
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: reload) {
            NavigationStack { InstallSettingsView(showsCloseButton: true) }
                .dockSheetPresentation()
        }
        .onDisappear { operation?.cancel() }
    }

    private func reload() {
        do {
            let next = try InstallService.loadConfiguration()
            if configuration != next, ticket != nil {
                ticket = nil
                message = "安装服务配置已更改。原服务上的包仍会按原有效期清理。"
            }
            configuration = next
        }
        catch { message = error.localizedDescription }
    }
    private func upload() {
        guard let configuration, operation == nil else { return }
        ticket = nil; message = ""
        operation = Task {
            defer { operation = nil }
            do {
                let next = try await InstallService.upload(file: file, info: info, expectedSHA256: hash, configuration: configuration)
                guard self.configuration == configuration else {
                    message = "安装服务配置已更改。原服务上的包会按有效期清理。"; return
                }
                ticket = next
                if promptToInstall { openInstaller(next) }
            }
            catch is CancellationError { message = "上传已取消；已完成的服务器文件会按有效期清理。" }
            catch { message = error.localizedDescription }
        }
    }

    private func openInstaller(_ ticket: InstallTicket) {
        guard let url = ticket.installationURL, ticket.expiresAt > Date() else {
            message = "安装链接已过期，请重新上传。"
            return
        }
        UIApplication.shared.open(url) { accepted in
            message = accepted ? "已交给系统安装，请回到桌面查看进度。" : "系统未接受安装请求，可从本页导出 IPA。"
        }
    }
    private func remove() {
        guard let ticket, let configuration, operation == nil else { return }
        operation = Task {
            defer { operation = nil }
            do {
                try await InstallService.delete(ticket, configuration: configuration)
                self.ticket = nil; message = "服务器安装包已删除。"
            } catch { message = error.localizedDescription }
        }
    }
}

struct InstallSettingsView: View {
    var showsCloseButton = false
    @Environment(\.dismiss) private var dismiss
    @State private var base = ""
    @State private var token = ""
    @State private var message = ""
    var body: some View {
        Form {
            Section("你的 HTTPS 安装服务") {
                TextField("https://install.example.com", text: $base)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel("安装服务地址")
                    .accessibilityIdentifier("install-settings.base-url")
                SecureField("服务访问令牌", text: $token)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("install-settings.access-token")
                Button(role: .destructive) {
                    do { try Vault.remove("installation.relay"); base = ""; token = ""; dismiss() }
                    catch { message = error.localizedDescription }
                } label: {
                    Label("移除安装服务配置", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .dockActionStyle()
                .accessibilityIdentifier("install-settings.remove")
            }
            Section {
                Text("随项目提供自部署服务。需要能被 iPhone 访问且证书受信任的 HTTPS 域名。个人开发者使用匹配设备的开发或 Ad Hoc 描述文件；系统仍会验证安装资格。")
                    .font(.footnote).foregroundStyle(.secondary)
                Link(destination: URL(string: "https://github.com/HamizDev/SignDock/blob/feat/0.0.1-provisioning/server/README.md")!) {
                    Label("查看部署说明", systemImage: "book")
                        .frame(maxWidth: .infinity)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .dockActionStyle()
                .accessibilityIdentifier("install-settings.deployment-guide")
                if !message.isEmpty { Text(message).font(.footnote).foregroundStyle(.orange) }
            }
        }
        .navigationTitle("安装服务")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("screen.install-settings")
        .toolbar {
            if showsCloseButton {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Label("关闭", systemImage: "xmark") }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("install-settings.close")
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    do {
                        try InstallService.saveConfiguration(.init(baseURL: base, token: token))
                        token = ""; dismiss()
                    } catch { message = error.localizedDescription }
                }
                .accessibilityIdentifier("install-settings.save")
            }
        }
        .task {
            do {
                if let saved = try InstallService.loadConfiguration() { base = saved.baseURL; token = saved.token }
            } catch { message = error.localizedDescription }
        }
    }
}
