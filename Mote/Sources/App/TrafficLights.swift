import AppKit
import MoteCore
import SwiftUI

/// The original AppKit group is hosted inside the moving pane.
struct TrafficLights: FillsRoom {
    var showing: Bool
    var strip = false
    var inset: CGFloat = 0
    /// Where the close button's middle goes in this view, when not the layout's own place.
    var at: CGPoint?
    func makeNSView(context: Context) -> Host { Host() }
    func updateNSView(_ host: Host, context: Context) {
        host.showing = showing
        host.strip = strip
        host.inset = inset
        host.at = at
        host.mount()
    }

    @MainActor final class Host: NSView {
        static let groups = NSMapTable<NSWindow, NSView>.weakToStrongObjects()
        static let titlebars = NSMapTable<NSWindow, NSView>.weakToWeakObjects()
        /// Where the group and its buttons sat in the title bar, for full
        /// screen to have them back.
        static let frames = NSMapTable<NSWindow, NSArray>.weakToStrongObjects()
        static let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        static let watched = NSHashTable<NSWindow>.weakObjects()
        static let hosts = NSHashTable<Host>.weakObjects()
        var showing = false
        var strip = false
        var inset: CGFloat = 0
        var at: CGPoint?
        override var isFlipped: Bool { true }
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            Self.hosts.add(self)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            mount()
        }
        /// Leaving the window with the buttons would take them along: the
        /// host showing them now takes them, once this one has gone.
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            guard let window, newWindow !== window, Self.groups.object(forKey: window)?.superview === self else { return }
            DispatchQueue.main.async { [weak window] in
                if let window { TrafficLights.refresh(in: window) }
            }
        }
        func mount() {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            guard let group = Self.group(in: window), showing else { return }
            if group.superview !== self { addSubview(group) }
            layoutControls()
        }

        static func group(in window: NSWindow) -> NSView? {
            if let saved = Self.groups.object(forKey: window) {
                return saved
            }
            guard let group = window.standardWindowButton(.closeButton)?.superview else { return nil }
            // AppKit can reveal its titlebar again after SwiftUI finishes opening
            // the window. Take the controls out even when no pane is showing;
            // the retained group waits here until a visible host takes it up.
            if let titlebar = group.superview {
                titlebar.isHidden = true
                Self.titlebars.setObject(titlebar, forKey: window)
                let frames = [group.frame] + buttons.map { window.standardWindowButton($0)?.frame ?? .zero }
                Self.frames.setObject(frames.map(NSValue.init(rect:)) as NSArray, forKey: window)
            }
            watchFullScreen(window)
            holdInPlace(group, in: window)
            group.removeFromSuperview()
            group.autoresizesSubviews = false
            group.autoresizingMask = []
            Self.groups.setObject(group, forKey: window)
            return group
        }
        /// AppKit still tiles the buttons as the window resizes, to where its
        /// own title bar had them. Each time it moves one, it goes back at
        /// once, in the same pass, before the frame is drawn: put back later,
        /// the two took turns and the buttons jumped on every frame of a resize.
        private static func holdInPlace(_ group: NSView, in window: NSWindow) {
            for view in [group] + buttons.compactMap({ window.standardWindowButton($0) }) { watch(view, in: window) }
        }

        /// The views watched. AppKit makes a new zoom button now and then (it
        /// carries the full-screen and tiling menu), which is watched too
        /// when it turns up: the first one watched alone left the new one
        /// wherever AppKit put it.
        private static let watchedViews = NSHashTable<NSView>.weakObjects()

        private static func watch(_ view: NSView, in window: NSWindow) {
            guard !watchedViews.contains(view) else { return }
            watchedViews.add(view)
            view.postsFrameChangedNotifications = true
            _ = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: nil) {
                [weak window] _ in
                MainActor.assumeIsolated {
                    guard let window else { return }
                    // Moving one makes AppKit tile the others: placed again after.
                    if placing { return movedMeanwhile = true }
                    for host in hosts.allObjects where host.window === window { host.layoutControls() }
                }
            }
        }
        /// Mote is placing them: their frames changing is its own doing.
        private static var placing = false
        private static var movedMeanwhile = false

        /// Full screen wants the buttons in AppKit's own title bar, which
        /// shows them on hover at the top; they come back on leaving it.
        private static func watchFullScreen(_ window: NSWindow) {
            guard !watched.contains(window) else { return }
            watched.add(window)
            let center = NotificationCenter.default
            _ = center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated { if let window { lend(window) } }
            }
            _ = center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated { if let window { TrafficLights.refresh(in: window) } }
            }
        }

        /// Puts the group back in its title bar, as AppKit left it.
        private static func lend(_ window: NSWindow) {
            guard let group = groups.object(forKey: window), let titlebar = titlebars.object(forKey: window) else { return }
            groups.removeObject(forKey: window)
            group.removeFromSuperview()
            titlebar.addSubview(group)
            let saved = (frames.object(forKey: window) as? [NSValue])?.map(\.rectValue) ?? []
            if let frame = saved.first { group.frame = frame }
            group.autoresizesSubviews = true
            group.autoresizingMask = [.width, .minYMargin]
            titlebar.isHidden = false
            for (index, type) in buttons.enumerated() {
                guard let button = window.standardWindowButton(type) else { continue }
                if index + 1 < saved.count { button.frame = saved[index + 1] }
                button.isHidden = false
            }
        }

        override func layout() {
            super.layout()
            layoutControls()
        }
        fileprivate func layoutControls() {
            guard let window, let group = Self.groups.object(forKey: window), group.superview === self else { return }
            Self.placing = true
            defer { Self.placing = false }
            // Until AppKit leaves them be: a pass or two.
            for _ in 0..<4 {
                Self.movedMeanwhile = false
                place(group, in: window)
                if !Self.movedMeanwhile { break }
            }
            group.updateTrackingAreas()
        }

        /// AppKit keeps the zoom button where its title bar has it, putting it
        /// back each time it's moved, so the zoom button stays and the group
        /// moves (its place only: sizing it lays the title bar out again) to
        /// bring it to Mote's place; the other two, which stay where they're
        /// put, go beside it.
        private func place(_ group: NSView, in window: NSWindow) {
            Self.titlebars.object(forKey: window)?.isHidden = true
            guard let zoom = window.standardWindowButton(.zoomButton) else { return }
            let place = ChromeLayout.lights(for: strip ? .strip : .sidebar)
            let center = at.map { CGPoint(x: $0.x + inset, y: $0.y + inset) } ?? place
            // The zoom button's middle, where it is and where it goes, in this view's points.
            let now = group.convert(NSPoint(x: zoom.frame.midX, y: zoom.frame.midY), to: self)
            let goes = NSPoint(x: center.x - inset + 40, y: center.y - inset)
            let origin = NSPoint(x: group.frame.minX + goes.x - now.x, y: group.frame.minY + goes.y - now.y)
            if abs(origin.x - group.frame.minX) > 0.25 || abs(origin.y - group.frame.minY) > 0.25 { group.setFrameOrigin(origin) }
            for (index, type) in Self.buttons.enumerated() {
                guard let button = window.standardWindowButton(type) else { continue }
                Self.watch(button, in: window)
                button.isHidden = false
                guard button !== zoom else { continue }
                button.autoresizingMask = []
                let place = NSPoint(x: zoom.frame.minX - CGFloat(2 - index) * 20, y: zoom.frame.minY)
                if button.frame.origin != place {
                    button.setFrameOrigin(place)
                    button.updateTrackingAreas()
                }
            }
        }

        /// The buttons first, asked directly: the group is moved to bring them
        /// into place, and AppKit's title bar view, out of its own place, no
        /// longer claims the points over them, which went to the drag strip
        /// below. Anywhere else, nothing: what's under it gets the click.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let window, !isHidden, Self.groups.object(forKey: window)?.superview === self else { return nil }
            let local = convert(point, from: superview)
            for type in Self.buttons {
                guard let button = window.standardWindowButton(type), !button.isHidden, let holder = button.superview else { continue }
                if button.frame.contains(holder.convert(local, from: self)) { return button }
            }
            return nil
        }
    }
    @MainActor static func refresh(in window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        _ = Host.group(in: window)
        for host in Host.hosts.allObjects where host.window === window { host.mount() }
    }
    @MainActor static func visible(in window: NSWindow) -> Bool {
        window.standardWindowButton(.closeButton).map { $0.window === window && !$0.isHiddenOrHasHiddenAncestor } ?? false
    }
}
