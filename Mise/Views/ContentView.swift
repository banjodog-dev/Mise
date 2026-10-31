import SwiftUI

struct ContentView: View {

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

    var body: some View {
        TabView {
            LibraryView()
                .tabItem { Label("Recipes", systemImage: "fork.knife") }

            GroceryView()
                .tabItem { Label("Groceries", systemImage: "cart") }

            MealPlanView()
                .tabItem { Label("Plan", systemImage: "calendar") }

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gear") }
        }
        .miseAdaptiveToolbar()
        .tabBarMinimizeBehavior(.onScrollDown)
        .tint(MiseTheme.accent)
        .miseStyle()
        .observeFold(using: foldModel)
        .environmentObject(foldModel)
        #if DEBUG
        .overlay(alignment: .topLeading) {
            FoldDebugOverlay(model: foldModel)
        }
        #endif
    }
}
