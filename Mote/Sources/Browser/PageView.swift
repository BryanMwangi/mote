import MoteCore
import WebKit

/// Progress of a swipe, for the indicator at the page's edge.
typealias Pull = SwipeTracker.Pull

/// The web view in a tab. On top of WKWebView it adds Mote's own swipe
/// navigation, mouse back and forward buttons, smart zoom, a fade-in instead
/// of a white first frame, and its own items in the context menu.
final class PageView: WKWebView {
    /// The engine's name for "Search with …", and what to do with the words.
    var searchName: (() -> String?)?
    var onSearch: ((String) -> Void)?
    /// "Ask about This": what to do with the selected text, as a chat about
    /// the page the selection sits on.
    var onAsk: ((String) -> Void)?
    /// A swipe's progress, or nil when there is none to show.
    var onPull: ((Pull?) -> Void)?
    /// Files dropped on the page that it didn't take: they open in tabs.
    var onFiles: (([URL]) -> Void)?
    /// The files over the page now go to Mote, not to the page.
    private var takesFiles = false
    /// Any click or scroll, so a wake snapshot never gets in the way.
    var onTouch: (() -> Void)?
    /// The assistant at work on this page: while it has it, the person's
    /// keys wait, unless a step of its own is pressing them.
    weak var agent: AgentActivity?
    /// A click, not a scroll.
    var onPress: (() -> Void)?

    /// A Responsive Design Mode handle is being dragged: the page is told it's
    /// in a live resize, as a window drag tells it, so WebKit keeps its layout
    /// and drawing in step with each new size.
    var resizingByHand = false {
        didSet {
            guard resizingByHand != oldValue else { return }
            if resizingByHand { viewWillStartLiveResize() } else { viewDidEndLiveResize() }
        }
    }

    override var inLiveResize: Bool { resizingByHand || super.inLiveResize }

    /// WebKit does the sampling in its renderer, including fixed/sticky headers.
    /// These optional SPI are guarded so older engines keep the page background.
    // ponytail: native heuristics can reject complex imagery; add custom sampling only if needed.
    var onPageColor: ((NSColor) -> Void)?
    private var colorKeys: [String] = []

    func watchColors() {
        guard colorKeys.isEmpty else { return }
        // A separate toolbar has no obscured inset. Request a top edge sample
        // without changing the page's viewport or its scroll position.
        let overflow = NSSelectorFromString("_setOverflowHeightForTopScrollEdgeEffect:")
        if responds(to: overflow) {
            typealias Setter = @convention(c) (AnyObject, Selector, CGFloat) -> Void
            unsafeBitCast(method(for: overflow), to: Setter.self)(self, overflow, 1)
        }
        // A header in the normal flow is never sampled, so a declared
        // theme-color comes before the body's background.
        colorKeys = ["_sampledTopFixedPositionContentColor", "themeColor", "underPageBackgroundColor"]
            .filter { responds(to: NSSelectorFromString($0)) }
        for key in colorKeys { addObserver(self, forKeyPath: key, options: [], context: nil) }
        reportColor()
    }

    func stopColors() {
        for key in colorKeys { removeObserver(self, forKeyPath: key) }
        colorKeys = []
        onPageColor = nil
    }

