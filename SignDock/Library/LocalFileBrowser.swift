import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import RorkSign

struct LocalFileBrowser: View {
    let tools: LocalFileTools
    let folder: URL
    let openPackage: (URL) -> Void
    let addPlugin: (URL) -> Void
    @State private var files: [LocalFileItem] = []
    @State private var search = ""
    @State private var error = ""
    @State private var busy = false
    @State private var picking = false
    @State private var creatingFolder = false
    @State private var renaming: LocalFileItem?
    @State private var deleting: LocalFileItem?
    @State private var transferring: Transfer?
    @State private var name = ""
    @State private var refreshID = UUID()

    private struct Transfer: Identifiable {
        let file: LocalFileItem
        let move: Bool
        var id: URL { file.url }
    }

    var body: some View {
        List {
            if busy { ProgressView("正在处理文件…") }
            if !error.isEmpty { Text(error).font(.footnote) }
            if files.isEmpty && !busy {
                ContentUnavailableView(search.isEmpty ? "文件夹为空" : "没有匹配的文件", systemImage: "folder")
            }
            ForEach(files) { item in
                let icon = item.directory ? "folder" : "doc"
                Group {
                    if item.directory {
                        NavigationLink {
                            LocalFileBrowser(tools: tools, folder: item.url, openPackage: openPackage, addPlugin: addPlugin)
                        } label: {
                            Label(item.name, systemImage: icon).fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        NavigationLink {
                            LocalFileInspector(tools: tools, item: item)
                        } label: {
                            Label(item.name, systemImage: icon).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .contextMenu { actions(item) }
                .disabled(busy)
            }
        }
        .navigationTitle(folder == tools.root ? "文件工具" : folder.lastPathComponent)
        .searchable(text: $search, prompt: "搜索当前目录及子目录")
        .accessibilityIdentifier("screen.file-tools")
        .task(id: search + refreshID.uuidString) { await reload() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("导入文件", systemImage: "square.and.arrow.down") { picking = true }
                    Button("新建文件夹", systemImage: "folder.badge.plus") { name = ""; creatingFolder = true }
                } label: { Label("添加文件", systemImage: "plus") }
                .disabled(busy)
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item, .data], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                run { tools, folder in
                    for url in urls { try tools.importFile(url, into: folder) }
                }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .alert("新建文件夹", isPresented: $creatingFolder) {
            TextField("名称", text: $name)
            Button("新建") {
                let input = name
                run { tools, folder in try tools.makeFolder(input, in: folder) }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("重命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { file in
            TextField("名称", text: $name)
            Button("保存") {
                let input = name
                run { tools, _ in try tools.rename(file, to: input) }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("删除文件？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { file in
            Button("删除", role: .destructive) { run { tools, _ in try tools.remove(file) } }
            Button("取消", role: .cancel) {}
        } message: { file in Text(file.name) }
        .sheet(item: $transferring) { transfer in
            NavigationStack {
                LocalFolderDestination(tools: tools, folder: tools.root, action: transfer.move ? "移动到此处" : "复制到此处") { destination in
                    transferring = nil
                    run { tools, _ in try tools.duplicate(transfer.file, into: destination, move: transfer.move) }
                }
            }
            .dockSheetPresentation()
        }
    }

    @ViewBuilder
    private func actions(_ file: LocalFileItem) -> some View {
        let ext = file.url.pathExtension.lowercased()
        if ["ipa", "tipa", "app"].contains(ext) {
            Button("导入工作区", systemImage: "square.and.pencil") { openPackage(file.url) }
        }
        if PluginKind(file.url) != nil || (!file.directory && ["zip", "deb"].contains(ext)) {
            Button("添加插件到当前项目", systemImage: "puzzlepiece") { addPlugin(file.url) }
        }
        if !file.directory { ShareLink(item: file.url) }
        Button("重命名", systemImage: "pencil") { name = file.name; renaming = file }
        Button("复制到…", systemImage: "document.on.document") { transferring = Transfer(file: file, move: false) }
        Button("移动到…", systemImage: "folder") { transferring = Transfer(file: file, move: true) }
        Button("压缩为 ZIP", systemImage: "doc.zipper") { run { tools, _ in try tools.archive(file) } }
        if !file.directory, ["zip", "ipa", "tipa"].contains(ext) {
            Button("解压到新文件夹", systemImage: "archivebox") { run { tools, _ in try tools.extract(file) } }
        }
        Button(role: .destructive) { deleting = file } label: { Label("删除", systemImage: "trash") }
    }

    private func reload() async {
        let value = search
        let tools = tools, folder = folder
        do {
            let next = try await Task.detached(priority: .userInitiated) { try tools.list(folder, search: value) }.value
            if !Task.isCancelled, search == value { files = next }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func run(_ work: @escaping @Sendable (LocalFileTools, URL) throws -> Void) {
        guard !busy else { return }
        busy = true
        error = ""
        let tools = tools, folder = folder
        Task {
            defer { busy = false; refreshID = UUID() }
            do { try await Task.detached(priority: .userInitiated) { try work(tools, folder) }.value }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct LocalFolderDestination: View {
    let tools: LocalFileTools
    let folder: URL
    let action: String
    let selected: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [LocalFileItem] = []
    @State private var error = ""

    var body: some View {
        List {
            Section {
                Button(action) { selected(folder) }
                    .dockActionStyle(.primary)
            } footer: { Text(folder.lastPathComponent) }
            ForEach(folders) { child in
                NavigationLink {
                    Self(tools: tools, folder: child.url, action: action, selected: selected)
                } label: { Label(child.name, systemImage: "folder") }
            }
            if !error.isEmpty { Text(error) }
        }
        .navigationTitle("选择文件夹")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        }
        .task {
            let tools = tools, folder = folder
            do {
                folders = try await Task.detached { try tools.list(folder).filter(\.directory) }.value
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct LocalFileInspector: View {
    let tools: LocalFileTools
    let item: LocalFileItem
    @State private var preview: URL?
    @State private var text: String?
    @State private var plist = false
    @State private var hex = ""
    @State private var editableHex: String?
    @State private var dependencies: [String] = []
    @State private var editing = false
    @State private var editingHex = false
    @State private var error = ""

    var body: some View {
        Form {
            Section {
                LabeledContent("大小", value: ByteCountFormatter.string(fromByteCount: Int64(item.size), countStyle: .file))
                Button("系统预览", systemImage: "eye") {
                    do { preview = try tools.checked(item.url) }
                    catch { self.error = error.localizedDescription }
                }
            }
            if let text {
                Section(plist ? "属性列表" : "文本") {
                    Text(text).font(.caption.monospaced()).textSelection(.enabled)
                    Button("编辑文本", systemImage: "pencil") { editing = true }
                }
            }
            if !dependencies.isEmpty {
                Section("Mach-O 动态库依赖") {
                    ForEach(Array(dependencies.enumerated()), id: \.offset) { dependency in
                        Text(dependency.element).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            }
            if !hex.isEmpty {
                Section("十六进制 · 前 4096 字节") {
                    ScrollView(.horizontal) {
                        Text(hex).font(.caption.monospaced()).textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if editableHex != nil {
                        Button("编辑字节", systemImage: "number") { editingHex = true }
                    }
                }
            }
            if !error.isEmpty { Section { Text(error).font(.footnote) } }
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .quickLookPreview($preview)
        .task { await read() }
        .sheet(isPresented: $editing, onDismiss: { Task { await read() } }) {
            if let text {
                LocalTextEditor(tools: tools, item: item, content: text, plist: plist)
            }
        }
        .sheet(isPresented: $editingHex, onDismiss: { Task { await read() } }) {
            if let editableHex {
                LocalHexEditor(tools: tools, item: item, content: editableHex)
            }
        }
    }

    private func read() async {
        let tools = tools, item = item
        do {
            let data = try await Task.detached(priority: .userInitiated) {
                let url = try tools.checked(item.url)
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let prefix = try handle.read(upToCount: 4096) ?? Data()
                let machO = MachOSigningVerification.isMachO(Data(prefix.prefix(4)))
                let limit = machO ? 64_000_000 : 128_000
                let entire = size <= limit ? try Data(contentsOf: url, options: .mappedIfSafe) : nil
                let rows = stride(from: 0, to: prefix.count, by: 16).map { offset in
                    let bytes = prefix[offset..<min(prefix.count, offset + 16)]
                    let ascii = String(decoding: bytes.map { (32...126).contains($0) ? $0 : 46 }, as: UTF8.self)
                    let codes = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
                    return String(format: "%08X  ", offset) + codes.padding(toLength: 47, withPad: " ", startingAt: 0) + "  " + ascii
                }
                let editable = !machO && size <= 4096 ? prefix.map { String(format: "%02X", $0) }.joined(separator: " ") : nil
                if machO, let entire, let entries = try? RorkSigner.dylibLoadCommands(in: entire) {
                    return (rows.joined(separator: "\n"), nil as String?, false, entries.map { $0.path + ($0.weak ? "  (weak)" : "") }, editable)
                }
                if url.pathExtension.lowercased() == "plist", let entire,
                   let value = try? PropertyListSerialization.propertyList(from: entire, options: [], format: nil),
                   let xml = try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0) {
                    return (rows.joined(separator: "\n"), String(decoding: xml, as: UTF8.self), true, [String](), editable)
                }
                let utf8 = entire.flatMap { $0.contains(0) ? nil : String(data: $0, encoding: .utf8) }
                return (rows.joined(separator: "\n"), utf8, false, [String](), editable)
            }.value
            if !Task.isCancelled { (hex, text, plist, dependencies, editableHex) = data }
        } catch { self.error = error.localizedDescription }
    }
}

private struct LocalHexEditor: View {
    let tools: LocalFileTools
    let item: LocalFileItem
    @State var content: String
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $content)
                        .font(.body.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.characters)
                        .frame(minHeight: 280)
                } footer: { Text("每个字节输入两位十六进制，可以用空格分隔。") }
                if !error.isEmpty { Text(error).font(.footnote) }
            }
            .navigationTitle("编辑字节")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do {
                            let bytes = try LocalFileTools.hexBytes(content)
                            try bytes.write(to: tools.checked(item.url), options: .atomic)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }
            }
        }
        .dockSheetPresentation()
    }
}

private struct LocalTextEditor: View {
    let tools: LocalFileTools
    let item: LocalFileItem
    @State var content: String
    let plist: Bool
    @State private var find = ""
    @State private var replacement = ""
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("查找与替换") {
                    TextField("查找", text: $find)
                    TextField("替换为", text: $replacement)
                    Button("全部替换") { content = content.replacingOccurrences(of: find, with: replacement) }
                        .disabled(find.isEmpty)
                }
                TextEditor(text: $content).font(.body.monospaced()).frame(minHeight: 280)
                if !error.isEmpty { Text(error).font(.footnote) }
            }
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() } }
            }
        }
        .dockSheetPresentation()
    }

    private func save() {
        do {
            let url = try tools.checked(item.url)
            var data = Data(content.utf8)
            guard data.count <= 128_000 else { throw DockError.invalid("文本编辑上限为 128 KB。") }
            if plist {
                var format = PropertyListSerialization.PropertyListFormat.xml
                _ = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), options: [], format: &format)
                let value = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
                data = try PropertyListSerialization.data(fromPropertyList: value, format: format, options: 0)
            }
            try data.write(to: url, options: .atomic)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
