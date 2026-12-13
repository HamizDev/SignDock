import SafariServices
import SwiftUI

struct WorkspaceLinkView: View {
    let project: WorkspaceProject?
    let onDownload: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var error = ""
    @State private var page: Page?

    private struct Page: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/MyApp.ipa", text: $input)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("HTTPS 链接")
                        .accessibilityIdentifier("workspace.link-input")
                    if let project {
                        DockDetailValue(title: "更新项目", value: project.draft.name)
                        DockDetailValue(title: "原 Bundle ID", value: project.originalBundle, monospaced: true)
                    }
                }
                Section {
                    DockGlassGroup {
                        VStack(spacing: 12) {
                            Button {
                                guard let url = validatedURL() else { return }
                                onDownload(url)
                                dismiss()
                            } label: {
                                Label(project == nil ? "下载 IPA 并导入" : "下载 IPA 并更新", systemImage: "arrow.down.circle")
                                    .frame(maxWidth: .infinity)
                            }
                            .dockActionStyle(.primary)
                            .accessibilityIdentifier("workspace.download-link")
                            if project == nil {
                                Button {
                                    if let url = validatedURL() { page = Page(url: url) }
                                } label: {
                                    Label("在浏览器中打开", systemImage: "safari")
                                        .frame(maxWidth: .infinity)
                                }
                                .dockActionStyle()
                            }
                        }
                    }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } footer: {
                    Text("导入前会检查下载内容是否为有效 IPA。网页链接可以用浏览器打开。")
                }
                if !error.isEmpty { Section { Text(error).font(.footnote) } }
            }
            .navigationTitle(project == nil ? "输入链接" : "从链接更新项目")
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("screen.workspace-link")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .sheet(item: $page) { entry in HTTPSBrowser(url: entry.url).ignoresSafeArea() }
        }
        .dockSheetPresentation()
    }

    private func validatedURL() -> URL? {
        do {
            error = ""
            let typed = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: typed) else { throw DockError.invalid("请输入有效的 HTTPS 链接。") }
            return try SourceURLPolicy.validate(url)
        } catch { self.error = error.localizedDescription; return nil }
    }
}

private struct HTTPSBrowser: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
