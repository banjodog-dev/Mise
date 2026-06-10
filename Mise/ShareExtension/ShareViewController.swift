import UIKit
import SwiftUI
import UniformTypeIdentifiers
import CloudKit

/// Entry point for the Share Extension.
/// Receives a recipe URL from the system share sheet — an Instagram or TikTok
/// post, or any recipe-site link — validates it, and presents ShareImportView
/// via a UIHostingController. The backend decides how to extract the recipe.
final class ShareViewController: UIViewController {

    override func viewDidLoad() {
        super.viewDidLoad()
        extractSupportedURL { [weak self] url in
            DispatchQueue.main.async {
                guard let self else { return }
                if let url {
                    self.presentImportUI(for: url)
                } else {
                    self.completeWithError("Share a recipe link — an Instagram or TikTok post, or a recipe website.")
                }
            }
        }
    }

    // MARK: - URL extraction

    private func extractSupportedURL(completion: @escaping (String?) -> Void) {
        guard let extensionItem = extensionContext?.inputItems.first as? NSExtensionItem,
              let attachments = extensionItem.attachments else {
            completion(nil)
            return
        }

        for provider in attachments {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.url.identifier) { item, _ in
                    if let url = item as? URL, Self.isSupported(url) {
                        completion(url.absoluteString)
                    } else {
                        completion(nil)
                    }
                }
                return
            }
        }
        completion(nil)
    }

    private static func isSupported(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    // MARK: - Present SwiftUI import UI

    private func presentImportUI(for url: String) {
        let importView = ShareImportView(sourceURL: url) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        } onCancel: { [weak self] in
            self?.extensionContext?.cancelRequest(withError: CancellationError())
        }

        let host = UIHostingController(rootView: importView)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
    }

    // MARK: - Error state

    private func completeWithError(_ message: String) {
        let alert = UIAlertController(title: "Mise", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
            self?.extensionContext?.cancelRequest(withError: CancellationError())
        })
        present(alert, animated: true)
    }
}
