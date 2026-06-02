import SwiftUI
import UIKit

/// Reusable `UIActivityViewController` wrapper for presenting the system share
/// sheet from a SwiftUI `.sheet`. (SettingsView has its own private copy for the
/// library-export flow; this one is shared by the recipe share button.)
struct ShareActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
