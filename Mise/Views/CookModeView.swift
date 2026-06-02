import SwiftUI
import Combine
import UIKit
import UserNotifications

// MARK: - Cook Mode
//
// Full-screen, step-by-step cooking view. Opens on a "mise en place"
// ingredient checklist, then one step per page. Durations in step text become
// tappable countdown timers backed by local notifications, so a timer still
// alerts after the phone is locked or the app is backgrounded. The screen is
// kept awake while Cook Mode is open.

struct CookModeView: View {

    let recipe: Recipe

    @Environment(\.dismiss) private var dismiss
    @StateObject private var timers = CookTimerManager()
    @State private var page = 0                  // 0 = mise en place, 1...n = steps
    @State private var checked: Set<String> = [] // ticked ingredient ids
    @State private var showIngredients = false

    private var stepCount: Int { recipe.steps.count }

    var body: some View {
        VStack(spacing: 0) {
            header
            TabView(selection: $page) {
                MiseEnPlacePage(recipe: recipe, checked: $checked) {
                    withAnimation { page = 1 }
                }
                .tag(0)

                ForEach(Array(recipe.steps.enumerated()), id: \.element.id) { index, step in
                    StepPage(
                        step: step,
                        number: index + 1,
                        isLast: index == stepCount - 1,
                        timers: timers,
                        onFinish: { dismiss() },
                        onAdvance: { withAnimation { page = min(page + 1, stepCount) } },
                        onBack: { withAnimation { page = max(page - 1, 0) } }
                    )
                    .tag(index + 1)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
        .background(MiseTheme.background.ignoresSafeArea())
        .miseStyle()
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            timers.teardown()
        }
        .sheet(isPresented: $showIngredients) {
            IngredientSheet(recipe: recipe, checked: $checked)
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                circleButton("xmark") { dismiss() }
                Spacer(minLength: 8)
                Text(recipe.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MiseTheme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                circleButton("list.bullet") { showIngredients = true }
            }

            VStack(spacing: 6) {
                HStack {
                    Text(progressLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MiseTheme.textSecondary)
                    Spacer()
                }
                ProgressView(value: Double(page), total: Double(max(stepCount, 1)))
                    .tint(MiseTheme.accent)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private func circleButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(MiseTheme.textPrimary)
                .frame(width: 36, height: 36)
                .background(MiseTheme.surface)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
    }

    private var progressLabel: String {
        guard page >= 1, page <= stepCount else { return "Mise en place" }
        let base = "Step \(page) of \(stepCount)"
        if let section = recipe.steps[page - 1].section, !section.isEmpty {
            return section.uppercased() + "  ·  " + base
        }
        return base
    }
}

// MARK: - Mise en place page

private struct MiseEnPlacePage: View {
    let recipe: Recipe
    @Binding var checked: Set<String>
    let onStart: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Mise en place")
                        .font(.system(size: 28, weight: .bold, design: .serif))
                        .foregroundStyle(MiseTheme.textPrimary)
                    Text("Gather everything before you start cooking.")
                        .font(.subheadline)
                        .foregroundStyle(MiseTheme.textSecondary)
                }

                if recipe.ingredients.isEmpty {
                    Text("No ingredients listed for this recipe.")
                        .font(.subheadline)
                        .foregroundStyle(MiseTheme.textSecondary)
                        .padding(.vertical, 8)
                } else {
                    IngredientChecklist(recipe: recipe, checked: $checked)
                }

                Button(action: onStart) {
                    Text("Start cooking")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(MiseTheme.accent)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Ingredient checklist (shared by the mise-en-place page and the sheet)

private struct IngredientChecklist: View {
    let recipe: Recipe
    @Binding var checked: Set<String>

    var body: some View {
        let groups = groupBySection(recipe.ingredients) { $0.section }
        VStack(spacing: 14) {
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 0) {
                    if let title = group.section {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MiseTheme.textSecondary)
                            .padding(.horizontal, 14)
                            .padding(.top, 12)
                            .padding(.bottom, 2)
                    }
                    ForEach(group.items) { ing in
                        Button { toggle(ing.id) } label: { row(ing) }
                            .buttonStyle(.plain)
                        if ing.id != group.items.last?.id {
                            Divider().padding(.leading, 46)
                        }
                    }
                }
                .background(MiseTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: MiseTheme.cardRadius))
            }
        }
    }

    private func row(_ ing: Ingredient) -> some View {
        let isOn = checked.contains(ing.id)
        let amount = amountText(ing)
        return HStack(spacing: 12) {
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 20))
                .foregroundStyle(isOn ? MiseTheme.accent : MiseTheme.textSecondary.opacity(0.4))
            if !amount.isEmpty {
                Text(amount)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(MiseTheme.textSecondary)
            }
            Text(ing.name)
                .font(.subheadline)
                .strikethrough(isOn, color: MiseTheme.textSecondary)
                .foregroundStyle(isOn ? MiseTheme.textSecondary : MiseTheme.textPrimary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
        .contentShape(Rectangle())
    }

    private func toggle(_ id: String) {
        if checked.contains(id) { checked.remove(id) } else { checked.insert(id) }
    }

    private func amountText(_ ing: Ingredient) -> String {
        var s = ""
        if ing.quantity > 0 {
            s = ing.quantity.truncatingRemainder(dividingBy: 1) == 0
                ? "\(Int(ing.quantity))"
                : String(format: "%.1f", ing.quantity)
        }
        if !ing.unit.isEmpty { s += s.isEmpty ? ing.unit : " \(ing.unit)" }
        return s
    }
}

// MARK: - Ingredient sheet (reachable from any step)

private struct IngredientSheet: View {
    let recipe: Recipe
    @Binding var checked: Set<String>
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                IngredientChecklist(recipe: recipe, checked: $checked)
                    .padding(20)
            }
            .background(MiseTheme.background)
            .navigationTitle("Ingredients")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .miseStyle()
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Step page

private struct StepPage: View {
    let step: Step
    let number: Int
    let isLast: Bool
    @ObservedObject var timers: CookTimerManager
    let onFinish: () -> Void
    let onAdvance: () -> Void
    let onBack: () -> Void

