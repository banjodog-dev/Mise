import SwiftUI

/// Frosted glass backing for a screen's header. Denser at the top so the title
/// stays crisp, lighter toward the bottom so any search/filter row reads as
/// glass. Extends up behind the status bar.
struct GlassHeaderBackground: View {
    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
            LinearGradient(
                colors: [
                    MiseTheme.background.opacity(0.92),
                    MiseTheme.background.opacity(0.55),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea(edges: .top)
    }
}

/// Collapses a header's secondary row when the attached scroll view scrolls
/// down, and restores it on scroll-up — direction-based, so it returns part-way
/// down a list, not only at the top. A brief lock after each toggle absorbs the
/// safe-area-inset shift, which would otherwise read as a scroll the other way
/// and immediately flip it back.
private struct ScrollCollapseModifier: ViewModifier {
    @Binding var collapsed: Bool
    @State private var locked = false

    func body(content: Content) -> some View {
        content.onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y
        } action: { oldValue, newValue in
            guard !locked else { return }
            let delta = newValue - oldValue
            if delta > 6, !collapsed {
                set(true)
            } else if delta < -6, collapsed {
                set(false)
            }
        }
    }

    private func set(_ value: Bool) {
        collapsed = value
        locked = true
        Task {
            try? await Task.sleep(for: .seconds(0.3))
            locked = false
        }
    }
}

extension View {
    /// Drives `collapsed` from the scroll direction of the scroll view / list in
    /// this view. Pair with a `safeAreaInset` header that shows its secondary
    /// row only when `!collapsed`.
    func scrollCollapsesHeader(_ collapsed: Binding<Bool>) -> some View {
        modifier(ScrollCollapseModifier(collapsed: collapsed))
    }
}

// Real navigation items let Duo place controls below the right status cluster.
// Keep all new APIs behind availability checks for the iOS 26.2 target.
extension View {
    @ViewBuilder
    func miseAdaptiveToolbar() -> some View {
        if #available(iOS 27.1, *) {
            self.modifier(MiseVerticalToolbarModifier())
        } else {
            self
        }
    }
}

@available(iOS 27.1, *)
private struct MiseVerticalToolbarModifier: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var verticalEdge

    func body(content: Content) -> some View {
        content
            .toolbarVerticalBehavior(.automatic)
            // The edge is system-owned/read-only. Preserve page controls when
            // the system installs the landscape rail; let app tabs compress.
            .toolbarVerticalCompressionBehavior(verticalEdge == nil ? .automatic : .prefersToolbarItems)
            .toolbarMinimizationBehavior(.never, for: .navigationBar)
            .toolbarMinimizationBehavior(.onScrollDown, for: .tabBar)
    }
}

extension View {
    @ViewBuilder
    func miseToolbar<Items: ToolbarContent>(@ToolbarContentBuilder content: () -> Items) -> some View {
        if #available(iOS 27.1, *) {
            self.toolbar { content().axisBehavior(.verticalPreferred) }
        } else {
            self.toolbar { content() }
        }
    }
}

private extension EnvironmentValues {
    var misePrefersVerticalToolbar: Bool {
        if #available(iOS 27.1, *) { return toolbarVerticalEdge != nil }
        return false
    }
}

/// For items in `miseToolbar` only. The edge describes the system's preference,
/// so a text-only item with automatic placement could still be horizontal.
struct MiseToolbarButton: View {
    @Environment(\.misePrefersVerticalToolbar) private var prefersVerticalToolbar
    let title: LocalizedStringKey
    let systemImage: String
    let action: () -> Void

    var body: some View {
        if prefersVerticalToolbar {
            Button(title, systemImage: systemImage, action: action)
                .labelStyle(.iconOnly)
        } else {
            Button(title, action: action)
        }
    }
}
