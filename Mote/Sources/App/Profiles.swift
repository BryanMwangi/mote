import AppKit
import Combine
import MoteCore
import SwiftUI
import WebKit

/// Profiles, as Firefox's (and so Zen's): Motes that share nothing. Each
/// runs as its own Mote, with its own folder, settings, website data,
/// passwords and extensions (see Storage); the first is the data Mote
/// always had. The list is kept in the first's folder, for every profile
/// to read. A new profile starts from the first's settings, so it opens
/// straight to the browser.
@MainActor
final class Profiles: ObservableObject {
    static let shared = Profiles()

    /// What a profile wears: a symbol (or its initial) on a colour, or a
    /// picture, already cropped round.
    nonisolated struct Avatar: Codable, Equatable, Sendable {
        var symbol: String?
        var color = "#6cbad9"
        /// A PNG in the profile's folder.
        var image: String?
        /// Worn on the Dock icon while this profile runs (not the first's).
        var inDock = true

        init(symbol: String? = nil, color: String = "#6cbad9") {
            self.symbol = symbol
            self.color = color
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
            color = try c.decodeIfPresent(String.self, forKey: .color) ?? color
            image = try c.decodeIfPresent(String.self, forKey: .image)
            inDock = try c.decodeIfPresent(Bool.self, forKey: .inDock) ?? true
        }
    }

    nonisolated struct Profile: Codable, Identifiable, Equatable, Sendable {
        let id: String
        var name: String
        var avatar: Avatar

        init(id: String, name: String, avatar: Avatar) {
            self.id = id
            self.name = name
            self.avatar = avatar
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decode(String.self, forKey: .name)
            avatar = try c.decodeIfPresent(Avatar.self, forKey: .avatar) ?? Avatar()
        }
    }

    /// The profiles besides the first.
    @Published private(set) var list: [Profile]
    /// The first profile's avatar, kept beside the list.
    @Published private(set) var base: Avatar
    /// Each profile's avatar at menu size, nil the first's. Drawn on the
    /// main queue after a change, never in a view's body: an ImageRenderer
    /// run during SwiftUI's update crashes it on macOS 14.
    @Published private(set) var icons: [String?: NSImage] = [:]
    private var drawing: AnyCancellable?
    private let file = JSONFile<[Profile]>(at: Storage.base.appending(path: "profiles.json"))
    private let baseFile = JSONFile<Avatar>(at: Storage.base.appending(path: "profile.json"))

    private init() {
        list = file.load() ?? []
        base = baseFile.load() ?? Avatar(symbol: "person.fill", color: "#ff8558")
        drawing = $list.combineLatest($base).receive(on: DispatchQueue.main).sink { [weak self] list, _ in
            guard let self else { return }
            icons = Dictionary(uniqueKeysWithValues: ([nil] + list.map(\.id)).map { ($0, image(of: $0, size: 16)) })
        }
    }

    // MARK: - Containers

    /// Profiles open in their own Mote instead of as containers in this one
    /// (Settings › Profiles). Off: a profile is a store tabs and spaces use here.
    var ownMote: Bool { Storage.settings.bool(forKey: "profiles.ownMote") }

    /// One store per profile: WebKit only shares processes between views
    /// using the same store object. The one its own Mote uses, so its
    /// sign-ins come along. "" is the default profile's.
    private var stores: [String: WKWebsiteDataStore] = [:]

    func store(for id: String) -> WKWebsiteDataStore {
        let id = id == Storage.profile ? "" : id
        if id.isEmpty { return Storage.websites }
        if let store = stores[id] { return store }
        let store = WKWebsiteDataStore(forIdentifier: Storage.profileStore(1, id))
        stores[id] = store
        return store
    }

    /// The profile a store is: nil for the default (this Mote's own).
    func profile(of store: WKWebsiteDataStore) -> String? {
        // By its identifier: WebKit hands back another object for the same store.
        guard let id = store.identifier else { return nil }
        return list.first { $0.id != Storage.profile && Storage.profileStore(1, $0.id) == id }?.id
    }

    /// Each profile's history, as a container here; nil, the default's.
    private var histories: [String: History] = [:]

    func history(for id: String?) -> History {
        guard let id, !id.isEmpty, id != Storage.profile else { return AppState.shared.history }
        if let history = histories[id] { return history }
        let history = History(at: folder(of: id).appending(path: "history.json"))
        histories[id] = history
        return history
    }

    /// This Mote's profile's name; the first is "Default".
    var current: String { name(of: Storage.profile) }

    func name(of id: String?) -> String { id.flatMap { id in list.first { $0.id == id }?.name } ?? "Default" }

    func avatar(of id: String?) -> Avatar { id.flatMap { id in list.first { $0.id == id }?.avatar } ?? base }

    /// Where a profile keeps its things: the world's folder for the first.
    func folder(of id: String?) -> URL { id.map { Storage.base.appending(path: "Profiles/\($0)") } ?? Storage.base }

    func picture(of id: String?) -> NSImage? {
        avatar(of: id).image.flatMap { NSImage(contentsOf: folder(of: id).appending(path: $0)) }
    }

    /// A new profile, with the first's settings, opened at once unless not `opening`.
    /// `importing`: another browser's things for it to bring once it opens (see importOnLaunch).
    @discardableResult
    func add(named name: String, avatar: Avatar, picture: NSImage? = nil, importing: String? = nil, opening: Bool = true) -> String {
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        list.append(Profile(id: id, name: name.isEmpty ? "Profile" : name, avatar: avatar))
        if let picture { keep(picture, for: id) }
        file.save(list)
        copySettings(to: id)
        guard opening else {
            // Brought in the first time it opens, however it's opened.
            if let importing, let suite = Storage.suite(for: id) { UserDefaults(suiteName: suite)?.set(importing, forKey: "import.pending") }
            return id
        }
        open(id, importing: importing)
        return id
    }

