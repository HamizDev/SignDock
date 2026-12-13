import Foundation
import SwiftUI
import UIKit

@MainActor
final class SigningWorkspaceModel: ObservableObject {
    @Published private(set) var info: IPAInfo?
    @Published private(set) var source: URL?
    private var sourceItemID: UUID?
    @Published var name = "" { didSet { draftChanged() } }
    @Published var bundle = "" { didSet { draftChanged() } }
    @Published var version = "" { didSet { draftChanged() } }
    @Published var build = "" { didSet { draftChanged() } }
    @Published var componentOverrides: [String: String] = [:] { didSet { draftChanged() } }
    @Published var profileOverrides: [String: String] = [:] { didSet { draftChanged() } }
    @Published var deviceUDID = "" { didSet { draftChanged() } }
    @Published var icon: Data? { didSet { draftChanged() } }
    @Published var libraries: [ProjectLibrary] = [] { didSet { draftChanged() } }
    @Published private(set) var projects = WorkspaceProjects()
    @Published private(set) var transferProgress: TransferProgress?
    @Published private(set) var downloading = false
    @Published private(set) var projectsError: String?
    @Published private(set) var entitlementReports: [IPAEntitlementReport] = []
    @Published var confirmingInstall = false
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
    private let projectsURL: URL
    private var canSaveProjects = false
    private var settingDraft = false
    private var restored = false
    private var saveTask: Task<Void, Never>?
    private var download: BoundedDownload?

    init(projectsURL: URL = URL.applicationSupportDirectory.appendingPathComponent("SignDock/workspaces.json")) {
        self.projectsURL = projectsURL
        do {
            projects = try WorkspaceProjects.load(from: projectsURL)
            canSaveProjects = true
        } catch { projectsError = error.localizedDescription }
    }

    var mappedComponents: [IPAInfo.Component] {
        guard let info else { return [] }
        let main = bundle.trimmingCharacters(in: .whitespacesAndNewlines)
        return info.components.enumerated().map { index, component in
            let automatic = component.bundle.hasPrefix(info.bundle + ".") ? main + component.bundle.dropFirst(info.bundle.count) : component.bundle
            return .init(path: component.path, bundle: index == 0 ? main : componentOverrides[component.path] ?? automatic)
        }
    }

    var signingTargets: [AppSigningTarget] {
        let mapped = mappedComponents
        return mapped.compactMap { component in
            guard let report = entitlementReports.first(where: { $0.component.path == component.path }) else { return nil }
            let associatedPath = entitlementReports.first { $0.component.bundle == report.associatedBundle }?.component.path
            let associated = mapped.first { $0.path == associatedPath }?.bundle ?? report.associatedBundle
            return AppSigningTarget(report: report, bundle: component.bundle, associatedBundle: associated)
        }
    }

    func inspectProfiles(certificates: CertificateStore) async -> AssessedProfiles? {
        guard let selected = certificates.selectedIdentity, !signingTargets.isEmpty else { return nil }
        let targets = signingTargets
        let candidates = certificates.profiles.map { AssessedProfiles.Candidate(data: $0.data, name: $0.name) }
        let udid = deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        let overrides = profileOverrides
        return await Task.detached(priority: .userInitiated) {
            AssessedProfiles.select(targets: targets, local: candidates, certificate: selected.certificateDER,
                                    udid: udid.isEmpty ? nil : udid, overrides: overrides)
        }.value
    }

    func clearResult() { result = nil; resultInfo = nil }

    private func currentDraft() -> WorkspaceDraft? {
        guard let info else { return nil }
        var draft = WorkspaceDraft(info)
        draft.name = name
        draft.bundle = bundle
        draft.version = version
        draft.build = build
        draft.componentOverrides = componentOverrides
        draft.profileOverrides = profileOverrides
        draft.deviceUDID = deviceUDID
        draft.icon = icon
        draft.libraries = libraries.isEmpty ? nil : libraries
        return draft
    }

    private func setDraft(_ draft: WorkspaceDraft) {
        settingDraft = true
        defer { settingDraft = false }
        name = draft.name; bundle = draft.bundle
        version = draft.version; build = draft.build
        componentOverrides = draft.componentOverrides
        profileOverrides = draft.profileOverrides
        deviceUDID = draft.deviceUDID
        icon = draft.icon
        libraries = draft.libraries ?? []
    }

