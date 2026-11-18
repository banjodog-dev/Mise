import Foundation
import WebKit

struct RenderedRecipePage: Encodable {
    let url: String
    let jsonld: [String]
    let html: String
    let text: String

    init(result: Any, url: URL) throws {
        guard let object = result as? [String: Any],
              let jsonld = object["jsonld"] as? [String],
              let html = object["html"] as? String,
              let text = object["text"] as? String else {
            throw ImportError.noRecipeFound("The rendered page couldn't be read.")
        }
        self.url = url.absoluteString
        self.jsonld = jsonld
        self.html = html
        self.text = text
    }
}

@MainActor
protocol RecipePageRendering {
    func render(_ url: URL) async throws -> RenderedRecipePage
}

/// Retains its offscreen web view through navigation and DOM evaluation. The extension
/// skips this to avoid starting a WebKit process under the share-sheet memory limit.
@MainActor
final class RecipePageRenderer: NSObject, RecipePageRendering, WKNavigationDelegate {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<RenderedRecipePage, Error>?
    private var deadline: Task<Void, Never>?
    private var settling: Task<Void, Never>?
    private var lateSnapshot: Task<Void, Never>?
    private var sourceURL: URL?
    private let settleNanoseconds: UInt64
    private let timeoutNanoseconds: UInt64

    init(settleNanoseconds: UInt64 = 2_500_000_000, timeoutNanoseconds: UInt64 = 12_000_000_000) {
        self.settleNanoseconds = settleNanoseconds
        self.timeoutNanoseconds = timeoutNanoseconds
    }

    // Export full schema roots so nested microdata/RDFa ownership is preserved server-side.
    static let extractionScript = #"""
    (() => {
      const jsonld = Array.from(document.querySelectorAll('script[type]'))
        .filter(e => e.type.toLowerCase().split(';')[0].trim() === 'application/ld+json')
        .map(e => e.textContent).filter(Boolean);
      const roots = Array.from(document.querySelectorAll('[itemtype],[typeof]'))
        .filter(e => /(?:^|[\s/:#])Recipe(?:\s|$)/i.test(e.getAttribute('itemtype') || e.getAttribute('typeof') || ''));
      const meta = Array.from(document.querySelectorAll('meta[property="og:image"],meta[name="twitter:image"]'));
      const html = [...meta, ...roots].map(e => e.outerHTML).join('\n').slice(0, 900000);
      const root = document.querySelector('main,article,[role="main"]') || document.body;
      // innerText from the live DOM observes CSS visibility. Use a TreeWalker to skip
      // hidden elements without inserting a clone into the site's layout.
      const walker = document.createTreeWalker(root || document.createElement('div'), NodeFilter.SHOW_TEXT);
      const lines = []; let node;
      while ((node = walker.nextNode())) {
        const parent = node.parentElement;
        if (!parent || parent.closest('script,style,noscript,template,nav,header,footer,aside,form,[hidden],[aria-hidden="true"]')) continue;
        const style = getComputedStyle(parent);
        if (!parent.getClientRects().length || style.display === 'none' || style.visibility === 'hidden') continue;
        const value = node.textContent.trim(); if (value) lines.push(value);
      }
      return {jsonld, html, text: lines.join(' ').slice(0, 24000)};
    })()
    """#

    func render(_ url: URL) async throws -> RenderedRecipePage {
        try Task.checkCancellation()
        guard continuation == nil else { throw ImportError.noRecipeFound("A page is already rendering.") }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                self.sourceURL = url
                let config = WKWebViewConfiguration()
                config.websiteDataStore = .nonPersistent()
                let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: config)
                view.navigationDelegate = self
                self.webView = view
                self.deadline = Task { [weak self] in
                    guard let self else { return }
                    try? await Task.sleep(nanoseconds: self.timeoutNanoseconds)
                    guard !Task.isCancelled else { return }
                    // Do not await JS past the deadline: an unresponsive process must finish too.
                    self.finish(.failure(ImportError.noRecipeFound("The page took too long to render.")))
                }
                self.lateSnapshot = Task { [weak self] in
                    guard let self else { return }
                    try? await Task.sleep(nanoseconds: self.timeoutNanoseconds * 5 / 6)
                    guard !Task.isCancelled, self.settling == nil else { return }
                    // Analytics or streaming resources can keep navigation open after
                    // the recipe appears. Try its DOM before the hard deadline.
                    await self.snapshot()
                }
                view.load(URLRequest(url: url, timeoutInterval: 12))
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(.failure(CancellationError())) }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        settling?.cancel()
        settling = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: self.settleNanoseconds)
            guard !Task.isCancelled else { return }
            await self.snapshot()
        }
    }

    private func snapshot() async {
        guard let view = webView, let url = sourceURL else { return }
        do {
            let result = try await view.evaluateJavaScript(Self.extractionScript)
            let page = try RenderedRecipePage(result: result as Any, url: url)
            guard !page.jsonld.isEmpty || !page.html.isEmpty || !page.text.isEmpty else {
                throw ImportError.noRecipeFound("The rendered page contains no recipe text.")
            }
            finish(.success(page))
        } catch { finish(.failure(error)) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(.failure(error)) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(.failure(ImportError.noRecipeFound("The page stopped rendering."))) }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let scheme = navigationAction.request.url?.scheme?.lowercased()
        decisionHandler(scheme == "https" || scheme == "http" ? .allow : .cancel)
    }

    private func finish(_ result: Result<RenderedRecipePage, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        deadline?.cancel(); deadline = nil
        settling?.cancel(); settling = nil
        lateSnapshot?.cancel(); lateSnapshot = nil
        webView?.stopLoading(); webView?.navigationDelegate = nil; webView = nil
        continuation.resume(with: result)
    }
}
