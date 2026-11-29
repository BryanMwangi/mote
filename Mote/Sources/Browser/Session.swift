import Foundation
import MoteCore

/// Each space's open tabs, saved so they come back at launch: address,
/// title, essential letter, pinned or not, given name, and which tab was in front.
enum Session {
    nonisolated struct Entry: Codable, Sendable {
        var url: String
        var title: String
        var pin: String?
        /// A pinned tab; nil in older files and for the others.
        var kept: Bool?
        /// A name the user gave the tab.
        var name: String?
        /// A chat tab: the kept chat it shows, by id; `url` is empty.
        var chat: String?
        /// An essential or pinned tab's id, the same in every window (see
        /// Browser+Held.swift); nil in older files and for the others.
        var held: String?
        /// An essential or pinned tab's pinned address, when it has browsed
        /// on; nil in older files, where it's `url`.
        var home: String?
        /// A pinned tab's folder; nil in older files and for the others.
        var folder: String?
        /// When the tab was last used; nil in older files.
        var used: Date?
        /// Its back and forward pages, as WebKit keeps them; nil in older
        /// files, and for a history too long to keep (see `keptState`).
        var state: Data?
        /// Its chat sidebar was open, and the chat in it (a kept chat's id);
        /// nil in older files and for tabs without.
        var chatOpen: Bool?
        var pageChat: String?
        /// The profile it lives in when not its space's ("" the default);
        /// nil in older files and for the others.
        var profile: String?
        /// Kept awake by the person (the site menu); nil for the others.
        var awake: Bool?
    }

    /// A tab's back and forward pages, for the session: WebKit's own record,
    /// if it's a reasonable size.
    nonisolated static func keptState(_ state: Any?) -> Data? {
        guard let data = state as? Data, data.count <= 256 * 1024 else { return nil }
        return data
    }

    /// A window's tabs in one space. What belongs to one part of the window
    /// is an object of its own (`held`, `chat`), every field optional, so
    /// more can be kept there without changing the rest.
    nonisolated struct Saved: Codable, Sendable {
        var tabs: [Entry]
        var active: Int
        /// Split views, by their tabs' places in `tabs`; nil in older files.
        var splits: [SplitLayout<Int>]? = nil
        /// Where the window left the space's essentials and pinned tabs; nil
        /// in older files and for none.
        var held: Held? = nil
        /// The window's chat sidebar; nil in older files and for none.
        var chat: Chat? = nil

        struct Held: Codable, Sendable {
            /// One of them in front: its held id.
            var active: String?
            /// The window's own pages in them, matched by held id.
            var pages: [Entry]?
        }

        struct Chat: Codable, Sendable, Equatable {
            /// The sidebar was open.
            var open: Bool?
            /// The chat in it, a kept chat's id.
            var id: String?
        }

        static let empty = Saved(tabs: [], active: 0)

        init(tabs: [Entry], active: Int, splits: [SplitLayout<Int>]? = nil, held: Held? = nil, chat: Chat? = nil) {
            (self.tabs, self.active, self.splits, self.held, self.chat) = (tabs, active, splits, held, chat)
        }

        private enum CodingKeys: String, CodingKey {
            case tabs, active, splits, held, chat
            /// Older files kept the held tabs' two fields flat.
            case activeHeld, heldPages
        }

        init(from decoder: Decoder) throws {
            let keys = try decoder.container(keyedBy: CodingKeys.self)
            tabs = try keys.decode([Entry].self, forKey: .tabs)
            active = try keys.decode(Int.self, forKey: .active)
            splits = try keys.decodeIfPresent([SplitLayout<Int>].self, forKey: .splits)
            chat = try keys.decodeIfPresent(Chat.self, forKey: .chat)
            held = try keys.decodeIfPresent(Held.self, forKey: .held)
            if held == nil {
                let active = try keys.decodeIfPresent(String.self, forKey: .activeHeld)
                let pages = try keys.decodeIfPresent([Entry].self, forKey: .heldPages)
                if active != nil || pages != nil { held = Held(active: active, pages: pages) }
            }
        }

        func encode(to encoder: Encoder) throws {
            var keys = encoder.container(keyedBy: CodingKeys.self)
            try keys.encode(tabs, forKey: .tabs)
            try keys.encode(active, forKey: .active)
            try keys.encodeIfPresent(splits, forKey: .splits)
            try keys.encodeIfPresent(held, forKey: .held)
            try keys.encodeIfPresent(chat, forKey: .chat)
        }
    }

    /// session.json for the first space, session-<id>.json for others.
    private static func file(_ space: UUID) -> JSONFile<Saved> {
        JSONFile(space == Space.firstID ? "session.json" : "session-\(space.uuidString).json")
    }

    static func read(space: UUID = Space.firstID) -> Saved {
        file(space).load() ?? .empty
    }

    /// `now` saves before returning, for quitting.
    static func write(now: Bool = false, space: UUID = Space.firstID, _ saved: Saved) {
        now ? file(space).saveNow(saved) : file(space).save(saved)
    }

    static func erase(space: UUID) {
        if space != Space.firstID { file(space).delete() }
    }

    // MARK: - Windows opened since the main one

    /// Such a window's open tabs in a space; its essentials and pinned tabs
    /// are the space's, kept in the main window's file.
    private static func file(window: UUID, space: UUID) -> JSONFile<Saved> {
        JSONFile("window-\(window.uuidString)-session-\(space.uuidString).json")
    }

    static func read(window: UUID, space: UUID) -> Saved {
        file(window: window, space: space).load() ?? .empty
    }

    static func write(now: Bool = false, window: UUID, space: UUID, _ saved: Saved) {
        now ? file(window: window, space: space).saveNow(saved) : file(window: window, space: space).save(saved)
    }

    static func erase(window: UUID, spaces: [UUID]) {
        for space in spaces { file(window: window, space: space).delete() }
    }
}
