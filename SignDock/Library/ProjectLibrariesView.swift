import SwiftUI
import UniformTypeIdentifiers

struct ProjectLibrariesView: View {
    @ObservedObject var workspace: SigningWorkspaceModel
    @State private var choosing = false
    @State private var removing: ProjectLibrary?

    var body: some View {
        List {
            Section {
                Button("添加 .dylib", systemImage: "plus") { choosing = true }
                    .dockActionStyle(.primary)
                    .accessibilityIdentifier("project-libraries.import")
                if workspace.busy { ProgressView("正在验证动态库…") }
            } footer: {
                Text("添加自己开发或获准使用的动态库。选择链接的目标 App 或扩展，SignDock 会在签名时一起验证。")
            }
            ForEach($workspace.libraries) { $library in
                Section {
                    Toggle(library.fileName, isOn: $library.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Picker("目标组件", selection: $library.componentBundle) {
                        ForEach(workspace.info?.components ?? []) { component in
                            Text(component.bundle).tag(component.bundle)
                        }
                        if workspace.info?.components.contains(where: { $0.bundle == library.componentBundle }) != true {
                            Text("请选择新目标组件").tag(library.componentBundle)
                        }
                    }
                    Toggle("弱链接", isOn: $library.weak)
                    Button("移除动态库", role: .destructive) { removing = library }
                }
            }
            if !workspace.message.isEmpty { Section { Text(workspace.message).font(.footnote) } }
        }
        .disabled(workspace.busy || workspace.isAutomating)
        .navigationTitle("动态库")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.data, .item]) { result in
            switch result {
            case .success(let url): Task { await workspace.importLibrary(url) }
            case .failure(let error): workspace.message = error.localizedDescription
            }
        }
        .confirmationDialog("移除此项目的库文件？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { library in
            Button("移除", role: .destructive) { workspace.removeLibrary(library) }
            Button("取消", role: .cancel) {}
        } message: { library in Text(library.fileName) }
    }
}
