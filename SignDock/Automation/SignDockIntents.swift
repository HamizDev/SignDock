import AppIntents
import UniformTypeIdentifiers

struct OpenSignDockIntent: AppIntent {
    static let title: LocalizedStringResource = "打开 SignDock 工作区"
    static let description = IntentDescription("打开本地 IPA 编辑和签名工作区。")
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        SignDockState.shared.selection = .workspace
        return .result()
    }
}

struct ImportIPAIntent: AppIntent {
    static let title: LocalizedStringResource = "导入 IPA 到 SignDock"
    static let description = IntentDescription("把文件保存到本地 IPA 文件库并打开编辑器。")
    static let openAppWhenRun = true
    // The UTType overload starts at iOS 18; retain the identifier overload for iOS 17.
    @Parameter(title: "IPA 文件", supportedTypeIdentifiers: ["public.data"])
    var file: IntentFile

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let url = file.fileURL else { throw DockError.invalid("请选择“文件”App 中的 IPA 文件。") }
        let state = SignDockState.shared
        state.selection = .workspace
        guard await state.workspace.open(url, library: state.library, importing: true) else {
            throw DockError.invalid(state.workspace.message)
        }
        return .result(dialog: "IPA 已导入 SignDock。")
    }
}

struct SignIPAIntent: AppIntent {
    static let title: LocalizedStringResource = "使用默认身份签名 IPA"
    static let description = IntentDescription("在手机上使用已选证书及匹配的描述文件签名，并返回 IPA 文件。先在 SignDock 导入签名身份；临时身份需要当前会话仍可用。")
    static let openAppWhenRun = true
    @Parameter(title: "IPA 文件", supportedTypeIdentifiers: ["public.data"])
    var file: IntentFile
    @Parameter(title: "新的 Bundle ID（可选）") var bundleIdentifier: String?
    @Parameter(title: "目标设备 UDID（可选）") var deviceUDID: String?

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog {
        guard let url = file.fileURL else { throw DockError.invalid("请选择“文件”App 中的 IPA 文件。") }
        let state = SignDockState.shared
        state.selection = .workspace
        let item = try await state.workspace.signFromShortcut(url, newBundle: bundleIdentifier, udid: deviceUDID,
                                                              certificates: state.certificates, library: state.library)
        let result = IntentFile(fileURL: try state.library.fileURL(for: item), filename: item.fileName, type: .data)
        return .result(value: result, dialog: "签名 IPA 已生成并保存在文件库。")
    }
}

struct SignDockShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenSignDockIntent(), phrases: ["打开 \(.applicationName) 工作区"],
                    shortTitle: "签名工作区", systemImageName: "checkmark.seal")
        AppShortcut(intent: ImportIPAIntent(), phrases: ["导入 IPA 到 \(.applicationName)"],
                    shortTitle: "导入 IPA", systemImageName: "square.and.arrow.down")
        AppShortcut(intent: SignIPAIntent(), phrases: ["用 \(.applicationName) 签名 IPA"],
                    shortTitle: "签名 IPA", systemImageName: "signature")
    }
}
