import SwiftUI

struct SourceManagerView: View {
    @ObservedObject var store: SourceStore
    @ObservedObject var library: IPALibraryStore
    let onOpen: (URL) -> Void
    let onInstall: (URL) -> Void
    @State private var adding = false
    @State private var url = ""
    @State private var message = ""
    @State private var pendingDelete: SourceRecord?
    @State private var search = ""
    @State private var showSearch = false

    var body: some View {
        List {
            Section {
                if store.sources.isEmpty {
                    ContentUnavailableView {
                        Label { Text("No software sources", tableName: "Library") } icon: { Image(systemName: "square.stack.3d.up") }
                    } description: { Text("Add an HTTPS source containing IPA download links.", tableName: "Library") }
                }
                ForEach(store.sources) { source in
                    NavigationLink {
                        SourceDetailView(store: store, library: library, sourceID: source.id, onOpen: onOpen, onInstall: onInstall)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(source.name).font(.headline)
                            Text(SourceURLPolicy.display(source.url)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            if let releases = source.gitHubAssets {
                                Text("GitHub Releases · \(releases.count) 个附件").font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("\(source.apps.count) applications", tableName: "Library").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 3)
                    }
                    .swipeActions {
                        Button(role: .destructive) { pendingDelete = source } label: {
                            Label { Text("Remove", tableName: "Library") } icon: { Image(systemName: "trash") }
                        }
                    }
                    .confirmationDialog(String(localized: "Remove this source?", table: "Library"), isPresented: removePresented(for: source), titleVisibility: .visible) {
                        Button(String(localized: "Remove", table: "Library"), role: .destructive) {
                            pendingDelete = nil
                            do { try store.remove(source) } catch { message = error.localizedDescription }
                        }
                    } message: {
                        Text("Downloaded IPA files remain in your file library.", tableName: "Library")
                    }
                }
            } footer: {
                Text("支持 AltStore JSON 和公开的 GitHub Releases。")
            }
            if let error = store.lastError { Section { Text(error).foregroundStyle(.red) } }
            if !message.isEmpty { Section { Text(message).foregroundStyle(.red) } }
            if let name = store.downloadingName {
                DownloadStatusView(name: name, progress: store.downloadProgress, cancel: store.cancelDownload)
            }
        }
        .accessibilityIdentifier("screen.sources")
        .navigationTitle(Text("Sources", tableName: "Library"))
        .navigationDestination(isPresented: $showSearch) {
            List {
                if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("搜索全部软件源", systemImage: "magnifyingglass")
                } else {
                    searchResults
                }
            }
            .navigationTitle("搜索软件源")
            .searchable(text: $search, prompt: "应用名、Bundle ID 或附件")
        }
        .refreshable {
            for source in store.sources {
                do { try await store.refresh(source) }
                catch { message = error.localizedDescription }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSearch = true } label: { Label("搜索全部软件源", systemImage: "magnifyingglass") }
                    .disabled(store.sources.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { adding = true } label: {
                    Label { Text("Add source", tableName: "Library") } icon: { Image(systemName: "plus") }
                }
                .disabled(store.adding)
                .accessibilityIdentifier("action.add-source")
            }
        }
        .sheet(isPresented: $adding) {
            NavigationStack {
                Form {
                    Section {
                        TextField("https://example.com/apps.json", text: $url)
                            .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityLabel(Text("Source URL", tableName: "Library"))
                        if store.adding { ProgressView { Text("Adding source…", tableName: "Library") } }
                        if !message.isEmpty { Text(message).foregroundStyle(.red) }
                    } footer: { Text("Only this source's catalog is fetched when you add it. IPA downloads start when you choose a version.", tableName: "Library") }
                }
                .accessibilityIdentifier("screen.add-source")
                .navigationTitle(Text("Add source", tableName: "Library"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", table: "Library")) { adding = false }.disabled(store.adding)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Add", table: "Library")) {
                            message = ""
                            Task {
                                do { _ = try await store.add(url); url = ""; adding = false }
                                catch { message = error.localizedDescription }
                            }
                        }.disabled(store.adding || url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .interactiveDismissDisabled(store.adding)
            }
            .dockSheetPresentation(compact: true)
        }
    }

    private var searchResults: some View {
        ForEach(store.sources) { source in
            let matches = source.apps.filter {
                $0.name.localizedStandardContains(search) || $0.bundleIdentifier.localizedStandardContains(search)
            }
            let assets = (source.gitHubAssets ?? []).filter {
                $0.fileName.localizedStandardContains(search) || $0.tag.localizedStandardContains(search)
            }
            if !matches.isEmpty || !assets.isEmpty {
                Section(source.name) {
                    ForEach(matches) { app in
                        NavigationLink(app.name) {
                            SourceApplicationView(store: store, library: library, sourceID: source.id, appID: app.id,
                                onOpen: onOpen, onInstall: onInstall)
                        }
                    }
                    ForEach(assets) { asset in
                        NavigationLink(asset.fileName) {
                            GitHubAssetView(store: store, library: library, source: source, asset: asset, onOpen: onOpen, onInstall: onInstall)
                        }
                    }
                }
            }
        }
    }

    private func removePresented(for source: SourceRecord) -> Binding<Bool> {
        Binding(get: { pendingDelete?.id == source.id }, set: { presented in
            if !presented, pendingDelete?.id == source.id { pendingDelete = nil }
        })
    }
}

private struct SourceDetailView: View {
    @ObservedObject var store: SourceStore
    @ObservedObject var library: IPALibraryStore
    let sourceID: UUID
    let onOpen: (URL) -> Void
    let onInstall: (URL) -> Void
    @State private var search = ""
    @State private var message = ""

