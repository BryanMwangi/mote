import AppKit
import MoteCore

@MainActor
enum WindowDressing {
    /// Mote's windows can't be moved by macOS (DragStrip moves them), and
    /// macOS greys out Move to a display, Fill, Center and Remove Window from
    /// Set for such windows. While a menu of the menu bar is open, and a
    /// moment after for its action, they can.
    static func movableWhileMenusOpen() {
        let windows = { Windows.shared.all.compactMap(\.window) }
        NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { note in
            let menu = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard menu != nil, menu == NSApp.mainMenu.map(ObjectIdentifier.init) else { return }
                windows().forEach { $0.isMovable = true }
            }
        }
        NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { note in
            let menu = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard menu != nil, menu == NSApp.mainMenu.map(ObjectIdentifier.init) else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { windows().forEach { $0.isMovable = false } }
            }
        }
    }

    /// `main`: the main window, the one the Dock and links bring back.
    /// `id`: a window opened since, which keeps its own place by it.
    static func dress(_ window: NSWindow, id: UUID? = nil) {
        PageKeySink.end(window)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isOpaque = false
        window.backgroundColor = .clear
        // DragStrip owns window dragging; text selection and tab drags cannot move it.
        window.isMovableByWindowBackground = false
        window.isMovable = false
        WindowPlace.keep(window, as: id.map { "window.\($0.uuidString)" } ?? "window.main")
        // macOS doesn't say how round it draws windows; AppKit knows.
        if window.responds(to: NSSelectorFromString("_cornerRadius")), let radius = window.value(forKey: "_cornerRadius") as? CGFloat {
            ChromeLayout.corner = ChromeLayout.corner(inside: radius)
        }
        TrafficLights.refresh(in: window)
    }

}

/// Where a browser window was, how big, and whether it was full screen or
/// minimised, so it comes back so at the next launch, as Zen's do. AppKit's
/// frame autosave can't: SwiftUI's scenes size their windows after it.
///
/// Displays coming and going (a lid closed, a monitor unplugged) are macOS's
/// to handle, as for every other app's windows: it moves them off a display
/// that went and back when it returns. Mote moving them too, stacking them
/// and sending them home, had its windows push each other about, and kept
/// the places macOS put them in for a moment as their own.
@MainActor
final class WindowPlace: NSObject {
    private static var kept: [ObjectIdentifier: WindowPlace] = [:]
    private let key: String
    private weak var window: NSWindow?

    static func keep(_ window: NSWindow, as key: String) {
        guard kept[ObjectIdentifier(window)] == nil else { return }
        let place = WindowPlace(key: key, window: window)
        kept[ObjectIdentifier(window)] = place
        place.putBack()
    }

    /// A closed window's place goes with it, unless Mote is quitting.
    static func forget(_ id: UUID) {
        for end in ["", ".full", ".mini", ".screen"] { Storage.settings.removeObject(forKey: "window.\(id.uuidString)\(end)") }
    }

    private init(key: String, window: NSWindow) {
        self.key = key
        self.window = window
        super.init()
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didResizeNotification] {
            center.addObserver(self, selector: #selector(moved), name: name, object: window)
        }
        center.addObserver(self, selector: #selector(fullChanged), name: NSWindow.didEnterFullScreenNotification, object: window)
        center.addObserver(self, selector: #selector(fullChanged), name: NSWindow.didExitFullScreenNotification, object: window)
        center.addObserver(self, selector: #selector(miniChanged), name: NSWindow.didMiniaturizeNotification, object: window)
        center.addObserver(self, selector: #selector(miniChanged), name: NSWindow.didDeminiaturizeNotification, object: window)
        center.addObserver(self, selector: #selector(closing), name: NSWindow.willCloseNotification, object: window)
    }

    private var full: Bool { window?.styleMask.contains(.fullScreen) == true }

    /// After SwiftUI has sized the window: where it was, when that's on a
    /// display that's here; else where SwiftUI put it.
    private func putBack() {
        guard let window, let kept = Storage.settings.string(forKey: key).map(NSRectFromString),
            let frame = FloatGeometry.remembered(kept, on: NSScreen.screens.map(\.visibleFrame))
        else { return moved() }
        let wasFull = Storage.settings.bool(forKey: "\(key).full")
        let wasMini = Storage.settings.bool(forKey: "\(key).mini")
        window.setFrame(frame, display: true)
        // SwiftUI may size it once more as it shows; put it back once more.
        DispatchQueue.main.async {
            if window.frame != frame { window.setFrame(frame, display: true) }
            if wasFull, !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            // Minimised when Mote quit: back in the Dock, once it has shown.
            else if wasMini, !window.isMiniaturized { window.miniaturize(nil) }
        }
    }

    @objc private func moved() {
        // Full screen's frame isn't a place; the one before it is kept.
        guard let window, !full, window.isVisible || window.frame.width > 0 else { return }
        Storage.settings.set(NSStringFromRect(window.frame), forKey: key)
    }

    @objc private func fullChanged(_ note: Notification) {
        Storage.settings.set(full, forKey: "\(key).full")
    }

    @objc private func miniChanged(_ note: Notification) {
        Storage.settings.set(window?.isMiniaturized == true, forKey: "\(key).mini")
    }

    @objc private func closing() {
        if let window { Self.kept[ObjectIdentifier(window)] = nil }
    }
}

/// The end of a browser window's responder chain. A key nothing took gets
/// here: one the page used without saying so, coming back up from WebKit as
/// a command (`moveLeft:` for ←, which YouTube seeks with), or one pressed
/// while a page is still opening and the keyboard hasn't reached it yet.
/// AppKit would beep; Safari stays quiet, and so does Mote. Keys meant for
/// Mote are taken before the page sees them (KeyRouter, the menus).
final class PageKeySink: NSResponder {
    /// How many it kept quiet, for the bench.
    @MainActor static var caught = 0
    private weak var window: NSWindow?

    /// Puts one at the end of the window's chain, once.
    @MainActor static func end(_ window: NSWindow) {
        var last: NSResponder = window
        while let next = last.nextResponder {
            if next is PageKeySink { return }
            last = next
        }
        let sink = PageKeySink()
        sink.window = window
        last.nextResponder = sink
    }

    /// A key is being handled: what's left over from it is kept quiet. Other
    /// actions are left as AppKit has them.
    @MainActor private var fromPage: Bool { NSApp.currentEvent?.type == .keyDown }

    override func tryToPerform(_ action: Selector, with object: Any?) -> Bool {
        guard MainActor.assumeIsolated({ fromPage }) else { return super.tryToPerform(action, with: object) }
        MainActor.assumeIsolated { Self.caught += 1 }
        return true
    }

    override func doCommand(by selector: Selector) {
        guard MainActor.assumeIsolated({ fromPage }) else { return super.doCommand(by: selector) }
        MainActor.assumeIsolated { Self.caught += 1 }
    }

    override func keyDown(with event: NSEvent) {
        guard MainActor.assumeIsolated({ fromPage }) else { return super.keyDown(with: event) }
        MainActor.assumeIsolated { Self.caught += 1 }
    }

    override func noResponder(for eventSelector: Selector) {
        if !MainActor.assumeIsolated({ fromPage }) { super.noResponder(for: eventSelector) }
    }
}
