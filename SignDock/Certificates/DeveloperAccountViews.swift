import SwiftUI

struct DevelopmentCertificateView: View {
    @ObservedObject var model: DockModel
    @ObservedObject var store: CertificateStore
    @State private var name = ""
    @State private var confirming = false

    var body: some View {
        Form {
            Section {
                if let pending = model.pendingDevelopmentName {
                    DockDetailValue(title: "待处理申请", value: pending)
                    Button("查找已签发证书") { run(allowSubmission: false) }
                        .dockActionStyle(.primary)
                        .accessibilityIdentifier("developer.recover-certificate")
                    Button("重新提交同一申请") { confirming = true }
                        .dockActionStyle()
                    Text("SignDock 会先查找与本机私钥匹配的证书。若 Apple 已签发，会直接保存到证书库。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    TextField("证书备注名称", text: $name)
                        .accessibilityIdentifier("developer.certificate-name")
                    Button("申请开发证书") { confirming = true }
                        .dockActionStyle(.primary)
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("developer.issue-certificate")
                }
            } header: {
                Text("Apple Development")
            } footer: {
                Text("使用已配置的 App Store Connect 团队 API 密钥。私钥在本机生成并保存到钥匙串，向 Apple 提交证书签名请求。")
            }
            if model.busy { Section { ProgressView("正在联系 Apple…") } }
            if !model.message.isEmpty { Section { Text(model.message).font(.footnote) } }
        }
        .navigationTitle("申请开发证书")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("screen.issue-development-certificate")
        .disabled(model.busy || model.credentials == nil || !store.isAvailable)
        .task { model.updatePendingDevelopment() }
        .confirmationDialog("向 Apple 申请开发证书？", isPresented: $confirming, titleVisibility: .visible) {
            Button("确认申请") { run(allowSubmission: true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("证书会登记到当前团队，并占用一个开发证书名额。")
        }
    }

    private func run(allowSubmission: Bool) {
        let requestedName = name
        Task { await model.issueDevelopmentCertificate(store: store, name: requestedName, allowSubmission: allowSubmission) }
    }
}

struct DeviceRegistrationView: View {
    @ObservedObject var model: DockModel
    @State private var name = ""
    @State private var udid = ""
    @State private var registration: DeviceRegistration?
    @State private var confirming = false
    @State private var error = ""

    var body: some View {
        Form {
            Section {
                TextField("设备名称", text: $name)
                    .accessibilityIdentifier("developer.device-name")
                TextField("设备 UDID", text: $udid)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .accessibilityIdentifier("developer.device-udid")
                Button("登记到当前团队") {
                    do {
                        registration = try DeviceRegistration(name: name, udid: udid)
                        error = ""
                        confirming = true
                    } catch { self.error = error.localizedDescription }
                }
                .dockActionStyle(.primary)
                .disabled(name.isEmpty || udid.isEmpty)
            } header: {
                Text("iPhone 或 iPad")
            } footer: {
                Text("可在 Mac 的 Finder 或 Xcode 的设备列表中复制 UDID。Apple 已登记的同一设备会直接复用。")
            }
            if model.busy { Section { ProgressView("正在联系 Apple…") } }
            if !error.isEmpty { Section { Text(error).font(.footnote) } }
            if !model.message.isEmpty { Section { Text(model.message).font(.footnote) } }
        }
        .disabled(model.busy || model.credentials == nil)
        .navigationTitle("登记设备")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("screen.register-ios-device")
        .confirmationDialog("登记此设备？", isPresented: $confirming, titleVisibility: .visible) {
            Button("确认登记") {
                guard let registration else { return }
                Task { await model.registerDevice(registration) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(registration?.name ?? "")
        }
    }
}