    private func draftChanged() {
        guard !settingDraft, projects.currentID != nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            self?.flushDraft()
        }
    }

    func flushDraft() {
        saveTask?.cancel()
        saveTask = nil
        guard let id = projects.currentID, let draft = currentDraft(),
              let index = projects.entries.firstIndex(where: { $0.id == id }),
              projects.entries[index].draft != draft else { return }
        var next = projects
        next.entries[index].draft = draft
        next.entries[index].updatedAt = Date()
        save(next)
    }

    private func save(_ next: WorkspaceProjects) {
        // Keep the live edits available if a write fails so the user can still
        // sign or export them, and show that the index could not be saved.
        projects = next
        guard canSaveProjects else { return }
        do { try next.save(to: projectsURL); projectsError = nil }
        catch { projectsError = error.localizedDescription }
    }

    func restore(library: IPALibraryStore) async {
        guard !restored else { return }
        restored = true
        guard info == nil, let project = projects.entries.first(where: { $0.id == projects.currentID }) else { return }
        await reopen(project, library: library)
    }

    func reopen(_ project: WorkspaceProject, library: IPALibraryStore) async {
        guard let item = library.items.first(where: { $0.id == project.itemID }),
              let file = try? library.fileURL(for: item) else {
            message = "找不到这个项目的安装包。可选择新文件更新项目。"
            return
        }
        await open(file, library: library, openingProject: project.id)
    }

    func resetDraft() {
        guard !busy, let info else { return }
        let previousLibraries = libraries
        setDraft(WorkspaceDraft(info))
        clearResult()
        flushDraft()
        if projectsError == nil { for item in previousLibraries { item.removeCopy() } }
    }

    func removeProject(_ project: WorkspaceProject) {
        guard !busy else { return }
        flushDraft()
        let removedLibraries = projects.entries.first { $0.id == project.id }?.draft.libraries ?? []
        var next = projects
        next.entries.removeAll { $0.id == project.id }
        if next.currentID == project.id {
            next.currentID = nil
            info = nil
            entitlementReports = []
            source = nil
            sourceItemID = nil
            clearResult()
        }
        save(next)
        if projectsError == nil { for item in removedLibraries { item.removeCopy() } }
    }

    func importLibrary(_ url: URL) async {
        guard !busy, let info, projects.currentID != nil else { return }
        guard libraries.count < 32 else { message = "此项目最多可导入 32 个动态库。"; return }
        busy = true
        phase = "正在验证动态库"
        defer { busy = false; phase = "" }
        do {
            let library = try await Task.detached(priority: .userInitiated) { try ProjectLibrary.copy(url, component: info.bundle) }.value
            if libraries.contains(where: { $0.sha256 == library.sha256 && $0.fileName == library.fileName }) {
                library.removeCopy()
                throw DockError.invalid("此动态库已添加。")
            }
            libraries.append(library)
            clearResult()
            flushDraft()
        } catch { message = error.localizedDescription }
    }

    func removeLibrary(_ library: ProjectLibrary) {
        guard !busy else { return }
        libraries.removeAll { $0.id == library.id }
        clearResult()
        flushDraft()
        if projectsError == nil { library.removeCopy() }
    }

    func downloadIPA(_ url: URL, library: IPALibraryStore, updateProject: UUID? = nil) async {
        guard !busy, automationLease == nil else { return }
        busy = true; downloading = true; message = ""
        transferProgress = .init(received: 0, expected: nil)
        let transfer = BoundedDownload(limit: LibraryPolicy.maximumIPABytes) { [weak self] update in
            Task { @MainActor in
                guard let self, self.downloading else { return }
                self.transferProgress = update
            }
        }
        download = transfer
        defer { download = nil; downloading = false; transferProgress = nil; busy = false }
        do {
            let local = try await transfer.fetch(url)
            defer { try? FileManager.default.removeItem(at: local) }
            downloading = false
            busy = false
            await open(local, library: library, importing: true, updateProject: updateProject)
        } catch is CancellationError { message = "下载已取消。" }
        catch { message = error.localizedDescription }
    }

    func cancelDownload() { download?.cancel() }

    @discardableResult
    func open(_ url: URL, library: IPALibraryStore, importing: Bool = false, lease: UUID? = nil,
              openingProject: UUID? = nil, updateProject: UUID? = nil) async -> Bool {
        guard !busy, automationLease == nil || automationLease == lease else { message = "请等待当前任务结束。"; return false }
        confirmingInstall = false
        busy = true; message = ""; progress = 0
        phase = importing ? "正在导入并检查 IPA" : "正在读取 IPA"
        defer { busy = false }
        do {
            flushDraft()
            let updating = projects.entries.first { $0.id == updateProject }
            guard updateProject == nil || updating != nil else { throw DockError.invalid("找不到要更新的项目。") }
            let oldInfo: IPAInfo?
            if let updating, updating.id == projects.currentID { oldInfo = info }
            else if let updating, let item = library.items.first(where: { $0.id == updating.itemID }),
                    let url = try? library.fileURL(for: item) {
                oldInfo = try? await Task.detached(priority: .userInitiated) { try IPAEditor.inspect(url) }.value
            } else { oldInfo = nil }
            let local: URL
            let itemID: UUID?
            if importing {
                let item = try await library.importIPA(at: url, expectedBundleID: updating?.originalBundle)
                local = try library.fileURL(for: item)
                itemID = item.id
            } else {
                local = url
                itemID = library.items.first { (try? library.fileURL(for: $0)) == url }?.id
            }
            let reader = Task.detached(priority: .userInitiated) {
                let info = try IPAEditor.inspect(local)
                return (info, try IPAEntitlementReport.inspect(local, info: info))
            }
            let (read, reports) = try await withTaskCancellationHandler(operation: { try await reader.value }, onCancel: { reader.cancel() })
            try Task.checkCancellation()
            var draft = WorkspaceDraft(read)
            var next = projects
            if let itemID {
                let index = next.entries.firstIndex {
                    if let updateProject { return $0.id == updateProject }
                    if let openingProject { return $0.id == openingProject }
                    return $0.itemID == itemID
                }
                if let index {
                    let existing = next.entries[index]
                    draft = existing.draft
                    if updating != nil {
                        if let oldInfo { draft = draft.updating(from: oldInfo, to: read) }
                        else {
                            draft.version = read.version
                            draft.build = read.build
                            draft.componentOverrides = [:]
                        }
                        next.entries[index].itemID = itemID
                        next.entries[index].draft = draft
                    }
                    next.entries[index].updatedAt = Date()
                    next.currentID = existing.id
                } else {
                    let project = WorkspaceProject(itemID: itemID, info: read, draft: draft)
                    next.entries.insert(project, at: 0)
                    next.currentID = project.id
                }
            } else { next.currentID = nil }
            source = local; sourceItemID = itemID; info = read
            entitlementReports = reports
            setDraft(draft)
            save(next)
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
        let signingRequirements = signingTargets
        guard signingRequirements.count == targets.count, !signingRequirements.isEmpty else {
            throw DockError.invalid("尚未获得每个组件的权限清单。请重新载入 IPA。")
        }
        let savedProfiles = certificates.profiles.map { AssessedProfiles.Candidate(data: $0.data, name: $0.name) }
        let overrides = profileOverrides
        let editedName = name, editedBundle = bundle.trimmingCharacters(in: .whitespacesAndNewlines)
        let editedVersion = version, editedBuild = build, editedIcon = icon
        let selectedLibraries = try libraries.filter(\.enabled).map { library in
            guard let component = info?.components.first(where: { $0.bundle == library.componentBundle }) else {
                throw DockError.invalid("\(library.fileName) 的目标组件已变化，请在动态库列表重新选择。")
            }
            return SigningLibrary(file: library.file, componentPath: component.path, sha256: library.sha256, weak: library.weak)
        }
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
            let checker = Task.detached(priority: .userInitiated) {
                AssessedProfiles.select(targets: signingRequirements, local: savedProfiles, certificate: identity.certificate,
                                        udid: udid.isEmpty ? nil : udid, overrides: overrides)
            }
            let assessment = await withTaskCancellationHandler(operation: { await checker.value }, onCancel: { checker.cancel() })
            try Task.checkCancellation()
            guard assessment.accepted.count == targets.count else {
                let reasons = signingRequirements.compactMap { target in assessment.explanation[target.bundle].map { "\(target.bundle) · \($0)" } }
                throw DockError.invalid(reasons.joined(separator: "\n"))
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
            let prepared = directory.appendingPathComponent("Prepared.ipa")
            let output = directory.appendingPathComponent("Signed.ipa")
            let editor = Task.detached(priority: .userInitiated) {
                try IPAEditor.edit(source, output: prepared, bundle: editedBundle, name: editedName,
                                   version: editedVersion, build: editedBuild, componentBundles: mapping, icon: editedIcon)
            }
            _ = try await withTaskCancellationHandler(operation: { try await editor.value }, onCancel: { editor.cancel() })
            try Task.checkCancellation()
            let request = LocalSigningRequest(inputURL: prepared, outputURL: output, identity: identity,
                                              profiles: assessment.accepted, deviceUDID: udid.isEmpty ? nil : udid,
                                              libraries: selectedLibraries)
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
        let n = name, b = bundle.trimmingCharacters(in: .whitespacesAndNewlines), v = version, k = build, editedIcon = icon
        let mapping = Dictionary(uniqueKeysWithValues: mappedComponents.dropFirst().map { ($0.path, $0.bundle) })
        busy = true; clearResult(); message = ""; progress = 0; phase = "正在保存编辑后的 IPA"
        defer { busy = false; try? FileManager.default.removeItem(at: target) }
        do {
            let source = try sourceFile(library: library)
            let editor = Task.detached(priority: .userInitiated) {
                try IPAEditor.edit(source, output: target, bundle: b, name: n, version: v, build: k, componentBundles: mapping, icon: editedIcon)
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
