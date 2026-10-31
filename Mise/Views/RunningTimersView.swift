import SwiftUI

/// Shared by cook screens and the floating overlay; finished timers stay until dismissed.
struct RunningTimersView: View {
    @ObservedObject var timers: CookTimerManager
    var compact = false
    var compactAlignment: UnitPoint = .center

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
                                    .lineLimit(compact ? 1 : nil)
                                    .fixedSize(horizontal: compact, vertical: false)
                                Image(systemName: "xmark.circle.fill")
                            }
                            .font(.subheadline.weight(.medium))
                            .padding(compact ? 8 : 12)
                            .modifier(TimerCapsuleStyle(compact: compact))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(timer.label), \(timer.isDone ? "finished, dismiss" : "cancel timer")")
                    }
                }
                .padding(.horizontal, compact ? 0 : 16)
                .padding(.vertical, compact ? 0 : 6)
            }
            .defaultScrollAnchor(compact ? compactAlignment : .leading, for: .alignment)
            .fixedSize(horizontal: false, vertical: compact)
        }
    }

    private func clock(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

private struct TimerCapsuleStyle: ViewModifier {
    let compact: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if compact {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content.background(MiseTheme.surface, in: Capsule())
        }
    }
}
