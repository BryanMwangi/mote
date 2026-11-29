import SwiftUI
import WebKit

// Feature Flags (Develop › Feature Flags…): WebKit's own switches for what
// it's still making or keeping off by default (WebGPU, new CSS), as Safari
// lists them: the ones for developers, testing, preview and stable, not
// WebKit's internal ones. Read from WebKit itself, so the list follows the
// Mac's WebKit. What's changed is kept and given to every page as it's made.

/// One of WebKit's feature flags.
struct WebFeature: Identifiable {
    let key: String
    let name: String
    let details: String
    let status: Status
    let category: Category
    let onByDefault: Bool
    /// WebKit's own `_WKFeature`, to set it by.
    fileprivate let feature: NSObject

    var id: String { key }

    /// `_WKFeatureStatus`, those Safari shows.
    enum Status: Int {
        case developer = 3, testable, preview, stable

        var title: String {
            switch self {
            case .developer: "Developer"
            case .testable: "Testable"
            case .preview: "Preview"
            case .stable: "Stable"
            }
        }
    }

    /// `_WKFeatureCategory`.
    enum Category: Int, CaseIterable {
        case animation = 1, css, dom, javascript, media, networking, privacy, security, html, other = 0

        var title: String {
            switch self {
            case .animation: "Animation"
            case .css: "CSS"
            case .dom: "DOM"
            case .javascript: "JavaScript"
            case .media: "Media"
            case .networking: "Networking"
            case .privacy: "Privacy"
            case .security: "Security"
            case .html: "HTML"
            case .other: "Other"
            }
        }
    }
}

@MainActor
@Observable
final class FeatureFlags {
    static let shared = FeatureFlags()

    /// Every flag listed, by category and name. Read from WebKit once.
    let all: [WebFeature]
    /// What's been changed from WebKit's default, by key.
    private(set) var changed: [String: Bool]

    private static let key = "develop.features"

    private init() {
        // A class method, as FrameRate reads it.
        let type: AnyObject = WKPreferences.self
        let selector = NSSelectorFromString("_features")
        let list = type.responds(to: selector) ? type.perform(selector)?.takeUnretainedValue() as? [NSObject] ?? [] : []
        let all = list.compactMap { feature -> WebFeature? in
            guard let status = (feature.value(forKey: "status") as? Int).flatMap(WebFeature.Status.init(rawValue:)),
                feature.value(forKey: "hidden") as? Bool != true, let key = feature.value(forKey: "key") as? String
            else { return nil }
            return WebFeature(
                key: key, name: feature.value(forKey: "name") as? String ?? key, details: feature.value(forKey: "details") as? String ?? "",
                status: status,
                category: (feature.value(forKey: "category") as? Int).flatMap(WebFeature.Category.init(rawValue:)) ?? .other,
                onByDefault: feature.value(forKey: "defaultValue") as? Bool ?? false, feature: feature)
        }
        .sorted { ($0.category.title, $0.name.lowercased()) < ($1.category.title, $1.name.lowercased()) }
        self.all = all
        let kept = Storage.settings.dictionary(forKey: Self.key) as? [String: Bool] ?? [:]
        // Only flags this WebKit still has.
        changed = kept.filter { key, _ in all.contains { $0.key == key } }
    }

    func isOn(_ flag: WebFeature) -> Bool { changed[flag.key] ?? flag.onByDefault }

    func set(_ flag: WebFeature, _ on: Bool) {
        changed[flag.key] = on == flag.onByDefault ? nil : on
        save()
    }

    func reset() {
        changed = [:]
        save()
    }

    private func save() {
        if changed.isEmpty { Storage.settings.removeObject(forKey: Self.key) } else { Storage.settings.set(changed, forKey: Self.key) }
    }

    /// Before a page is made: the flags changed here. A flag back at its
    /// default isn't set, so the page has WebKit's own.
    static func apply(to preferences: WKPreferences) {
        let flags = shared
        guard !flags.changed.isEmpty else { return }
        for flag in flags.all {
            guard let on = flags.changed[flag.key] else { continue }
            preferences.unpublished("_setEnabled:forFeature:", on, flag.feature)
        }
    }
}

/// The window, one for the app.
@MainActor
enum FeatureFlagsWindow {
    private static var window: NSWindow?

    static func show() {
        if let window { return window.makeKeyAndOrderFront(nil) }
        let made = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 600), styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false)
        made.title = "Feature Flags"
        made.isReleasedWhenClosed = false
        made.minSize = NSSize(width: 480, height: 360)
        made.contentViewController = NSHostingController(rootView: FeatureFlagsView(flags: .shared, prefs: AppState.shared.prefs))
        made.center()
        window = made
        made.makeKeyAndOrderFront(nil)
    }
}

private struct FeatureFlagsView: View {
    let flags: FeatureFlags
    @ObservedObject var prefs: Preferences
    @State private var query = ""

    private var shown: [WebFeature] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return flags.all }
        return flags.all.filter {
            $0.name.lowercased().contains(needle) || $0.key.lowercased().contains(needle) || $0.details.lowercased().contains(needle)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Search Feature Flags", text: $query).textFieldStyle(.roundedBorder)
            List {
                if query.isEmpty {
                    Section("Mote") {
                        Toggle(
                            "Source Maps in Inspector",
                            isOn: Binding(
                                get: { prefs.sourceMaps },
                                set: { on in
                                    prefs.sourceMaps = on
                                    Windows.shared.all.forEach { $0.syncSourceMaps() }
                                })
                        )
                        .toggleStyle(.checkbox)
                    }
                }
                ForEach(WebFeature.Category.allCases, id: \.self) { category in
                    let rows = shown.filter { $0.category == category }
                    if !rows.isEmpty {
                        Section(category.title) {
                            ForEach(rows) { flag in row(flag) }
                        }
                    }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .overlay { if shown.isEmpty { Text("No feature flag matches.").foregroundStyle(.secondary) } }
            HStack {
                Text("Changes apply to pages opened or reloaded after them.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset Feature Flags", action: flags.reset).disabled(flags.changed.isEmpty)
            }
        }
        .padding(20)
        .frame(minWidth: 480, minHeight: 360)
    }

    private func row(_ flag: WebFeature) -> some View {
        HStack {
            Toggle(flag.name, isOn: Binding(get: { flags.isOn(flag) }, set: { flags.set(flag, $0) }))
                .toggleStyle(.checkbox)
                .help(flag.details.isEmpty ? flag.key : flag.details)
            Spacer()
            Text(flag.status.title).foregroundStyle(.secondary)
        }
    }
}
