import AppKit
import MoteCore
import WebKit

// WebKit's questions about navigation, new windows, permissions and load
// results. The decisions themselves are NavigationPolicy's; this connects
// them to tabs.
extension Browser: WKNavigationDelegate, WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor action: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        // Context-menu downloads and `download` links. Allowing them would make
        // WebKit try to show them and fail silently.
        guard !action.shouldPerformDownload else { return decisionHandler(.download) }
        guard let url = action.request.url, let scheme = url.scheme?.lowercased() else { return decisionHandler(.allow) }
        let mainFrame = action.targetFrame?.isMainFrame ?? true
        let from = tab(for: webView)

        // An extension's sign-in redirect goes to the extension, not the page.
        if ExtensionAuth.intercept(url, browser: self, from: webView) { return decisionHandler(.cancel) }
        // An extension page sending its own tab to a website (see replace(_:going:)).
        if #available(macOS 15.4, *), scheme == "http" || scheme == "https", mainFrame,
            webView.url?.scheme == Extensions.scheme, let from
        {
            decisionHandler(.cancel)
            Task { self.replace(from, going: url) }
            return
        }

        let request = NavigationPolicy.Request(
            scheme: scheme,
            clicked: action.navigationType == .linkActivated,
            button: action.buttonNumber,
            keys: Self.keys(action.modifierFlags),
            // Only tabs in the row preview; links inside a preview just navigate.
            peekKeys: prefs.peeksLinks && from != nil && peekTab == nil ? prefs.peekClick.keys : nil)

        switch NavigationPolicy.decide(request) {
        case .ignore:
            decisionHandler(.cancel)
        case .peek:
            decisionHandler(.cancel)
            if let from { Task { self.peek(url, from: from) } }
        case .split:
            decisionHandler(.cancel)
            open(url, as: .split, from: from)
        case .openTab(let foreground):
            let tab = open(url, foreground: foreground, from: from)
            if !foreground { openedBehind(tab) }
            decisionHandler(.cancel)
        case .handOff:
            decisionHandler(.cancel)
            handOff(url, clicked: request.clicked, mainFrame: mainFrame, from: webView)
        case .load:
            // A site a rule gives to another space opens there (Browser+Routing.swift).
            if mainFrame, action.navigationType != .reload, let from, let space = routedSpace(for: url, from: from) {
                decisionHandler(.cancel)
                let fresh = webView.backForwardList.currentItem == nil
                Task { self.route(url, to: space, from: from, fresh: fresh) }
                return
            }
            // The destination site's hidden elements and blocking rules go in
            // before its document loads.
            if mainFrame, let from {
                let host = Address.siteHost(of: url)
                from.boostScript = Boosts.script(for: Boosts.shared.boost(for: host))
                from.arm(hiding: elementHider.hiding(on: host), for: url)
                AdBlocker.shared.tune(webView.configuration.userContentController, for: host)
            }
            decisionHandler(.allow)
        }
    }

    private static func keys(_ flags: NSEvent.ModifierFlags) -> NavigationPolicy.Keys {
        var keys: NavigationPolicy.Keys = []
        if flags.contains(.shift) { keys.insert(.shift) }
        if flags.contains(.command) { keys.insert(.command) }
        if flags.contains(.option) { keys.insert(.option) }
        if flags.contains(.control) { keys.insert(.control) }
        return keys
    }

    /// Opens a URL as Settings › General › Links says for its scheme: a web
    /// service in a tab, a chosen app, or the app that owns the scheme,
    /// asking first as Safari does, except for clicked mail and phone links.
    func handOff(_ url: URL, clicked: Bool, mainFrame: Bool, from webView: WKWebView) {
        guard NavigationPolicy.mayHandOff(mainFrame: mainFrame, clicked: clicked) else { return }
        // Kept, with the site that asked, for Settings › Files and applications.
        LinkHandlers.seen(url.scheme ?? "", from: webView.url?.host())
        let handler = LinkHandlers.handler(for: url.scheme ?? "")
        switch handler {
        case .web(let template):
            if let page = LinkHandler.address(template, for: url) { open(page, foreground: true, from: tab(for: webView)) }
            return
        case .app(let id):
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                return
            }
        case .system, .ask:
            break
        }
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: url), app.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL
        else { return }
        if handler == .system, NavigationPolicy.handsOffQuietly(scheme: url.scheme ?? "", clicked: clicked) {
            NSWorkspace.shared.open(url)
            return
        }
        let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        let alert = Dialogs.alert(
            "Open \u{201C}\(name)\u{201D}?", "\(webView.url?.host() ?? "This page") wants to open \(name).", buttons: ["Open", "Cancel"])
        Dialogs.ask(alert, over: webView) { opens in
            if opens { NSWorkspace.shared.open(url) }
        }
    }

    /// `window.open` and target=_blank links become tabs. The new page must use
    /// the configuration WebKit hands over, or it can't talk to its opener.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let opener = tab(for: webView)
        // A link in a preview that would open a tab goes on in the preview, as a Glance does.
        if let opener, opener === peekTab, linkOpening == nil, action.navigationType == .linkActivated, let url = action.request.url {
            opener.go(to: url)
            return nil
        }
        // A link from Mote's own menu items, to open somewhere else (Browser+Links.swift).
        if let opening = linkOpening, let url = action.request.url {
            linkOpening = nil
            guard case .tab(let background) = opening else {
                open(url, as: opening, from: opener)
                return nil
            }
            // A tab here, as below, left behind when asked.
            configuration.userContentController = WKUserContentController()
            let tab = Tab(shy: opener?.shy ?? isPrivate, configuration: configuration)
            adopt(tab)
            tab.opener = opener?.id ?? activeID
            if !background { bringForward(tab) } else { openedBehind(tab) }
            tab.setAddressOptimistically(url)
            return tab.web
        }
        // A pop-up nobody asked for is held back, with the way to it.
        if action.navigationType != .linkActivated, (webView as? PageView)?.mayOpenWindow == false {
            blockedPopUp(action.request.url, from: opener)
            return nil
        }
        // WebKit's copy still points at the opener's content controller; sharing it
        // would let the new tab remove the opener's message handlers when it closes.
        configuration.userContentController = WKUserContentController()
        let tab = Tab(shy: opener?.shy ?? false, configuration: configuration)
        tab.popup =
            windowFeatures.width != nil || windowFeatures.height != nil || windowFeatures.toolbarsVisibility?.boolValue == false
        // Asked for as a window of its own: one, with only the page.
        if tab.popup {
            if let url = action.request.url { tab.setAddressOptimistically(url) }
            LinkWindow.popUp(tab, for: self, features: windowFeatures, over: webView.window)
            return tab.web
        }
        adopt(tab)
        tab.opener = opener?.id ?? activeID
        // As any link's tab: an open chat comes along.
        bringForward(tab)
        // Returning the view makes it the target; WebKit loads the request into it.
        if let url = action.request.url { tab.setAddressOptimistically(url) }
        return tab.web
    }

    private func blockedPopUp(_ url: URL?, from opener: Tab?) {
        let open = url.flatMap { url in
            url.scheme == "http" || url.scheme == "https"
                ? Announcement.Action(title: "Open") { [weak self] in _ = self?.open(url, foreground: true, from: opener) } : nil
        }
        announce(Announcement("Pop-up blocked", symbol: "macwindow.badge.plus", action: open))
    }

    /// Responses the page can't show are downloaded (see NavigationPolicy.downloads).
    func webView(
        _ webView: WKWebView,
        decidePolicyFor response: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        let http = response.response as? HTTPURLResponse
        let downloads = NavigationPolicy.downloads(
            status: http?.statusCode, disposition: http?.value(forHTTPHeaderField: "Content-Disposition"),
            canShow: response.canShowMIMEType)
        // A PDF shown in the tab goes to Mote's reader once it's in.
        if response.isForMainFrame, let tab = tab(for: webView) {
            let pdf = !downloads && response.response.mimeType == "application/pdf"
            if pdf { tab.pdfAt = response.response.url } else if tab.pdfAt == response.response.url { tab.pdfAt = nil }
        }
        decisionHandler(downloads ? .download : .allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        keep(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        keep(download)
    }

    /// Camera and microphone. Without this WebKit denies every request.
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
    ) {
        guard let tab = tab(for: webView) else { return decisionHandler(.deny) }
        let host = origin.host.isEmpty ? (tab.address?.host() ?? "This page") : origin.host
        permissions.ask(.capture(type), host: host, tab: tab.id) { decisionHandler($0 ? .grant : .deny) }
        bringOutQuestion(for: tab)
    }

    /// Files dragged over a page: its drop zones and editable fields may
    /// take them, but WebKit doesn't load one in the tab; PageView opens
    /// those the page doesn't take in new tabs. Links still load where dropped.
    @objc(_webView:dragDestinationActionMaskForDraggingInfo:)
    func webView(_ webView: WKWebView, dragDestinationActionMaskFor info: Any) -> UInt {
        guard let info = info as? NSDraggingInfo, !PageView.files(in: info).isEmpty else { return .max }
        // Script (1) and editing (2), not loading (4).
        return 1 | 2
    }

    /// Where you are, through a private WebKit delegate call: WebKit asks it
    /// before Core Location, and without it turns every site down. It's
    /// answered with a `WKPermissionDecision`, not yes or no: 0 is "prompt",
    /// on which WebKit puts up an alert of its own, so a no must be deny.
    @objc(_webView:requestGeolocationPermissionForOrigin:initiatedByFrame:decisionHandler:)
    func webView(
        _ webView: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo,
        decisionHandler: @escaping (Int) -> Void
    ) {
        let (grant, deny) = (WKPermissionDecision.grant.rawValue, WKPermissionDecision.deny.rawValue)
        guard let tab = tab(for: webView), !origin.host.isEmpty else { return decisionHandler(deny) }
        permissions.ask(.location, host: origin.host, tab: tab.id) { decisionHandler($0 ? grant : deny) }
        bringOutQuestion(for: tab)
    }

    /// Sharing the screen or a window (`getDisplayMedia`), privately as for
    /// location. Allowed, macOS's own picker asks what to share.
    @objc(_webView:requestDisplayCapturePermissionForOrigin:initiatedByFrame:withSystemAudio:decisionHandler:)
    func webView(
        _ webView: WKWebView, requestDisplayCapturePermissionFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo,
        withSystemAudio: Bool, decisionHandler: @escaping (Int) -> Void
    ) {
        // WebKit's `_WKDisplayCapturePermissionDecision`: deny, or the screen picker.
        let (deny, screen) = (0, 1)
        guard let tab = tab(for: webView), !origin.host.isEmpty else { return decisionHandler(deny) }
        permissions.ask(.screen, host: origin.host, tab: tab.id) { decisionHandler($0 ? screen : deny) }
        bringOutQuestion(for: tab)
    }

    // MARK: - Pointer lock

    /// A page's requestPointerLock (a game, a 3D view): the cursor hidden and
    /// held, the page given its movement. Granted to the tab in front of the
    /// window in use, as Safari, Chrome and Firefox grant it; WebKit asks only
    /// after a click or a key on the page. With word of how to let go.
    @objc(_webViewDidRequestPointerLock:completionHandler:)
    func webViewDidRequestPointerLock(_ webView: WKWebView, completionHandler: @escaping (Bool) -> Void) {
        guard let tab = tab(for: webView), !tab.shy,
            (tab.id == activeID && window?.isKeyWindow == true) || (tab.bench && Storage.testing)
        else { return completionHandler(false) }
        pointerLocked = tab.id
        completionHandler(true)
        announce(Announcement("Press Esc to show your cursor", symbol: "cursorarrow"))
    }

    /// Let go: Esc, the page's exitPointerLock, or the page going.
    @objc(_webViewDidLosePointerLock:)
    func webViewDidLosePointerLock(_ webView: WKWebView) {
        if let tab = tab(for: webView), tab.id == pointerLocked { pointerLocked = nil }
    }

    /// The page's speech recognition (`SpeechRecognition`), privately as for location.
    @objc(_webView:requestSpeechRecognitionPermissionForOrigin:decisionHandler:)
    func webView(
        _ webView: WKWebView, requestSpeechRecognitionPermissionFor origin: WKSecurityOrigin, decisionHandler: @escaping (Bool) -> Void
    ) {
        guard let tab = tab(for: webView), !origin.host.isEmpty else { return decisionHandler(false) }
        permissions.ask(.speech, host: origin.host, tab: tab.id, answer: decisionHandler)
        bringOutQuestion(for: tab)
    }

    /// A site's question hangs from the page button: a folded sidebar slides
    /// out for it, and a hidden toolbar comes down.
    func bringOutQuestion(for tab: Tab) {
        guard tab.id == activeID, permissions.first(for: tab.id) != nil else { return }
        if navInSidebar {
            if folded, !peeking { peek(true) }
        } else if !toolbarDocked, !toolbarRevealed {
            toolbarRevealed = true
        }
    }

    /// `window.close()`. Sign-in pop-ups close themselves when done; the tab
    /// goes and its opener, where the sign-in started, comes back.
    func webViewDidClose(_ webView: WKWebView) {
        if let popUp = LinkWindow.showing(webView) { return popUp.close() }
        guard let tab = tab(for: webView) else { return }
        if let home = tab.opener.flatMap(self.tab) { select(home) }
        tab.pin = nil
        tab.kept = false
        close(tab)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard let tab = tab(for: webView) else { return }
        // What the last page asked goes with it.
        permissions.drop(tab: tab.id)
        if tab.id == activeID { linkStatus.dismiss() }
        tab.failure = nil
        tab.typing = false
        // The site's zoom before the first frame.
        tab.applyRememberedZoom()
        // A tab waking from sleep drops its snapshot shortly after the new document.
        tab.uncover(after: 0.45)
    }

    /// The first frame with content: a page held back to avoid a white flash
    /// fades in (only pages that asked, via `PageView.holdForFirstFrame()`).
    @objc(_webView:renderingProgressDidChange:)
    func webView(_ webView: WKWebView, renderingProgressDidChange events: UInt) {
        guard events & PageView.firstFrame != 0 else { return }
        (webView as? PageView)?.showFirstFrame()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // An empty page never reports a first frame.
        (webView as? PageView)?.showFirstFrame()
        guard let tab = tab(for: webView), let url = tab.address else { return }
        tab.uncover()
        tab.scrollBackIfAsked()
        tab.keepPlace()
        tellStore(tab)
        tab.settleSignIn()
        // The icon is fetched even when icons are hidden; they may be turned on later.
        Favicons.shared.fetch(for: tab)
        // Into the history of the profile it lives in.
        if !tab.shy, !tab.bench { Profiles.shared.history(for: tab.profile).record(url, title: tab.title) }
        noteLanguage(of: tab)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(webView, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(webView, error)
    }

    private func failed(_ webView: WKWebView, _ error: Error) {
        let tab = tab(for: webView)
        tab?.uncover()
        let error = error as NSError
        let url =
            error.userInfo[NSURLErrorFailingURLErrorKey] as? URL
            ?? (error.userInfo[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:))
        if let failure = LoadFailure(domain: error.domain, code: error.code, url: url) { tab?.failure = failure }
    }
}

// MARK: - Downloads

extension Browser: WKDownloadDelegate {
    /// Follows a download; tabs with one running don't sleep.
    func keep(_ download: WKDownload) {
        download.delegate = self
        downloading.append(download)
        downloads.began(download)
    }

    /// Pauses, or goes on with, a download from the Downloads list or popover.
    func resume(_ transfer: Transfer) {
        // In a page of this window, for its sign-ins; any page will do.
        guard let page = active?.built ?? tabs.lazy.compactMap(\.built).first else { return announce("Open a tab to go on") }
        downloads.resume(transfer, in: page) { [weak self] download in
            download.delegate = self
            self?.downloading.append(download)
        }
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        let asked = response.url.flatMap { namedDownloads.removeValue(forKey: $0) }
        let name = asked?.name ?? (suggestedFilename.isEmpty ? "download" : suggestedFilename)
        let folder = downloadsFolder

        let transfer = downloads.transfer(for: download)
        // An extension's downloads come in batches: asked where only if it says so.
        guard prefs.asksWhereToSave, asked?.asks ?? true else {
            // Taken on disk, or by a download still under way, whose file
            // may not be written yet: two of the same would share a name.
            let underWay = Set(downloads.transfers.compactMap { $0.file?.standardizedFileURL.path })
            let free = Clippings.freeName(name) {
                let path = folder.appendingPathComponent($0).standardizedFileURL.path
                return FileManager.default.fileExists(atPath: path) || underWay.contains(path)
            }
            let file = folder.appendingPathComponent(free)
            // Into the folders an extension named, made as needed.
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            transfer?.file = file
            completionHandler(file)
            DownloadDrop.fly(FileKind.icon(named: free), in: window)
            announce("Downloading \(free)")
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.directoryURL = folder
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else {
            transfer.map(downloads.cancel)
            return completionHandler(nil)
        }
        // Replacing a file the panel asked about: WebKit won't write over one,
        // so it goes to the Trash first, where it can be got back.
        if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        transfer?.file = url
        completionHandler(url)
        DownloadDrop.fly(FileKind.icon(named: url.lastPathComponent), in: window, within: 120)
        announce("Downloading \(url.lastPathComponent)")
    }

    func downloadDidFinish(_ download: WKDownload) {
        downloading.removeAll { $0 === download }
        guard let record = downloads.finished(download) else { return announce("Download finished") }
        // What this kind of file does once it's here (Settings › General › Files).
        switch OpenFiles.of(record.url)?.after {
        case .mote: open(record.url, foreground: true)
        case .app: NSWorkspace.shared.open(record.url)
        default: announce("Saved \(record.name)")
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloading.removeAll { $0 === download }
        // A pause stops it too, and says so itself.
        guard downloads.transfer(for: download)?.state == .running else { return }
        downloads.failed(download, resumeData: resumeData)
        announce(resumeData == nil ? "Download failed" : "Download stopped; it can go on from the Downloads list")
    }
}
