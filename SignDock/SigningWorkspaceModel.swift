import Foundation
import SwiftUI
import UIKit

@MainActor
final class SigningWorkspaceModel: ObservableObject {
    @Published private(set) var info: IPAInfo?
    @Published private(set) var source: URL?
    private var sourceItemID: UUID?
    @Published var name = ""
    @Published var bundle = ""
    @Published var version = ""
    @Published var build = ""
    @Published var componentOverrides: [String: String] = [:]
    @Published var profileOverrides: [String: String] = [:]
    @Published var deviceUDID = ""
    @Published private(set) var busy = false
    @Published private(set) var canCancel = false
    @Published private(set) var isAutomating = false
    @Published private(set) var progress = 0.0
    @Published private(set) var phase = ""
    @Published var message = ""
    @Published private(set) var result: LibraryItem?
    @Published private(set) var resultInfo: IPAInfo?
    private var operation: Task<LibraryItem, Error>?
    private var activeJobID: UUID?
    private var automationLease: UUID?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private let activity = SigningActivityController()

    var mappedComponents: [IPAInfo.Component] {
        guard let info else { return [] }
        let main = bundle.trimmingCharacters(in: .whitespacesAndNewlines)
        return info.components.enumerated().map { index, component in
            let automatic = component.bundle.hasPrefix(info.bundle + ".") ? main + component.bundle.dropFirst(info.bundle.count) : component.bundle
            return .init(path: component.path, bundle: index == 0 ? main : componentOverrides[component.path] ?? automatic)
        }
    }

    func clearResult() { result = nil; resultInfo = nil }

    @discardableResult
    func open(_ url: URL, library: IPALibraryStore, importing: Bool = false, lease: UUID? = nil) async -> Bool {
        guard !busy, automationLease == nil || automationLease == lease else { message = "请等待当前任务结束。"; return false }
        busy = true; message = ""; progress = 0
        phase = importing ? "正在导入并检查 IPA" : "正在读取 IPA"
        defer { busy = false }
        do {
            let local: URL
            let itemID: UUID?
            if importing {
                let item = try await library.importIPA(at: url)
                local = try library.fileURL(for: item)
                itemID = item.id
            } else {
                local = url
                itemID = library.items.first { (try? library.fileURL(for: $0)) == url }?.id
            }
            let reader = Task.detached(priority: .userInitiated) { try IPAEditor.inspect(local) }
            let read = try await withTaskCancellationHandler(operation: { try await reader.value }, onCancel: { reader.cancel() })
            try Task.checkCancellation()
            source = local; sourceItemID = itemID; info = read
            name = read.name; bundle = read.bundle; version = read.version; build = read.build
            componentOverrides = [:]; profileOverrides = [:]
            clearResult(); progress = 0; phase = ""
            return true
        } catch { message = error.localizedDescription; return false }
    }

    private func sourceFile(library: IPALibraryStore) throws -> URL {
        if let sourceItemID {
            guard let item = library.items.first(where: { $0.id == sourceItemID }) else { throw DockError.invalid("原 IPA 已从文件库删除，请重新导入。") }
            return try library.fileURL(for: item)
        }
        guard let source else { throw DockError.invalid("请先导入 IPA。") }
        return source
    }

    func signFromShortcut(_ url: URL, newBundle: String?, udid: String?, certificates: CertificateStore,
                          library: IPALibraryStore) async throws -> LibraryItem {
        guard !busy, automationLease == nil else { throw DockError.invalid("已有任务正在运行，请稍后再试。") }
        let lease = UUID()
        automationLease = lease; isAutomating = true
        defer { automationLease = nil; isAutomating = false }
        guard await open(url, library: library, importing: true, lease: lease) else { throw DockError.invalid(message) }
        try Task.checkCancellation()
        if let newBundle, !newBundle.isEmpty { bundle = newBundle }
        deviceUDID = udid ?? ""
        return try await sign(certificates: certificates, library: library, lease: lease)
    }

