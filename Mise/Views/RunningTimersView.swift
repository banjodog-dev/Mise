import SwiftUI

/// Shared by cook screens and the content inset; finished timers stay until dismissed.
struct RunningTimersView: View {
    @ObservedObject var timers: CookTimerManager

    private var ordered: [CookTimerManager.Running] {
        timers.running.values.sorted { $0.endDate < $1.endDate }
    }

    var body: some View {
        if !ordered.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ordered, id: \.id) { timer in
                        Button { timers.cancel(id: timer.id) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: timer.isDone ? "checkmark.circle" : "timer")
                                Text("\(timer.label) · \(clock(timer.remaining))")
                                    .monospacedDigit()
                                Image(systemName: "xmark.circle.fill")
                            }
                            .font(.subheadline.weight(.medium))
                            .padding(12)
                            .background(MiseTheme.surface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(timer.label), \(timer.isDone ? "finished, dismiss" : "cancel timer")")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
        }
    }

    private func clock(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
