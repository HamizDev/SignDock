import SwiftUI

struct AutomaticSigningView: View {
    @ObservedObject var workspace: SigningWorkspaceModel
    @ObservedObject var certificates: CertificateStore
    @ObservedObject var account: DockModel
    let onPrepared: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var availableDevices: [Resource] = []
    @State private var selected = ""
    @State private var plan: AutomaticProvisioningPlan?
    @State private var error = ""
    @State private var busy = false
    @State private var confirming = false
    @State private var approvedPlan: AutomaticProvisioningPlan?
    @State private var previewInput: [String] = []

    var body: some View {
        NavigationStack {
            Form {
                if let identity = certificates.selectedIdentity {
                    Section("当前 P12") { Text(identity.name) }
                }
                if account.credentials == nil {
                    Section { Text("先在“证书 → 开发者管理”配置团队 API 密钥。现有描述文件仍可从证书页导入。") }
                } else if !availableDevices.isEmpty {
                    Section("签名设备") {
                        Picker("设备", selection: $selected) {
                            Text("请选择").tag("")
                            ForEach(availableDevices) { device in
                                Text(device.title + " · " + String((device.attributes.udid ?? "").suffix(4))).tag(device.id)
                            }
                        }
                        .disabled(busy)
                    }
                } else if !busy, error.isEmpty {
                    Section { Text("团队中没有已启用的 iOS 设备。可在开发者管理中登记。") }
                }
                if !error.isEmpty { Section { Text(error).font(.footnote).foregroundStyle(.red) } }
                if busy { Section { ProgressView("正在核对 Apple 账号和描述文件…") } }
                if let plan {
                    ForEach(plan.components) { component in
                        Section(component.target.bundle) {
                            if let issue = component.issue {
                                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            } else if let name = component.profileName {
                                LabeledContent("复用描述文件", value: name)
                            } else if let registration = component.registration {
                                DockDetailValue(title: registration.existingID == nil ? "注册 App ID" : "复用 App ID",
                                    value: registration.identifier, monospaced: true)
                                if !registration.enable.isEmpty {
                                    DockDetailValue(title: "将启用的能力", value: registration.enable.map(\.title).joined(separator: "、"))
                                }
                                Text("申请 \(plan.kind.title) 描述文件")
                            }
                        }
                    }
                    if plan.canProceed {
                        Section {
                            Button("确认配签并继续签名") {
                                approvedPlan = plan
                                confirming = true
                            }
                            .dockActionStyle(.primary)
                            .disabled(busy)
                            .accessibilityIdentifier("auto-provision.apply")
                        }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle("自动配签")
            .accessibilityIdentifier("screen.auto-provision")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("刷新", systemImage: "arrow.clockwise") { Task { await loadDevices() } }
                        .labelStyle(.iconOnly).disabled(busy || account.credentials == nil)
                }
            }
            .task { await loadDevices() }
            .onChange(of: selected) { Task { await preview() } }
            .confirmationDialog("执行以上 Apple 账号操作？", isPresented: $confirming, titleVisibility: .visible) {
                Button("确认执行") {
                    guard let approvedPlan else { return }
                    self.approvedPlan = nil
                    Task { await apply(approvedPlan) }
                }
                Button("取消", role: .cancel) { approvedPlan = nil }
            } message: {
                Text("Apple 将按照上面的计划处理 App ID、能力和描述文件。完成后使用当前 P12 签名。")
            }
            .interactiveDismissDisabled(busy)
        }
        .dockSheetPresentation()
    }

    private func loadDevices() async {
        guard let credentials = account.credentials, !busy else { return }
        busy = true
        error = ""
        plan = nil
        do {
            availableDevices = try await AppleAPI(credentials: credentials).devices().filter(\.isEnabledIOSDevice)
            let requested = workspace.deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
            if !requested.isEmpty {
                if let device = availableDevices.first(where: { $0.attributes.udid?.caseInsensitiveCompare(requested) == .orderedSame }) {
                    selected = device.id
                } else { error = "工作区填写的 UDID 未在团队启用，请选择已登记的设备。" }
            } else if availableDevices.contains(where: { $0.id == account.selectedDevice }) {
                selected = account.selectedDevice
            } else if availableDevices.count == 1 {
                selected = availableDevices[0].id
            }
            if !availableDevices.contains(where: { $0.id == selected }) { selected = "" }
        } catch { self.error = error.localizedDescription }
        busy = false
        if !selected.isEmpty { await preview() }
    }

    private func preview() async {
        guard !busy, let credentials = account.credentials,
              let device = availableDevices.first(where: { $0.id == selected }),
              let certificate = certificates.selectedIdentity else { return }
        let selectedID = selected
        let inputsAtStart = signingInputs
        plan = nil
        error = ""
        busy = true
        defer { busy = false }
        do {
            _ = try certificates.material(identityID: certificate.id)
            let inputs = certificates.profiles.map { AssessedProfiles.Candidate(data: $0.data, name: $0.name) }
            let draft = try await AutomaticProvisioning(api: AppleAPI(credentials: credentials)).preview(
                targets: workspace.signingTargets, local: inputs, identity: certificate, device: device,
                overrides: workspace.profileOverrides)
            guard selected == selectedID, certificates.selectedIdentityID == certificate.id,
                  inputsAtStart == signingInputs else { return }
            plan = draft
            previewInput = inputsAtStart
        } catch { self.error = error.localizedDescription }
    }

    private func apply(_ plan: AutomaticProvisioningPlan) async {
        guard !busy, let credentials = account.credentials, let cert = certificates.selectedIdentity,
              plan.certificate.certificate == cert.certificateDER, plan.device.id == selected,
              signingInputs == previewInput else {
            error = "签名输入已变化，请刷新预览。"
            return
        }
        busy = true
        defer { busy = false }
        do {
            let profiles = try await AutomaticProvisioning(api: AppleAPI(credentials: credentials)).apply(plan)
            guard cert.id == certificates.selectedIdentityID, signingInputs == previewInput else {
                throw DockError.invalid("工作区或团队已变化，请刷新并核对刚创建的资源。")
            }
            let rows = try profiles.mapValues { try StoredProfile(data: $0) }
            let known = Set(certificates.profiles.map(\.data))
            let newBytes = Set(profiles.values).subtracting(known)
            if !newBytes.isEmpty { try certificates.importProfiles(Array(newBytes)) }
            for (bundle, profile) in rows { workspace.profileOverrides[bundle] = profile.id }
            workspace.deviceUDID = plan.device.attributes.udid ?? ""
            workspace.flushDraft()
            onPrepared()
            dismiss()
        } catch {
            self.error = error.localizedDescription
            self.plan = nil
        }
    }

    private var signingInputs: [String] {
        [
            workspace.source?.absoluteString ?? "",
            certificates.selectedIdentityID ?? "",
            account.credentials?.issuerID ?? "",
            account.credentials?.keyID ?? "",
            selected
        ] + workspace.signingTargets.map { $0.bundle + "|" + $0.report.component.path + "|" + ($0.report.contents?.fingerprint ?? "") }
        + workspace.profileOverrides.sorted(by: { $0.key < $1.key }).map { $0.key + "|" + $0.value }
    }
}
