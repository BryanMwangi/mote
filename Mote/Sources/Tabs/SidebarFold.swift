import MoteCore
import SwiftUI
import WebKit

/// Folded tabs (⌘S): they slide out over the page when the pointer reaches
/// the window's left edge (or top, for the strip) and go again soon after it
/// leaves, the traffic lights with them. The sidebar comes out as a panel of
/// its own floating over the card. When is EdgeReveal's decision.
struct SidebarFold: View {
    @ObservedObject var browser: Browser
    @ObservedObject var prefs: Preferences

    @State private var timers = PeekTimers()
    @State private var pointer = PointerWatch()
    /// The pointer is over the peeking tabs.
    @State private var inside = false

    /// Folded, with the page not full screen.
    private var folding: Bool { browser.folded && browser.active?.immersed != true }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // With the sidebar the page reaches the window's top, so a thin band
            // there drags the window and double-click zooms it.
            if prefs.sidebar, browser.active?.immersed != true {
                DragStrip().frame(height: ChromeLayout.gap).frame(maxWidth: .infinity)
            }
            if folding, !prefs.sidebar, browser.peeking {
                // The strip has no ground of its own: give it the frame's, so the page
                // doesn't show through and its shadow falls from the strip's edge.
                TabBar(browser: browser)
                    .background { Palette.frame.shadow(color: .black.opacity(0.16), radius: 20, y: 6) }
                    .transition(.move(edge: .top))
            }
            // Kept built, out past the window's edge, as Zen keeps its sidebar:
            // a peek only slides it in, and folding and unfolding (⌃⌥S, again
            // and again) doesn't build every row and throw them away each time.
            if prefs.sidebar {
                SlidingPanel(out: folding && browser.peeking, width: prefs.sideWidth + ChromeLayout.gap * 2, right: prefs.sideRight) {
                    floatingSidebar.padding(ChromeLayout.gap)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: prefs.sideRight ? .topTrailing : .topLeading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .onAppear {
            watch()
        }
        .onDisappear {
            pointer.stop()
            timers.cancelShow()
            timers.cancelHide()
        }
        .background(
            WindowSetup { window in
                pointer.window = window
                watch()
            }
        )
        .onChange(of: folding) {
            timers.cancelShow()
            timers.cancelHide()
            inside = false
            if !folding { browser.peeking = false }
            watch()
        }
        // Each layout owns its persisted fold; a temporary peek never carries over.
        .onChange(of: prefs.sidebar) {
            browser.peeking = false
        }
        .onChange(of: prefs.sideHides) {
            guard prefs.sidebar else { return }
            browser.peeking = false
        }
        // Hiding waits while a tab is being renamed; once that ends, hide if the pointer left.
        .onChange(of: browser.editingTab) { _, editing in
            if editing == nil, !inside, browser.peeking { hide() }
        }
        // What the pointer is listened for over: out, or which edge.
        .onChange(of: [browser.peeking, prefs.sidebar, prefs.sideRight]) { pointer.refresh() }
        .onChange(of: prefs.sideWidth) { pointer.refresh() }
    }

    /// The sidebar as a floating panel: the frame's colour, rounded, outlined,
    /// and lifted off the card by a deep, soft shadow.
    private var floatingSidebar: some View {
        let shape = RoundedRectangle(cornerRadius: ChromeLayout.corner, style: .continuous)
        // The traffic lights only while it's out: on its way away it mustn't
        // take them from the docked sidebar.
        return Sidebar(browser: browser, prefs: prefs, showing: folding && browser.peeking)
            .frame(maxHeight: .infinity)
            // The space's colours, as behind the docked one; the window keeps its look.
            .background {
                Palette.frame.overlay {
                    SpaceGround(spaces: browser.spaces, here: browser.spaceID, swipe: browser.swipeOffset, page: browser.prefs.sideWidth)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Palette.ink.opacity(0.12)))
            // Straddling the edge; the width it sets is the docked sidebar's too.
            .overlay(alignment: prefs.sideRight ? .leading : .trailing) {
                ResizeGrip(prefs: prefs, mirrored: prefs.sideRight) {}
                    .frame(width: ResizeGrip.width)
                    .offset(x: (prefs.sideRight ? -1 : 1) * ResizeGrip.width / 2)
            }
            .background {
                shape.fill(Palette.frame)
                    .shadow(color: .black.opacity(0.1), radius: 2, y: 1)
                    .shadow(color: .black.opacity(0.18), radius: 28, x: 6, y: 10)
            }
    }

    /// The pointer is watched only while folded, and only at the sidebar's
    /// edge (or the top, for the strip); out, over the room the tabs take.
    private func watch() {
        pointer.regions = { [browser, prefs] in
            guard let window = pointer.window else { return [] }
            let size = window.frame.size
            if prefs.sidebar {
                let reach = browser.peeking ? prefs.sideWidth + ChromeLayout.gap + ResizeGrip.width : EdgeReveal.edge
                return [NSRect(x: prefs.sideRight ? size.width - reach : 0, y: 0, width: reach, height: size.height)]
            }
            let reach = browser.peeking ? ChromeLayout.strip : EdgeReveal.edge
            return [NSRect(x: 0, y: size.height - reach, width: size.width, height: reach)]
        }
        folding ? pointer.start { follow() } : pointer.stop()
    }

    /// Works out peeking from where the pointer is, on every move. Hover
    /// tracking can't be trusted here: a view appearing under a still pointer
    /// never hears it enter, so never hears it leave.
    private func follow() {
        guard folding, let window = pointer.window, window.isVisible else { return timers.cancelShow() }
        // A drag begun on the peeking tabs, such as resizing them, keeps them out.
        if browser.peeking, NSEvent.pressedMouseButtons & 1 != 0 {
            timers.cancelShow()
            return show()
        }
        let screen = NSEvent.mouseLocation
        let point = window.convertPoint(fromScreen: screen)
        let size = window.frame.size
        let inWindow = point.x >= 0 && point.x < size.width && point.y >= 0 && point.y < size.height
        // From the sidebar's edge, left or right, or from the top for the strip.
        let distance = prefs.sidebar ? (prefs.sideRight ? size.width - point.x : point.x) : size.height - point.y
        // Other apps' windows on top don't count; Mote's own (a menu from the
        // sidebar) do. The hit test is costly, so it runs only while out or at the edge.
        let near = browser.peeking || (inWindow && distance < EdgeReveal.edge)
        let top = near ? NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0) : 0
        let onWindow = top == window.windowNumber
        let along = prefs.sidebar ? point.y : point.x
        let span = prefs.sidebar ? size.height : size.width
        let pointer = EdgeReveal.Pointer(
            inWindow: inWindow, onWindow: onWindow, onOwnPanel: near && !onWindow && NSApp.windows.contains { $0.windowNumber == top },
            distance: distance, beside: along > -EdgeReveal.slop && along < span + EdgeReveal.slop)
        // The floating sidebar sits in by the card's gap, its resize grip just
        // past its edge; the strip has neither.
        let reach = prefs.sidebar ? prefs.sideWidth + ChromeLayout.gap + ResizeGrip.width : ChromeLayout.strip
        // The strip always waits, as its edge is crossed on the way to the menu
        // bar; so does a sidebar that hides by itself.
        let waits = !prefs.sidebar || (prefs.sideHides && prefs.revealDelay > 0)
        switch EdgeReveal.step(pointer, peeking: browser.peeking, reach: reach, waits: waits) {
        case .show:
            timers.cancelShow()
            if browser.peeking { inside = true }
            show()
        case .showSoon:
            timers.showAfter(Double(prefs.revealDelay)) { show() }
        case .hideSoon:
            timers.cancelShow()
            inside = false
            hide()
        case .pass:
            timers.cancelShow()
        }
    }

