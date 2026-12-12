import SwiftUI

struct CertificateCapabilityLinks: View {
    let certificate: StoredCertificate
    let profiles: [StoredProfile]
    @State private var linked: [StoredProfile]?

    var body: some View {
        Section {
            if let linked {
                if linked.isEmpty {
                    Text(certificateText("导入包含这张证书的描述文件后，就能查看对应的签名能力。", "Import a profile containing this certificate to see its entitlements."))
                        .foregroundStyle(.secondary)
                }
                ForEach(linked) { profile in
                    NavigationLink {
                        CertificateCapabilitiesView(profile: profile)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(profile.name).fixedSize(horizontal: false, vertical: true)
                            Text(profile.applicationID).font(.caption.monospaced()).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if profile.expiry <= Date() {
                                Label(certificateText("已过期", "Expired"), systemImage: "exclamationmark.triangle")
                                    .font(.caption).foregroundStyle(.red)
                            }
                        }
                    }
                    .accessibilityIdentifier("certificate.linked-profile")
                }
            } else { ProgressView() }
            NavigationLink {
                ImportedChainView(certificate: certificate)
            } label: {
                Label(certificateText("证书链", "Certificate chain"), systemImage: "link")
            }
            .accessibilityIdentifier("certificate.chain")
        } header: {
            Text(certificateText("签名能力", "Signing capabilities"))
        } footer: {
            if linked?.isEmpty == false {
                Text(certificateText("点选描述文件，分别查看各应用或扩展的授权。", "Choose a profile to inspect authorizations for each app or extension."))
            }
        }
        .task(id: profiles.map(\.importedAt)) {
            let identity = certificate, records = profiles
            let matches = await Task.detached(priority: .userInitiated) { identity.linkedProfiles(in: records) }.value
            if !Task.isCancelled { linked = matches }
        }
    }
}

struct CertificateCapabilitiesView: View {
    let profile: StoredProfile
    @State private var entries: [CertificateCapability]?
    @State private var query = ""
    @State private var failed = false

    var body: some View {
        List {
            if let entries {
                let filtered = entries.filter { $0.matches(query) }
                if query.isEmpty {
                    Section {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(profile.name).font(.headline)
                            Text(profile.applicationID).font(.footnote.monospaced()).foregroundStyle(.secondary)
                            if profile.expiry <= Date() {
                                Label(certificateText("描述文件已过期", "Profile expired"), systemImage: "exclamationmark.triangle")
                                    .font(.subheadline).foregroundStyle(.red)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    } footer: {
                        Text(certificateText("这里显示描述文件的授权范围。应用实际使用哪些能力取决于签名内容，签名时会重新校验。",
                            "These are the profile's entitlements. The signed app may use a subset. Signing rechecks each entitlement."))
                    }
                }
                if filtered.isEmpty {
                    ContentUnavailableView.search(text: query)
                } else {
                    Section(certificateText("授权项（\(filtered.count)）", "Entitlements (\(filtered.count))")) {
                        ForEach(filtered) { entry in
                            CapabilityRow(entry: entry)
                        }
                    }
                }
            } else if failed {
                Text(certificateText("无法解析此描述文件。", "Unable to read this profile."))
            } else { ProgressView() }
        }
        .navigationTitle(certificateText("签名能力", "Signing capabilities"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("screen.certificate-capabilities")
        .searchable(text: $query, prompt: certificateText("搜索能力、键或值", "Search by name, key or value"))
        .task(id: profile.importedAt) {
            let data = profile.data
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    CertificateCapability.entries(try ProfileMetadata(data))
                }.value
                if !Task.isCancelled { entries = result }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

private struct CapabilityRow: View {
    let entry: CertificateCapability
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(entry.title).font(.headline)
            if !entry.detail.isEmpty {
                Text(entry.detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Text(entry.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                .textSelection(.enabled)
            if let flag = entry.flag {
                Label(flag ? certificateText("允许 · true", "Allowed · true") : certificateText("未允许 · false", "Not allowed · false"),
                      systemImage: flag ? "checkmark.circle" : "minus.circle")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(flag ? Color.accentColor : Color.secondary)
            } else if entry.value.utf8.count > 512 {
                DisclosureGroup(certificateText("完整值", "Full value"), isExpanded: $expanded) {
                    if expanded { rawValue }
                }
            } else { rawValue }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
    }

    private var rawValue: some View {
        Text(entry.value).font(.footnote.monospaced()).textSelection(.enabled)
    }
}

private struct ImportedChainView: View {
    let certificate: StoredCertificate

    var body: some View {
        List {
            Section {
                Text(certificateText("仅展示导入时取得的证书。缺少的中间证书或根证书不会自动补全，请在证书详情中另行检测撤销状态。",
                    "Only certificates available at import are shown. Missing intermediates and roots are not inferred. Check revocation separately in certificate details."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(certificate.importedChain, id: \.self) { data in
                Section(data == certificate.certificateDER ? certificateText("签名证书", "Signing certificate") : certificateText("链上证书", "Chain certificate")) {
                    Text(LocalCertificate(data: data).name).font(.headline)
                    if let dates = CertificateDates(der: data) {
                        DockDetailValue(title: certificateText("生效时间", "Valid from"), value: dates.notBefore.formatted())
                        DockDetailValue(title: certificateText("到期时间", "Expires"), value: dates.notAfter.formatted())
                    }
                    DockDetailValue(title: "SHA-256", value: data.fingerprint, monospaced: true)
                }
            }
        }
        .navigationTitle(certificateText("证书链", "Certificate chain"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("screen.certificate-chain")
    }
}
