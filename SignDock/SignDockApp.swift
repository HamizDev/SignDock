import SwiftUI

@main
struct SignDockApp: App {
    @StateObject private var model = DockModel()

    var body: some Scene {
        WindowGroup {
            DockView(model: model)
        }
    }
}
