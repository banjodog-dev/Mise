import SwiftUI
import UIKit

struct ChairCookView: View {
    let recipe: Recipe
    @Binding var page: Int
    let onClose: () -> Void
    @EnvironmentObject private var fold: FoldModel
    @EnvironmentObject private var timers: CookTimerManager
    @AppStorage("chairCookSwapped") private var swapped = false
    @State private var checked: Set<String> = []
    @State private var showAllIngredients = false
    @State private var presentationID = UUID()

    private var step: Step? {
        guard page > 0, page <= recipe.steps.count else { return nil }
        return recipe.steps[page - 1]
    }

    private var progress: String {
        page == 0 ? "Mise en place" : "Step \(page) of \(recipe.steps.count)"
    }

    var body: some View {
        GeometryReader { geometry in
            let bounds = geometry.frame(in: .global)
            let globalFold = fold.foldFrame ?? CGRect(x: bounds.minX, y: bounds.midY, width: bounds.width, height: 0)
            let local = globalFold.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
            let top = min(geometry.size.height, max(0, local.minY))
            let bottomStart = min(geometry.size.height, max(top, local.maxY))
            VStack(spacing: 0) {
                half(controls: swapped)
                    .padding(.top, geometry.safeAreaInsets.top)
                    .frame(height: top).clipped()
                Color.clear.frame(height: bottomStart - top)
                half(controls: !swapped)
                    .frame(height: geometry.size.height - bottomStart).clipped()
            }
        }
        .background(MiseTheme.background)
        .onAppear {
            page = min(max(page, 0), recipe.steps.count)
            timers.activeCookViews.insert(presentationID)
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onChange(of: page) { _, _ in showAllIngredients = false }
        .onDisappear {
            timers.activeCookViews.remove(presentationID)
            UIApplication.shared.isIdleTimerDisabled = !timers.activeCookViews.isEmpty
        }
    }

    @ViewBuilder
    private func half(controls: Bool) -> some View {
        if controls { controlsPane } else { instructions }
    }

    private var instructions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(recipe.title).font(.headline).foregroundStyle(.secondary)
                Text(progress).font(.title2.bold())
                if let section = step?.section, !section.isEmpty {
                    Text(section).font(.headline).foregroundStyle(.secondary)
                }
                Text(step?.text ?? "Gather and check your ingredients before you start cooking. Use Next when you are ready.")
                    .font(.title2).lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
    }

    private var controlsPane: some View {
        VStack(spacing: 8) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let step {
                        ForEach(detectTimers(in: step.text)) { detected in
                            TimerChip(recipeID: recipe.id, large: true, detected: detected,
                                      stepNumber: page, timers: timers)
                        }
                    }
                    RunningTimersView(timers: timers)
                    StepIngredientPanel(recipe: recipe, page: page, checked: $checked,
                                        showAll: $showAllIngredients)
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
            }
            navigation
        }
    }

    private var navigation: some View {
        VStack(spacing: 8) {
            HStack {
                Button(action: onClose) { Label("Close", systemImage: "xmark") }
                    .frame(minHeight: 56)
                Spacer()
                Text(progress).font(.subheadline).monospacedDigit()
                Spacer()
                Button { swapped.toggle() } label: {
                    Image(systemName: "arrow.up.arrow.down").frame(width: 56, height: 56)
                }
                .accessibilityLabel("Swap instructions and ingredients")
            }
            HStack(spacing: 12) {
                Button { page = max(0, page - 1) } label: {
                    Text("Previous").frame(maxWidth: .infinity, minHeight: 56)
                }
                .disabled(page == 0)
                Button {
                    if page >= recipe.steps.count { onClose() } else { page += 1 }
                } label: {
                    Text(page >= recipe.steps.count ? "Finish" : "Next")
                        .frame(maxWidth: .infinity, minHeight: 56)
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .tint(MiseTheme.accent)
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }
}