    var body: some View {
        Group {
            if let source = store.sources.first(where: { $0.id == sourceID }) {
                List {
                    Section {
                        Text(source.name).font(.title2.bold())
                        DockDetailValue(title: String(localized: "Source URL", table: "Library"), value: SourceURLPolicy.display(source.url))
                        LabeledContent { Text(source.refreshedAt, format: .dateTime.month().day().hour().minute()) } label: { Text("Last refreshed", tableName: "Library") }
                        if store.refreshingIDs.contains(sourceID) {
                            ProgressView { Text("Refreshing source…", tableName: "Library") }
                        }
                        if !message.isEmpty { Text(message).foregroundStyle(.red) }
                    }
                    if let assets = source.gitHubAssets {
                        Section("发布附件") {
                            let matches = assets.filter { search.isEmpty || $0.fileName.localizedStandardContains(search) || $0.tag.localizedStandardContains(search) }
                            if matches.isEmpty { Text("没有可用的 IPA 或 TIPA 附件。").foregroundStyle(.secondary) }
                            ForEach(matches) { asset in
                                NavigationLink {
                                    GitHubAssetView(store: store, library: library, source: source, asset: asset, onOpen: onOpen, onInstall: onInstall)
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(asset.fileName).font(.headline)
                                        Text(asset.tag).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } else { Section {
                        ForEach(source.apps.filter { search.isEmpty || $0.name.localizedStandardContains(search) || $0.bundleIdentifier.localizedStandardContains(search) }) { app in
                            NavigationLink {
                                SourceApplicationView(store: store, library: library, sourceID: sourceID, appID: app.id, onOpen: onOpen, onInstall: onInstall)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(app.name).font(.headline)
                                    if let subtitle = app.subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                                    Text(app.bundleIdentifier).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                }.padding(.vertical, 3)
                            }
                        }
                    } header: { Text("Applications", tableName: "Library") } }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            message = ""
                            Task { do { try await store.refresh(source) } catch { message = error.localizedDescription } }
                        } label: {
                            Label { Text("Refresh source", tableName: "Library") } icon: { Image(systemName: "arrow.clockwise") }
                        }
                        .disabled(store.refreshingIDs.contains(sourceID))
                    }
                }
            } else {
                ContentUnavailableView { Label { Text("Source removed", tableName: "Library") } icon: { Image(systemName: "square.stack.3d.up") } }
            }
        }
        .navigationTitle(Text("Source details", tableName: "Library"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: Text("Name or Bundle ID", tableName: "Library"))
    }
}

private struct GitHubAssetView: View {
    @ObservedObject var store: SourceStore
    @ObservedObject var library: IPALibraryStore
    let source: SourceRecord
    let asset: GitHubReleaseAsset
    let onOpen: (URL) -> Void
    let onInstall: (URL) -> Void
    @State private var error = ""

