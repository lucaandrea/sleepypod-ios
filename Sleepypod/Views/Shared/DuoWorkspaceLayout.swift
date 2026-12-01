import SwiftUI

/// The system owns fold geometry; app state and actions stay in the caller across poses.
struct DuoWorkspaceLayout<Controls: View, Context: View>: View {
    @Environment(\.horizontalSizeClass) private var widthClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(SettingsManager.self) private var settings
    let controls: Controls
    let context: Context
    let refresh: () async -> Void
    let compactContextFirst: Bool
    let showsBedsideClock: Bool

    init(compactContextFirst: Bool = false, showsBedsideClock: Bool = true,
         @ViewBuilder controls: () -> Controls, @ViewBuilder context: () -> Context,
         refresh: @escaping () async -> Void) {
        self.controls = controls()
        self.context = context()
        self.refresh = refresh
        self.compactContextFirst = compactContextFirst
        self.showsBedsideClock = showsBedsideClock
    }

    var body: some View {
        // Xcode 27.2 supplies these Duo APIs; older SDK builds retain the complete compact UI.
        #if compiler(>=6.4.2)
        if #available(iOS 27.1, *) {
            GeometryReader { geometry in
                let divided = !geometry.reservedRegions(kind: .division).isEmpty
                if divided || (widthClass == .regular && !typeSize.isAccessibilitySize) {
                    ArrangementView {
                        pane {
                            if divided && showsBedsideClock { bedsideClock }
                            context
                        }
                        .accessibilityIdentifier("duo.nightPlan")
                    } secondary: {
                        pane { controls }
                            .accessibilityIdentifier("duo.controls")
                    }
                    .arrangementViewStyle(.split)
                } else {
                    compact
                }
            }
        } else {
            compact
        }
        #else
        compact
        #endif
    }

    private var compact: some View {
        pane {
            if compactContextFirst {
                context
                controls.padding(.top, 12)
            } else {
                controls
                context.padding(.top, 12)
            }
        }
        .accessibilityIdentifier("duo.compact")
    }

    /// Each pane scrolls independently, including when a 45° fold leaves little vertical room.
    private func pane<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(spacing: 20, content: content)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
        }
        .refreshable { await refresh() }
    }

    private var bedsideClock: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            VStack(alignment: .leading, spacing: 4) {
                Text(timeline.date, style: .time)
                    .font(.system(.largeTitle, design: .rounded, weight: .medium))
                    .monospacedDigit()
                Text("Your night, at a glance")
                    .font(.subheadline).foregroundStyle(Theme.text2)
            }
            .environment(\.timeZone, TimeZone(identifier: settings.timeZone) ?? .current)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("duo.bedsideClock")
        }
    }
}
