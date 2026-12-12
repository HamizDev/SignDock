import SwiftUI

@main
@MainActor
struct SignDockApp: App {
    @StateObject private var state = SignDockState.shared

    var body: some Scene {
        WindowGroup {
            DockView(state: state)
                .onOpenURL { url in
                    if url.isFileURL { Task { await state.open(url, importing: true) } }
                    else if url.scheme == "signdock", url.host == "workspace" { state.selection = .workspace }
                }
        }
    }
}
