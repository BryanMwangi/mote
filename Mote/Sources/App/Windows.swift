import AppKit
import MoteCore

/// Every window's Browser, all alike, as in other browsers: each a
/// `WindowGroup` scene of its own (MoteApp), opened with ⌘N, a link or at
/// launch, kept in windows.json with its open tabs beside it (Session), so
/// the windows open at quit come back at launch; private ones don't. A
/// window closed joins the few that Reopen Closed Window brings back; with
/// none open, Mote keeps running, and a new one opens on ⌘N, the Dock or a link.
@MainActor
final class Windows {
    static let shared = Windows()

    private var windows: [UUID: Browser] = [:]
    /// The order they opened in, for `all`.
    private var order: [UUID] = []
    /// The window SwiftUI shows first, made with the app (see `prepareLaunch`),
    /// and those open at the last quit that come back once it's up.
    private var launching: Browser?
    private var pending: [Record] = []
    /// The last window open, kept once every window has closed: the menus' window.
    private var last: Browser?
    /// Opens a window scene for an id: SwiftUI's `openWindow`, handed over by
    /// the first window's view.
    var opener: ((UUID) -> Void)?
    /// Quitting: windows closing now come back at the next launch.
    var quitting = false

    private nonisolated struct Record: Codable, Sendable {
        let id: UUID
        var space: UUID
    }

    private let file = JSONFile<[Record]>("windows.json")
    private var shown = false
    /// Windows closed by hand, the latest last, their tabs' files kept to reopen them.
    private var closedWindows: [(record: Record, spaces: [UUID])] = []
    var canReopen: Bool { !closedWindows.isEmpty }

    var all: [Browser] { order.compactMap { windows[$0] } }

    /// The window in front, or the first open, or, with none open, the last
    /// that was: the one the menus go to.
    var front: Browser? { inFront ?? last ?? launching }

    /// The window in front, or the first open; nil with none open.
    var inFront: Browser? {
        if let front = Browser.front, windows.values.contains(where: { $0 === front }) { return front }
        return all.first
    }

    /// With the app: the first window's browser, the first of those open at
    /// the last quit (or a new one), ready for SwiftUI's first window.
    func prepareLaunch() {
        guard launching == nil, order.isEmpty else { return }
        WindowsMigration.run()
        var records = file.load() ?? []
        let first = records.isEmpty ? nil : records.removeFirst()
        pending = records
        launching = make(id: first?.id ?? UUID(), space: first?.space)
    }

    /// SwiftUI's window without an id (the first at launch, or one it opens
    /// for a link with none open): the launch window's id, or a new window's.
    func take() -> UUID {
        if let launching, windows[launching.windowID] === launching, launching.window == nil {
            self.launching = nil
            return launching.windowID
        }
        return make(id: UUID(), space: nil).windowID
    }

    /// A new window on `space` (the front window's by default) with that
    /// space's essentials and pinned tabs and its own open tabs (a new tab for
    /// a new window). `prepare` runs before it shows, to put a tab in it.
    @discardableResult
    func open(id: UUID = UUID(), space: UUID? = nil, private isPrivate: Bool = false, prepare: (Browser) -> Void = { _ in }) -> Browser {
        let browser = make(id: id, space: space, private: isPrivate)
        prepare(browser)
        opener?(id)
        return browser
    }

    private func make(id: UUID, space: UUID?, private isPrivate: Bool = false) -> Browser {
        let browser = Browser(id: id, space: space ?? front?.spaceID, isPrivate: isPrivate)
        windows[id] = browser
        order.append(id)
        if #available(macOS 15.4, *) { Extensions.shared.followTabs(of: browser) }
        save()
        return browser
    }

    /// The first window has shown: the app's services that need a window, and
    /// the windows open at the last quit beside it.
    func firstShown(_ browser: Browser) {
        guard !shown else { return }
        shown = true
        AppDelegate.hand(to: browser)
        BookmarkMenu.shared.start(for: browser)
        DevelopMenuIcons.shared.start()
        HistoryMenuIcons.shared.start()
        let records = pending
        pending = []
        for record in records where windows[record.id] == nil { open(id: record.id, space: record.space) }
        // The one in front at quit was saved last: in front again.
        if let front = records.last.flatMap({ windows[$0.id] }) { DispatchQueue.main.async { front.window?.makeKeyAndOrderFront(nil) } }
    }

    func browser(for id: UUID) -> Browser? { windows[id] }

    /// The browser whose window this is, if any (not Settings or a small link window).
    func browser(for window: NSWindow?) -> Browser? {
        guard let window else { return nil }
        return all.first { $0.window === window }
    }

    /// Which space each window shows changed, or a window came or went.
    func save() {
        file.save(records)
    }

    /// The windows to bring back, back to front so the front one opens last
    /// and stays in front: not the private ones.
    private var records: [Record] {
        let open = all.filter { !$0.isPrivate }
        let stack = NSApp.orderedWindows
        let sorted = open.sorted { a, b in
            (a.window.flatMap { stack.firstIndex(of: $0) } ?? Int.max) > (b.window.flatMap { stack.firstIndex(of: $0) } ?? Int.max)
        }
        return sorted.map { Record(id: $0.windowID, space: $0.spaceID) }
    }

    /// The window closed last, back with its tabs.
    func reopenClosed() {
        guard let last = closedWindows.popLast() else { return }
        open(id: last.record.id, space: last.record.space)
    }

    /// The Dock with no window showing: the last closed back, or a new one.
    func reopenOrNew() {
        if canReopen { reopenClosed() } else { open() }
    }