    func sign(certificates: CertificateStore, library: IPALibraryStore, lease: UUID? = nil) async throws -> LibraryItem {
        guard !busy, automationLease == nil || automationLease == lease, info != nil else { throw DockError.invalid("请先导入 IPA，并等待当前任务结束。") }
        let source = try sourceFile(library: library)
        guard let identityID = certificates.selectedIdentityID else { throw DockError.invalid("请先在证书页导入并选择 P12。") }
        let identity = try certificates.material(identityID: identityID)
        let targets = mappedComponents
        let udid = deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        let profiles = try certificates.profileData(for: targets.map(\.bundle), identityID: identityID,
                                                   overrides: profileOverrides, deviceUDID: udid.isEmpty ? nil : udid)
        let editedName = name, editedBundle = bundle.trimmingCharacters(in: .whitespacesAndNewlines)
        let editedVersion = version, editedBuild = build
        let mapping = Dictionary(uniqueKeysWithValues: targets.dropFirst().map { ($0.path, $0.bundle) })
        let jobID = UUID()
        let progressGate = SigningProgressGate()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SignDock-Job-" + jobID.uuidString, isDirectory: true)
        busy = true; clearResult(); message = ""; progress = 0; phase = "准备签名"; activeJobID = jobID
        await SigningActivityController.endInterruptedActivities()
        activity.start(name: editedName, jobID: jobID)
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "SignDock signing") { [weak self] in
            Task { @MainActor in self?.cancel() }
        }
        defer {
            busy = false; canCancel = false; operation = nil; activeJobID = nil
            if backgroundTask != .invalid { UIApplication.shared.endBackgroundTask(backgroundTask); backgroundTask = .invalid }
        }
        let worker = Task<LibraryItem, Error> {
            defer { try? FileManager.default.removeItem(at: directory) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
            let prepared = directory.appendingPathComponent("Prepared.ipa")
            let output = directory.appendingPathComponent("Signed.ipa")
            let editor = Task.detached(priority: .userInitiated) {
                try IPAEditor.edit(source, output: prepared, bundle: editedBundle, name: editedName,
                                   version: editedVersion, build: editedBuild, componentBundles: mapping)
            }
            _ = try await withTaskCancellationHandler(operation: { try await editor.value }, onCancel: { editor.cancel() })
            try Task.checkCancellation()
            let request = LocalSigningRequest(inputURL: prepared, outputURL: output, identity: identity,
                                              profiles: profiles, deviceUDID: udid.isEmpty ? nil : udid)
            let signed = try await SigningService.sign(request, progress: { [weak self] update in
                guard progressGate.accept(update.fraction) else { return }
                Task { @MainActor in
                    guard let self, self.activeJobID == jobID else { return }
                    self.progress = update.fraction
                    self.phase = update.message
                    await self.activity.update(fraction: update.fraction, message: update.message)
                }
            })
            try Task.checkCancellation()
            let item = try await library.importIPA(at: output, kind: .signed,
                                                  expectedBundleID: signed.bundle, expectedVersion: signed.version, expectedBuild: signed.build)
            self.resultInfo = signed
            return item
        }
        operation = worker
        canCancel = true
        do {
            let item = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            result = item; progress = 1; phase = "签名与完整性校验完成"
            message = udid.isEmpty ? "已生成签名 IPA。未指定设备 UDID，安装时仍需系统确认设备资格。" : "已生成签名 IPA，并匹配指定设备的描述文件。安装结果仍由系统确认。"
            await activity.end(message: "签名完成", failed: false)
            return item
        } catch {
            result = nil; resultInfo = nil
            message = error is CancellationError ? "签名已取消。" : error.localizedDescription
            phase = error is CancellationError ? "已取消" : "签名失败"
            await activity.end(message: phase, failed: true)
            throw error
        }
    }

    func exportEdited(library: IPALibraryStore) async {
        guard !busy, automationLease == nil, source != nil else { return }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("Requires-Resigning-" + UUID().uuidString + ".ipa")
        let n = name, b = bundle.trimmingCharacters(in: .whitespacesAndNewlines), v = version, k = build
        let mapping = Dictionary(uniqueKeysWithValues: mappedComponents.dropFirst().map { ($0.path, $0.bundle) })
        busy = true; clearResult(); message = ""; progress = 0; phase = "正在保存编辑后的 IPA"
        defer { busy = false; try? FileManager.default.removeItem(at: target) }
        do {
            let source = try sourceFile(library: library)
            let editor = Task.detached(priority: .userInitiated) {
                try IPAEditor.edit(source, output: target, bundle: b, name: n, version: v, build: k, componentBundles: mapping)
            }
            let outputInfo = try await withTaskCancellationHandler(operation: { try await editor.value }, onCancel: { editor.cancel() })
            try Task.checkCancellation()
            result = try await library.importIPA(at: target, kind: .edited)
            resultInfo = outputInfo
            message = "已保存编辑后的 IPA，安装前需要重新签名。"
        } catch { message = error.localizedDescription }
    }

    func cancel() { operation?.cancel() }
}

/// Archives can have thousands of entries. Coalesce worker notifications before
/// scheduling main-actor work so progress cannot flood the UI task queue.
private final class SigningProgressGate: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    func accept(_ fraction: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        guard fraction >= 1 || now.timeIntervalSince(last) >= 0.15 else { return false }
        last = now
        return true
    }
}
