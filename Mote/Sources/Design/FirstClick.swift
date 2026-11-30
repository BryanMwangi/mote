import AppKit
import SwiftUI

/// SwiftUI chrome that takes the first click in a window in back, as the
/// Mac's own sidebars and toolbars do: one click picks a tab or presses a
/// button, where it took two, the first only bringing the window forward.
/// Pages keep WebKit's own rule: a click on one lands on its web view.
///
/// Not generic: Swift 6.2's optimizer crashes on a generic subclass's deinit.
final class FirstClickHost: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// A press on the chrome is the chrome's (a tab, a button, a drag of a
    /// tab), never a move of the window: DragStrip moves it. So the window
    /// can stay movable for macOS, which moves it between displays.
    override var mouseDownCanMoveWindow: Bool { false }

    /// SwiftUI's hover tracking, as it hands it in: always active, so every
    /// move over the window, in front or not, hit-tested its whole tree, a
    /// core and more for a pointer moving over a window in back. Here it's
    /// active in the key window, as the Mac's own controls light up: kept by
    /// the area SwiftUI gave, to take off again when it asks.
    private var standIns: [ObjectIdentifier: NSTrackingArea] = [:]

    override func addTrackingArea(_ area: NSTrackingArea) {
        guard area.options.contains(.activeAlways), let owner = area.owner else { return super.addTrackingArea(area) }
        var options = area.options
        options.remove(.activeAlways)
        options.insert(.activeInKeyWindow)
        let standIn = NSTrackingArea(rect: area.rect, options: options, owner: owner, userInfo: area.userInfo)
        standIns[ObjectIdentifier(area)] = standIn
        super.addTrackingArea(standIn)
    }

    override func removeTrackingArea(_ area: NSTrackingArea) {
        super.removeTrackingArea(standIns.removeValue(forKey: ObjectIdentifier(area)) ?? area)
    }
}

/// A split view's pane drawn by SwiftUI, taking the first click.
final class FirstClickPane: NSViewController {
    let host: FirstClickHost

    init(rootView: some View) {
        host = FirstClickHost(rootView: AnyView(rootView))
        host.sizingOptions = []
        host.safeAreaRegions = []
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() { view = host }
}

extension View {
    /// The first click in a window in back reaches it too, where SwiftUI is
    /// hosted out of Mote's reach (a table's rows); macOS 14 keeps two clicks.
    @ViewBuilder var firstClick: some View {
        if #available(macOS 15, *) { allowsWindowActivationEvents() } else { self }
    }
}
