import SwiftUI

enum DockTab: Hashable {
    case workspace, files, certificates, settings, sources
}

/// One process-wide workflow is shared by windows and App Intents. Views observe
/// the individual stores, rather than invalidating the entire app on progress ticks.
@MainActor
final class SignDockState: ObservableObject {
    static let shared = SignDockState()
    let provisioning = DockModel()
    let certificates = CertificateStore()
    let library = IPALibraryStore()
    let sources = SourceStore()
    let workspace = SigningWorkspaceModel()
    @Published var selection: DockTab = .workspace
    @Published var showProvisioning = false

    func open(_ url: URL, importing: Bool = false) async {
        selection = .workspace
        await workspace.open(url, library: library, importing: importing)
    }

    func openForInstall(_ url: URL) async {
        selection = .workspace
        if await workspace.open(url, library: library) { workspace.confirmingInstall = true }
    }

    func provision(_ bundle: String) {
        provisioning.bundle = bundle
        provisioning.plan = nil
        syncIdentity()
        showProvisioning = true
    }

    func syncIdentity() {
        let selected = certificates.selectedIdentity
        if provisioning.localCert?.data != selected?.certificateDER {
            provisioning.localCert = selected.map { LocalCertificate(data: $0.certificateDER) }
            provisioning.invalidateResources()
        }
    }
}