    private func show() {
        timers.cancelHide()
        if folding, !browser.peeking { browser.peek(true) }
    }

    /// After a grace period counted from when the pointer left, not from its
    /// latest move; not while a tab is being renamed, nor while something
    /// opened from it (a popover, an extension's popup, the site card) is
    /// open, when it looks again a moment later.
    private func hide() {
        timers.hideAfter(EdgeReveal.grace) {
            guard folding, browser.editingTab == nil else { return }
            // Nor while a tab's right-click menu is open, the pointer over it
            // outside the tabs, nor while Share… or the site card looks for
            // the row it hangs from.
            let menuOpen = NSApp.windows.contains { $0.isVisible && $0.className.contains("Menu") && $0.level >= .popUpMenu }
            if MenuPanel.open > 0 || Browser.sharing || browser.siteCardRow != nil || menuOpen
                || pointer.window?.childWindows?.contains(where: \.isVisible) == true
            {
                return hide()
            }
            browser.peek(false)
        }
    }
}

/// The floating sidebar, slid in and out by Core Animation. SwiftUI animating an
/// offset would layout the whole window on every frame of the slide.
private struct SlidingPanel: FillsRoom {
    let out: Bool
    /// The panel's own; past it there's room for its shadow.
    let width: CGFloat
    /// From the window's right edge, for a sidebar on the right.
    let right: Bool
    let content: AnyView