    override nonisolated func observeValue(
        forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?
    ) {
        let own = object as? PageView === self
        let handled = MainActor.assumeIsolated {
            if let keyPath, own, colorKeys.contains(keyPath) {
                reportColor()
                return true
            }
            return false
        }
        if !handled { super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context) }
    }

    private func reportColor() {
        let color = colorKeys.lazy.compactMap { self.value(forKey: $0) as? NSColor }
            .first { $0.alphaComponent == 1 }
        if let color { onPageColor?(color) }
    }

    deinit {
        for key in colorKeys { removeObserver(self, forKeyPath: key) }
    }

    // MARK: - Context menu

    private var selection: String?
    private var webSearch: (target: AnyObject?, action: Selector?)

    /// Reads the selected text: a focused field's selection first, then the
    /// page and its same-origin frames. Cross-origin frames and password
    /// fields read as empty, and WebKit's own search runs instead.
    /// See Scripts/src/selected-text.ts.
    static let selected = InjectedScript.call("selected-text")

    /// The browser's Touch Bar on pages, as Safari shows it, except while
    /// the page has a video to control or is full screen: then WebKit's own
    /// playback bar (play, time, scrubber, full screen), which is Safari's.
    // MARK: Files dropped on the page

    /// Files dragged over a page go to its own drop zone if it has one;
    /// anywhere else they open in new tabs. WebKit is told not to load them
    /// itself (see Browser's dragDestinationActionMask), so it says when the
    /// page doesn't want them.
    static func files(in info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private func taking(_ page: NSDragOperation, _ info: NSDraggingInfo) -> NSDragOperation {
        takesFiles = page.isEmpty && !Self.files(in: info).isEmpty && onFiles != nil
        return takesFiles ? .copy : page
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        taking(super.draggingEntered(sender), sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        taking(super.draggingUpdated(sender), sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        takesFiles = false
        super.draggingExited(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard takesFiles else { return super.performDragOperation(sender) }
        takesFiles = false
        // The page's own drag ends without a drop.
        super.draggingExited(sender)
        onFiles?(Self.files(in: sender))
        return true
    }

    override func makeTouchBar() -> NSTouchBar? {
        // This page's own window's: the window in front may be another one
        // for a moment as windows change, and its buttons would act there.
        let browser = Windows.shared.browser(for: window) ?? Browser.front
        let immersed = browser?.tab(for: self)?.immersed == true
        let playback = wantsPlaybackBar(immersed: immersed)
        barIsPlayback = playback
        barImmersed = immersed
        guard let browser else { return super.makeTouchBar() }
        guard playback else { return browser.touchBarItems.make() }
        // WebKit's controls inside Mote's bar, beside reload and full screen.
        guard let controls = super.makeTouchBar() else { return browser.touchBarItems.make() }
        return browser.touchBarItems.makePlayback(around: controls)
    }

    /// Which kind of bar was last made: nil before the first.
    private var barIsPlayback: Bool?
    /// Full screen when it was made, for the full-screen button's look.
    private var barImmersed = false

    private func wantsPlaybackBar(immersed: Bool) -> Bool { immersed || hasVideoControls }

    /// Asks for the bar again only when it should change kind (or, for the
    /// playback bar, full screen came or went), so making it can never lead
    /// to asking again.
    func refreshTouchBar(immersed: Bool) {
        guard let made = barIsPlayback else { return }
        let changed = made != wantsPlaybackBar(immersed: immersed) || (made && immersed != barImmersed)
        if changed { touchBar = nil }
    }

    /// A tab moved to another window makes its bar again, for that window.
    /// Not on every switch, which takes the page out of its window and back.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        Self.windowMoves += 1
        guard let window, window !== barWindow else { return }
        if barWindow != nil { touchBar = nil }
        barWindow = window
    }

    private weak var barWindow: NSWindow?
    /// Pages put in or taken out of a window, for the bench: each costs WebKit a wait.
    static var windowMoves = 0

    /// The Touch Bar's full-screen button: the playing video (or the largest)
    /// in full screen, or out of it. Run from the app, which WebKit counts
    /// as the person asking, as full screen needs.
    func toggleVideoFullScreen() {
        evaluateInAppWorld(
            """
            (() => {
              const doc = document;
              if (doc.fullscreenElement || doc.webkitFullscreenElement) {
                (doc.exitFullscreen || doc.webkitExitFullscreen).call(doc);
                return;
              }
              const videos = [...doc.querySelectorAll('video')];
              const video = videos.find((v) => !v.paused)
                ?? videos.sort((a, b) => b.clientWidth * b.clientHeight - a.clientWidth * a.clientHeight)[0];
              if (!video) return;
              if (video.requestFullscreen) video.requestFullscreen(); else video.webkitEnterFullscreen?.();
            })();
            """)
    }

    /// WebKit's own test for showing playback controls, through its private
    /// `_hasActiveVideoForControlsManager`; without it, Mote's bar stays.
    private var hasVideoControls: Bool {
        let check = NSSelectorFromString("_hasActiveVideoForControlsManager")
        guard responds(to: check) else { return false }
        typealias Read = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(method(for: check), to: Read.self)(self, check)
    }

    /// A context menu is on its way or up: the page offers Services nothing,
    /// as macOS's list does nothing useful for what's under the pointer.
    /// AppKit asks what the page can send as the click comes in, before
    /// WebKit hands over the menu, and adds Services from the answers.
    private var menuOpen = false

    override func rightMouseDown(with event: NSEvent) {
        menuOpen = true
        super.rightMouseDown(with: event)
    }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        menuOpen ? nil : super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        menuOpen = false
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        // Where it was opened, for what hangs from the link (Share), then the
        // link's own box, as Safari hangs its share picker from it.
        let click = convert(event.locationInWindow, from: nil)
        menuSpot = NSRect(origin: click, size: .zero).insetBy(dx: -2, dy: -2)
        // A link saved from the menu falls from where it was right-clicked.
        DownloadDrop.pressed = (NSEvent.mouseLocation, Date())
        findLinkBox(at: click)
        findSelectionBox()
        // No Services: see `menuOpen`.
        menu.allowsContextMenuPlugIns = false
        if let search = menu.items.first(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierSearchWeb" }) {
            // Read the selection once, for both items: the search, and the
            // chat about the page the selection sits on. WebKit offers its own
            // search only when text is selected, so the two live together.
            selection = nil
            callAsyncJavaScript(Self.selected, arguments: [:], in: nil, in: .defaultClient) { [weak self] result in
                self?.selection = (try? result.get()) as? String ?? ""
            }
            if let name = searchName?() {
                webSearch = (search.target, search.action)
                search.title = "Search with \(name)"
                search.target = self
                search.action = #selector(searchSelection(_:))
            }
            if let index = menu.items.firstIndex(of: search) {
                menu.insertItem(ask(), at: index + 1)
            }
            // macOS's Translate, as Mote's: languages macOS lacks go to Mozilla's engine.
            if #available(macOS 15, *), let translate = menu.items.first(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierTranslate" }) {
                translate.target = self
                translate.action = #selector(translateSelection(_:))
            }
        }
        // Look Up, as Mote's: the dictionary and a few results from the web.
        if let lookUp = menu.items.first(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierLookUp" }) {
            lookUp.target = self
            lookUp.action = #selector(lookUpSelection(_:))
        }
        linkItems(in: menu)
        pageItems(in: menu)
        passwordItems(in: menu)
        // Extensions' items go last.
        guard #available(macOS 15.4, *) else { return }
        let tab = Extensions.shared.browser?.tab(for: self)
        let placed = Extensions.shared.ownItems(in: menu, for: tab)
        guard let tab else { return }
        let items = Extensions.shared.menuItems(for: tab, except: placed)
        guard !items.isEmpty else { return }
        menu.addItem(.separator())
        items.forEach(menu.addItem)
    }

    /// On the page itself (after WebKit's Reload): keep
    /// it, save it, select it all, take a picture of it, ask about it.
    private func pageItems(in menu: NSMenu) {
        guard let reload = menu.items.first(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierReload" }),
            let at = menu.items.firstIndex(of: reload), let browser = Windows.shared.all.first(where: { $0.tab(for: self) != nil }),
            let tab = browser.tab(for: self)
        else { return }
        // As Firefox's: the whole page, when it's in a language you don't read.
        let translate: [NSMenuItem] =
            tab.translated
            ? [ActionItem("Show Original") { browser.toggleTranslation(tab) }]
            : tab.pageLanguage != nil ? [ActionItem("Translate Page from \(tab.languageName)") { browser.toggleTranslation(tab) }] : []
        let items: [NSMenuItem] =
            [
                .separator(),
                ActionItem("Bookmark Page…") { browser.bookmarkCurrent() },
                ActionItem("Save Page As…") { browser.savePage() },
                NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: ""),
                .separator(),
                tab.screenshotItem(),
                ActionItem("Ask about This Page") { if !browser.chatting { browser.togglePageChat() } },
            ] + translate + [
                .separator(),
                ActionItem("View Page Source") { browser.viewSource(of: tab) },
            ]
        for (offset, item) in items.enumerated() { menu.insertItem(item, at: at + 1 + offset) }
        // WebKit's inspector shows an element's accessibility in its Node panel:
        // Inspect Element opens it there; there's no way to open that panel itself.
        if let inspect = menu.items.first(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierInspectElement" }),
            let action = inspect.action, let spot = menu.items.firstIndex(of: inspect)
        {
            let target = inspect.target
            let accessibility = ActionItem("Inspect Accessibility Properties") { NSApp.sendAction(action, to: target, from: inspect) }
            accessibility.toolTip = "Opens the Web Inspector on this element: accessibility is in its Node panel"
            menu.insertItem(accessibility, at: spot)
        }
    }

    /// On a sign-in field, whatever else is in the menu: the accounts saved
    /// for the site, to fill from that field, and the Passwords panel; on a
    /// password field also a strong one, made up for a new account, which
    /// the page offers to save when the sign-up goes, as with any password.
    private func passwordItems(in menu: NSMenu) {
        guard let browser = Windows.shared.all.first(where: { $0.tab(for: self) != nil }), let tab = browser.tab(for: self),
            let field = tab.menuField
        else { return }
        let saved = NSMenuItem(title: "Use Saved Password", action: nil, keyEquivalent: "")
        saved.submenu = NSMenu()
        if let site = browser.logins.accounts(for: tab), !site.logins.isEmpty {
            for login in site.logins {
                saved.submenu?.addItem(
                    ActionItem(login.user.isEmpty ? "No Username" : login.user) {
                        browser.logins.fill(login, in: tab, host: site.host, clear: site.clear, atMenu: true)
                    })
            }
        } else {
            saved.submenu?.addItem(withTitle: "No Saved Passwords", action: nil, keyEquivalent: "")
        }
        var items = [saved]
        if field == .password {
            items.append(
                ActionItem("Suggest Strong Password…") {
                    tab.suggestPassword { made in
                        guard let made else { return browser.announce("Couldn't find the password field anymore") }
                        browser.announce(
                            Announcement(
                                "Strong password filled", detail: "Mote offers to save it once you sign up.", symbol: "key.fill",
                                action: .init(title: "Copy") { Logins.copyConcealed(made) }))
                    }
                })
        }
        items.append(ActionItem("Manage Passwords") { browser.perform(.passwords) })
        items.append(.separator())
        for (at, item) in items.enumerated() { menu.insertItem(item, at: at) }
    }

    /// On a link: WebKit's "Open Link in New Window" knows the link, so Mote's
    /// items say where it goes, then send it on through WebKit's action (see
    /// Browser+Links.swift). "Download Linked File" is "Save
    /// Link As…", as Firefox calls it.
    private func linkItems(in menu: NSMenu) {
        guard let open = menu.items.first(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierOpenLinkInNewWindow" }),
            let action = open.action, let browser = Windows.shared.all.first(where: { $0.tab(for: self) != nil }),
            let at = menu.items.firstIndex(of: open)
        else { return }
        let target = open.target
        let send = { (opening: LinkOpening) in
            ActionItem("") {
                browser.linkOpening = opening
                NSApp.sendAction(action, to: target, from: open)
            }
        }
        func item(_ title: String, _ opening: LinkOpening) -> NSMenuItem {
            let made = send(opening)
            made.title = title
            return made
        }
        var items = [item("Open Link in New Tab", .tab(background: true))]
        let others = browser.usesSpaces ? browser.spaces.filter { $0.id != browser.spaceID } : []
        if !others.isEmpty {
            let spaces = NSMenuItem(title: "Open Link in New Tab in Space", action: nil, keyEquivalent: "")
            spaces.submenu = NSMenu()
            for space in others { spaces.submenu?.addItem(item(space.name, .space(space.id))) }
            items.append(spaces)
        }
        if let page = browser.tab(for: self), browser.splittable(page) { items.append(item("Split Link to New Tab", .split)) }
        items += [
            item("Open Link in New Window", .window(private: false)),
            item("Open Link in New Private Window", .window(private: true)),
            item("Open Link in Preview", .preview),
            .separator(),
            item("Bookmark Link…", .bookmark),
            // Where the link is, as known when it's picked: the page answers after the menu opens.
            ActionItem("Share Link…") { [weak self] in
                guard let self else { return }
                browser.linkOpening = .share(at: menuSpot, in: self)
                NSApp.sendAction(action, to: target, from: open)
            },
        ]
        // WebKit's own Share hangs its picker from the middle of the page.
        for share in menu.items where share.identifier?.rawValue == "WKMenuItemIdentifierShareMenu" { menu.removeItem(share) }
        menu.removeItem(open)
        for (offset, made) in items.enumerated() { menu.insertItem(made, at: at + offset) }
        menu.items.first { $0.identifier?.rawValue == "WKMenuItemIdentifierDownloadLinkedFile" }?.title = "Save Link As…"
    }

    /// The chat's way in from the page: the words under the pointer are quoted
    /// in the composer, and the page they sit on is shared with it.
    private func ask() -> NSMenuItem {
        let item = NSMenuItem(title: "Ask about This", action: #selector(askAboutSelection(_:)), keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)
        return item
    }

    @objc private func askAboutSelection(_ item: NSMenuItem) {
        defer { selection = nil }
        let words = selection?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !words.isEmpty else { return }
        onAsk?(words)
    }

    @available(macOS 15, *)
    @objc private func translateSelection(_ item: NSMenuItem) {
        let spot = selectionBox ?? menuSpot
        withSelection { [weak self] words, browser in
            guard let self else { return }
            SelectionTranslation.show(words, pageLanguage: browser.tab(for: self)?.pageLanguage, from: self, at: spot, browser: browser)
        }
    }

    @objc private func lookUpSelection(_ item: NSMenuItem) {
        let spot = selectionBox ?? menuSpot
        withSelection { [weak self] words, browser in
            guard let self else { return }
            LookUp.show(words, from: self, at: spot, browser: browser, tab: browser.tab(for: self))
        }
    }

    /// The selected words and this page's window, for a menu item that acts
    /// on them: read when the menu opened, or now if picked quicker than that.
    private func withSelection(_ use: @escaping (String, Browser) -> Void) {
        let take = { [weak self] (text: String?) in
            let words = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let self, !words.isEmpty, let browser = Windows.shared.all.first(where: { $0.tab(for: self) != nil }) else { return }
            use(words, browser)
        }
        if let selection { return take(selection) }
        callAsyncJavaScript(Self.selected, arguments: [:], in: nil, in: .defaultClient) { take((try? $0.get()) as? String) }
    }

    @objc private func searchSelection(_ item: NSMenuItem) {
        defer { selection = nil }
        let words = selection?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !words.isEmpty else {
            if let action = webSearch.action { NSApp.sendAction(action, to: webSearch.target, from: item) }
            return
        }
        onSearch?(words)
    }

    // MARK: - Mouse

    /// When the person last clicked or typed in the page, for its pop-ups.
    private var used = Date.distantPast

    /// Whether a pop-up the page opens now follows something the person did.
    /// Five seconds after a click or a key: sign-ins and verifications
    /// often ask their server first and open the window after; WebKit's own
    /// second dropped those without a word.
    var mayOpenWindow: Bool { Date().timeIntervalSince(used) < 5 }

    /// The assistant clicked or typed for the person: its pop-ups (a sign-in
    /// window) open as theirs would.
    func actedOnBehalf() { used = Date() }

    override func mouseDown(with event: NSEvent) {
        // A control-click is a right click (its menu offers no Services); any
        // other click ends a menu that never came.
        menuOpen = event.modifierFlags.contains(.control)
        used = Date()
        DownloadDrop.pressed = (NSEvent.mouseLocation, Date())
        onTouch?()
        onPress?()
        // A touch device: held until it's known whether it's a tap or a drag.
        if touchScrolls, event.clickCount == 1 {
            pressed = (event, false)
            return
        }
        super.mouseDown(with: event)
    }

    /// Where the page's menu was last opened, in this view: the link's box
    /// once the page has said, a little apart from it.
    private var menuSpot = NSRect.zero

    private static let linkBox = """
        const hit = document.elementFromPoint(x, y);
        const link = hit && hit.closest("a[href]");
        if (!link) return null;
        const box = link.getBoundingClientRect();
        return [box.left, box.top, box.width, box.height];
        """

    /// The selection's box, in this view, for what hangs from the selection
    /// itself (Translate, Look Up), as macOS hangs its own; nil until read.
    private var selectionBox: NSRect?

    private static let selectionBoxScript = """
        const selection = getSelection();
        if (!selection || !selection.rangeCount || selection.isCollapsed) return null;
        const box = selection.getRangeAt(0).getBoundingClientRect();
        if (!box.width && !box.height) return null;
        return [box.left, box.top, box.width, box.height];
        """

    private func findSelectionBox() {
        selectionBox = nil
        let scale = pageZoom * magnification
        callAsyncJavaScript(Self.selectionBoxScript, arguments: [:], in: nil, in: .defaultClient) { [weak self] result in
            guard let self, let box = (try? result.get()) as? [Double], box.count == 4 else { return }
            let height = box[3] * scale
            let y = isFlipped ? box[1] * scale : bounds.height - box[1] * scale - height
            selectionBox = NSRect(x: box[0] * scale, y: y, width: box[2] * scale, height: height).intersection(bounds)
        }
    }

    private func findLinkBox(at click: NSPoint) {
        let scale = pageZoom * magnification
        let css = NSPoint(x: click.x / scale, y: (isFlipped ? click.y : bounds.height - click.y) / scale)
        callAsyncJavaScript(Self.linkBox, arguments: ["x": css.x, "y": css.y], in: nil, in: .defaultClient) { [weak self] result in
            guard let self, let box = (try? result.get()) as? [Double], box.count == 4 else { return }
            let height = box[3] * scale
            let y = isFlipped ? box[1] * scale : bounds.height - box[1] * scale - height
            menuSpot = NSRect(x: box[0] * scale, y: y, width: box[2] * scale, height: height).insetBy(dx: 0, dy: -4)
        }
    }

    // MARK: - Touch (Responsive Design Mode)

    /// A touch device's page (see Responsive.swift): dragging scrolls it, as
    /// a finger does, and a press that doesn't move is a click.
    var touchScrolls = false {
        didSet { pressed = nil }
    }
    /// The press held back, and whether it has turned into a drag.
    private var pressed: (event: NSEvent, dragging: Bool)?

    override func mouseDragged(with event: NSEvent) {
        guard touchScrolls, let held = pressed else { return super.mouseDragged(with: event) }
        let start = held.event.locationInWindow, now = event.locationInWindow
        if !held.dragging, hypot(now.x - start.x, now.y - start.y) < 4 { return }
        pressed?.dragging = true
        // The page follows the pointer: a wheel turned the other way.
        guard
            let wheel = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(event.deltaY.rounded()),
                wheel2: Int32(event.deltaX.rounded()), wheel3: 0),
            let scroll = NSEvent(cgEvent: wheel)
        else { return }
        // Past Mote's own swipes: the page alone scrolls.
        super.scrollWheel(with: scroll)
    }

    override func mouseUp(with event: NSEvent) {
        guard touchScrolls, let held = pressed else { return super.mouseUp(with: event) }
        pressed = nil
        guard !held.dragging else { return }
        super.mouseDown(with: held.event)
        super.mouseUp(with: event)
    }

    /// Something lies over the page (the floating tabs, a panel), or no
    /// longer does. Tracking areas ignore what lies on top, and WebKit's own,
    /// which follow the pointer for hover and the cursor, belong to an object
    /// of its own rather than this view: they're set aside meanwhile, and the
    /// page hears the pointer leave, so what it hovered lets go.
    func cover(_ covered: Bool) {
        guard covered != !setAside.isEmpty else { return }
        if covered {
            setAside = trackingAreas.filter { area in area.owner.map { $0 !== self && "\(type(of: $0))".contains("Tracking") } ?? false }
            setAside.forEach(removeTrackingArea)
            let point = window?.mouseLocationOutsideOfEventStream ?? .zero
            let left = NSEvent.enterExitEvent(
                with: .mouseExited, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)
            left.map(super.mouseExited)
            NSCursor.arrow.set()
        } else {
            // WebKit may have put them back itself, moving windows.
            for area in setAside where !trackingAreas.contains(area) { addTrackingArea(area) }
            setAside = []
        }
    }

    /// WebKit's pointer tracking, while something covers the page.
    private var setAside: [NSTrackingArea] = []

    override func cursorUpdate(with event: NSEvent) {
        if Windows.shared.browser(for: window)?.pageCovered == true { return NSCursor.arrow.set() }
        super.cursorUpdate(with: event)
    }

    /// Side buttons, numbered as most mouse drivers do: 3 back, 4 forward.
    override func otherMouseDown(with event: NSEvent) {
        if !sideButton(event) { super.otherMouseDown(with: event) }
    }

    /// Back as Mote's Back goes: when there's no page before, to the tab that
    /// opened this one, closing it (Browser.backCloses).
    private var owner: (browser: Browser, tab: Tab)? {
        guard let browser = Windows.shared.browser(for: window), let tab = browser.tab(for: self) else { return nil }
        return (browser, tab)
    }

    var mayGoBack: Bool { canGoBack || owner.map { $0.tab.reader != nil || $0.browser.backCloses($0.tab) != nil } == true }

    func back() {
        guard let owner else {
            goBack()
            return
        }
        owner.browser.back(owner.tab)
    }

    /// Back or forward for a side button; false for any other.
    @discardableResult
    func sideButton(_ event: NSEvent) -> Bool {
        switch event.buttonNumber {
        case 3 where mayGoBack: back()
        case 4 where canGoForward: goForward()
        default: return false
        }
        return true
    }

    /// Logi Options+ sends its back and forward buttons as swipes, as Safari
    /// reads them: positive for back.
    override func swipe(with event: NSEvent) {
        if event.deltaX > 0, mayGoBack {
            back()
        } else if event.deltaX < 0, canGoForward {
            goForward()
        } else {
            super.swipe(with: event)
        }
    }

    // MARK: - Keys the page didn't use

    /// Keys given to the page that it hasn't answered yet. WebKit sends a key
    /// the page didn't handle back up the responder chain, where the window
    /// beeps; editors that insert text themselves (Draft.js) get reported as
    /// unhandled, so the second delivery is dropped, as Safari does. A page
    /// busy loading answers late, after more keys, so all those it hasn't
    /// answered are kept, not only the last.
    private var handed: [NSEvent] = []
    /// Keys dropped that way, for the bench.
    static var quieted = 0

    override func keyDown(with event: NSEvent) {
        if let agent, agent.owned, !agent.stepping { return }
        used = Date()
        if let back = handed.firstIndex(where: { Self.same($0, event) }) {
            handed.remove(at: back)
            Self.quieted += 1
            return
        }
        hand(event)
        super.keyDown(with: event)
    }

    /// WebKit takes arrows (function keys) and key combinations here rather
    /// than through keyDown, and gives back those the page didn't use the same way.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let took = super.performKeyEquivalent(with: event)
        if took, event.type == .keyDown { hand(event) }
        return took
    }

    /// Handled ones never come back: only the last few wait.
    private func hand(_ event: NSEvent) {
        handed = Array(handed.suffix(15)) + [event]
    }

    /// Whether two events are one key press. WebKit sends back the original
    /// event, and no two presses share a timestamp.
    static func same(_ one: NSEvent, _ other: NSEvent) -> Bool {
        one === other || (one.timestamp == other.timestamp && one.keyCode == other.keyCode && one.type == other.type)
    }

    // MARK: - First frame

    /// A web view that has never drawn is opaque white, which flashes in a
    /// dark window. New views stay transparent until their first layout with
    /// content, then fade in.
    private(set) var unpainted = false

    /// `_WKRenderingProgressEventFirstVisuallyNonEmptyLayout`.
    static let firstFrame: UInt = 1 << 1

    /// Asks WebKit (privately) for the first-paint event; without it the view
    /// just shows at once.
    func holdForFirstFrame() {
        let observe = NSSelectorFromString("_setObservedRenderingProgressEvents:")
        guard responds(to: observe) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(method(for: observe), to: Setter.self)(self, observe, Self.firstFrame)
        unpainted = true
        alphaValue = 0
    }

    func showFirstFrame() {
        guard unpainted else { return }
        unpainted = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            animator().alphaValue = 1
        }
    }

    // MARK: - Smart zoom

    // Pinching is left to WebKit, which scales on the GPU during the gesture
    // and lays out once at the end; only the two-finger double-tap is Mote's.

    /// Returns, as JSON, the scale fitting the block under the pointer to the
    /// width and the scroll that keeps the tapped point in place, or the way
    /// back when already zoomed. See Scripts/src/smart-zoom.ts.
    static let smart = InjectedScript.call("smart-zoom", arguments: ["x", "y", "scale", "width"])

    private struct SmartZoom: Decodable {
        var scale: CGFloat
        var x: CGFloat
        var y: CGFloat
    }

    /// Fits the block under the pointer to the width, like Safari; again to go back.
    override func smartMagnify(with event: NSEvent) {
        guard allowsMagnification else { return super.smartMagnify(with: event) }
        let point = convert(event.locationInWindow, from: nil)
        let tap: [String: Any] = ["x": point.x, "y": point.y, "scale": magnification, "width": bounds.width]
        callAsyncJavaScript(Self.smart, arguments: tap, in: nil, in: .page) { [weak self] result in
            guard let self, let text = (try? result.get()) as? String,
                let zoom = try? JSONDecoder().decode(SmartZoom.self, from: Data(text.utf8))
            else { return }
            setMagnification(zoom.scale, centeredAt: point)
            callAsyncJavaScript("window.scrollTo(x, y)", arguments: ["x": zoom.x, "y": zoom.y], in: nil, in: .page)
        }
    }

    // MARK: - Swipe navigation

    private var swipe = SwipeTracker()
    /// A navigation's indicator is still leaving; counts gestures so a late
    /// hide doesn't touch a newer one.
    private var leaving = false
    private var gestures = 0

    override func scrollWheel(with event: NSEvent) {
        onTouch?()
        // The page sees every event; the swipe only watches.
        super.scrollWheel(with: event)
        watchSwipe(event)
    }

    /// A two-finger swipe back or forward, watched from a scroll the page,
    /// or Mote's PDF reader over it, also gets.
    func watchSwipe(_ event: NSEvent) {
        // Live trackpad gestures only: momentum and mouse wheels have no phases.
        guard event.momentumPhase == [] else { return }
        switch event.phase {
        case .mayBegin, .began:
            swipe.begin()
            gestures += 1
            if leaving {
                leaving = false
                onPull?(nil)
            }
        case .changed:
            apply(
                swipe.move(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY, at: Date()) { [unowned self] back in
                    back ? mayGoBack : canGoForward
                })
        case .ended:
            apply(swipe.end(at: Date()))
        case .cancelled:
            apply(swipe.cancel())
        default:
            break
        }
    }

    /// The page's answer: whether the swipe would scroll something on it.
    func swipeAnswered(free: Bool) {
        apply(swipe.pageAnswered(free: free, at: Date()))
    }

    private func apply(_ effects: [SwipeTracker.Effect]) {
        for effect in effects {
            switch effect {
            case .show(let pull):
                onPull?(pull)
            case .tick(let armed):
                Haptic.tick(armed ? .levelChange : .alignment)
            case .navigate(let back):
                if back { self.back() } else { goForward() }
                leaving = true
                gestures += 1
                let mine = gestures
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(0.32))
                    guard let self, gestures == mine else { return }
                    leaving = false
                    onPull?(nil)
                }
            }
        }
    }
}

extension WKWebView {
    /// Loads a URL. A file needs its folder granted, or WebKit shows nothing.
    func open(_ url: URL) {
        if url.isFileURL {
            loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            load(URLRequest(url: url))
        }
    }

    /// Runs JavaScript in Mote's world (see Web.world); `then` gets the
    /// result, or nil on error or no value.
    func evaluateInAppWorld(_ js: String, then: ((Any?) -> Void)? = nil) {
        evaluateJavaScript(js, in: nil, in: Web.world) { then?(try? $0.get()) }
    }

    /// Runs `body` as an async function in Mote's world with each argument as
    /// a variable. WebKit serializes the values, so no Swift string becomes code.
    func callInAppWorld(_ body: String, arguments: [String: Any], then: ((Any?) -> Void)? = nil) {
        callAsyncJavaScript(body, arguments: arguments, in: nil, in: Web.world) { then?(try? $0.get()) }
    }
}