    func rename(_ id: String, to name: String) {
        guard !name.isEmpty, let at = list.firstIndex(where: { $0.id == id }) else { return }
        list[at].name = name
        file.save(list)
    }

    /// A new avatar, with a new picture when there is one.
    func dress(_ id: String?, as avatar: Avatar, picture: NSImage? = nil) {
        set(avatar, for: id)
        if let picture { keep(picture, for: id) }
        dressDock()
    }

    func showInDock(_ id: String, _ on: Bool) {
        var avatar = avatar(of: id)
        avatar.inDock = on
        set(avatar, for: id)
        dressDock()
    }

    private func set(_ avatar: Avatar, for id: String?) {
        if let id, let at = list.firstIndex(where: { $0.id == id }) {
            list[at].avatar = avatar
            file.save(list)
        } else if id == nil {
            base = avatar
            baseFile.save(base)
        }
    }

    /// Saves the picture as the avatar's, under a new name so menus and
    /// the Dock don't keep the old one, and drops the old file.
    private func keep(_ picture: NSImage, for id: String?) {
        let folder = folder(of: id)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let tiff = picture.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return }
        let name = "avatar-\(UUID().uuidString.prefix(6)).png"
        guard (try? png.write(to: folder.appending(path: name))) != nil else { return }
        var avatar = avatar(of: id)
        if let old = avatar.image { try? FileManager.default.removeItem(at: folder.appending(path: old)) }
        avatar.image = name
        set(avatar, for: id)
    }

    /// The first profile's settings as the new one's start: its look, layout,
    /// engine, keys, ad blocking, AI and having been welcomed; not what AppKit
    /// keeps (window frames), nor which space was in front, nor the bench.
    private func copySettings(to id: String) {
        let from = Storage.suite(for: nil) ?? Bundle.main.bundleIdentifier ?? ""
        guard let to = Storage.suite(for: id) else { return }
        let settings = (UserDefaults.standard.persistentDomain(forName: from) ?? [:]).filter { key, _ in
            !["NS", "Apple", "com.apple", "space.current", "bench", "Sparkle"].contains { key.hasPrefix($0) }
        }
        // Made from the welcome, before it was through: no welcome of its own.
        UserDefaults.standard.setPersistentDomain(settings.merging(["welcomed": true]) { $1 }, forName: to)
    }

    /// A profile: a new tab in it here, or its own Mote when profiles open
    /// that way (or it has things to bring in, which its Mote does). nil for the first.
    func open(_ id: String?, importing: String? = nil) {
        if !ownMote, importing == nil, let browser = Browser.front ?? Windows.shared.front {
            return browser.openTab(inProfile: id ?? "")
        }
        openOwn(id, importing: importing)
    }

    /// A profile as its own Mote, as Firefox's -P does: nil for the first.
    func openOwn(_ id: String?, importing: String? = nil) {
        let setup = NSWorkspace.OpenConfiguration()
        setup.createsNewApplicationInstance = true
        var environment = ProcessInfo.processInfo.environment.filter { $0.key == "MOTE_PROBE" }
        if let id { environment["MOTE_PROFILE"] = id }
        if let importing { environment["MOTE_IMPORT"] = importing }
        setup.environment = environment
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: setup)
    }

    /// Deletes a profile and everything it kept: its folder, its settings and
    /// its website and extension data. Not the one running here.
    func delete(_ id: String) {
        guard id != Storage.profile else { return }
        // Its spaces and tabs here go back to the default profile first.
        if let browser = Windows.shared.all.first {
            for space in browser.spaces where space.profile == id { browser.setProfile(nil, ofSpace: space.id) }
        }
        for browser in Windows.shared.all {
            for tab in browser.tabs where tab.profile == id { browser.move(tab, toProfile: "") }
        }
        stores[id] = nil
        histories[id] = nil
        list.removeAll { $0.id == id }
        file.save(list)
        try? FileManager.default.removeItem(at: Storage.base.appending(path: "Profiles/\(id)"))
        if let suite = Storage.suite(for: id) { UserDefaults.standard.removePersistentDomain(forName: suite) }
        for kind: UInt32 in [1, 2] {
            WKWebsiteDataStore.remove(forIdentifier: Storage.profileStore(kind, id)) { _ in }
        }
    }

    // MARK: - Pictures of it

    /// The avatar drawn to an image, for menus and the Dock.
    func image(of id: String?, size: CGFloat) -> NSImage {
        let renderer = ImageRenderer(content: ProfileAvatar(id: id, size: size, profiles: self))
        renderer.scale = 2
        return renderer.nsImage ?? NSImage()
    }

    /// The Dock icon wears this profile's avatar, as Chrome's does, while
    /// there is more than one profile and this isn't the first; round, at
    /// the bottom right.
    func dressDock() {
        let worn = Storage.profile.flatMap { id in avatar(of: id).inDock ? dockIcon(for: id) : nil }
        NSApp.applicationIconImage = worn
    }

    /// Mote's icon with a profile's avatar on it; nil for the first, or an
    /// unknown one.
    func dockIcon(for id: String) -> NSImage? {
        guard list.contains(where: { $0.id == id }), let icon = NSImage(named: NSImage.applicationIconName)?.copy() as? NSImage
        else { return nil }
        let side: CGFloat = 512
        let badge = image(of: id, size: 200)
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            icon.draw(in: rect)
            badge.draw(in: NSRect(x: side - 222, y: 22, width: 200, height: 200))
            return true
        }
    }
}
