import SwiftUI
import UniformTypeIdentifiers

struct ProjectLibrariesView: View {
    @ObservedObject var workspace: SigningWorkspaceModel
    @State private var choosing = false
    @State private var removing: ProjectLibrary?

    var body: some View {
        List {
            Section {
                Button("导入插件", systemImage: "plus") { choosing = true }
                    .dockActionStyle(.primary)
                    .accessibilityIdentifier("project-libraries.import")
                if workspace.busy { ProgressView("正在检查插件包…") }
                if !workspace.message.isEmpty { Text(workspace.message).font(.footnote) }
            } footer: {
                Text("支持 .dylib、.framework、资源 .bundle、ZIP 和 DEB。为导入的项目选择目标 App 或扩展，签名时会一起校验。")
            }
            ForEach($workspace.libraries) { $library in
                Section {
                    Toggle(library.fileName, isOn: $library.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if let source = library.packageName {
                        LabeledContent("来源", value: source)
                    }
                    Picker("目标组件", selection: $library.componentBundle) {
                        ForEach(workspace.info?.components ?? []) { component in
                            Text(component.bundle).tag(component.bundle)
                        }
                        if workspace.info?.components.contains(where: { $0.bundle == library.componentBundle }) != true {
                            Text("请选择新目标组件").tag(library.componentBundle)
                        }
                    }
                    if PluginKind(library.file) != .resources { Toggle("弱链接", isOn: $library.weak) }
                    Button("移除插件", role: .destructive) { removing = library }
                }
            }
        }
        .disabled(workspace.busy || workspace.isAutomating)
        .accessibilityIdentifier("screen.project-libraries")
        .navigationTitle("插件与动态库")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.item, .folder, .package]) { result in
            switch result {
            case .success(let url): Task { await workspace.importPlugin(url) }
            case .failure(let error): workspace.message = error.localizedDescription
            }
        }
        .confirmationDialog("移除此项目的插件？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { library in
            Button("移除", role: .destructive) { workspace.removeLibrary(library) }
            Button("取消", role: .cancel) {}
        } message: { library in Text(library.fileName) }
    }
}
