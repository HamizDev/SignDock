import SwiftUI

struct OriginalEntitlementsView: View {
    let report: IPAEntitlementReport
    @State private var query = ""

    var body: some View {
        List {
            Section {
                DockDetailValue(title: "原始 Bundle ID", value: report.component.bundle, monospaced: true)
                if let appID = report.values["application-identifier"] as? String {
                    DockDetailValue(title: "原始 App ID", value: appID, monospaced: true)
                }
            }
            if let issue = report.issue {
                Section { Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            } else {
                let rows = report.values.map { CertificateCapability(key: $0.key, raw: $0.value) }
                    .filter { $0.matches(query) }.sorted { $0.id < $1.id }
                if rows.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "未声明额外权限" : "没有匹配的权限", systemImage: "checklist")
                } else {
                    Section {
                        ForEach(rows) { entry in CapabilityRow(entry: entry) }
                    } footer: {
                        Text("签名时会按描述文件更新团队、App ID、钥匙串前缀、调试与 TestFlight 标记，并逐项核对其余权限。")
                    }
                }
            }
        }
        .navigationTitle("原始权限")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "名称、权限键或值")
        .accessibilityIdentifier("screen.original-entitlements")
    }
}