    var body: some View {
        List {
            Section {
                DockDetailValue(title: "附件", value: asset.fileName)
                DockDetailValue(title: "发布标签", value: asset.tag, monospaced: true)
                LabeledContent("大小", value: ByteCountFormatter.string(fromByteCount: asset.size, countStyle: .file))
                if let hash = asset.sha256 { DockDetailValue(title: "SHA-256", value: hash, monospaced: true) }
                if let notes = asset.notes { Text(notes).font(.footnote).textSelection(.enabled) }
            }
            Section {
                Button("下载并导入", systemImage: "arrow.down.circle") { download(then: onOpen) }
                    .dockActionStyle(.primary)
                Button("签名并安装", systemImage: "arrow.down.app") { download(then: onInstall) }
                    .dockActionStyle()
            }.disabled(store.downloadingName != nil)
            if let name = store.downloadingName {
                DownloadStatusView(name: name, progress: store.downloadProgress, cancel: store.cancelDownload)
            }
            if !error.isEmpty { Section { Text(error).font(.footnote) } }
        }
        .navigationTitle("GitHub Releases")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func download(then completion: @escaping (URL) -> Void) {
        error = ""
        Task {
            do {
                let item = try await store.downloadGitHubAsset(asset, source: source, library: library)
                completion(try library.fileURL(for: item))
            } catch is CancellationError { error = "下载已取消。" }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct SourceApplicationView: View {
    @ObservedObject var store: SourceStore
    @ObservedObject var library: IPALibraryStore
    let sourceID: UUID
    let appID: String
    let onOpen: (URL) -> Void
    let onInstall: (URL) -> Void
    @State private var message = ""
    @State private var downloadTask: Task<Void, Never>?

    var body: some View {
        Group {
            if let source = store.sources.first(where: { $0.id == sourceID }),
               let app = source.apps.first(where: { $0.id == appID }) {
                List {
                    Section {
                        Text(app.name).font(.title2.bold())
                        Text(app.bundleIdentifier).font(.caption.monospaced()).textSelection(.enabled)
                        if let developer = app.developerName { Text(developer).foregroundStyle(.secondary) }
                        if let description = app.appDescription { Text(description) }
                    } footer: { Text("Descriptions and release details are supplied by the source.", tableName: "Library") }
                    if let downloading = store.downloadingName {
                        DownloadStatusView(name: downloading, progress: store.downloadProgress) {
                            downloadTask?.cancel()
                            store.cancelDownload()
                        }
                    }
                    if !message.isEmpty { Section { Text(message).foregroundStyle(.red) } }
                    Section {
                        if app.releases.isEmpty { Text("No IPA release is available.", tableName: "Library") }
                        ForEach(app.releases) { release in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(release.version + (release.buildVersion.map { " (\($0))" } ?? "")).font(.headline)
                                if let size = release.size { Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).font(.caption).foregroundStyle(.secondary) }
                                if let minimum = release.minimumOSVersion { Text("iOS \(minimum) or later", tableName: "Library").font(.caption) }
                                if let description = release.releaseDescription { Text(description).font(.subheadline) }
                                Text(release.downloadURL.host ?? "HTTPS").font(.caption).foregroundStyle(.secondary)
                                if release.sha256 == nil {
                                    Text("No SHA-256 checksum was supplied. The publisher is unverified.", tableName: "Library").font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text("The download will be checked against the source's SHA-256. The publisher is unverified.", tableName: "Library").font(.caption).foregroundStyle(.secondary)
                                }
                                Button {
                                    download(release, app: app, source: source, completion: onOpen)
                                } label: {
                                    Label { Text("Download and import", tableName: "Library") } icon: { Image(systemName: "arrow.down.circle") }
                                }
                                .dockActionStyle(.secondary)
                                .disabled(store.downloadingName != nil)
                                Button {
                                    download(release, app: app, source: source, completion: onInstall)
                                } label: { Label("签名并安装", systemImage: "arrow.down.app") }
                                .dockActionStyle(.secondary)
                                .disabled(store.downloadingName != nil)
                            }.padding(.vertical, 5)
                        }
                    } header: { Text("Versions", tableName: "Library") }
                }
            } else {
                ContentUnavailableView { Label { Text("Application unavailable", tableName: "Library") } icon: { Image(systemName: "app.dashed") } }
            }
        }
        .navigationTitle(Text("Application", tableName: "Library"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func download(_ release: SourceRelease, app: SourceApplication, source: SourceRecord, completion: @escaping (URL) -> Void) {
        message = ""
        downloadTask = Task {
            defer { downloadTask = nil }
            do {
                let item = try await store.download(release, app: app, source: source, library: library)
                completion(try library.fileURL(for: item))
            } catch is CancellationError {
                message = String(localized: "Download cancelled.", table: "Library")
            } catch { message = error.localizedDescription }
        }
    }
}

private struct DownloadStatusView: View {
    let name: String
    let progress: TransferProgress?
    let cancel: () -> Void

    var body: some View {
        Section {
            Text(name).font(.headline)
            if let fraction = progress?.fraction {
                ProgressView(value: fraction)
                    .accessibilityLabel(Text("Downloading \(name)", tableName: "Library"))
            } else {
                ProgressView()
                    .accessibilityLabel(Text("Downloading \(name)", tableName: "Library"))
            }
            if let progress { Text(ByteCountFormatter.string(fromByteCount: progress.received, countStyle: .file)).font(.caption).foregroundStyle(.secondary) }
            Button(String(localized: "Cancel download", table: "Library"), role: .cancel, action: cancel)
                .dockActionStyle(.secondary)
        } header: { Text("Downloading", tableName: "Library") }
    }
}