    /// Before quitting: every window's tabs, now.
    func flush() {
        quitting = true
        for closed in closedWindows {
            Session.erase(window: closed.record.id, spaces: closed.spaces)
            WindowPlace.forget(closed.record.id)
        }
        closedWindows = []
        // One never shown has nothing to come back to: it would open, out of
        // nowhere, at the next launch.
        for browser in all where browser.window == nil {
            Session.erase(window: browser.windowID, spaces: browser.spaces.map(\.id))
            WindowPlace.forget(browser.windowID)
            windows[browser.windowID] = nil
            order.removeAll { $0 == browser.windowID }
        }
        for browser in all { browser.writeSession(now: true) }
        file.saveNow(records)
    }

    /// A window has closed: its tabs go with it. The last few are kept to
    /// reopen (a private one isn't); at quit, all come back.
    func closed(_ browser: Browser) {
        let id = browser.windowID
        guard !quitting, windows[id] === browser else { return }
        windows[id] = nil
        order.removeAll { $0 == id }
        if #available(macOS 15.4, *) { Extensions.shared.forget(browser) }
        let spaces = browser.spaces.map(\.id)
        if browser.isPrivate {
            Session.erase(window: id, spaces: spaces)
            WindowPlace.forget(id)
        } else {
            for space in spaces {
                browser.writeSession(
                    now: true, space: space, tabs: space == browser.spaceID ? browser.tabs : browser.parked[space]?.tabs ?? [],
                    active: space == browser.spaceID ? browser.activeID : browser.parked[space]?.active)
            }
            closedWindows.append((Record(id: id, space: browser.spaceID), spaces))
            if closedWindows.count > 5 {
                let oldest = closedWindows.removeFirst()
                Session.erase(window: oldest.record.id, spaces: oldest.spaces)
                WindowPlace.forget(oldest.record.id)
            }
        }
        browser.tabs.forEach { $0.close() }
        browser.parkedTabs.forEach { $0.close() }
        // And what lives with the window but isn't a tab: its link previews,
        // its sidebar site and its extensions' panels.
        browser.peekTab?.close()
        browser.parkedPeeks.values.forEach { $0.tab.close() }
        browser.parkedPeeks = [:]
        browser.siteChat.drop()
        browser.stopWatchingForSleep()
        if #available(macOS 15.4, *) { ExtensionPanels.shared.drop(windowOf: browser) }
        if Browser.front === browser { Browser.front = all.last }
        if windows.isEmpty, !browser.isPrivate { last = browser }
        save()
    }
}

/// Once, at the first launch with every window alike: the first window's
/// tabs, kept in each space's own file with its essentials and pinned tabs,
/// move into a window file of their own, as every window's are; each space's
/// file keeps only its essentials and pinned tabs. A copy of each file it
/// changes is kept beside it (.v1).
@MainActor
enum WindowsMigration {
    private static let done = "windows.v2"

    static func run() {
        guard !Storage.settings.bool(forKey: done) else { return }
        let folder = Storage.file("")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        // session.json is the first space's; session-<id>.json the others'.
        let spaces: [UUID] = names.compactMap { name in
            if name == "session.json" { return Space.firstID }
            guard name.hasPrefix("session-"), name.hasSuffix(".json") else { return nil }
            return UUID(uuidString: String(name.dropFirst("session-".count).dropLast(".json".count)))
        }
        let id = UUID()
        for space in spaces {
            let name = space == Space.firstID ? "session.json" : "session-\(space.uuidString).json"
            let file = folder.appendingPathComponent(name)
            try? FileManager.default.copyItem(at: file, to: file.appendingPathExtension("v1"))
            let saved = Session.read(space: space)
            let held = saved.tabs.filter(\.isHeld)
            // The window's own tabs: the rest, with which was in front and how they were split.
            let places = saved.tabs.indices.filter { !saved.tabs[$0].isHeld }
            let at = Dictionary(uniqueKeysWithValues: places.enumerated().map { ($1, $0) })
            let front = saved.tabs.indices.contains(saved.active) ? saved.tabs[saved.active] : nil
            let splits = saved.splits?.compactMap { layout in layout.compactMap { at[$0] } }
            Session.write(
                now: true, window: id, space: space,
                .init(
                    tabs: places.map { saved.tabs[$0] }, active: at[saved.active] ?? 0, splits: splits?.isEmpty == false ? splits : nil,
                    held: .init(active: front?.isHeld == true ? front?.held : nil, pages: held)))
            Session.write(now: true, space: space, .init(tabs: held, active: 0))
        }
        // It's the first window, on the space it was on.
        let list = JSONFile<[WindowRecord]>("windows.json")
        let current = Storage.settings.string(forKey: "space.current").flatMap(UUID.init) ?? spaces.first ?? Space.firstID
        if let listed = try? Data(contentsOf: folder.appendingPathComponent("windows.json")) {
            try? listed.write(to: folder.appendingPathComponent("windows.json.v1"))
        }
        list.saveNow([WindowRecord(id: id, space: current)] + (list.load() ?? []))
        // Its place, minimised or full screen.
        for end in ["", ".full", ".mini", ".screen"] {
            if let kept = Storage.settings.object(forKey: "window.main\(end)") {
                Storage.settings.set(kept, forKey: "window.\(id.uuidString)\(end)")
                Storage.settings.removeObject(forKey: "window.main\(end)")
            }
        }
        Storage.settings.set(true, forKey: done)
    }

    /// windows.json's entries, as `Windows` keeps them.
    nonisolated struct WindowRecord: Codable, Sendable {
        let id: UUID
        var space: UUID
    }
}
