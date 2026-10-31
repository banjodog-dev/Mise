import SwiftUI
import UIKit

struct ChairCookView: View {
    @EnvironmentObject private var libraryVM: RecipeLibraryViewModel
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
                    .padding(.top, topContentInset(in: geometry))
                    .frame(height: top).clipped()
                Color.clear.frame(height: bottomStart - top)
                half(controls: !swapped)
                    .frame(height: geometry.size.height - bottomStart).clipped()
            }
        }
        .background(MiseTheme.background)
        .onAppear {
            libraryVM.markOpened(id: recipe.id)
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

    private func topContentInset(in geometry: GeometryProxy) -> CGFloat {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        let windowInset = max(0, (window?.safeAreaInsets.top ?? 0) - geometry.frame(in: .global).minY)
        return max(geometry.safeAreaInsets.top, windowInset)
    }

    private var instructions: some View {
        HStack(spacing: 0) {
            stepInstructions
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            ingredientColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var ingredientColumn: some View {
        ScrollView {
            StepIngredientPanel(recipe: recipe, page: page, checked: $checked,
                                showAll: $showAllIngredients, compact: true)
                .padding(24)
        }
    }

    private var stepInstructions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(recipe.title).font(.subheadline).foregroundStyle(.secondary)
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

    private var detectedTimers: [DetectedTimer] {
        guard let step else { return [] }
        return detectTimers(in: step.text)
    }

    private let quickTimerMinutes: [Int] = [1, 3, 5, 10, 15, 20, 30, 45, 60]

    private var controlsPane: some View {
        VStack(spacing: 8) {
            controlHeader
            ScrollView {
                timerControls
                    .padding(.horizontal, 20)
            }
            navigation
        }
        .tint(MiseTheme.accent)
    }

    private var controlHeader: some View {
        HStack {
            Button(action: onClose) { Label("Close", systemImage: "xmark") }
                .frame(minHeight: 56)
            Spacer()
            Button { swapped.toggle() } label: {
                Image(systemName: "arrow.up.arrow.down").frame(width: 56, height: 56)
            }
            .accessibilityLabel("Swap view and touch halves")
        }
        .overlay {
            Text(progress)
                .font(.subheadline).monospacedDigit()
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 20)
    }

    private var timerControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if step != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        if detectedTimers.isEmpty {
                            quickTimerPicker
                        } else {
                            ForEach(detectedTimers) { detected in
                                TimerChip(recipeID: recipe.id, large: true, detected: detected,
                                          stepNumber: page, timers: timers)
                            }
                        }
                    }
                }
            }
            RunningTimersView(timers: timers)
        }
    }

    private var quickTimerPicker: some View {
        Menu {
            ForEach(quickTimerMinutes, id: \.self) { minutes in
                Button("\(minutes) minutes") { startQuickTimer(minutes: minutes) }
            }
        } label: {
            Label("Timer", systemImage: "timer")
                .font(.headline)
                .padding(.horizontal, 20)
                .frame(minHeight: 56)
                .background(MiseTheme.accent.opacity(0.12), in: Capsule())
        }
    }

    private func startQuickTimer(minutes: Int) {
        guard step != nil else { return }
        // Use TimerChip's recipe:step:duration-index namespace. Undetected steps
        // have no duration chips, so index zero represents their manual timer.
        timers.start(id: "\(recipe.id):\(page):0", label: "Step \(page) · \(minutes) min",
                     seconds: minutes * 60, stepNumber: page)
    }

    private var navigation: some View {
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
        .tint(MiseTheme.accent)
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
    }
}
