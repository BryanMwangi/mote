import Combine
import MoteCore
import SwiftUI
import WebKit

/// Reader mode: the page's main article, in a view of its own over the page,
/// as the PDF reader is (PageArea). The page stays under it as it was, so
/// Back, or Reading Mode again, closes it and the page is just there.
enum Reader {
    /// The page's article as a document of its own, or null. See
    /// Scripts/src/reader.ts.
    static let page = InjectedScript.source("reader") + "\nreturn \(InjectedScript.globalName("reader")).page();"

    /// The page's text, read without entering reading mode.
    ///
    /// `page` reads the article off the live page, so calling it to read a
    /// page for the model would load its pictures. This reads the same
    /// article through the script's `text()`, which cleans a copy and never
    /// touches the page; when no article scores, it falls back to the page's
    /// own text.
    static let text = InjectedScript.source("reader") + "\nreturn \(InjectedScript.globalName("reader")).text();"
}

/// A tab's article, read: its own web view, without the site's scripts.
/// A link in it is followed by the tab, and the reader closes.
@MainActor
final class ReaderPage: NSObject, WKNavigationDelegate {
    /// The page it was read from.
    let article: URL
    let web: ReaderWebView
    private let follow: (URL) -> Void
    /// The reader's boost, worn as it changes.
    private var dressed: AnyCancellable?

    /// `page`: the tab's page under it, which takes its swipes and side
    /// buttons, so Back works as it does on the page.
    init(html: String, article: URL, page: PageView, follow: @escaping (URL) -> Void) {
        self.article = article
        self.follow = follow
        let config = WKWebViewConfiguration()
        // The pictures from the cache the page already filled.
        config.websiteDataStore = page.configuration.websiteDataStore
        // The article's words and pictures only: the site's code stays on its page.
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.applicationNameForUserAgent = Web.userAgentName
        web = ReaderWebView(frame: .zero, configuration: config)
        web.page = page
        super.init()
        web.navigationDelegate = self
        web.loadHTMLString(html, baseURL: article)
        dressed = Boosts.shared.$reader.dropFirst().sink { [weak self] boost in self?.wear(boost) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        wear(Boosts.shared.reader)
    }

    private func wear(_ boost: Boost) {
        web.evaluateJavaScript(Boosts.dressing(for: boost), in: nil, in: Web.world)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        // Its own load, and a jump to a footnote, stay; any other page is the tab's.
        guard action.navigationType == .linkActivated, action.targetFrame?.isMainFrame != false, let url = action.request.url,
            url.absoluteString.split(separator: "#").first != article.absoluteString.split(separator: "#").first
        else { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        follow(url)
    }
}

/// The reader's web view: a swipe, a side button or a Back swipe from a
/// mouse go to the page under it, which goes back as the page would, out of
/// the reader first (Browser.back).
final class ReaderWebView: WKWebView {
    weak var page: PageView?

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        page?.watchSwipe(event)
    }

    override func otherMouseDown(with event: NSEvent) {
        if page?.sideButton(event) != true { super.otherMouseDown(with: event) }
    }

    override func swipe(with event: NSEvent) {
        if let page { page.swipe(with: event) } else { super.swipe(with: event) }
    }
}

/// The reader's web view in the page's place.
struct ReaderPageView: NSViewRepresentable {
    let page: ReaderPage
    func makeNSView(context: Context) -> WKWebView { page.web }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
