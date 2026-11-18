import SwiftUI
import UIKit
import MessageUI

struct HomeViewSheet: View {
    let recipe: Recipe
    @State private var link: Result<URL, HomeViewLinkError>?
    @Environment(\.dismiss) private var dismiss
    @State private var showMessages = false
    @State private var showShare = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Show on HomeView")
                        .font(.system(size: 28, weight: .bold, design: .serif))
                        .foregroundStyle(MiseTheme.textPrimary)
                    switch link {
                    case nil:
                        ProgressView("Preparing recipe…")
                        Button("Open the page") {}
                            .buttonStyle(PillButtonStyle(isSelected: true))
                            .disabled(true)
                    case .success(let url):
                        instructions(url: url)
                    case .failure(let error):
                        Text(errorMessage(error))
                            .foregroundStyle(MiseTheme.textPrimary)
                        Button("Close") { dismiss() }
                            .buttonStyle(PillButtonStyle(isSelected: true))
                    }
                }
                .padding(24)
            }
            .background(MiseTheme.background)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .miseStyle()
        .task {
            guard link == nil else { return }
            guard HomeViewLink.canShow(recipe) else { link = .failure(.missingContent); return }
            let localURL = recipe.imageAssetURL
            let remoteURL = recipe.imageURL.flatMap(URL.init(string:))
            let cacheID = recipe.id
            let revision = recipe.imageRevision
            let resolver = HomeViewImageResolver(thumbnailEndpoint: URL(string: "\(ImportService.baseURL)/api/thumbnail")!)
            let image = await resolver.resolve(storedURL: recipe.imageURL, sourceURL: recipe.sourceURL) {
                HomeViewThumbnail.make(localURL: localURL, remoteURL: remoteURL, cacheID: cacheID, revision: revision)
            }
            guard !Task.isCancelled else { return }
            link = HomeViewLink.url(for: recipe, resolvedImage: image)
        }
        .sheet(isPresented: $showMessages) {
            if case .success(let url) = link {
                HomeViewMessageComposer(body: recipe.title + "\n" + url.absoluteString)
            }
        }
        .sheet(isPresented: $showShare) {
            if case .success(let url) = link { ShareActivityView(items: [url]) }
        }
    }

    private func instructions(url: URL) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            instruction(1, "Tap Open the page. The recipe opens in Safari on this iPhone. Leave it open.")
            instruction(2, "On HomeView, open Safari and tap the tabs button. Pick the recipe under this iPhone.")
            instruction(3, "Tap the recipe button on the page, then Start Cooking.")
            Text("Needs Safari on in iCloud on this iPhone, and HomeView signed in to the same Apple Account. Not showing up? Text it to yourself and open the message on HomeView.")
                .font(.footnote)
                .foregroundStyle(MiseTheme.textSecondary)
            Button {
                UIApplication.shared.open(url)
            } label: {
                Text("Open the page")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(MiseTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            if MFMessageComposeViewController.canSendText() {
                Button("Text it to myself") { showMessages = true }
                    .buttonStyle(PillButtonStyle())
            }
            Button("More ways to share") { showShare = true }
                .buttonStyle(PillButtonStyle())
        }
    }

    private func instruction(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(number)")
                .font(.headline)
                .foregroundStyle(MiseTheme.accent)
                .frame(width: 24)
            Text(text)
                .foregroundStyle(MiseTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func errorMessage(_ error: HomeViewLinkError) -> String {
        switch error {
        case .tooLong: "This recipe is too long to send as a link."
        case .missingContent: "Add ingredients and a method to send this recipe."
        case .invalidPayload, .encodingFailed: "This recipe couldn’t be sent. Please try again."
        }
    }
}

private struct HomeViewMessageComposer: UIViewControllerRepresentable {
    let body: String
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let controller = MFMessageComposeViewController()
        controller.body = body
        controller.messageComposeDelegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let dismiss: DismissAction
        init(dismiss: DismissAction) { self.dismiss = dismiss }
        func messageComposeViewController(_ controller: MFMessageComposeViewController, didFinishWith result: MessageComposeResult) {
            dismiss()
        }
    }
}
