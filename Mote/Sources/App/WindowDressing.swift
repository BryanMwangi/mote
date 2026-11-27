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
    static func dress(_ window: NSWindow, main: Bool = true, id: UUID? = nil) {
        if main { AppDelegate.window = window }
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

/// Where a browser window was, on which display, how big, and whether it was
/// full screen or minimised, so it comes back so at the next launch, as Zen's
/// do. AppKit's frame autosave can't: SwiftUI's scenes size their windows
/// after it.
///
/// Its place is a home: the frame and the display it's on, changed only by the
/// person's own moves. When a display goes, macOS moves its windows onto
/// another, and those moves are its, not the person's, so the home stays;
/// the windows from the display gone stack on the main screen, each a little
/// below the last, rather than on top of one another; and when the display
/// comes back, they go home.
@MainActor
final class WindowPlace: NSObject {
    private static var kept: [ObjectIdentifier: WindowPlace] = [:]
    private let key: String
    private weak var window: NSWindow?

    /// When the displays last changed: moves for a moment after are macOS's.
    private static var rearranged = Date.distantPast
    private static var watching = false
    /// Windows put on the main screen while their display is away, for the next's place.
    private static var stacked = 0

    static func keep(_ window: NSWindow, as key: String) {
        guard kept[ObjectIdentifier(window)] == nil else { return }
        watchDisplays()
        let place = WindowPlace(key: key, window: window)
        kept[ObjectIdentifier(window)] = place
        place.putBack()
    }

    /// A closed window's place goes with it, unless Mote is quitting.
    static func forget(_ id: UUID) {
        for end in ["", ".full", ".mini", ".screen"] { Storage.settings.removeObject(forKey: "window.\(id.uuidString)\(end)") }
    }

    /// The displays changed (one unplugged or plugged in, arranged anew):
    /// every window to its home, or stacked while its home is away.
    private static func watchDisplays() {
        guard !watching else { return }
        watching = true
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                rearranged = Date()
                // After macOS has moved what it moves.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    stacked = 0
                    for window in NSApp.orderedWindows.reversed() { kept[ObjectIdentifier(window)]?.goHome() }
                }
            }
        }
    }

    /// A display's lasting name, the same each time it's plugged in.
    static func id(of screen: NSScreen?) -> String? {
        guard let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
            let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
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

    /// The frame kept, and the display it was on.
    private var home: (frame: NSRect, screen: String?)? {
        Storage.settings.string(forKey: key).map { (NSRectFromString($0), Storage.settings.string(forKey: "\(key).screen")) }
    }

    /// Where it goes now: home, when its display is here; else stacked on the main screen.
    private func placeNow() -> NSRect? {
        guard let home else { return nil }
        let screens = NSScreen.screens
        if home.screen == nil || screens.contains(where: { Self.id(of: $0) == home.screen }) {
            return FloatGeometry.remembered(home.frame, on: screens.map(\.visibleFrame))
        }
        // The display with the menu bar, not whichever has the window in front.
        guard let main = screens.first else { return nil }
        let room = main.visibleFrame
        let step = CGFloat(Self.stacked % 8) * 28
        Self.stacked += 1
        let size = NSSize(width: min(home.frame.width, room.width - 80), height: min(home.frame.height, room.height - 80))
        return NSRect(x: room.minX + 40 + step, y: room.maxY - 40 - step - size.height, width: size.width, height: size.height)
    }

    /// After SwiftUI has sized the window: its place, or where it was put.
    private func putBack() {
        guard let window, let frame = placeNow() else { return moved() }
        let wasFull = Storage.settings.bool(forKey: "\(key).full")
        let wasMini = Storage.settings.bool(forKey: "\(key).mini")
        Self.rearranged = Date()
        window.setFrame(frame, display: true)
        // SwiftUI may size it once more as it shows; put it back once more.
        DispatchQueue.main.async { [key] in
            if window.frame != frame { window.setFrame(frame, display: true) }
            // Kept before displays were: the one it's on is its home's.
            if Storage.settings.string(forKey: "\(key).screen") == nil, let screen = Self.id(of: window.screen) {
                Storage.settings.set(screen, forKey: "\(key).screen")
            }
            if wasFull, !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
            // Minimised when Mote quit: back in the Dock, once it has shown.
            else if wasMini, !window.isMiniaturized { window.miniaturize(nil) }
        }
    }

    /// After the displays changed: home, or stacked while home is away.
    private func goHome() {
        guard let window, !full, let frame = placeNow(), window.frame != frame else { return }
        window.setFrame(frame, display: true, animate: false)
    }

    @objc private func moved() {
        // Full screen's frame isn't a place; the one before it is kept. Nor
        // is where macOS (or Mote) moved it as the displays changed.
        guard let window, !full, window.isVisible || window.frame.width > 0, Date().timeIntervalSince(Self.rearranged) > 2 else { return }
        Storage.settings.set(NSStringFromRect(window.frame), forKey: key)
        if let screen = Self.id(of: window.screen) { Storage.settings.set(screen, forKey: "\(key).screen") }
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
