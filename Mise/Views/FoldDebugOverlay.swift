#if DEBUG
import SwiftUI

struct FoldDebugOverlay: View {
    @ObservedObject var model: FoldModel

    var body: some View {
        if ProcessInfo.processInfo.arguments.contains("-MiseShowPosture") {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(model.posture.rawValue) · hinge: \(model.hingeStatus?.rawValue ?? "none") · \(angleText)")
                Text("\(model.foldAxis?.rawValue ?? "no axis") · \(model.divisionFrames.count) division(s)")
                if let frame = model.foldFrame {
                    Text("global x\(Int(frame.minX)) y\(Int(frame.minY)) w\(Int(frame.width)) h\(Int(frame.height))")
                }
            }
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: Capsule())
            .padding(8)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var angleText: String {
        model.angle.map { String(format: "%.1f°", $0.degrees) } ?? "—°"
    }
}
#endif
