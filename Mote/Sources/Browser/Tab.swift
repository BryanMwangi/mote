import Combine
import ImageIO
import MoteAI
import MoteCore
import SwiftUI
import WebKit

/// One tab: its page and what the row shows about it.
///
/// The web view is made on first use, so a restored session doesn't start a
/// web process per tab, and each tab keeps its own, so switching tabs keeps
/// scroll positions and half-filled forms. An idle tab can let its view go
/// and come back from a saved state and a snapshot (see `sleep(picture:)`).
@MainActor
final class Tab: ObservableObject, Identifiable {
    let id = UUID()
    /// A private tab: its own cookies, no history, left out of the session.
    let shy: Bool
    /// Opened by a script through the bench: shares the user's store but is
    /// never selected, saved or recorded in history.
    let bench: Bool
    private let configuration: WKWebViewConfiguration

    /// Where the page's doings are reported.
    weak var owner: TabOwner?
    /// Navigation and UI delegate, handed to the web view when it is made.
    weak var delegate: (WKNavigationDelegate & WKUIDelegate)? {
        didSet {
            built?.navigationDelegate = delegate
            built?.uiDelegate = delegate
        }
    }

    // MARK: - What the row and the page show

    @Published private(set) var title = ""
    @Published private(set) var address: URL?
    @Published private(set) var progress: Double = 0
    @Published private(set) var loading = false
    @Published private(set) var pageColor: NSColor?
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    /// Why the page didn't load, shown in its place.
    @Published var failure: LoadFailure?
    /// The address the toolbar shows: the one that failed while its failure
    /// is up, since WebKit keeps `address` on the page before it.
    var shownAddress: URL? { failure?.url ?? address }
    /// How far down the page is scrolled, for the tab's reading bar. Its own
    /// object, watched only by the bar: it changes as the page scrolls, and
    /// published from the tab it redrew and laid out every view on the tab
    /// mid-scroll, which made the page's frames reach the screen unevenly.
    let reading = Reading()
    /// How far what it plays has got, for its media strip: apart, as `reading` is.
    let mediaProgress = Reading()
    /// The page's article, read, over the page (Reader.swift). Its reading
    /// bar is the reader's while it shows; the page's comes back after.
    @Published private(set) var reader: ReaderPage? {
        didSet {
            guard reader == nil else { return }
            waitingForReader(false)
            guard let kept = readBeforeReader else { return }
            readBeforeReader = nil
            reading.fraction = kept
        }
    }
    private var readBeforeReader: Double?
    /// The reader last open on this page, kept while the tab stays there:
    /// back in the reader, it shows at once where it was left, without
    /// reading the page again.
    private var readerKept: ReaderPage?
    /// The busy pointer, if the reader took over 5 seconds to come.
    private var readerSlow: DispatchWorkItem?
    private var readerBusy = false

