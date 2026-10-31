import SwiftUI

struct ContentView: View {

    @EnvironmentObject private var cookTimers: CookTimerManager
    @State private var didStartDemoTimer = false
    @StateObject private var foldModel = FoldModel()

    init() {
        // Clean up tab bar appearance — white, no blur
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = .white
        appearance.shadowImage = UIImage()
        appearance.shadowColor = UIColor(white: 0.9, alpha: 1)
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance

    }

    private var chairTabVisibility: Visibility {
        if #available(iOS 27.1, *), foldModel.posture == .chair { return .hidden }
        return .visible
    }

    var body: some View {
        TabView {
            LibraryView()
                .toolbar(chairTabVisibility, for: .tabBar)
                .tabItem { Label("Recipes", systemImage: "fork.knife") }

            GroceryView()
                .toolbar(chairTabVisibility, for: .tabBar)
                .tabItem { Label("Groceries", systemImage: "cart") }

            MealPlanView()
                .toolbar(chairTabVisibility, for: .tabBar)
                .tabItem { Label("Plan", systemImage: "calendar") }

            SettingsView()
                .toolbar(chairTabVisibility, for: .tabBar)
                .tabItem { Label("Settings", systemImage: "gear") }
        }
        .overlay(alignment: .bottom) {
            floatingTimers
        }
        .task {
            #if DEBUG
            if !didStartDemoTimer, ProcessInfo.processInfo.arguments.contains("-MiseStartTimer") {
                didStartDemoTimer = true
                cookTimers.start(id: "demo-recipe:launch", label: "Demo timer", seconds: 300, stepNumber: 0)
            }
            #endif
        }
        .fullScreenCover(item: $cookTimers.presentedRecipe) { recipe in
            CookModeView(recipe: recipe)
        }
        .miseAdaptiveToolbar()
        .tabBarMinimizeBehavior(.onScrollDown)
        .tint(MiseTheme.accent)
        .miseStyle()
        .observeFold(using: foldModel)
        .environmentObject(foldModel)
        #if DEBUG
        .overlay(alignment: .bottomLeading) {
            GeometryReader { geometry in
                FoldDebugOverlay(model: foldModel)
                    .padding(.bottom, 70 + geometry.safeAreaInsets.bottom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            .allowsHitTesting(false)
        }
        #endif
    }

    private var floatingTimers: some View {
        GeometryReader { geometry in
            if cookTimers.activeCookViews.isEmpty, !cookTimers.running.isEmpty {
                RunningTimersView(
                    timers: cookTimers, compact: true,
                    compactAlignment: timerAlignment(in: geometry) == .bottomTrailing ? .trailing : .center
                )
                    .padding(.horizontal, 16)
                    .padding(.trailing, timerAlignment(in: geometry) == .bottomTrailing ? geometry.safeAreaInsets.trailing : 0)
                    .padding(.bottom, timerBottomPadding(in: geometry))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: timerAlignment(in: geometry))
            }
        }
    }

    private func timerAlignment(in geometry: GeometryProxy) -> Alignment {
        geometry.size.width > geometry.size.height && foldModel.posture != .chair
            ? .bottomTrailing : .bottom
    }

    private func timerBottomPadding(in geometry: GeometryProxy) -> CGFloat {
        let isLandscape = geometry.size.width > geometry.size.height
        let tabsHidden = chairTabVisibility == .hidden
        let clearance: CGFloat = isLandscape || tabsHidden ? 16 : 64
        return geometry.safeAreaInsets.bottom + clearance
    }
}
