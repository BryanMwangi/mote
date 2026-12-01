import AppKit
import Combine
import MoteCore
import SwiftUI
import UniformTypeIdentifiers

/// Every site's boost, kept in one file every window shares (see Boost).
@MainActor
final class Boosts: ObservableObject {
    static let shared = Boosts()
    @Published private(set) var bySite: [String: Boost]
    private let file = JSONFile<[String: Boost]>("boosts.json")
    /// The reader's boost, on every article read, whatever its site: Auto's
    /// colours until it's changed; deleted, none.
    @Published private(set) var reader: Boost
    private let readerFile = JSONFile<Boost>("reader-boost.json")
    /// What the editor calls the reader's boost; no site's host looks like it.
    static let readerKey = "mote:reader"
    static let readerDefault = Boost(theme: ReaderTheme.all[0].id)

    private init() {
        bySite = file.load() ?? [:]
        reader = readerFile.load() ?? Self.readerDefault
    }

    func boost(for site: String?) -> Boost {
        if site == Self.readerKey { return reader }
        return site.flatMap { bySite[$0] } ?? Boost()
    }

    func set(_ boost: Boost, for site: String) {
        if site == Self.readerKey {
            reader = boost
            return readerFile.save(boost)
        }
        bySite[site] = boost.isEmpty ? nil : boost
        file.save(bySite)
    }

    /// What a page runs to wear `boost`, or to take off what it wore.
    nonisolated static func dressing(for boost: Boost) -> String {
        let script = script(for: boost)
        return script.isEmpty ? styling("") + ";\nwindow.__moteBoostColors && window.__moteBoostColors.set({ strength: 0 })" : script
    }

    /// What a page runs for `boost`: its stylesheet, and its colours (see
    /// Scripts/src/boost-colors.ts), or nothing for a site without one.
    nonisolated static func script(for boost: Boost) -> String {
        guard !boost.isEmpty else { return "" }
        let colors =
            boost.colors.map { InjectedScript.source("boost-colors", config: $0) }
            ?? "window.__moteBoostColors && window.__moteBoostColors.set({ strength: 0 })"
        return styling(boost.stylesheet) + ";\n" + colors
    }

    /// A style element at the top of the document with the boost's rules,
    /// replaced in place when it changes.
    nonisolated static func styling(_ sheet: String) -> String {
        let text = (try? JSONEncoder().encode(sheet)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        return """
            (() => {
              let style = document.getElementById("mote-boost");
              if (!style) { style = document.createElement("style"); style.id = "mote-boost"; (document.head || document.documentElement).appendChild(style); }
              style.textContent = \(text);
            })()
            """
    }
}

extension Browser {
    /// Boost This Site…: the panel for the site in front, or the reader's
    /// in the reader.
    func boostSite() {
        if active?.reader != nil { return boosting = Boosts.readerKey }
        guard let site = Address.siteHost(of: active?.address) else { return }
        boosting = site
    }

    /// A boost, kept and shown at once on every tab of its site.
    func setBoost(_ boost: Boost, for site: String) {
        Boosts.shared.set(boost, for: site)
        // The reader's: every reader open wears it (ReaderPage watches).
        guard site != Boosts.readerKey else { return }
        let script = Boosts.script(for: boost)
        // Taken off a page that had one: its style and colours go too.
        let now = Boosts.dressing(for: boost)
        for tab in Windows.shared.all.flatMap(\.tabs) where Address.siteHost(of: tab.address) == site {
            tab.boostScript = script
            tab.arm(hiding: tab.hiding)
            tab.built?.evaluateInAppWorld(now)
        }
    }
}

/// The boost editor in a frosted panel that stays over the page
/// while it changes: a field with two dots, the cast over the page and its
/// links' colour; dark, the finer controls, and off; fonts; size and case;
/// Snap, to pick things off the page; and CSS of your own.
struct BoostEditor: View {
    @ObservedObject var browser: Browser
    let site: String
    @ObservedObject private var boosts = Boosts.shared
    @ObservedObject private var hider: ElementHider

    @State private var tuning = false
    @State private var coding = false
    /// The dots mid-drag: the page is recoloured when the drag ends.
    @State private var dots: [String]?

    private static let fonts = ["Georgia", "Helvetica Neue", "Avenir Next", "New York", "Charter", "Menlo", "Verdana", "Futura", "Optima"]
    private static let sizes = [0.9, 1, 1.1, 1.25, 1.5]
    private static let cases: [String?] = [nil, "uppercase", "lowercase", "capitalize"]

    init(browser: Browser, site: String) {
        self.browser = browser
        self.site = site
        hider = browser.elementHider
    }

