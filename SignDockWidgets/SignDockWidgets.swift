import ActivityKit
import SwiftUI
import WidgetKit

@main
struct SignDockWidgets: WidgetBundle {
    var body: some Widget { SigningProgressWidget() }
}

struct SigningProgressWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SigningActivity.self) { context in
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: context.state.failed ? "exclamationmark.circle.fill" : "checkmark.seal.fill")
                        .foregroundStyle(context.state.failed ? .orange : .indigo)
                    Text("SignDock").font(.headline)
                    Spacer()
                    Text(context.state.phase).font(.caption)
                }
                Text(context.attributes.appName).font(.subheadline).lineLimit(1)
                if !context.state.finished { ProgressView(value: context.state.progress).tint(.indigo) }
            }
            .padding()
            .activityBackgroundTint(Color(.secondarySystemBackground))
            .widgetURL(URL(string: "signdock://workspace"))
            .accessibilityElement(children: .combine)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "checkmark.seal.fill").foregroundStyle(.indigo) }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.finished ? (context.state.failed ? "中断" : "完成") : context.state.progress.formatted(.percent.precision(.fractionLength(0))))
                        .font(.caption.monospacedDigit())
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.attributes.appName).lineLimit(1)
                        Text(context.state.phase).font(.caption).foregroundStyle(.secondary)
                        if !context.state.finished { ProgressView(value: context.state.progress).tint(.indigo) }
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.failed ? "exclamationmark.circle" : "checkmark.seal.fill").foregroundStyle(.indigo)
            } compactTrailing: {
                if context.state.finished { Image(systemName: context.state.failed ? "xmark" : "checkmark") }
                else { Text(context.state.progress.formatted(.percent.precision(.fractionLength(0)))).font(.caption.monospacedDigit()) }
            } minimal: {
                Image(systemName: context.state.failed ? "exclamationmark.circle" : "checkmark.seal.fill")
            }
            .widgetURL(URL(string: "signdock://workspace"))
            .keylineTint(.indigo)
        }
    }
}
