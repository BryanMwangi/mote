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
final class ReaderPage: NSObject, ObservableObject, WKNavigationDelegate {
    /// Loaded and wearing its boost: it fades in then, not before, so the
    /// page doesn't jump to a half-made reader.
    @Published private(set) var shown = false
    /// Once it's shown.
    var onShown: (() -> Void)?
    /// How far it's read, for the reading bar when it's shown again.
    private(set) var fraction = 0.0
    /// The page it was read from.
    let article: URL
    let web: ReaderWebView
    private let follow: (URL) -> Void
    /// The reader's boost, worn as it changes.
    private var dressed: AnyCancellable?

    /// `page`: the tab's page under it, which takes its swipes and side
    /// buttons, so Back works as it does on the page. `progress`: how far
    /// it's read, 0 to 1, as the page's reading bar shows it.
    init(html: String, article: URL, page: PageView, progress: @escaping (Double) -> Void, follow: @escaping (URL) -> Void) {
        self.article = article
        self.follow = follow
        let config = WKWebViewConfiguration()
        // The pictures from the cache the page already filled.
        config.websiteDataStore = page.configuration.websiteDataStore
        // The article's words and pictures only: the site's code stays on its page.
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.applicationNameForUserAgent = Web.userAgentName
        // How far it's read, reported as a page's is (Scripts/src/scroll-report.ts).
        var tell: (Double) -> Void = progress
        let scroll = ReaderScroll { fraction in tell(fraction) }
        config.userContentController.addUserScript(
            WKUserScript(source: ScrollRelay.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Web.world))
        config.userContentController.add(scroll, contentWorld: Web.world, name: ScrollRelay.name)
        web = ReaderWebView(frame: .zero, configuration: config)
        web.page = page
        // No white of its own: its first frame is the theme's.
        web.setValue(false, forKey: "drawsBackground")
        super.init()
        tell = { [weak self] fraction in
            self?.fraction = fraction
            progress(fraction)
        }
        web.navigationDelegate = self
        web.loadHTMLString(Self.dressed(html, in: Boosts.shared.reader), baseURL: article)
        dressed = Boosts.shared.$reader.dropFirst().sink { [weak self] boost in self?.wear(boost) }
    }

    /// The article wearing `boost` from its first frame, as `wear` later
    /// replaces it (Boosts.styling's element).
    private static func dressed(_ html: String, in boost: Boost) -> String {
        let sheet = boost.stylesheet.replacingOccurrences(of: "</", with: "<\\/")
        guard !sheet.isEmpty, let head = html.range(of: "</head>") else { return html }
        return html.replacingCharacters(in: head, with: "<style id=\"mote-boost\">\(sheet)</style></head>")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Shown once it has drawn, in its colours: two frames after loading.
        web.callAsyncJavaScript(
            "await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))", arguments: [:], in: nil, in: Web.world
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.shown else { return }
                self.shown = true
                self.onShown?()
            }
        }
    }

    private func wear(_ boost: Boost) {
        web.evaluateJavaScript(Boosts.dressing(for: boost), in: nil, in: Web.world)
    }

    /// The system's busy pointer, while a reader is slow to come.
    static let busy: NSCursor = {
        let name = NSSelectorFromString("busyButClickableCursor")
        guard NSCursor.responds(to: name), let cursor = NSCursor.perform(name)?.takeUnretainedValue() as? NSCursor else { return .arrow }
        return cursor
    }()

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

/// The reader's scroll, as a fraction read.
private final class ReaderScroll: NSObject, WKScriptMessageHandler {
    let progress: (Double) -> Void
    init(_ progress: @escaping (Double) -> Void) { self.progress = progress }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let y = body["y"] as? Double, let ceiling = body["max"] as? Double else { return }
        MainActor.assumeIsolated { progress(readingFraction(y: y, of: ceiling)) }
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

/// The reader in the page's place, faded in once it's ready, on a ground
/// of its theme's colour: it covers the page whole, even where a fast
/// scroll hasn't drawn yet, and draws no white of its own before its boost.
struct ReaderPageView: View {
    @ObservedObject var page: ReaderPage
    @ObservedObject private var boosts = Boosts.shared
    @Environment(\.colorScheme) private var scheme

    init(page: ReaderPage) { self.page = page }

    private var ground: Color {
        let boost = boosts.reader
        let theme = boost.enabled ? ReaderTheme.named(boost.theme) : nil
        let id = theme?.id == "auto" ? (scheme == .dark ? "black" : "white") : theme?.id
        return ReaderTheme.named(id).flatMap { Color(hex: $0.ground) } ?? .white
    }

    var body: some View {
        ReaderWeb(web: page.web)
            .background(ground)
            .opacity(page.shown ? 1 : 0)
            .allowsHitTesting(page.shown)
            .animation(.easeOut(duration: 0.18), value: page.shown)
    }
}

private struct ReaderWeb: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
