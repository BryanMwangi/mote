import AppKit

/// The app's delegate: links from other apps (Mote declares http and https
/// in Info.plist), files, the Dock, and quitting.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// A browser window: the one in front, else any open.
    @MainActor static var window: NSWindow? { Windows.shared.inFront?.window ?? Windows.shared.all.lazy.compactMap(\.window).first }

    func applicationWillFinishLaunching(_ notification: Notification) {
        CrashLog.start()
        // Mote's tabs are its own: macOS's window tabs would only repeat them
        // in the Window menu (Show Next Tab, Merge All Windows…).
        NSWindow.allowsAutomaticWindowTabbing = false
        MainActor.assumeIsolated {
            WindowDressing.movableWhileMenusOpen()
            WebNotifications.shared.start()
            WebPushService.shared.start()
        }
        // Links are taken straight from the Apple Event: through SwiftUI, every
        // link at launch would present the window again.
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(openLink(_:reply:)), forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL))
    }

    /// SwiftUI makes no window for a launch that isn't the usual one (`open
    /// -j`, a link), so one is asked for; a hidden launch stays hidden.
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Coding agents on this Mac may drive Mote (Settings › General).
        if Storage.settings.bool(forKey: "ai.agents") { MoteMCP.shared.outside(true) }
        // Another profile's Mote wears its avatar on the Dock icon.
        Profiles.shared.dressDock()
        // A profile made from another browser's brings its things in, once.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            Browser.front?.importOnLaunch()
        }
        guard notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool == false else { return }
        Task { @MainActor in
            if !NSApp.windows.contains(where: { $0.contentView != nil && !($0 is NSPanel) }) { LinkInbox.openWindow() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Windows.shared.flush() }
    }

    @objc private func openLink(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue, let url = URL(string: text) else { return }
        MainActor.assumeIsolated { Self.take(url) }
    }

    /// A link from another app: a web address, or a mail link (Mote can be
    /// their app, Settings › General › Links), which goes to the web mail
    /// chosen for it. Nothing else: handing one back to the Mac could come here again.
    @MainActor private static func take(_ url: URL) {
        let scheme = url.scheme?.lowercased() ?? ""
        if url.isFileURL || scheme.hasPrefix("http") { return LinkInbox.take(url) }
        if case .web(let template) = LinkHandlers.handler(for: scheme), let page = LinkHandler.address(template, for: url) {
            LinkInbox.take(page)
        }
    }

    /// Web addresses, and local files: pages (.html, .xhtml, .webarchive), PDFs, images, text and media (declared in Info.plist).
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            MainActor.assumeIsolated { Self.take(url) }
        }
    }

    /// Handoff from another device (see Handoff.swift).
    func application(_ application: NSApplication, willContinueUserActivityWithType type: String) -> Bool {
        type == NSUserActivityTypeBrowsingWeb
    }

    func application(
        _ application: NSApplication, continue activity: NSUserActivity,
        restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void
    ) -> Bool {
        MainActor.assumeIsolated { Handoff.take(activity) }
    }

    /// A click on the Dock icon brings a window back (a SwiftUI window with a
    /// hidden title bar doesn't by itself): one minimised or hidden, else the
    /// last closed, else a new one.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows visible: Bool) -> Bool {
        guard !visible else { return true }
        MainActor.assumeIsolated {
            if let window = AppDelegate.window { window.makeKeyAndOrderFront(nil) } else { Windows.shared.reopenOrNew() }
        }
        return false
    }

    /// Hands links to `browser` from now on, and those that came before it.
    @MainActor static func hand(to browser: Browser) { LinkInbox.connect(browser) }

    /// Runs `then` once a window shows (or after about a second).
    @MainActor static func onceShown(_ then: @escaping () -> Void) {
        Task {
            await LinkInbox.windowShown()
            then()
        }
    }

    static var isDefault: Bool { DefaultBrowser.isMote }
    static func becomeDefault(_ done: @escaping (Bool) -> Void) { DefaultBrowser.ask(done) }
    static func writeFeedback() { Feedback.write() }
}

/// Links from other apps: kept until the browser is ready, then opened.
@MainActor
enum LinkInbox {
    /// The first window has shown: links go to windows from now on.
    private static var connected = false
    private static var waiting: [URL] = []
    private static var askedForWindow = false

