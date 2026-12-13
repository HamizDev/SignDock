import SwiftUI
import UniformTypeIdentifiers

struct IPAFileManagerView: View {
    @ObservedObject var store: IPALibraryStore
    let onOpen: (URL) -> Void
    let onImportPackage: (URL) -> Void
    let onImportPlugin: (URL) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var search = ""
    @State private var filter: LibraryItem.Kind?
    @State private var sort = FileSort.newest
    @State private var importing = false
    @State private var busy = false
    @State private var message = ""
    @State private var pendingDelete: LibraryItem?

    private enum FileSort: String, CaseIterable { case newest, name, size }

    private var filteredItems: [LibraryItem] {
        let filtered = store.items.filter {
            (filter == nil || $0.kind == filter) &&
            (search.isEmpty || $0.displayName.localizedStandardContains(search) || $0.bundleIdentifier.localizedStandardContains(search))
        }
        switch sort {
        case .newest: return filtered.sorted { $0.importedAt > $1.importedAt }
        case .name: return filtered.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        case .size: return filtered.sorted { $0.size > $1.size }
        }
    }

    var body: some View {
        List {
            Section {
                LabeledContent {
                    Text(ByteCountFormatter.string(fromByteCount: store.totalBytes, countStyle: .file))
                } label: { Text("Storage used", tableName: "Library") }
                if dynamicTypeSize.isAccessibilitySize {
                    fileTypePicker.pickerStyle(.menu)
                } else {
                    fileTypePicker.pickerStyle(.segmented)
                }
                if busy { ProgressView { Text("Importing IPA…", tableName: "Library") } }
                NavigationLink {
                    let tools = LocalFileTools()
                    LocalFileBrowser(tools: tools, folder: tools.root, openPackage: onImportPackage, addPlugin: onImportPlugin)
                } label: {
                    Label("文件工具", systemImage: "folder.badge.gearshape")
                }
                .accessibilityIdentifier("files.tools")
                if let error = store.lastError { Text(error).foregroundStyle(.red) }
                if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            } footer: {
                Text("Original, edited and signed IPA files stay in SignDock's Documents folder. Certificates are stored separately.", tableName: "Library")
            }
            Section {
                if filteredItems.isEmpty {
                    ContentUnavailableView {
                        Label { Text("No IPA files", tableName: "Library") } icon: { Image(systemName: "doc.zipper") }
                    } description: { Text("Import an IPA or download one from a software source.", tableName: "Library") }
                } else {
                    ForEach(filteredItems) { item in
                        NavigationLink {
                            IPAFileDetailView(store: store, itemID: item.id, onOpen: onOpen)
                        } label: { LibraryFileRow(item: item) }
                        .swipeActions {
                            Button(role: .destructive) { pendingDelete = item } label: {
                                Label { Text("Delete", tableName: "Library") } icon: { Image(systemName: "trash") }
                            }
                        }
                        .confirmationDialog(String(localized: "Delete this IPA?", table: "Library"), isPresented: deletePresented(for: item), titleVisibility: .visible) {
                            Button(role: .destructive) {
                                pendingDelete = nil
                                do { try store.remove(item) } catch { message = error.localizedDescription }
                            } label: { Text("Delete", tableName: "Library") }
                        } message: {
                            Text("This removes only the copy stored in SignDock.", tableName: "Library")
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("screen.files")
        .navigationTitle(Text("Files", tableName: "Library"))
        .searchable(text: $search, prompt: Text("Name or Bundle ID", tableName: "Library"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker(selection: $sort) {
                        Text("Newest first", tableName: "Library").tag(FileSort.newest)
                        Text("Name", tableName: "Library").tag(FileSort.name)
                        Text("Largest first", tableName: "Library").tag(FileSort.size)
                    } label: { Text("Sort", tableName: "Library") }
                } label: {
                    Label { Text("Sort", tableName: "Library") } icon: { Image(systemName: "arrow.up.arrow.down") }
                }
            }
            if #available(iOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { importing = true } label: {
                    Label { Text("Import IPA", tableName: "Library") } icon: { Image(systemName: "plus") }
                }
                .disabled(busy)
                .accessibilityIdentifier("action.import-ipa")
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: WorkspaceView.importTypes, allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                busy = true
                message = ""
                Task {
                    defer { busy = false }
                    var imported = 0
                    var failures = 0
                    var firstError = ""
                    for url in urls {
                        do { _ = try await store.importIPA(at: url); imported += 1 }
                        catch { failures += 1; if firstError.isEmpty { firstError = error.localizedDescription } }
                    }
                    if failures == 0 {
                        message = String(localized: "Imported \(imported) IPA files.", table: "Library")
                    } else {
                        message = String(localized: "Imported \(imported); failed \(failures). \(firstError)", table: "Library")
                    }
                }
            case .failure(let error): message = error.localizedDescription
            }
        }
    }

    private var fileTypePicker: some View {
        Picker(selection: $filter) {
            Text("All", tableName: "Library").tag(Optional<LibraryItem.Kind>.none)
            Text("Original", tableName: "Library").tag(Optional(LibraryItem.Kind.original))
            Text("Edited", tableName: "Library").tag(Optional(LibraryItem.Kind.edited))
            Text("Signed", tableName: "Library").tag(Optional(LibraryItem.Kind.signed))
        } label: { Text("File type", tableName: "Library") }
    }

    private func deletePresented(for item: LibraryItem) -> Binding<Bool> {
        Binding(get: { pendingDelete?.id == item.id }, set: { presented in
            if !presented, pendingDelete?.id == item.id { pendingDelete = nil }
        })
    }
}

private struct LibraryFileRow: View {
    let item: LibraryItem
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: item.kind == .signed ? "checkmark.seal" : "doc.zipper")
                .font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayName).font(.headline).fixedSize(horizontal: false, vertical: true)
                Text(item.bundleIdentifier).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 4) { metadata }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { metadata }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 4) { metadata }
                        }
                    }
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var metadata: some View {
        LibraryKindLabel(kind: item.kind)
        Text(item.version)
        Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
    }
}