    private var boost: Boost { boosts.boost(for: site) }
    /// The reader's boost: themes in place of the colour field, and nothing
    /// of a site's to pick off.
    private var isReader: Bool { site == Boosts.readerKey }
    /// What Reset puts back.
    private var fresh: Boost { isReader ? Boosts.readerDefault : Boost() }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Door(icon: "xmark", help: "Close") { browser.boosting = nil }
                Spacer()
                Menu {
                    Button("Rename Boost…") {
                        Prompt.name("Rename Boost", placeholder: site, initial: boost.name ?? "", confirm: "Rename") { name in
                            change { $0.name = name.isEmpty ? nil : name }
                        }
                    }
                    Button(isReader ? "Next Theme" : "Shuffle Colours", action: shuffle)
                    Button("Reset All Edits") { browser.setBoost(fresh, for: site) }.disabled(boost == fresh)
                    Divider()
                    Button("Import Boost…", action: importBoost)
                    Button("Export Boost…", action: exportBoost).disabled(boost.isEmpty)
                    Divider()
                    Button("Delete Boost", role: .destructive) {
                        browser.setBoost(Boost(), for: site)
                        browser.boosting = nil
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(boost.name ?? (isReader ? "Reader" : site)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    }
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                Spacer()
                Door(icon: "dice", help: isReader ? "The next theme" : "Shuffle the colours", act: shuffle)
            }
            .background(DragHandle())
            if coding { code } else { controls }
        }
        // Back, a link, Reading Mode: the page it was for has gone, and so does it.
        .background { if let tab = browser.active { LeavesPage(tab: tab) { browser.boosting = nil } } }
        .padding(14)
        // From the top, the panel as tall as the controls; the code box takes
        // what's left of it.
        .frame(width: 268)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if isReader {
                ReaderThemes(chosen: boost.theme) { id in change { $0.theme = id } }
            } else {
                siteColors
            }
            HStack(spacing: 8) {
                Tile(symbol: "lightbulb", on: boost.dark, help: "Dark") { change { $0.dark.toggle() } }
                Tile(symbol: "slider.horizontal.3", on: tuning, help: "Brightness, contrast and colour") { tuning.toggle() }
                    .popover(isPresented: $tuning, arrowEdge: .bottom) { finer }
                Tile(symbol: "nosign", on: !boost.enabled, help: boost.enabled ? "Switch the boost off, keeping it" : "Switch it back on") {
                    change { $0.enabled.toggle() }
                }
            }
            fonts
            HStack(spacing: 8) {
                Tile(title: "Size", value: "\(Int((boost.size * 100).rounded()))%", on: boost.size != 1) {
                    change { $0.size = Self.sizes[((Self.sizes.firstIndex(of: $0.size) ?? 1) + 1) % Self.sizes.count] }
                }
                Tile(title: "Case", value: boost.textCase?.capitalized ?? "None", on: boost.textCase != nil) {
                    change { $0.textCase = Self.cases[((Self.cases.firstIndex(of: $0.textCase) ?? 0) + 1) % Self.cases.count] }
                }
            }
            if !isReader {
                Tile(title: "Snap", value: "\(hider.hiddenElements(on: site).count)", symbol: "hands.and.sparkles", on: browser.pickingElement)
                {
                    browser.toggleHiding()
                }
                .help("Pick things off the page, to dust; ⌘Z puts the last back")
            }
            Tile(title: "Code", value: "{ }", on: !boost.css.isEmpty) { coding = true }
        }
    }

    /// A site's colours: the field with its two dots, or its own.
    private var siteColors: some View {
        ZStack(alignment: .top) {
            ThemeField(colors: dots ?? [boost.tint, boost.accent].compactMap { $0 }, harmony: nil, limit: 2, side: 240) {
                colors, done in
                guard done else { return dots = colors }
                dots = nil
                change {
                    $0.tint = colors.first
                    $0.accent = colors.count > 1 ? colors[1] : nil
                }
            }
            Door(icon: "sparkles", help: "The site's own colours") { change { ($0.tint, $0.accent) = (nil, nil) } }.padding(6)
        }
    }

    /// The font grid: each in its own face, then the site's own.
    private var fonts: some View {
        VStack(spacing: 6) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 4) {
                ForEach(Self.fonts, id: \.self) { font in
                    Button {
                        change { $0.font = font }
                    } label: {
                        Text("Aa").font(.custom(font, size: 15)).frame(maxWidth: .infinity, minHeight: 30)
                            .background(
                                boost.font == font ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(font)
                }
            }
            Button("Default") { change { $0.font = nil } }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(boost.font == nil ? Palette.ink : Palette.muted)
        }
        .padding(8)
        .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var finer: some View {
        VStack(alignment: .leading, spacing: 10) {
            slider("Brightness", \.brightness)
            slider("Contrast", \.contrast)
            slider("Colour", \.saturation)
        }
        .padding(14)
        .frame(width: 240)
    }

    private func slider(_ title: String, _ value: WritableKeyPath<Boost, Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11.5)).foregroundStyle(Palette.muted)
            Slider(value: Binding(get: { boost[keyPath: value] }, set: { new in change { $0[keyPath: value] = new } }), in: 0.5...1.5)
        }
    }

    private var code: some View {
        VStack(spacing: 8) {
            TextEditor(text: Binding(get: { boost.css }, set: { css in change { $0.css = css } }))
                .font(.system(size: 12, design: .monospaced))
                .frame(maxHeight: .infinity)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            HStack {
                Pill("Back") { coding = false }
                Spacer()
                Pill("Reset Boost") { browser.setBoost(Boost(), for: site) }.disabled(boost.isEmpty)
            }
        }
    }

    private func shuffle() {
        if isReader { return change { $0.theme = ReaderTheme.next(after: $0.theme).id } }
        let hex = SpaceTheme.swatches.randomElement()!.hex
        let across = ThemeColors.others(.complementary, from: ThemeColors.point(for: hex)).map(ThemeColors.hex(at:)).first
        change {
            $0.tint = hex
            $0.accent = across
        }
    }

    private func exportBoost() {
        let save = NSSavePanel()
        save.nameFieldStringValue = "\(site) boost.json"
        save.allowedContentTypes = [.json]
        guard save.runModal() == .OK, let file = save.url, let data = try? JSONEncoder().encode(boost) else { return }
        try? data.write(to: file)
    }

    private func importBoost() {
        let open = NSOpenPanel()
        open.allowedContentTypes = [.json]
        guard open.runModal() == .OK, let file = open.url, let data = try? Data(contentsOf: file),
            let read = try? JSONDecoder().decode(Boost.self, from: data)
        else { return }
        browser.setBoost(read, for: site)
    }

    private func change(_ edit: (inout Boost) -> Void) {
        var next = boost
        edit(&next)
        browser.setBoost(next, for: site)
    }
}