    private var detected: [DetectedTimer] { detectTimers(in: step.text) }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("\(number)")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(MiseTheme.accent)
                        .clipShape(Circle())

                    Text(step.text)
                        .font(.system(size: 22))
                        .foregroundStyle(MiseTheme.textPrimary)
                        .lineSpacing(6)
                        .fixedSize(horizontal: false, vertical: true)

                    if !detected.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(detected) { timer in
                                TimerChip(detected: timer, stepNumber: number, timers: timers)
                            }
                        }
                    }

                    if isLast {
                        Button(action: onFinish) {
                            Label("Finish", systemImage: "checkmark")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 15)
                                .background(MiseTheme.accent)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 8)
                    }
                }
                .padding(20)
                .padding(.bottom, 40)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Tap the left half of the page to step back, the right half to
            // advance. Buttons (timer chips, Finish) keep their own taps.
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture()
                    .onEnded { tap in
                        if tap.location.x < geo.size.width / 2 {
                            onBack()
                        } else {
                            onAdvance()
                        }
                    }
            )
        }
    }
}

// MARK: - Timer chip

private struct TimerChip: View {
    let detected: DetectedTimer
    let stepNumber: Int
    @ObservedObject var timers: CookTimerManager

    private var key: String { "\(stepNumber)-\(detected.id)" }

    var body: some View {
        if let running = timers.timer(for: key) {
            if running.isDone {
                chip(icon: "checkmark.circle.fill", text: "\(detected.label) — done", filled: true)
            } else {
                chip(icon: "stop.fill", text: "\(detected.label)  ·  \(clock(running.remaining))", filled: true)
            }
        } else {
            chip(icon: "timer", text: "Start \(detected.label) timer", filled: false)
        }
    }

