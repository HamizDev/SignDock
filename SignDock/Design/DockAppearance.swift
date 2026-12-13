import SwiftUI

enum DockAccent: String, CaseIterable, Identifiable {
    case indigo, teal, amber, rose
    var id: String { rawValue }

    var name: String {
        switch self {
        case .indigo: "靛蓝"
        case .teal: "青绿"
        case .amber: "琥珀"
        case .rose: "玫红"
        }
    }

    var color: Color {
        switch self {
        case .indigo: .indigo
        case .teal: Color(red: 0.05, green: 0.46, blue: 0.40)
        case .amber: Color(red: 0.61, green: 0.33, blue: 0.10)
        case .rose: Color(red: 0.68, green: 0.24, blue: 0.44)
        }
    }

    var alternateIconName: String? {
        switch self {
        case .indigo: nil
        case .teal: "DockIconTeal"
        case .amber: "DockIconAmber"
        case .rose: "DockIconRose"
        }
    }
}

struct DockAppearanceView: View {
    @AppStorage("appearance.accent") private var accent = DockAccent.indigo
    @State private var iconName: String?
    @State private var changing = false
    @State private var error = ""

    var body: some View {
        Form {
            Section("强调色") {
                Picker("强调色", selection: $accent) {
                    ForEach(DockAccent.allCases) { tone in
                        Label(tone.name, systemImage: "circle.fill")
                            .foregroundStyle(tone.color)
                            .tag(tone)
                    }
                }
            }
            if UIApplication.shared.supportsAlternateIcons {
                Section("桌面图标") {
                    ForEach(DockAccent.allCases) { tone in
                        Button {
                            changeIcon(tone)
                        } label: {
                            HStack {
                                Text(tone == .indigo ? "默认图标" : tone.name)
                                Spacer()
                                if iconName == tone.alternateIconName {
                                    Image(systemName: "checkmark").accessibilityLabel("当前图标")
                                }
                            }
                        }
                        .disabled(changing || iconName == tone.alternateIconName)
                    }
                }
            }
            if !error.isEmpty { Section { Text(error).font(.footnote) } }
        }
        .navigationTitle("外观")
        .task { iconName = UIApplication.shared.alternateIconName }
    }

    private func changeIcon(_ tone: DockAccent) {
        changing = true
        error = ""
        UIApplication.shared.setAlternateIconName(tone.alternateIconName) { failure in
            Task { @MainActor in
                changing = false
                iconName = UIApplication.shared.alternateIconName
                if let failure { error = failure.localizedDescription }
            }
        }
    }
}
