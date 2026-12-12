import SwiftUI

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
    @Published var selection = 0
    @Published var showProvisioning = false

    func open(_ url: URL, importing: Bool = false) async {
        selection = 0
        await workspace.open(url, library: library, importing: importing)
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