    static func take(_ url: URL) {
        guard connected else {
            waiting.append(url)
            Task { @MainActor in openWindow() }
            return
        }
        if let browser = target { return open(url, in: browser) }
        // No window open: the small window alone, when links open in one.
        if let last = Windows.shared.front, last.prefs.littleLinks { return LinkWindow.show(url, for: last) }
        // Else a new window, with the link in it.
        let fresh = Windows.shared.open()
        Task {
            await windowShown()
            open(url, in: fresh)
        }
    }

    /// The window a link goes to: the one in front, when it's a browser
    /// window that isn't private and is open; else any open that isn't private.
    private static var target: Browser? {
        if let front = Browser.front, !front.isPrivate, front.window?.isVisible == true { return front }
        return Windows.shared.all.first { !$0.isPrivate && $0.window?.isVisible == true }
    }

    /// Links that came before the window: the first into its blank tab, the
    /// rest in background tabs a little apart, so the first frame isn't held up.
    static func connect(_ browser: Browser) {
        connected = true
        let early = waiting
        waiting = []
        guard let first = early.first else { return }
        Task {
            await windowShown()
            browser.arrive(first)
            NSApp.activate()
            for (n, url) in early.dropFirst().enumerated() {
                try? await Task.sleep(for: .seconds(0.15 * Double(n + 1)))
                browser.open(url, foreground: false, atEnd: true)
            }
        }
    }

    private static func open(_ url: URL, in browser: Browser) {
        if browser.prefs.littleLinks { return LinkWindow.show(url, for: browser) }
        browser.arrive(url)
        // Bring the window back if it was closed. It's looked for among the app's
        // windows too: a stale reference would open a second one.
        if let window = browser.window ?? AppDelegate.window ?? browserWindow() {
            window.makeKeyAndOrderFront(nil)
        } else {
            _ = NSApp.delegate?.applicationOpenUntitledFile?(NSApp)
        }
        // A link from another app is meant to come forward: the plain request
        // is turned down when the app that sent it doesn't step aside.
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func browserWindow() -> NSWindow? {
        NSApp.windows.first { $0.contentView != nil && !($0 is NSPanel) && $0.canBecomeMain }
    }

    /// A link launched the app: SwiftUI skips its window for such launches and
    /// never saw the Apple Event, so the window is asked of SwiftUI's delegate.
    static func openWindow() {
        guard !connected, AppDelegate.window == nil, !askedForWindow else { return }
        askedForWindow = true
        _ = NSApp.delegate?.applicationOpenUntitledFile?(NSApp)
    }

    /// Until a window shows, or about a second: a hidden launch has none.
    static func windowShown() async {
        for _ in 0...40 {
            if NSApp.windows.contains(where: { $0.isVisible && $0.contentView != nil }) { return }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }
}

/// Mote as the Mac's web browser.
enum DefaultBrowser {
    private static let probe = URL(string: "https://example.com")!

    static var isMote: Bool {
        NSWorkspace.shared.urlForApplication(toOpen: probe)?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    /// Asks macOS to send http and https here; it asks the user itself.
    /// `done` hears whether both went through.
    static func ask(_ done: @escaping (Bool) -> Void) {
        let app = Bundle.main.bundleURL
        Task { @MainActor in
            curtainMakesWay(true)
            defer { curtainMakesWay(false) }
            var worked = true
            for scheme in ["http", "https"] {
                do { try await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme) } catch { worked = false }
            }
            done(worked)
        }
    }
}

/// A GitHub issue started with the version details; nothing is sent until
/// the user sends it.
enum Feedback {
    static func write() {
        var issue = URLComponents(string: "https://github.com/mote-browser/mote/issues/new")!
        let about = "Mote \(Updater.shownVersion), build \(Updater.build), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        issue.queryItems = [URLQueryItem(name: "body", value: "\n\n—\n\(about)")]
        if let url = issue.url { NSWorkspace.shared.open(url) }
    }
}

/// Uncaught exceptions, written to crash.log in the profile folder. Nothing
/// is sent anywhere.
enum CrashLog {
    static func start() {
        NSSetUncaughtExceptionHandler { exception in
            let entry =
                "\(Date()) — \(exception.name.rawValue): \(exception.reason ?? "?")\n" + exception.callStackSymbols.joined(separator: "\n")
                + "\n\n"
            let file = Storage.file("crash.log")
            if let handle = FileHandle(forWritingAtPath: file.path) {
                handle.seekToEndOfFile()
                handle.write(Data(entry.utf8))
                handle.closeFile()
            } else {
                try? FileManager.default.createDirectory(at: Storage.folder, withIntermediateDirectories: true)
                try? entry.write(to: file, atomically: true, encoding: .utf8)
            }
        }
    }
}
