import RorkSign
import SwiftUI
import UniformTypeIdentifiers

struct CertificateExportView: View {
    @ObservedObject var store: CertificateStore
    let identityID: String
    @State private var password = ""
    @State private var repeated = ""
    @State private var exporting = false
    @State private var busy = false
    @State private var document: EncryptedP12?
    @State private var error = ""

    var body: some View {
        Form {
            Section {
                SecureField("导出密码", text: $password).autocorrectionDisabled().textInputAutocapitalization(.never)
                SecureField("确认导出密码", text: $repeated).autocorrectionDisabled().textInputAutocapitalization(.never)
            } footer: { Text("此密码将用于解锁导出的 P12。请在安全的位置保存文件和密码。") }
            Section {
                Button("选择保存位置", systemImage: "square.and.arrow.up") { prepare() }
                    .dockActionStyle(.primary)
                    .disabled(busy || password.isEmpty || password != repeated)
                if busy { ProgressView("正在加密 P12…") }
                if !error.isEmpty { Text(error).font(.footnote) }
            }
        }
        .navigationTitle("导出加密 P12")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exporting, document: document, contentType: .pkcs12,
                      defaultFilename: "SignDock-Identity.p12") { result in
            if case .failure(let failure) = result { error = failure.localizedDescription }
            document = nil
        }
        .onDisappear { password = ""; repeated = "" }
    }

    private func prepare() {
        let selected = password
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do {
                let stored = try store.storedCredential(identityID: identityID)
                let bytes = try await Task.detached(priority: .userInitiated) {
                    let identity = try SigningIdentity(pkcs12Data: stored.pkcs12, password: stored.password)
                    guard identity.certificateDER == stored.certificate else { throw CertificateStoreError.invalidIdentity }
                    return try identity.pkcs12Representation(password: selected)
                }.value
                document = EncryptedP12(bytes: bytes)
                password = ""; repeated = ""
                exporting = true
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct EncryptedP12: FileDocument {
    static let readableContentTypes: [UTType] = [.pkcs12]
    let bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        bytes = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: bytes) }
}
