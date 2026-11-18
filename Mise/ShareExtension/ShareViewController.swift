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
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        // Try every provider and text representation; a non-web attachment must
        // not hide a later URL from the same share operation.
        Task { @MainActor in
            for provider in providers {
                for type in [UTType.url.identifier, UTType.plainText.identifier, UTType.text.identifier] {
                    guard provider.hasItemConformingToTypeIdentifier(type) else { continue }
                    let item: NSSecureCoding? = await withCheckedContinuation { continuation in
                        provider.loadItem(forTypeIdentifier: type) { item, _ in continuation.resume(returning: item) }
                    }
                    let value = (item as? URL)?.absoluteString ?? (item as? String)
                        ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                    if let value, let url = RecipeURL.normalize(value) {
                        completion(url.absoluteString)
                        return
                    }
                }
            }
            for item in items {
                if let text = item.attributedContentText?.string, let url = RecipeURL.normalize(text) {
                    completion(url.absoluteString)
                    return
                }
            }
            completion(nil)
        }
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