    init(out: Bool, width: CGFloat, right: Bool = false, @ViewBuilder content: () -> some View) {
        self.out = out
        self.width = width
        self.right = right
        self.content = AnyView(content())
    }

    func makeNSView(context: Context) -> Holder { Holder(FirstClickHost(rootView: content), out: out, width: width) }

    func updateNSView(_ holder: Holder, context: Context) {
        holder.panel.rootView = content
        holder.right = right
        holder.slide(out: out, width: width)
    }

    final class Holder: NSView {
        let panel: NSHostingView<AnyView>
        private var out: Bool
        private var width: CGFloat
        var right = false
        /// Room for the shadow and the resize grip beside the panel.
        private static var margin: CGFloat { 60 }

        init(_ panel: NSHostingView<AnyView>, out: Bool, width: CGFloat) {
            self.panel = panel
            self.out = out
            self.width = width
            super.init(frame: .zero)
            wantsLayer = true
            panel.sizingOptions = []
            panel.safeAreaRegions = []
            panel.isHidden = !out
            addSubview(panel)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }

        /// Only the panel takes clicks, and only while out; past its edge,
        /// in the room for its shadow, they go through to the page.
        override func hitTest(_ point: NSPoint) -> NSView? {
            let x = convert(point, from: superview).x
            let inPanel = right ? x > bounds.width - width - ResizeGrip.width / 2 : x < width + ResizeGrip.width / 2
            guard out, inPanel else { return nil }
            let hit = super.hitTest(point)
            return hit === self ? nil : hit
        }

        override func layout() {
            super.layout()
            panel.frame = place(out)
        }

        private func place(_ out: Bool) -> NSRect {
            let span = width + Self.margin
            if right { return NSRect(x: out ? bounds.width - span : bounds.width, y: 0, width: span, height: bounds.height) }
            return NSRect(x: out ? 0 : -span, y: 0, width: span, height: bounds.height)
        }

        func slide(out now: Bool, width: CGFloat) {
            self.width = width
            guard now != out else { return panel.frame = place(out) }
            out = now
            if now { panel.isHidden = false }
            guard window != nil else {
                panel.frame = place(now)
                panel.isHidden = !now
                return
            }
            // Zen's timings: out in a quarter second, half of the way in the first
            // fifth of it, so it's there as the pointer arrives; back in faster.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = now ? 0.25 : 0.15
                context.timingFunction =
                    now ? CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1) : CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().frame = place(now)
            } completionHandler: { [weak self] in
                // Gone: nothing of it is drawn or tracked until it comes back.
                if let self, !self.out { self.panel.isHidden = true }
            }
        }
    }
}

/// The pending show and hide of the folded tabs, or of the toolbar.
@MainActor
final class PeekTimers {
    private var showing: Task<Void, Never>?
    private var hiding: Task<Void, Never>?

    /// Unless one is already waiting.
    func showAfter(_ delay: TimeInterval, _ show: @escaping @MainActor () -> Void) {
        guard showing == nil else { return }
        showing = later(delay) { [weak self] in
            self?.showing = nil
            show()
        }
    }

    /// Unless one is already waiting: the grace runs from when the pointer left.
    func hideAfter(_ delay: TimeInterval, _ hide: @escaping @MainActor () -> Void) {
        guard hiding == nil else { return }
        hiding = later(delay) { [weak self] in
            self?.hiding = nil
            hide()
        }
    }

    func cancelShow() {
        showing?.cancel()
        showing = nil
    }