struct LibraryKindLabel: View {
    let kind: LibraryItem.Kind
    var body: some View {
        switch kind {
        case .original: Text("Original", tableName: "Library")
        case .edited: Text("Edited", tableName: "Library")
        case .signed: Text("Signed", tableName: "Library")
        }
    }
}

private struct IPAFileDetailView: View {
    @ObservedObject var store: IPALibraryStore
    let itemID: UUID
    let onOpen: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var renaming = false
    @State private var name = ""
    @State private var deleting = false
    @State private var message = ""
    @State private var installInfo: IPAInfo?
    @State private var showingInstall = false

    var body: some View {
        Group {
            if let item = store.items.first(where: { $0.id == itemID }) {
                Form {
                    Section {
                        Text(item.displayName).font(.title2.bold())
                        DockDetailValue(title: "Bundle ID", value: item.bundleIdentifier, monospaced: true)
                        LabeledContent { Text(item.version + " (" + item.build + ")") } label: { Text("Version", tableName: "Library") }
                        LabeledContent { LibraryKindLabel(kind: item.kind) } label: { Text("File type", tableName: "Library") }
                        LabeledContent { Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)) } label: { Text("Size", tableName: "Library") }
                        LabeledContent { Text(item.importedAt, format: .dateTime.year().month().day().hour().minute()) } label: { Text("Imported", tableName: "Library") }
                    }
                    Section {
                        DockGlassGroup {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 12) { fileActions(for: item) }
                                    .fixedSize(horizontal: true, vertical: false)
                                VStack(alignment: .leading, spacing: 12) { fileActions(for: item) }
                            }
                        }
                        Button { name = item.displayName; renaming = true } label: {
                            Label { Text("Rename", tableName: "Library") } icon: { Image(systemName: "pencil") }
                        }
                        Button(role: .destructive) { deleting = true } label: {
                            Label { Text("Delete", tableName: "Library") } icon: { Image(systemName: "trash") }
                        }
                        .confirmationDialog(String(localized: "Delete this IPA?", table: "Library"), isPresented: $deleting, titleVisibility: .visible) {
                            Button(String(localized: "Delete", table: "Library"), role: .destructive) {
                                do { try store.remove(item); dismiss() } catch { message = error.localizedDescription }
                            }
                        }
                    }
                    Section {
                        Text(item.sha256).font(.caption.monospaced()).textSelection(.enabled)
                        if let source = item.sourceURL { Text(SourceURLPolicy.display(source)).font(.caption).textSelection(.enabled) }
                        if item.matchedSourceChecksum {
                            Text("The file matched the source's SHA-256. This does not authenticate the publisher.", tableName: "Library")
                        } else {
                            Text("This hash records the imported file. The publisher has not been authenticated.", tableName: "Library")
                        }
                    } header: { Text("SHA-256", tableName: "Library") }
                    if !message.isEmpty { Section { Text(message).foregroundStyle(.red) } }
                }
                .alert(String(localized: "Rename IPA", table: "Library"), isPresented: $renaming) {
                    TextField(String(localized: "File name", table: "Library"), text: $name)
                    Button(String(localized: "Save", table: "Library")) {
                        do { try store.rename(item, to: name) } catch { message = error.localizedDescription }
                    }
                    Button(String(localized: "Cancel", table: "Library"), role: .cancel) {}
                }
                .navigationDestination(isPresented: $showingInstall) {
                    if let info = installInfo, let file = try? store.fileURL(for: item) {
                        InstallView(file: file, info: info, hash: item.sha256, promptToInstall: true)
                    }
                }
            } else {
                ContentUnavailableView { Label { Text("File removed", tableName: "Library") } icon: { Image(systemName: "doc") } }
            }
        }
        .navigationTitle(Text("IPA details", tableName: "Library"))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func fileActions(for item: LibraryItem) -> some View {
        Button {
            do { onOpen(try store.fileURL(for: item)) } catch { message = error.localizedDescription }
        } label: {
            Label { Text("Open in workspace", tableName: "Library") } icon: { Image(systemName: "square.and.pencil") }
                .fixedSize(horizontal: false, vertical: true)
        }
        .dockActionStyle(.primary)
        if let url = try? store.fileURL(for: item) {
            if item.kind == .signed {
                Button {
                    Task {
                        do {
                            installInfo = try await Task.detached(priority: .userInitiated) { try IPAEditor.inspect(url) }.value
                            showingInstall = true
                        } catch { message = error.localizedDescription }
                    }
                } label: { Label("安装", systemImage: "arrow.down.app") }
                    .dockActionStyle(.secondary)
            }
            ShareLink(item: url) {
                Label { Text("Share IPA", tableName: "Library") } icon: { Image(systemName: "square.and.arrow.up") }
                    .fixedSize(horizontal: false, vertical: true)
            }
            .dockActionStyle(.secondary)
        }
    }
}
