import SwiftUI

struct ContentView: View {
    @State private var containerWidth: CGFloat = 0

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
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { _, width in
            containerWidth = width
        }
        .tabBarMinimizeBehavior(containerWidth >= 760 ? .never : .onScrollDown)
        .tint(MiseTheme.accent)
        .miseStyle()
    }
}
