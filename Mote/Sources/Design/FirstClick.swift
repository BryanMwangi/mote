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