    func cancelHide() {
        hiding?.cancel()
        hiding = nil
    }

    private func later(_ delay: TimeInterval, _ act: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { act() }
        }
    }
}

/// The pointer at an edge of the window, with another app in front too: a
/// thin band along that edge (the sidebar's side, or the top), and while
/// what it brings out is out, the room it takes, so leaving says so. Each a
/// tracking area that's always active: moves anywhere else, over the page or
/// over other apps, never reach Mote. Listening for every move on the Mac
/// woke it at the mouse's rate, a quarter of a core and more.
@MainActor
final class PointerWatch {
    weak var window: NSWindow?
    /// Where to listen, in the window's points from its bottom left; asked
    /// again on `refresh()` and as the window resizes.
    var regions: @MainActor () -> [NSRect] = { [] }
    private var moved: (@MainActor () -> Void)?
    private var drags: Any?
    private var resizing: [NSObjectProtocol] = []
    private var areas: [NSTrackingArea] = []
    private weak var holder: NSView?
    private var laid: [NSRect] = []
    private let mover = Mover()
    private var pending = false
    /// Looks again after the pointer left the window, a few times: it may be
    /// just past the edge, where the tabs stay a moment (EdgeReveal.slop).
    private var lookingAgain: Task<Void, Never>?

    /// Hears the areas' moves, entries and exits.
    private final class Mover: NSResponder {
        var heard: (_ left: Bool) -> Void = { _ in }
        override func mouseMoved(with event: NSEvent) { heard(false) }
        override func mouseEntered(with event: NSEvent) { heard(false) }
        override func mouseExited(with event: NSEvent) { heard(true) }
    }

    func start(_ moved: @escaping @MainActor () -> Void) {
        guard self.moved == nil, let window else { return }
        self.moved = moved
        mover.heard = { [weak self] left in MainActor.assumeIsolated { self?.heard(left: left) } }
        // A tab carried to the edge: drags in Mote's own windows.
        drags = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
            MainActor.assumeIsolated { self?.heard(left: false) }
            return event
        }
        let center = NotificationCenter.default
        resizing = [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map { name in
            center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        }
        refresh()
    }

    func stop() {
        guard moved != nil else { return }
        moved = nil
        if let drags { NSEvent.removeMonitor(drags) }
        drags = nil
        resizing.forEach(NotificationCenter.default.removeObserver)
        resizing = []
        lookingAgain?.cancel()
        lay([])
    }

    /// What's out from the edge changed, or the window: the areas follow.
    func refresh() {
        guard moved != nil else { return }
        lay(regions())
    }

    /// Only the areas that changed come and go: one taken off and put back
    /// under the pointer is entered again, which would say the pointer moved.
    private func lay(_ rects: [NSRect]) {
        // The window's frame view: the whole window, title bar and all.
        let view = window?.contentView?.superview
        // AppKit sets that view's own areas afresh now and then, and ours may
        // go with them: put back what's gone, or the edge stops listening.
        let lost = areas.contains { area in view?.trackingAreas.contains(area) != true }
        guard rects != laid || lost else { return }
        if lost { areas = [] }
        laid = rects
        guard let view else { return }
        if holder !== view {
            areas.forEach { holder?.removeTrackingArea($0) }
            areas = []
            holder = view
        }
        for gone in areas where !rects.contains(gone.rect) { view.removeTrackingArea(gone) }
        areas.removeAll { !rects.contains($0.rect) }
        for rect in rects where !areas.contains(where: { $0.rect == rect }) {
            let area = NSTrackingArea(rect: rect, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways], owner: mover)
            view.addTrackingArea(area)
            areas.append(area)
        }
    }

    /// Once per turn of the run loop, however many moves came in it.
    private func heard(left: Bool) {
        lookingAgain?.cancel()
        if left, let window, !window.frame.contains(NSEvent.mouseLocation) { lookAgainSoon() }
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            pending = false
            moved?()
        }
    }

    private func lookAgainSoon() {
        lookingAgain = Task { [weak self] in
            for _ in 0..<8 {
                try? await Task.sleep(for: .seconds(0.25))
                guard !Task.isCancelled, let self, let window, !window.frame.contains(NSEvent.mouseLocation) else { return }
                moved?()
            }
        }
    }
}