/// A wide button in the editor: an icon, or a name with its value.
private struct Tile: View {
    var title: String?
    var value: String?
    var symbol: String?
    let on: Bool
    var help = ""
    let act: () -> Void
    @State private var hovering = false

    init(symbol: String, on: Bool, help: String, act: @escaping () -> Void) {
        (self.symbol, self.on, self.help, self.act) = (symbol, on, help, act)
    }

    init(title: String, value: String, symbol: String? = nil, on: Bool, act: @escaping () -> Void) {
        (self.title, self.value, self.symbol, self.on, self.act) = (title, value, symbol, on, act)
    }

    var body: some View {
        Button(action: act) {
            HStack(spacing: 8) {
                if let symbol { Image(systemName: symbol).font(.system(size: 14, weight: .medium)) }
                if let title { Text(title).font(.system(size: 14, weight: .semibold)) }
                if title != nil { Spacer(minLength: 4) }
                if let value { Text(value).font(.system(size: 13)).foregroundStyle(on ? Palette.ground.opacity(0.8) : Palette.muted) }
            }
            .foregroundStyle(on ? Palette.ground : Palette.ink)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(
                on ? Palette.ink.opacity(0.85) : hovering ? Palette.hover : Color.black.opacity(0.18),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// The reader's themes, each an "A" in its colours; Auto half light, half dark.
private struct ReaderThemes: View {
    let chosen: String?
    let pick: (String) -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 8) {
            ForEach(ReaderTheme.all) { theme in
                Button {
                    pick(theme.id)
                } label: {
                    swatch(theme)
                        .frame(width: 32, height: 32)
                        .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1))
                        .padding(5)
                        .background(
                            chosen == theme.id ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(theme.name)
            }
        }
        .padding(8)
        .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder private func swatch(_ theme: ReaderTheme) -> some View {
        if theme.id == "auto", let black = ReaderTheme.named("black") {
            ZStack {
                Circle().fill(Color(hex: theme.ground) ?? .white)
                Circle().fill(Color(hex: black.ground) ?? .black).mask(HalfMask())
            }
        } else {
            Circle().fill(Color(hex: theme.ground) ?? .white)
                .overlay(Text("A").font(.system(size: 14, weight: .medium)).foregroundStyle(Color(hex: theme.ink) ?? .black))
        }
    }

    /// The lower right half of a circle, as Auto is drawn.
    private struct HalfMask: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
            return path
        }
    }
}

/// Says when its tab leaves the page it's on, or goes into or out of the reader.
private struct LeavesPage: View {
    @ObservedObject var tab: Tab
    let left: () -> Void

    var body: some View {
        Color.clear
            .onChange(of: tab.address) { left() }
            .onChange(of: tab.reader.map(ObjectIdentifier.init)) { left() }
    }
}
