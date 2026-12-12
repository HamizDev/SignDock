import SwiftUI

/// Shared styling for actions in content. Navigation bars, tab bars, menus,
/// pickers and sheets keep their native system appearance.
enum DockActionEmphasis {
    case primary
    case secondary
}

private struct DockPrimaryActionLabelStyle: LabelStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            // Form's automatic Label style otherwise tints the symbol with the
            // same accent color as a prominent button's background.
            configuration.icon.foregroundStyle(isEnabled ? Color.white : Color.secondary)
            configuration.title.fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct DockActionModifier: ViewModifier {
    let emphasis: DockActionEmphasis
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        styled(content)
            .controlSize(.large)
            .buttonBorderShape(.capsule)
    }

    @ViewBuilder
    private func styled(_ content: Content) -> some View {
        if #available(iOS 26.0, *), !reduceTransparency, contrast != .increased {
            switch emphasis {
            case .primary: content.buttonStyle(.glassProminent).labelStyle(DockPrimaryActionLabelStyle())
            case .secondary: content.buttonStyle(.glass)
            }
        } else {
            switch emphasis {
            case .primary: content.buttonStyle(.borderedProminent).labelStyle(DockPrimaryActionLabelStyle())
            case .secondary: content.buttonStyle(.bordered)
            }
        }
    }
}

private struct DockSheetModifier: ViewModifier {
    let compact: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content
            .presentationDetents(compact && !dynamicTypeSize.isAccessibilitySize ? [.medium, .large] : [.large])
            .presentationDragIndicator(.visible)
    }
}

extension View {
    func dockActionStyle(_ emphasis: DockActionEmphasis = .secondary) -> some View {
        modifier(DockActionModifier(emphasis: emphasis))
    }

    func dockSheetPresentation(compact: Bool = false) -> some View {
        modifier(DockSheetModifier(compact: compact))
    }
}

/// Groups nearby glass actions without giving the surrounding content a second
/// glass background or combining the buttons into one accessibility element.
struct DockGlassGroup<Content: View>: View {
    let spacing: CGFloat
    private let content: Content

    init(spacing: CGFloat = 12, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// Long identifiers, fingerprints and URLs wrap at every text size instead of
/// competing with their label for space in a two-column row.
struct DockDetailValue: View {
    let title: String
    let value: String
    var monospaced: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(monospaced ? .body.monospaced() : .body)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
