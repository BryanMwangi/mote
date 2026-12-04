import AppKit
import SwiftUI

/// A small icon button that lights up when `on`. Its washes are see-through
/// ink, so it reads on the frame, on the card, and on anything else.
struct Door: View {
    let icon: String
    var on = false
    var help = ""
    let act: () -> Void

    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize

    @Environment(\.packedButtons) private var packed

    /// Large in roomy places; packed beside the sidebar's address.
    private var side: CGFloat { controlSize == .large ? 32 : packed ? Metrics.packedButton : Metrics.button }

    var body: some View {
        Button(action: act) {
            Image(systemName: icon)
                .font(.system(size: controlSize == .large ? 14 : 12, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(Palette.ink.opacity(on || hovering ? 0.85 : 0.6))
                .frame(width: side, height: side)
                .background(Palette.veil.opacity(on ? 1.8 : hovering && enabled ? 1.2 : 0), in: Rounded.row)
                .contentShape(Rounded.row)
        }
        .buttonStyle(Pressed())
        .onHover { hovering = $0 }
        .help(help)
        // The help text without its shortcut, which follows three spaces.
        .accessibilityLabel(help.isEmpty ? icon : help.components(separatedBy: "   ")[0])
        .animation(Motion.hover, value: hovering)
        .animation(Motion.quick, value: on)
    }
}

/// A quiet row-wide action with an icon, lit on hover, like "New tab" in the sidebar.
struct Quiet: View {
    let icon: String
    let title: String
    var height: CGFloat = 28
    let act: () -> Void

    @State private var hovering = false
    private let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)

    var body: some View {
        Button(action: act) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 11, weight: .medium)).frame(width: 16)
                Text(title).font(TextStyle.body.font)
                Spacer(minLength: 0)
            }
            .foregroundStyle(hovering ? Palette.ink.opacity(0.75) : Palette.muted)
            .padding(.leading, 10)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
            .background(hovering ? Palette.veil : .clear, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
    }
}

/// A spinning arc while something loads.
///
/// Turned by Core Animation, in the render server: as a SwiftUI clock it
/// was drawn again on every frame, and laid the window out with it, which
/// kept the app at half a core for as long as a tab was loading. A layer's
/// own turn also stays on its line when the row around it moves.
struct Ring: NSViewRepresentable {
    var size: CGFloat = 10

    func makeNSView(context: Context) -> Spinner { Spinner() }

    func updateNSView(_ spinner: Spinner, context: Context) { spinner.size = size }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Spinner, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }

    final class Spinner: NSView {
        private let arc = CAShapeLayer()
        var size: CGFloat = 10 { didSet { if size != oldValue { needsLayout = true } } }

        init() {
            super.init(frame: .zero)
            wantsLayer = true
            arc.fillColor = nil
            arc.lineWidth = 1.4
            arc.lineCap = .round
            arc.strokeEnd = 0.78
            layer?.addSublayer(arc)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

        override func layout() {
            super.layout()
            let side = min(bounds.width, bounds.height)
            arc.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            arc.position = CGPoint(x: bounds.midX, y: bounds.midY)
            arc.path = CGPath(ellipseIn: arc.bounds.insetBy(dx: 0.7, dy: 0.7), transform: nil)
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            colour()
        }

        /// The turn is taken off with the layer from the window; put back on its return.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            colour()
            guard window != nil, arc.animation(forKey: "turn") == nil else { return }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            // Clockwise, as the clock-driven one turned.
            turn.fromValue = 0
            turn.toValue = -2 * Double.pi
            turn.duration = 0.85
            turn.repeatCount = .infinity
            arc.add(turn, forKey: "turn")
        }

        private func colour() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                arc.strokeColor = Palette.NS.muted.withAlphaComponent(0.7).cgColor
            }
        }
    }
}

extension EnvironmentValues {
    /// Buttons packed close beside the sidebar's address (Door, extensions' buttons).
    @Entry var packedButtons = false
}