    private func chip(icon: String, text: String, filled: Bool) -> some View {
        Button {
            if timers.timer(for: key) != nil {
                timers.cancel(id: key)
            } else {
                timers.start(id: key, label: detected.label,
                             seconds: detected.seconds, stepNumber: stepNumber)
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                Text(text).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(filled ? .white : MiseTheme.accent)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(filled ? MiseTheme.accent : MiseTheme.accent.opacity(0.12))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func clock(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return "\(m):" + (s < 10 ? "0\(s)" : "\(s)")
    }
}

// MARK: - Timer detection

private struct DetectedTimer: Identifiable {
    let id: Int
    let label: String
    let seconds: Int
}

/// Scans step text for durations like "20 minutes", "8-10 mins", "1 hour",
/// "30 sec". For a range the lower bound is used (check early, don't overcook).
/// Returns one entry per distinct duration, in reading order.
private func detectTimers(in text: String) -> [DetectedTimer] {
    let pattern = #"(\d+(?:\.\d+)?)\s*(?:(?:-|–|—|to)\s*\d+(?:\.\d+)?\s*)?(hours?|hrs?|minutes?|mins?|seconds?|secs?)"#
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
        return []
    }
    let range = NSRange(text.startIndex..., in: text)
    var result: [DetectedTimer] = []
    var seen: Set<String> = []
    for match in regex.matches(in: text, range: range) {
        guard let numberRange = Range(match.range(at: 1), in: text),
              let unitRange = Range(match.range(at: 2), in: text),
              let value = Double(text[numberRange]) else { continue }
        let unit = text[unitRange].lowercased()
        let secondsPerUnit: Int
        let unitLabel: String
        if unit.hasPrefix("h") { secondsPerUnit = 3600; unitLabel = "hr" }
        else if unit.hasPrefix("m") { secondsPerUnit = 60; unitLabel = "min" }
        else { secondsPerUnit = 1; unitLabel = "sec" }
        let totalSeconds = Int(value * Double(secondsPerUnit))
        guard totalSeconds > 0 else { continue }
        let label = "\(cookFormatNumber(value)) \(unitLabel)"
        guard seen.insert(label).inserted else { continue }
        result.append(DetectedTimer(id: result.count, label: label, seconds: totalSeconds))
    }
    return result
}

private func cookFormatNumber(_ value: Double) -> String {
    value.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(value))" : String(value)
}

// MARK: - Timer manager

private final class CookTimerManager: ObservableObject {

    struct Running {
        let id: String
        let label: String
        let endDate: Date
        let notificationID: String
        var remaining: Int { max(0, Int(endDate.timeIntervalSinceNow.rounded(.up))) }
        var isDone: Bool { endDate.timeIntervalSinceNow <= 0 }
    }

    @Published private(set) var running: [String: Running] = [:]

    private var ticker: Timer?
    private var announced: Set<String> = []

    func timer(for id: String) -> Running? { running[id] }

    func start(id: String, label: String, seconds: Int, stepNumber: Int) {
        let notificationID = "cook-timer-\(UUID().uuidString)"
        running[id] = Running(
            id: id,
            label: label,
            endDate: Date().addingTimeInterval(TimeInterval(seconds)),
            notificationID: notificationID
        )
        announced.remove(id)
        scheduleNotification(id: notificationID, label: label, stepNumber: stepNumber, after: seconds)
        ensureTicker()
    }

    func cancel(id: String) {
        if let timer = running[id] {
            UNUserNotificationCenter.current()
                .removePendingNotificationRequests(withIdentifiers: [timer.notificationID])
        }
        running[id] = nil
        announced.remove(id)
        if running.isEmpty { stopTicker() }
    }

    /// Stops the in-app ticker. Scheduled notifications are deliberately left in
    /// place so a timer the user started still alerts after they leave Cook Mode.
    func teardown() { stopTicker() }

    private func ensureTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        for (key, timer) in running where timer.isDone && !announced.contains(key) {
            announced.insert(key)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        objectWillChange.send()
        if running.values.allSatisfy(\.isDone) { stopTicker() }
    }

    private func scheduleNotification(id: String, label: String, stepNumber: Int, after seconds: Int) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "Timer done"
            content.body = "\(label) — Step \(stepNumber)"
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(
                timeInterval: TimeInterval(seconds), repeats: false
            )
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }
}