    private func waitingForReader(_ waiting: Bool) {
        readerSlow?.cancel()
        readerSlow = nil
        if waiting {
            let slow = DispatchWorkItem { [weak self] in
                self?.readerBusy = true
                ReaderPage.busy.push()
            }
            readerSlow = slow
            DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: slow)
        } else if readerBusy {
            readerBusy = false
            NSCursor.pop()
        }
    }
    /// The site's icon: from the cache once the address is known, then from the page.
    @Published var icon: NSImage?
    /// Focus is in something editable on the page.
    @Published var typing = false
    /// The sign-in field the menu opening on the page is on (see FormRelay).
    var menuField: FormEvent.Field?
    /// The page is fullscreen.
    @Published var immersed = false
    /// The page is in the floating video window.
    @Published var floating = false
    /// A swipe in progress.
    @Published var pull: Pull?
    @Published private(set) var zoom: CGFloat = 1
    /// The page is playing sound.
    @Published var noisy = false {
        didSet { if noisy || oldValue { lastAudible = Date() } }
    }
    /// Responsive Design Mode: the screen the page is shown at, and whether
    /// it's scaled to fit the window (see Responsive.swift). Not saved.
    /// Develop › User Agent's choice for this tab, nil for Mote's own. Not
    /// kept across launches; the page loads again with it.
    @Published var userAgent: String? {
        didSet {
            guard userAgent != oldValue else { return }
            emulate()
            if !isBlank { reload() }
        }
    }

    @Published var device: Device? {
        // Not on a size change alone, which a drag makes on every frame.
        didSet {
            if device?.scale != oldValue?.scale || device?.touch != oldValue?.touch || device?.userAgent != oldValue?.userAgent {
                emulate()
            }
        }
    }
    @Published var deviceFits = true
    /// The device's size being dragged (see `dragDevice`): its own object,
    /// as `reading` is, so a drag's moves redraw only the device's outline.
    let deviceDrag = DeviceDrag()
    /// The assistant at work on this tab's page (AgentOverlay).
    let agent = AgentActivity()
    /// The page is a PDF, read in Mote's reader (PDFReader).
    @Published var pdf: PDFReader?
    /// The address whose response was a PDF, so the reader's ground shows at
    /// once instead of WebKit's own viewer; and its bytes are being read.
    @Published var pdfAt: URL?
    var readingPDF = false
    /// The site the page is loading from just now, for the status at its foot.
    /// Its own object: it changes many times a second while a page loads, and
    /// only the status watches it.
    let loadingFrom = LoadingFrom()
    /// What the page says it plays, for the media strip (MediaSession.swift).
    @Published var media: MediaState?
    /// The page's camera and microphone: off, on or muted.
    @Published private(set) var capture = Capture(camera: .none, microphone: .none)

    struct Capture: Equatable {
        var camera: WKMediaCaptureState
        var microphone: WKMediaCaptureState
        var any: Bool { camera != .none || microphone != .none }
    }

    /// Mutes or unmutes the page's camera or microphone, as a call's own buttons would.
    func toggleCapture(camera: Bool) {
        guard let web = built else { return }
        if camera {
            web.setCameraCaptureState(web.cameraCaptureState == .active ? .muted : .active)
        } else {
            web.setMicrophoneCaptureState(web.microphoneCaptureState == .active ? .muted : .active)
        }
    }
    /// When the page was last heard, from WebKit rather than the page.
    var lastAudible: Date?
    /// Muted by the user; the page keeps playing.
    @Published private(set) var muted = false
    /// The letter of an essential: essentials sit first in the row, as small
    /// squares that show it instead of a title.
    @Published var pin: String?
    /// A pinned tab: a full row after the essentials, kept when closed.
    @Published var kept = false
    /// As an essential or pinned tab, its id in every window (Browser+Held.swift).
    var heldID: UUID?
    /// A pinned tab's folder, if it's in one (see Browser+Folders.swift).
    @Published var folder: UUID?
    /// The page's language, when it isn't one you read (see Translate.swift).
    @Published var pageLanguage: String?
    /// What the page shows translated from and to, while it does.
    @Published var translation: TranslationJob?
    /// Translating, before its first words are in: the button turns a ring.
    @Published var translating = false
    var translated: Bool { translation != nil }
    /// As an essential or pinned tab, the address it was pinned at, which it
    /// can go back to.
    @Published var home: URL?
    /// Held, and browsed away from its pinned address.
    var wandered: Bool {
        guard held, let home, let here = pending ?? address else { return false }
        return Self.withoutFragment(here) != Self.withoutFragment(home)
    }

    private static func withoutFragment(_ url: URL) -> String {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        return parts?.string ?? url.absoluteString
    }
    /// A name given by the user, kept across navigations.
    @Published var name: String?
    /// The extension whose Web Store page already shows its own "Add to Mote".
    @Published var storePlaced: String?
    /// The snapshot shown while a woken page is made again.
    @Published private(set) var cover: NSImage?
    /// A chat with the assistant, shown in place of a page (see ChatView.swift).
    /// Going to an address replaces it.
    @Published var chat: Conversation?
    /// The chat about this tab's page, shown beside it in the side panel.
    /// Separate from `chat`: it is made on first use and kept as the tab
    /// navigates. Only the page is let go on navigation, never the chat.
    @Published private(set) var pageChat: Conversation?
    /// Whether this tab's page chat panel is open. Per tab, so each tab keeps
    /// its own open or closed state: a new tab — including one a link opened —
    /// starts closed, and coming back to a tab brings its panel back as it was.
    @Published var chatOpen = false
    /// The person asked for it to stay awake (the site menu): tab sleep leaves it be.
    @Published var keptAwake = false
    /// A draft waiting for the page chat's composer, put there by asking about
    /// a selection on the page. Taken up once, then cleared (see ChatView),
    /// so reopening the panel does not put it back.
    @Published var pendingAsk: String?
    /// Shows every kept chat in place of a page (see ChatsPage.swift). Going to
    /// an address or opening a chat replaces it.
    @Published var chats = false

    /// The tab whose page opened this one by script; sign-ins go back to it.
    var opener: Tab.ID?
    /// A window opened with its own size or features. It is labelled with its
    /// site, since the opener controls its title.
    var popup = false
    /// The page's process died while the tab was in the background; it loads
    /// again when shown.
    var stale = false
    /// When the tab was last on screen, for ordering and tab sleep.
    private(set) var touched = Date()

    /// No page: a new tab, or a chat.
    var isBlank: Bool { address == nil }
    /// A new tab, waiting for an address, a search or a question.
    var isStart: Bool { isBlank && chat == nil && !chats }
    var label: String {
        if let chat, isBlank, name?.isEmpty != false { return chat.title }
        if chats, isBlank, name?.isEmpty != false { return "Chats" }
        return TabLabel.text(name: name, popup: popup, address: address, title: title)
    }
    var monogram: String { chat != nil && isBlank ? "✦" : TabLabel.monogram(for: address) }
    var store: WKWebsiteDataStore { configuration.websiteDataStore }

    /// The profile this tab lives in, as a container; nil for the default.
    var profile: String? { Profiles.shared.profile(of: store) }

    /// Its profile when that isn't its space's ("" the default's): what a
    /// session keeps, and links from it follow.
    func profileOverride(in space: UUID) -> String? {
        guard !shy else { return nil }
        let own = profile ?? ""
        return own == (Spaces.profiles[space] ?? "") ? nil : own
    }

    /// Made with the extension controller, which can't be added later.
    @available(macOS 15.4, *)
    var carriesExtensions: Bool { configuration.webExtensionController != nil }

    init(shy: Bool = false, bench: Bool = false, configuration: WKWebViewConfiguration? = nil) {
        self.shy = shy
        self.bench = bench
        self.configuration = configuration ?? Web.configuration(shy: shy)
    }

    func touch(at when: Date = Date()) { touched = when }

    // MARK: - The web view

    /// The web view, made on first use.
    var web: PageView {
        if let built { return built }
        return build()
    }
    /// The web view if it exists, for callers that mustn't make one.
    private(set) var built: PageView?

    private let scroll = ScrollRelay()
    private let hider = ElementHiderRelay()
    private let forms = FormRelay()
    private let images = ImageRelay()
    private let store_ = WebStoreBridge()
    private let middle = MiddleRelay()
    private let passkeys = PasskeyRelay()
    private let hovered = HoveredLink()
    private let mediaRelay = MediaRelay()
    private let notifications = NotificationRelay()
    private let loadRelay = LoadRelay()
    private let protocolHandlers = ProtocolHandlerRelay()
    private let sound = AudioWatch()
    private var watches: [NSKeyValueObservation] = []
    /// This site's hidden elements, for the next document.
    private(set) var hiding = ElementHidingStyle.config(selectors: [])

    private func build() -> PageView {
        // Here rather than in Web.configuration: a configuration can come from an
        // opener or an extension, or be made long before its page.
        FrameRate.apply(to: configuration.preferences)
        FeatureFlags.apply(to: configuration.preferences)
        let web = PageView(frame: .zero, configuration: configuration)
        web.onPageColor = { [weak self] color in
            if self?.pageColor != color { self?.pageColor = color }
        }
        web.watchColors()
        // Pinch to magnify; ⌘+ and ⌘- change page zoom instead.
        web.allowsMagnification = true
        // PageView does its own swipes.
        web.allowsBackForwardNavigationGestures = false
        Swipe.calm(web)
        web.onPull = { [weak self] in self?.pull = $0 }
        web.onFiles = { [weak self] files in
            guard let browser = self?.owner as? Browser else { return }
            for file in files { _ = browser.open(file, foreground: true) }
        }
        web.onTouch = { [weak self] in self?.uncover() }
        web.agent = agent
        web.onPress = { [weak self] in if let self { owner?.tabPressed(self) } }
        web.searchName = { [weak self] in self?.owner?.searchEngineName }
        web.onSearch = { [weak self] text in
            guard let self else { return }
            owner?.tab(self, searches: text)
        }
        web.onAsk = { [weak self] text in self?.openPageChat(withSelection: text) }
        web.holdForFirstFrame()
        // Inspectable from Safari's Develop menu and Inspect Element, whoever
        // made the configuration.
        web.isInspectable = true
        Web.pages.add(web)
        Web.inspector(web.configuration.preferences)
        web.navigationDelegate = delegate
        web.uiDelegate = delegate

        let controller = web.configuration.userContentController
        Web.release(controller)
        let handlers: [(WKScriptMessageHandler, String)] = [
            (scroll, ScrollRelay.name), (hider, ElementHiderRelay.name), (images, ImageRelay.name),
            (store_, WebStoreBridge.name), (forms, FormRelay.name), (middle, MiddleRelay.name), (loadRelay, LoadRelay.name),
        ]
        for (handler, name) in handlers { controller.add(handler, contentWorld: Web.world, name: name) }
        controller.addScriptMessageHandler(passkeys, contentWorld: Web.world, name: PasskeyRelay.name)
        controller.add(hovered, contentWorld: .defaultClient, name: HoveredLink.name)
        controller.add(mediaRelay, contentWorld: .page, name: MediaRelay.name)
        controller.addScriptMessageHandler(notifications, contentWorld: .page, name: NotificationRelay.name)
        controller.add(protocolHandlers, contentWorld: .page, name: ProtocolHandlerRelay.name)
        AdBlocker.shared.protect(controller)

        built = web
        if device != nil || userAgent != nil { emulate() }
        // After `built`: the form relay starts watching full screen on the view
        // it finds there.
        let relays: [TabRelay] = [
            scroll, hider, forms, images, store_, middle, hovered, mediaRelay, loadRelay, notifications, protocolHandlers,
        ]
        for relay in relays { relay.tab = self }
        if muted { PageAudio.mute(true, web) }
        arm(hiding: hiding)
        watches = observe(web)
        sound.watch(web) { [weak self] in self?.noisy = $0 }
        return web
    }

    /// Watches the web view's title, address, progress and history.
    private func observe(_ web: PageView) -> [NSKeyValueObservation] {
        [
            web.observe(\.title) { [weak self] _, _ in self?.webChanged() },
            web.observe(\.url) { [weak self] _, _ in self?.webChanged() },
            web.observe(\.estimatedProgress) { [weak self] _, _ in self?.webChanged() },
            web.observe(\.isLoading) { [weak self] _, _ in self?.webChanged() },
            web.observe(\.canGoBack) { [weak self] _, _ in self?.webChanged() },
            web.observe(\.canGoForward) { [weak self] _, _ in self?.webChanged() },
            web.observe(\.cameraCaptureState) { [weak self] _, _ in self?.webChanged() },
            web.observe(\.microphoneCaptureState) { [weak self] _, _ in self?.webChanged() },
        ]
    }

    /// WebKit reports its own properties on the main thread.
    private nonisolated func webChanged() {
        MainActor.assumeIsolated { syncWithWeb() }
    }

    /// Copies what changed on the web view into the tab.
    private func syncWithWeb() {
        guard let web = built else { return }
        let capture = Capture(camera: web.cameraCaptureState, microphone: web.microphoneCaptureState)
        if self.capture != capture { self.capture = capture }
        if title != web.title ?? "" { title = web.title ?? "" }
        // Letting a pinned tab's page go loads about:blank, which must not
        // replace the address it comes back to.
        if let url = web.url, url != address, url.absoluteString != "about:blank" {
            let moved = url.host() != address?.host()
            address = url
            if moved { takeCachedIcon() }
        }
        // The page went elsewhere (a script, Back): the article read from it goes too.
        if let reader, address != reader.article { self.reader = nil }
        if let kept = readerKept, address != kept.article { readerKept = nil }
        if progress != web.estimatedProgress { progress = web.estimatedProgress }
        if loading != web.isLoading {
            loading = web.isLoading
            if loadingFrom.host != nil { loadingFrom.host = nil }
        }
        if canGoBack != web.canGoBack { canGoBack = web.canGoBack }
        if canGoForward != web.canGoForward { canGoForward = web.canGoForward }
        // Gone from the PDF (Back, a link): its reader goes at once. Once the
        // address is the page's, one done loading may be a PDF for the reader.
        if let pdf, web.url != pdf.url { self.pdf = nil }
        if !web.isLoading { readPDFIfShown() }
    }

    private func takeCachedIcon() {
        if let host = address?.host()?.lowercased() { icon = Favicons.shared.cached(host) }
    }

    // MARK: - Going places

    func go(to url: URL) {
        // Whether the load crosses between the web and extension pages depends on
        // the page showing, not on how the tab was made: a tab an extension page
        // opened uses that extension's configuration.
        if let owner, let here = built?.url ?? address, Browser.extensionHost(of: here) != Browser.extensionHost(of: url) {
            return owner.tab(self, crosses: url)
        }
        // At once rather than on KVO, so the tab stops being blank in the same
        // frame the address field goes away.
        address = url
        leaveChat()
        // The chat about the page outlives it: navigating stops sharing the
        // page, and never throws the chat away. A move within the page it
        // already shares is not another page.
        if PageSharing.detaches(from: pageChat?.page?.url, movingTo: url) { pageChat?.detachPage() }
        title = ""
        freshPage()
        // Going somewhere wakes a sleeping tab with nothing to restore.
        rested = nil
        cover = nil
        takeCachedIcon()
        web.open(url)
    }

    /// A tab from the saved session, not loaded until it is opened.
    /// `state`: a closed tab's history and scroll, for ⌘⇧T.
    func restore(url: URL, title: String, name: String? = nil, state: Any? = nil) {
        address = url
        self.title = title
        self.name = name
        rested = Rested(url: url, state: state)
        takeCachedIcon()
    }

    /// A tab opened by a link shows its address before WebKit commits, so the
    /// blank state doesn't flash.
    func setAddressOptimistically(_ url: URL) {
        address = url
        failure = nil
        takeCachedIcon()
    }

    /// Forgets what belonged to the previous document.
    private func freshPage() {
        failure = nil
        reader = nil
        readerKept = nil
        reading.fraction = 0
        typing = false
        immersed = false
    }

    func reload() {
        // A waiting tab has no view to reload; waking it loads the page.
        guard !wake() else { return }
        if hollow, let address { web.open(address) } else { web.reload() }
    }

    /// ⌥⌘R: everything asked for again, nothing from the cache.
    func reloadFromOrigin() {
        guard !wake() else { return }
        if hollow, let address { web.open(address) } else { web.reloadFromOrigin() }
    }

    /// Opens the address that failed again, or reloads when it isn't known.
    func tryAgain() {
        guard let url = failure?.url else { return reload() }
        go(to: url)
    }

    /// Lets the failing host's bad certificate through for the rest of the
    /// launch, and opens the address again.
    func continueAnyway() {
        guard let failure, failure.canContinue, let host = failure.host, let url = failure.url else { return }
        Dialogs.excused.insert(host)
        go(to: url)
    }

    func stop() { web.stopLoading() }
    func back() { web.goBack() }
    func forward() { web.goForward() }

    /// The article over the page, or the page again: it was under the
    /// reader all along, where it was left.
    func toggleReader(_ done: @escaping (Bool) -> Void) {
        guard !isBlank, let article = address else { return done(false) }
        guard reader == nil else {
            readerKept = reader
            reader = nil
            return done(true)
        }
        if let kept = readerKept, kept.article == article {
            readBeforeReader = reading.fraction
            reading.fraction = kept.fraction
            reader = kept
            return done(true)
        }
        waitingForReader(true)
        web.callAsyncJavaScript(Reader.page, arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            guard let html = (try? result.get()) as? String, address == article else {
                waitingForReader(false)
                return done(false)
            }
            showReader(html, of: article, done)
        }
    }

    private func showReader(_ html: String, of article: URL, _ done: (Bool) -> Void) {
        readBeforeReader = reading.fraction
        reader = ReaderPage(html: html, article: article, page: web) { [weak self] fraction in
            if let self, reading.fraction != fraction { reading.fraction = fraction }
        } follow: { [weak self] url in
            self?.go(to: url)
        }
        reader?.onShown = { [weak self] in self?.waitingForReader(false) }
        done(true)
    }

    // MARK: - Page chat

    /// The chat about this tab's page, made once and kept as the tab moves.
    /// Whether the page is shared is a separate matter: navigating detaches
    /// it, and sharing the new page is asked for again.
    @discardableResult
    func ensurePageChat() -> Conversation {
        if let pageChat { return pageChat }
        let chat = Conversation()
        // A sidebar chat, kept with the list of chats from its first question
        // on, and the tab it's about, to come back to.
        chat.sidebar = true
        chat.origin = pending ?? address
        chat.originHeld = held ? heldID : nil
        if !shy { Assistant.shared.keep(chat) }
        pageChat = chat
        return chat
    }

    /// A fresh chat in place of this one, which stays in the list of chats.
    func freshPageChat() -> Conversation {
        pageChat = nil
        return ensurePageChat()
    }

    /// Gives this tab's chat to `other`, which takes this one's place:
    /// closing this tab then leaves the chat, and any reply, going.
    func handChat(to other: Tab) {
        guard let chat = pageChat else { return }
        other.share(chat)
        other.chatOpen = chatOpen
        pageChat = nil
    }

    /// Takes over the chat another tab had, for one chat across the tabs.
    func share(_ chat: Conversation) {
        guard pageChat !== chat else { return }
        pageChat = chat
        // About this tab now: opened again later, it comes back here.
        if !shy, chat.sidebar, let here = pending ?? address {
            chat.origin = here
            chat.originHeld = held ? heldID : nil
        }
    }

    /// Shares `page` with this tab's chat, making the chat if it must.
    func attachPage(_ page: PageContext) {
        ensurePageChat().attach(page)
    }

    /// Asks about the selected words on this tab's page: opens the chat about
    /// it (even from closed), shares the page with `selection` quoted, and
    /// leaves the composer a draft to send or edit.
    ///
    /// The page is taken up directly, with the menu's own selection: this is an
    /// explicit act, so it is not the automatic take-up that `PageSharing`
    /// guards against repeating (`takesUp`), and no read runs after it to
    /// overwrite the selection (`replaces`).
    func openPageChat(withSelection selection: String) {
        guard let address, PageSharing.canShare(address), let draft = SelectionAsk.draft(for: selection) else { return }
        // Shared at once, before anything else reads the page: the keyboard
        // leaving it for the composer leaves nothing selected to read.
        ensurePageChat().attach(PageContext(url: address, title: title, selection: selection))
        pendingAsk = draft
        chatOpen = true
        let title = title
        // Then where on the page it sits, so the chat needn't read it all to tell.
        Task { [weak self] in
            guard let place = await self?.selectionPlace(), self?.pageChat?.page?.selection == selection else { return }
            self?.pageChat?.attach(PageContext(url: address, title: title, selection: selection, around: place.around, heading: place.heading))
        }
    }

    /// Shares the page showing now with the chat about it. Returns whether
    /// there was a page to share.
    @discardableResult
    func attachCurrentPage() async -> Bool {
        guard let page = await capturePageContext() else { return false }
        attachPage(page)
        return true
    }

    /// Stops sharing the page, keeping the chat and what it holds.
    func detachPage() {
        pageChat?.detachPage()
    }

    /// The page the tab shows, as the model should see it: its address and
    /// title always, its text when the page can be read, and what the person
    /// has selected when anything is. Nil when there is nothing to share.
    func capturePageContext() async -> PageContext? {
        guard let address, PageSharing.canShare(address) else { return nil }
        var selection = await selectedText()
        var place = selection?.isEmpty == false ? await selectionPlace() : nil
        // A selection asked about stays, once the keyboard has left the page for the chat.
        if selection?.isEmpty != false, let kept = pageChat?.page, kept.url == address, let asked = kept.selection {
            selection = asked
            place = kept.around.map { ($0, kept.heading ?? "") }
        }
        return PageContext(url: address, title: title, text: await pageText(), selection: selection, around: place?.around, heading: place?.heading)
    }

    /// The passage the selection sits in and the heading over it (Scripts/src/selection-place.ts).
    private func selectionPlace() async -> (around: String, heading: String)? {
        guard let built, let place = try? await built.callAsyncJavaScript(Self.placeScript, contentWorld: .defaultClient) as? [String: String]
        else { return nil }
        return (place["around"] ?? "", place["heading"] ?? "")
    }

    private static let placeScript = InjectedScript.call("selection-place")

    /// The page's text, read without changing the page. A tab whose view is
    /// asleep or gone has none to read.
    private func pageText() async -> String? {
        guard let built else { return nil }
        return try? await built.callAsyncJavaScript(Reader.text, contentWorld: .page) as? String
    }

    /// What the person has selected on the page, read as the context menu does.
    private func selectedText() async -> String? {
        guard let built else { return nil }
        return try? await built.callAsyncJavaScript(PageView.selected, contentWorld: .defaultClient) as? String
    }

    // MARK: - Zoom and sound

    func magnify(to value: CGFloat) {
        let wanted = PageZoom.clamped(value)
        guard PageZoom.differs(wanted, web.pageZoom) else { return }
        web.pageZoom = wanted
        zoom = wanted
        rememberZoom()
        owner?.tab(self, zoomedTo: wanted)
    }

    func magnify(by factor: CGFloat) { magnify(to: web.pageZoom * factor) }

    /// Back to 100%, both page zoom and pinch magnification.
    func resetZoom() {
        magnify(to: 1)
        guard web.magnification != 1 else { return }
        web.magnification = 1
        owner?.tab(self, zoomedTo: 1)
    }

    private static func zoomKey(_ host: String) -> String { "zoom." + host }

    /// Zoom is kept per site, not per tab; private tabs keep nothing.
    private func rememberZoom() {
        guard let host = address?.host(), !shy else { return }
        if PageZoom.isActualSize(zoom) {
            Storage.settings.removeObject(forKey: Self.zoomKey(host))
        } else {
            Storage.settings.set(Double(zoom), forKey: Self.zoomKey(host))
        }
    }

    /// The site's zoom, before the first frame of a new document.
    func applyRememberedZoom() {
        guard let host = address?.host() else { return }
        let kept = CGFloat(Storage.settings.object(forKey: Self.zoomKey(host)) as? Double ?? 1)
        guard PageZoom.differs(kept, web.pageZoom) else { return }
        web.pageZoom = kept
        zoom = kept
    }

    /// A sleeping tab isn't woken; its view is muted when it is made again.
    /// WebKit keeps the mute across navigations.
    func toggleMute() {
        muted.toggle()
        if let built { PageAudio.mute(muted, built) }
    }

    // MARK: - Scripts in the page

    /// Replaces the scripts for the next document (see PageScripts).
    func arm(hiding config: ElementHidingStyle.Config, for url: URL? = nil) {
        hiding = config
        let dev = PageScripts.wantsDevHooks(url ?? pending ?? address)
        let notify = PageScripts.notifying(url ?? pending ?? address)
        guard let controller = built?.configuration.userContentController else { return }
        // Every navigation arms the page; the scripts go to it again only when
        // they'd differ, or it's a page made since.
        let ads = AdBlocker.shared.pageRules(for: (url ?? pending ?? address)?.host())
        let armed = (ObjectIdentifier(controller), config, boostScript, ads, dev, notify)
        if let last = lastArmed, last.0 == armed.0, last.1 == armed.1, last.2 == armed.2, last.3 == armed.3, last.4 == armed.4,
            last.5 == armed.5
        {
            return
        }
        lastArmed = armed
        controller.removeAllUserScripts()
        PageScripts.all(hiding: config, boost: boostScript, ads: ads, dev: dev, notify: notify).forEach(controller.addUserScript)
    }

    /// What the page's scripts were last made from, and for which controller.
    private var lastArmed: (ObjectIdentifier, ElementHidingStyle.Config, String, AdBlocker.PageRules, Bool, String)?

    /// The boost for the site the tab is loading, as script (see Boosts.swift).
    var boostScript = ""

    /// Hides what `config` selects in the current document, and only that.
    func applyVeils(_ config: ElementHidingStyle.Config) {
        built?.evaluateInAppWorld(ElementPicker.hiding(config))
    }

    func startPicking() { web.evaluateInAppWorld("window.__moteVeil && window.__moteVeil.on()") }
    func stopPicking() { web.evaluateInAppWorld("window.__moteVeil && window.__moteVeil.off()") }

    /// Shows one hidden element while its row is hovered, the others staying hidden.
    func peek(_ selector: String, keeping others: ElementHidingStyle.Config) {
        web.callInAppWorld(
            "window.__moteVeil?.peek(selectors, selector)", arguments: ["selectors": others.selectors, "selector": selector])
    }

    func unpeek(_ hidden: ElementHidingStyle.Config) {
        web.callInAppWorld("window.__moteVeil?.unpeek(selectors)", arguments: ["selectors": hidden.selectors])
    }

    /// Where the element just picked was in the page's view, for its dust.
    var pickedRect: CGRect?

    func picked(selector: String, label: String, note: String) { owner?.tab(self, hid: selector, label: label, note: note) }
    func pickingEnded() { owner?.tabStoppedPicking(self) }
    func pickingFailed(_ reason: String) { owner?.tab(self, couldNotHide: reason) }

    /// From the page script, only when the whole percent read changes.
    func scrolled(to y: Double, of ceiling: Double) {
        let fraction = readingFraction(y: y, of: ceiling)
        if fraction != reading.fraction { reading.fraction = fraction }
        // Where it's scrolled to, for a page that dies: WebKit's history
        // only learns a page's scroll position as it's left.
        scrolledTo = y
        if -(placeKept?.timeIntervalSinceNow ?? -99) > 4 { keepPlace() }
    }

    private var scrolledTo: Double = 0
    /// A page brought back after its process ended scrolls here once loaded.
    private var scrollBack: Double?

    /// Once a page brought back has loaded (see `recoverFromCrash`).
    func scrollBackIfAsked() {
        guard let y = scrollBack, y > 0 else { return }
        scrollBack = nil
        built?.evaluateJavaScript("window.scrollTo(0, \(Int(y)))")
    }

    /// The page's history and scroll position, as last kept: a page whose
    /// process ended (memory ran short, a crash) comes back to them rather
    /// than to the top of its address. Kept when the tab goes to the
    /// background, when a load finishes, and every few seconds of scrolling.
    private var place: Any?
    private var placeKept: Date?

    func keepPlace() {
        guard let built, built.url != nil else { return }
        place = built.interactionState
        placeKept = Date()
    }

    func linkHovered(_ address: String?) { owner?.tab(self, hovers: address) }
    func imageMenu(for image: URL) { owner?.tab(self, openedImageMenuFor: image) }
    func addFromStorePressed() { owner?.tabAddsFromStore(self) }

    /// The Web Store page's own button: installed, installing or available.
    func tellStore(installed: [String], busy: String?) {
        built?.callInAppWorld(
            "window.__moteStore?.state({ installed, busy })", arguments: ["installed": installed, "busy": busy ?? NSNull()])
    }

    // MARK: - Sign-ins

    private var sent: SentSignIn?

    /// A sign-in field gained focus (its frame in CSS pixels) or lost it.
    /// Page zoom is the only scale between CSS pixels and points.
    func fieldFocused(_ rect: CGRect?) {
        let zoom = built?.pageZoom ?? 1
        owner?.tab(
            self,
            focusedSignInAt: rect.map { CGRect(x: $0.minX * zoom, y: $0.minY * zoom, width: $0.width * zoom, height: $0.height * zoom) })
    }

    /// A field asking for the person's details gained focus at `rect` (CSS pixels), or lost it.
    func contactFocused(_ rect: CGRect?, part: String? = nil, typed: String = "") {
        let zoom = built?.pageZoom ?? 1
        owner?.tab(
            self, focusedContactAt: rect.map { CGRect(x: $0.minX * zoom, y: $0.minY * zoom, width: $0.width * zoom, height: $0.height * zoom) },
            part: part, typed: typed)
    }

    /// Fills the empty contact fields around the focused one from the person's card; `done` hears how many.
    func fillContact(_ card: [String: String], done: @escaping (Int) -> Void) {
        web.callInAppWorld("return window.__moteForms?.contact(card) ?? 0", arguments: ["card": card]) { done(($0 as? Int) ?? 0) }
    }

    /// The page sent a sign-in. Its site is taken now, before any redirect.
    func sentSignIn(user: String, password: String) {
        sent = SentSignIn(page: address, user: user, password: password, at: Date())
    }

    /// A new document loaded (`navigated`), or the sign-in fields went away.
    /// With no password field left, the recent sign-in worked. Fields the page
    /// removed itself are checked a little later: inline forms often hide on
    /// submit and come back if the server says no.
    func settleSignIn(navigated: Bool = true) {
        guard let pending = sent else { return }
        guard !pending.expired(at: Date()) else {
            sent = nil
            return
        }
        guard navigated else {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                // Unless newer credentials were sent meanwhile.
                if self?.sent == pending { self?.settleSignIn() }
            }
            return
        }
        web.evaluateInAppWorld("!!(window.__moteForms && window.__moteForms.hasPassword())") { [weak self] still in
            MainActor.assumeIsolated {
                // Still a password field: turned down, or a multi-step sign-in.
                guard let self, let sent = self.sent, (still as? Bool) != true else { return }
                self.sent = nil
                self.owner?.tab(self, signedIn: sent)
            }
        }
    }

    /// Fills a saved account into the page's sign-in fields, or (`atMenu`)
    /// from the field the menu opened on; `done` hears false when the fields
    /// that were there are gone.
    func fill(user: String, password: String, atMenu: Bool = false, done: ((Bool) -> Void)? = nil) {
        web.callInAppWorld(
            "return window.__moteForms?.fill(user, password, menu) ?? false",
            arguments: ["user": user, "password": password, "menu": atMenu]
        ) {
            done?(($0 as? Bool) ?? false)
        }
    }

    /// A strong password into the password field the menu opened on, and the
    /// fields after it that ask for it again; `done` hears what went in.
    func suggestPassword(done: @escaping (String?) -> Void) {
        web.callInAppWorld("return window.__moteForms?.suggest(password) ?? null", arguments: ["password": StrongPassword.make()]) {
            done($0 as? String)
        }
    }

    // MARK: - Sleep

    /// A tab with an address but no page: restored and not opened yet, put to
    /// sleep, or a pinned tab closed with ⌘W.
    private struct Rested {
        let url: URL
        /// Back-forward list and scroll position, for the new view.
        var state: Any?
        /// A JPEG of the page, shown while it comes back.
        var picture: Data?
    }

    private var rested: Rested?

    /// Its history and scroll, however it is: awake, asleep, or a page that
    /// ended. Kept with a closed tab, for ⌘⇧T.
    var history: Any? { built?.url != nil ? built?.interactionState : rested?.state ?? place }

    var asleep: Bool { rested != nil }
    /// The address a resting tab comes back to.
    var pending: URL? { rested?.url }

    /// Where the tab sits in the row.
    var section: TabTier { pin != nil ? .essential : kept ? .pinned : .loose }
    /// An essential or pinned tab: closing it only lets its page go.
    var held: Bool { pin != nil || kept }

    /// ⌘W or – on a pinned tab: keeps its place, lets the page go. One that
    /// browsed away from its pinned page (`home`) goes back to it, afresh.
    func rest(home: Bool = false) {
        guard let url = home ? self.home ?? address : address else { return }
        // With its history, so it goes back as far as it did; from home, none.
        rested = Rested(url: url, state: home ? nil : history)
        reading.fraction = 0
        noisy = false
        // Loading about:blank isn't enough: WebKit keeps the old document in its
        // back-forward cache, where a site can still count it as open and block
        // the page when it comes back. Only removing the view lets it go.
        letPageGo()
    }

    /// Puts an idle tab to sleep, keeping its history, scroll and a snapshot.
    /// Unsent form input would be lost, so callers ask `unsaved` first.
    func sleep(picture: Data?) {
        guard let url = address, let built else { return }
        rested = Rested(url: url, state: built.interactionState, picture: picture)
        letPageGo()
    }

    /// Loads a resting tab. Returns whether there was one to wake; callers must
    /// not also `revive()` it, or two loads race for the same address.
    @discardableResult
    func wake() -> Bool {
        guard let rested else { return false }
        self.rested = nil
        // Woken to be used: its idle time starts now, not from when it slept.
        touch()
        freshPage()
        if let picture = rested.picture, let image = NSImage(data: picture) {
            cover = image
            // Gone even if the page never says it painted.
            uncover(after: 4)
        }
        load(rested.url, state: rested.state)
        return true
    }

    /// Whether the page holds unsent input. Pages that can't answer (PDFs,
    /// images, dead processes) say no.
    func unsaved(_ done: @escaping (Bool) -> Void) {
        guard let built else { return done(false) }
        built.evaluateInAppWorld("!!(window.__moteForms && window.__moteForms.unsaved && window.__moteForms.unsaved())") { value in
            MainActor.assumeIsolated { done((value as? Bool) == true) }
        }
    }

    /// A small picture of the page for the preview card on hover (TabPreview),
    /// and when it was taken: taken again after a minute.
    private var preview: (image: NSImage, at: Date)?

    /// The page's picture for the card: kept a minute, else drawn now by the
    /// web process (off screen too), else the picture it went to sleep with.
    func previewPicture(_ done: @escaping (NSImage?) -> Void) {
        if let preview, Date().timeIntervalSince(preview.at) < 60 { return done(preview.image) }
        guard let built else { return done(rested?.picture.flatMap(NSImage.init(data:))) }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 320
        built.takeSnapshot(with: config) { [weak self] image, _ in
            if let image { self?.preview = (image, Date()) }
            done(image)
        }
    }

    /// A JPEG of the page, drawn by the web process so it works off screen.
    func snapshot(_ done: @escaping (Data?) -> Void) {
        guard let built else { return done(nil) }
        built.takeSnapshot(with: nil) { image, _ in
            guard let image = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return done(nil) }
            Task { done(await Task.detached(priority: .utility) { Tab.jpeg(image) }.value) }
        }
    }

    nonisolated private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.55] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }

    /// Takes the wake snapshot away, now or after `delay`, once the page has
    /// painted or been touched.
    func uncover(after delay: TimeInterval = 0) {
        guard let shown = cover else { return }
        guard delay > 0 else {
            cover = nil
            return
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            if self?.cover === shown { self?.cover = nil }
        }
    }

    // MARK: - Crashes

    /// The view has an address but no document behind it.
    var hollow: Bool {
        guard address != nil else { return false }
        guard let there = built?.url else { return true }
        return there.absoluteString == "about:blank" && !asleep
    }

    /// The page's process died while it was on screen. Loads the address again
    /// rather than reloading, which needs what the dead process held.
    func recoverFromCrash() {
        guard let address else { return }
        failure = nil
        scrollBack = scrolledTo
        // In a fresh view, as waking does: a view whose process ended
        // doesn't take its history back.
        if let place {
            rested = Rested(url: address, state: place, picture: nil)
            letPageGo()
            _ = wake()
            return
        }
        load(address)
    }

    /// Shown again after being in the background, where WebKit may have ended
    /// its process without telling a view out of its window. Any script call
    /// surfaces that, and the page loads again.
    func revive() {
        if stale {
            stale = false
            return recoverFromCrash()
        }
        guard !isBlank, !asleep, !loading, failure == nil else { return }
        // No document to reload.
        if hollow, let address { return web.open(address) }
        whenProcessDied { [weak self] in self?.recoverFromCrash() }
    }

    /// Runs `then` if the page's web process has terminated.
    private func whenProcessDied(_ then: @escaping () -> Void) {
        web.evaluateJavaScript("document.readyState") { _, error in
            MainActor.assumeIsolated {
                guard let error = error as NSError?, error.domain == WKErrorDomain,
                    error.code == WKError.webContentProcessTerminated.rawValue
                else { return }
                then()
            }
        }
    }

    /// Loads the page, or puts back a slept tab's state, then checks on it.
    ///
    /// It waits (up to about a second) for the view to be in a window: a page
    /// loaded off-window starts hidden, and some sites (x.com) wait to be seen
    /// and miss the change. `select()` wakes a tab a step before SwiftUI puts
    /// its view in the window. A load right after a crash or as a new view's
    /// first act sometimes silently stays on about:blank, so it is tried once more.
    private func load(_ url: URL, state: Any? = nil) {
        Task { [weak self] in
            for _ in 0..<50 {
                guard let self, self.web.window == nil else { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard let self else { return }
            if let state { web.interactionState = state } else { web.open(url) }
            try? await Task.sleep(for: .seconds(1.5))
            if built?.url?.absoluteString == "about:blank" { return web.open(url) }
            whenProcessDied { [weak self] in self?.web.open(url) }
        }
    }

    // MARK: - Closing

    /// Lets the page go so its timers, media and sockets stop.
    func close() {
        owner = nil
        leaveChat()
        // The tab is going away: stop any reply still coming, but keep the
        // chat itself until the tab is released. A chat other tabs share
        // (one chat across the tabs, or one the assistant carried along) goes on.
        if let pageChat, !Windows.shared.all.contains(where: { ($0.tabs + $0.parkedTabs).contains { $0 !== self && $0.pageChat === pageChat } }) {
            pageChat.stop(why: "The tab this chat was about closed, which stopped your last reply.")
        }
        letPageGo()
    }

    /// Ends the chat, stopping any reply still coming.
    private func leaveChat() {
        chat?.stop()
        chat = nil
        chats = false
    }

    /// Removes the web view, and with it the document WebKit would keep in its
    /// back-forward cache. The tab keeps its address; `web` makes a new view.
    private func letPageGo() {
        // Its hover picture too: taken again from the page or its sleeping picture when next wanted.
        preview = nil
        stale = false
        pull = nil
        reader = nil
        readerKept = nil
        media = nil
        watches = []
        sound.stop()
        guard let web = built else { return }
        built = nil
        web.stopColors()
        let controller = web.configuration.userContentController
        Web.release(controller)
        controller.removeAllUserScripts()
        web.onPull = nil
        web.onFiles = nil
        web.onTouch = nil
        web.onPress = nil
        web.searchName = nil
        web.onSearch = nil
        web.onAsk = nil
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        web.removeFromSuperview()
    }
}

/// The site a tab's page is loading from just now.
@MainActor
final class LoadingFrom: ObservableObject {
    @Published var host: String?
}

/// How far down a tab's page is scrolled, 0 to 1.
@MainActor
final class Reading: ObservableObject {
    @Published var fraction: Double = 0
}
