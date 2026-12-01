import Foundation

/// A reader boost's colours: the page's ground, its words, its links and
/// what's quieter (the site's name, captions). The dice goes through them in
/// this order.
public struct ReaderTheme: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let ground: String
    public let ink: String
    public let link: String
    public let muted: String

    /// Auto is White in light mode and Black in dark.
    public static let all: [ReaderTheme] = [
        ReaderTheme(id: "auto", name: "Auto", ground: "#ffffff", ink: "#1c1c1e", link: "#2a5db0", muted: "#8e8e93"),
        ReaderTheme(id: "white", name: "White", ground: "#ffffff", ink: "#1c1c1e", link: "#2a5db0", muted: "#8e8e93"),
        ReaderTheme(id: "sepia", name: "Sepia", ground: "#f4ecdc", ink: "#3b2e22", link: "#8a5a2b", muted: "#8f7d68"),
        ReaderTheme(id: "pink", name: "Pink", ground: "#f2d4e2", ink: "#3a2330", link: "#9a3a68", muted: "#8c6a7b"),
        ReaderTheme(id: "lavender", name: "Lavender", ground: "#d8d8eb", ink: "#22243a", link: "#3d4199", muted: "#6c6e8a"),
        ReaderTheme(id: "blue", name: "Blue", ground: "#d4e5f1", ink: "#1c2a38", link: "#2a5d8f", muted: "#64798c"),
        ReaderTheme(id: "green", name: "Green", ground: "#d9e3d4", ink: "#21301e", link: "#3d6a34", muted: "#687a62"),
        ReaderTheme(id: "grey", name: "Grey", ground: "#3a3a3c", ink: "#e5e5e7", link: "#9ec1ff", muted: "#a1a1a6"),
        ReaderTheme(id: "black", name: "Black", ground: "#000000", ink: "#e5e5e7", link: "#8fb3ff", muted: "#8e8e93"),
        ReaderTheme(id: "night", name: "Night", ground: "#000000", ink: "#c9573f", link: "#de7a5f", muted: "#8a4a3c"),
    ]

    public static func named(_ id: String?) -> ReaderTheme? { all.first { $0.id == id } }

    /// The one after `id`, round to the first.
    public static func next(after id: String?) -> ReaderTheme {
        guard let at = all.firstIndex(where: { $0.id == id }) else { return all[0] }
        return all[(at + 1) % all.count]
    }

    /// The colours as the reader's stylesheet reads them (Scripts/src/reader/style.ts).
    var variables: String {
        ":root { --mote-ground: \(ground); --mote-ink: \(ink); --mote-link: \(link); --mote-muted: \(muted); }"
    }

    /// Its rules: Auto follows the Mac's light or dark.
    public var stylesheet: String {
        guard id == "auto", let black = Self.named("black") else { return variables }
        return variables + "\n@media (prefers-color-scheme: dark) { \(black.variables) }"
    }
}
