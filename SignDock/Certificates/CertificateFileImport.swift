import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum CertificateImportSource: String, Identifiable {
    case identity, profile, folder
    var id: String { rawValue }

    // Providers don't consistently declare a UTI for these files. Ask for the
    // concrete types and permit generic items too. Validate after selection.
    var contentTypes: [UTType] {
        guard self != .folder else { return [.folder] }
        var types: [UTType] = [.pkcs12, .zip]
        for ext in ["p12", "pfx", "mobileprovision", "provisionprofile"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) { types.append(type) }
            for type in UTType.types(tag: ext, tagClass: .filenameExtension, conformingTo: nil)
                where !types.contains(type) { types.append(type) }
        }
        for type in [UTType.data, .item] where !types.contains(type) { types.append(type) }
        return types
    }
}

enum CertificateFileKind: Sendable {
    case identity, profile, archive

    init?(url: URL) {
        switch url.pathExtension.lowercased() {
        case "p12", "pfx": self = .identity
        case "mobileprovision", "provisionprofile": self = .profile
        case "zip": self = .archive
        default: return nil
        }
    }

    var limit: Int {
        switch self {
        case .identity: 100_000
        case .profile: 1_000_000
        case .archive: 8_000_000
        }
    }
}

enum CertificateFileError: LocalizedError {
    case unsupported, unreadable, empty
    var errorDescription: String? {
        switch self {
        case .unsupported:
            return certificateText("请选择 .p12、.pfx、.mobileprovision、.provisionprofile 或证书 ZIP。",
                "Select a .p12, .pfx, .mobileprovision, .provisionprofile or certificate ZIP.")
        case .unreadable:
            return certificateText("无法读取文件。请在“文件”中下载到本机，再从文件夹导入。",
                "Unable to read the file. Download it in Files, then import from its folder.")
        case .empty: return certificateText("所选文件为空。", "The selected file is empty.")
        }
    }
}

struct CertificateImportFile: Identifiable, Sendable {
    let url: URL
    let folder: URL?
    var id: URL { url }

    // Only an explicit folder selection permits enumeration. Do not recurse,
    // retain bookmarks, or read the contents of unselected files.
    static func entries(in folder: URL) throws -> [Self] {
        try coordinated(url: folder, scope: folder) { root in
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
            let children = try FileManager.default.contentsOfDirectory(at: root,
                includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            return children.compactMap { child -> Self? in
                guard CertificateFileKind(url: child) != nil,
                      let info = try? child.resourceValues(forKeys: keys),
                      info.isRegularFile == true, info.isSymbolicLink != true else { return nil }
                return Self(url: folder.appendingPathComponent(child.lastPathComponent), folder: folder)
            }.sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
        }
    }

    func read() throws -> (kind: CertificateFileKind, bytes: Data) {
        // Individual picks are imported copies. Only remove copies inside our
        // temporary directory. Never delete the original or a folder selection.
        defer {
            if folder == nil, url.isFileURL,
               url.resolvingSymlinksInPath().path.hasPrefix(FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path + "/"),
               (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                try? FileManager.default.removeItem(at: url)
            }
        }
        guard let kind = CertificateFileKind(url: url) else { throw CertificateFileError.unsupported }
        let bytes = try Self.coordinated(url: url, scope: folder ?? url) { file in
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { throw CertificateFileError.unreadable }
            if let size = info.fileSize, size > kind.limit { throw CertificateStoreError.tooLarge }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            // Cloud providers may omit size or change it during a download.
            // Keep the actual read bounded, and never return a mapped file.
            var data = Data()
            while let chunk = try handle.read(upToCount: kind.limit + 1 - data.count), !chunk.isEmpty {
                data.append(chunk)
                guard data.count <= kind.limit else { throw CertificateStoreError.tooLarge }
            }
            guard !data.isEmpty else { throw CertificateFileError.empty }
            return data
        }
        return (kind, bytes)
    }

    private static func coordinated<T>(url: URL, scope: URL, read: (URL) throws -> T) throws -> T {
        guard url.isFileURL, scope.isFileURL else { throw CertificateFileError.unreadable }
        let access = scope.startAccessingSecurityScopedResource()
        defer { if access { scope.stopAccessingSecurityScopedResource() } }
        var error: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { local in
            result = Result { try read(local) }
        }
        guard error == nil, let result else { throw CertificateFileError.unreadable }
        do { return try result.get() }
        catch let error as CertificateStoreError { throw error }
        catch let error as CertificateFileError { throw error }
        catch { throw CertificateFileError.unreadable }
    }
}

/// A dedicated picker keeps the IPA and API-key importers out of this flow.
struct CertificateDocumentPicker: UIViewControllerRepresentable {
    let source: CertificateImportSource
    let completion: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: source.contentTypes,
                                                    asCopy: source != .folder)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let completion: (URL?) -> Void
        init(_ completion: @escaping (URL?) -> Void) { self.completion = completion }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            completion(urls.first)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { completion(nil) }
    }
}

struct CertificateFolderBrowser: View {
    let select: (CertificateImportFile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var root = URL.documentsDirectory
    @State private var browsing = false
    @State private var loading = true
    @State private var files: [CertificateImportFile] = []
    @State private var error = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { browsing = true } label: {
                        Label(certificateText("选择文件夹", "Choose folder"), systemImage: "folder.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .dockActionStyle(.primary)
                    .accessibilityIdentifier("certificate-folder.browse")
                } footer: {
                    Text(certificateText("单个文件置灰时，选它所在的文件夹。也可以在“文件”中把文件存到本机的 SignDock 文件夹。",
                        "If a file is dimmed, choose the folder containing it. You can also save it in the local SignDock folder in Files."))
                }
                Section(root == URL.documentsDirectory ? "SignDock" : root.lastPathComponent) {
                    if loading { ProgressView() }
                    else if !error.isEmpty { Text(error).foregroundStyle(.secondary) }
                    else if files.isEmpty {
                        Text(certificateText("当前文件夹中没有证书或描述文件。", "No certificates or profiles in this folder."))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(files) { file in
                        let kind = CertificateFileKind(url: file.url)
                        Button { select(file) } label: {
                            Label(file.url.lastPathComponent, systemImage: kind == .identity ? "person.badge.key.fill" : kind == .archive ? "doc.zipper" : "doc.badge.gearshape")
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityIdentifier(kind == .identity ? "certificate-folder.identity" : kind == .archive ? "certificate-folder.archive" : "certificate-folder.profile")
                    }
                }
            }
            .navigationTitle(certificateText("从文件夹导入", "Import from folder"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(certificateText("取消", "Cancel")) { dismiss() }
                }
            }
            .sheet(isPresented: $browsing) {
                CertificateDocumentPicker(source: .folder) { url in
                    browsing = false
                    if let url { root = url }
                }
            }
            .task(id: root) {
                loading = true
                files = []
                error = ""
                let directory = root
                do {
                    let entries = try await Task.detached(priority: .userInitiated) {
                        try CertificateImportFile.entries(in: directory)
                    }.value
                    if !Task.isCancelled { files = entries }
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
                if !Task.isCancelled { loading = false }
            }
        }
    }
}
