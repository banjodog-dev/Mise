import SwiftUI
import Combine
import UIKit
import UserNotifications

// MARK: - Timer manager

@MainActor
final class CookTimerManager: ObservableObject {

    struct Running {
        let id: String
        let label: String
        let endDate: Date
        let notificationID: String
        var remaining: Int { max(0, Int(endDate.timeIntervalSinceNow.rounded(.up))) }
        var isDone: Bool { endDate.timeIntervalSinceNow <= 0 }
    }

    // Present from the stable root so adaptive pane changes cannot dismiss cooking.
    @Published var presentedRecipe: Recipe?
    @Published var activeCookViews: Set<UUID> = []

    @Published private(set) var running: [String: Running] = [:]

    private var ticker: Timer?
    private var announced: Set<String> = []

    func timer(for id: String) -> Running? { running[id] }

    func start(id: String, label: String, seconds: Int, stepNumber: Int) {
        if running[id] != nil { cancel(id: id) }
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
            UNUserNotificationCenter.current()
                .removeDeliveredNotifications(withIdentifiers: [timer.notificationID])
        }
        running[id] = nil
        announced.remove(id)
        if running.values.allSatisfy(\.isDone) { stopTicker() }
    }


    private func ensureTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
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
