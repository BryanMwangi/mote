import AppKit
import MoteCore
import SwiftUI

@main
struct MoteApp: App {
    /// Links from other apps and reopening from the Dock.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var links

    init() {
        // The first window's browser, with the app, as the windows open at the last quit come back.
        MainActor.assumeIsolated { Windows.shared.prepareLaunch() }
    }

    var body: some Scene {
        // Every window alike, each with its own browser (Windows.swift). They
        // come back at launch through the session, not macOS.
        WindowGroup(id: "window", for: UUID.self) { $id in
            BrowserWindow(id: $id)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        // Links, files and Handoff are the app delegate's (LinkInbox): left to
        // SwiftUI, each would also open a window of its own, sometimes unseen.
        .handlesExternalEvents(matching: [])
        .commands {
            MenuBar(visits: AppState.shared.history, prefs: AppState.shared.prefs, profiles: .shared)
        }
    }
}

/// A window's content: its browser, or, for SwiftUI's own window without an
/// id (the first at launch, or one for a link with none open), the launch
/// window's or a new one's.
private struct BrowserWindow: View {
    @Binding var id: UUID?

    var body: some View {
        if let id, let browser = Windows.shared.browser(for: id) {
            ContentView(browser: browser).frame(minWidth: 640, minHeight: 420)
                // Not macOS's to bring back: after a crash it did, before
                // the session could, and opening the window for its id
                // then found the one being closed, and lost it.
                .background(WindowSetup { $0.isRestorable = false })
        } else if id == nil {
            Color.clear.onAppear { id = Windows.shared.take() }
        } else {
            // One macOS brought back from a past launch, with no browser behind it.
            WindowSetup { $0.close() }
        }
    }
}

/// The menu bar, for the window in front; with none open, the last there was.
private struct MenuBar: Commands {
    @FocusedObject private var focused: Browser?
    /// For Recently Visited; the browser doesn't pass on its changes.
    @ObservedObject var visits: History
    /// For Show Develop menu.
    @ObservedObject var prefs: Preferences
    /// For Open Profile's avatars.
    @ObservedObject var profiles: Profiles

    /// There's always one: the launch window's is made with the app.
    private var browser: Browser { focused ?? Windows.shared.front! }

    /// A command that opens something: in the window in front, or, with none
    /// open, in a new window.
    private func shown(_ run: @escaping (Browser) -> Void) -> () -> Void {
        {
            if let front = Windows.shared.inFront, front.window?.isVisible == true { return run(front) }
            let fresh = Windows.shared.open(space: browser.spaceID)
            DispatchQueue.main.async { run(fresh) }
        }
    }

    private var blank: Bool { browser.active?.isBlank ?? true }

    /// A command's key as the user has it (Settings › Keyboard), or none.
    private func keys(_ id: ShortcutID) -> KeyboardShortcut? {
        browser.prefs.shortcuts.combos(for: id).first.map(\.keyboardShortcut)
    }

    /// An Edit menu item for the page or field that has the keyboard.
    private func edit(_ title: String, _ action: Selector, _ key: Character? = nil, _ modifiers: EventModifiers = .command) -> some View {
        Button(title) { NSApp.sendAction(action, to: nil, from: nil) }
            .keyboardShortcut(key.map { KeyEquivalent($0) }.map { KeyboardShortcut($0, modifiers: modifiers) })
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Tab", action: shown { $0.newTab() }).keyboardShortcut(keys(.newTab))
            Button("New Window") { Windows.shared.open(space: browser.spaceID) }.keyboardShortcut(keys(.newWindow))
            Button("New Private Window") { Windows.shared.open(private: true) }.keyboardShortcut(keys(.newPrivateWindow))
            Button("New Private Tab", action: shown { $0.newShyTab() }).keyboardShortcut(keys(.newPrivateTab))
            Button("Reopen Closed Tab", action: shown { $0.reopen() }).keyboardShortcut(keys(.reopenTab)).disabled(
                browser.ghosts.isEmpty)
            Button("Reopen Closed Window") { Windows.shared.reopenClosed() }.disabled(!Windows.shared.canReopen)
            Divider()
            Button("Open Address…", action: shown { $0.edit() }).keyboardShortcut(keys(.editAddress))
            Button("Open File…", action: shown { $0.openFile() }).keyboardShortcut(keys(.openFile))
            Divider()
            Button("Close Tab") { if let tab = browser.active { browser.close(tab) } }.keyboardShortcut(keys(.closeTab))
            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut(keys(.closeWindow))
        }
        CommandGroup(replacing: .printItem) {
            Button("Share…", action: browser.share).disabled(blank)
            Button("Save Page As…", action: browser.savePage).keyboardShortcut(keys(.savePage)).disabled(blank)
            Button("Take Screenshot…") { browser.startScreenshot() }.keyboardShortcut(keys(.screenshot))
                .disabled(blank)
            Button("Take Screenshot of Whole Page") { browser.active?.screenshot(.wholePage) }.disabled(blank)
            Button("Copy Screenshot") { browser.active?.screenshot(copy: true) }.disabled(blank)
            Button("Print…", action: browser.printPage).keyboardShortcut(keys(.print)).disabled(blank)
        }
        // The main window's commands are removed (see MoteApp), and these with
        // them: put back, sent to whatever has the keyboard as AppKit's are.
        CommandGroup(replacing: .pasteboard) {
            edit("Cut", #selector(NSText.cut(_:)), "x")
            edit("Copy", #selector(NSText.copy(_:)), "c")
            edit("Paste", #selector(NSText.paste(_:)), "v")
            edit("Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift])
            edit("Delete", #selector(NSText.delete(_:)))
            edit("Select All", #selector(NSText.selectAll(_:)), "a")
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find on Page…", action: browser.openFind).keyboardShortcut(keys(.find)).disabled(blank)
            Button("Find Next") { browser.finder.look(forward: true) }.keyboardShortcut(keys(.findNext)).disabled(!browser.finder.showing)
            Button("Find Previous") { browser.finder.look(forward: false) }.keyboardShortcut(keys(.findPrevious))
                .disabled(!browser.finder.showing)
        }
        CommandGroup(replacing: .toolbar) { view }
        Group {
            CommandMenu("Tabs") { tabs }
            CommandMenu("Bookmarks") {
                Button("Add This Page", action: browser.bookmarkCurrent).keyboardShortcut(keys(.bookmark)).disabled(blank)
                Button("Show Bookmarks…", action: shown { $0.bookmarking = true })
                Toggle(
                    "Show Bookmarks Bar",
                    isOn: Binding(
                        get: { browser.prefs.bookmarksBar }, set: { on in withAnimation(Motion.glide) { browser.prefs.bookmarksBar = on } })
                )
                // The bookmarks themselves are added by AppKit (see BookmarkMenu).
            }
            CommandMenu("History") { history }
            if prefs.developerMenu {
                CommandMenu("Develop") {
                    DevelopItems(browser: browser)
                    InspectorItems(browser: browser, keys: keys)
                    Divider()
                    Button("Empty Caches", action: browser.emptyCaches)
                    Toggle(
                        "Source Maps in Inspector",
                        isOn: Binding(
                            get: { browser.prefs.sourceMaps },
                            set: {
                                browser.prefs.sourceMaps = $0
                                browser.syncSourceMaps()
                            }))
                }
            }
        }
        CommandGroup(after: .appSettings) {
            Button("Settings…", action: shown { $0.tuning = true }).keyboardShortcut(keys(.settings))
            Button("Welcome…", action: shown { $0.welcoming = true })
            Button("Passwords…", action: shown { $0.logins.managing = true }).keyboardShortcut(keys(.passwords))
            // Another profile: a tab in it, or its own Mote (see Profiles). Only once there is one.
            if !profiles.list.isEmpty {
                Menu("Open Profile") {
                    ForEach([nil] + profiles.list.map(\.id), id: \.self) { id in
                        Button {
                            profiles.open(id)
                        } label: {
                            Label {
                                Text(profiles.name(of: id))
                            } icon: {
                                if let icon = profiles.icons[id] { Image(nsImage: icon) }
                            }
                        }
                        .disabled(profiles.ownMote && Storage.profile == id)
                    }
                }
            }
        }
        CommandGroup(replacing: .help) {
            Button("Send Feedback…") { AppDelegate.writeFeedback() }
        }
    }

    @ViewBuilder
    private var view: some View {
        Toggle("Show Tabs in Sidebar", isOn: Binding(get: { browser.prefs.sidebar }, set: { _ in browser.toggleSidebar() }))
            .keyboardShortcut(keys(.toggleSidebar))
        // Folds the sidebar or strip away (see SidebarFold).
        Button("\(browser.folded ? "Show" : "Hide") \(browser.prefs.sidebar ? "Sidebar" : "Tab Bar")", action: browser.toggleFold)
            .keyboardShortcut(keys(.foldTabs))
        Button("Compact Mode", action: browser.toggleCompact).keyboardShortcut(keys(.compactMode))
        Button(browser.prefs.toolbarMode == .shown ? "Toolbar on Hover" : "Always Show Toolbar", action: browser.toggleToolbar)
            .keyboardShortcut(keys(.toggleToolbar))
        if browser.usesSpaces {
            Button("Previous Space") { browser.stepSpace(-1) }.keyboardShortcut(keys(.previousSpace))
            Button("Next Space") { browser.stepSpace(1) }.keyboardShortcut(keys(.nextSpace))
        }
        Picker("Tabs Wear", selection: Binding(get: { browser.prefs.glyph }, set: { browser.prefs.glyph = $0 })) {
            ForEach(Glyph.allCases) { Text($0.title).tag($0) }
        }
        Divider()
        Button("Reload Page", action: browser.reload).keyboardShortcut(keys(.reload))
        Button("Reload Skipping Cache", action: browser.reloadFromOrigin).keyboardShortcut(keys(.reloadFromOrigin))
            .disabled(blank)
        Button("Reading Mode", action: browser.toggleReader).keyboardShortcut(keys(.reader))
        Button("Float Video", action: browser.toggleFloat).keyboardShortcut(keys(.floatVideo))
        Toggle(
            "Chat about This Page",
            isOn: Binding(get: { browser.chatting }, set: { _ in browser.togglePageChat() })
        )
        .keyboardShortcut(keys(.pageChat))
        .disabled(!browser.pageChatPossible)
        Button("Ask about Selection or Page") { browser.askAboutSelection() }
            .keyboardShortcut(keys(.askSelection))
            .disabled(!browser.pageChatPossible)
        Button(browser.prefs.chatSide == .left ? "Move Chat to Right" : "Move Chat to Left") {
            browser.run(.chatSide)
        }
        .keyboardShortcut(keys(.chatSide))
        Divider()
        Button("Boost This Site…", action: browser.boostSite).disabled(blank)
        Button("Hide Elements…", action: browser.toggleHiding).keyboardShortcut(keys(.hideElements))
        Button("Hidden on This Site…") { browser.reviewing.toggle() }.keyboardShortcut(keys(.hiddenElements))
        Divider()
        Button("Zoom In") { browser.zoom(by: 1.1) }.keyboardShortcut(keys(.zoomIn))
        Button("Zoom Out") { browser.zoom(by: 1 / 1.1) }.keyboardShortcut(keys(.zoomOut))
        Button("Actual Size", action: browser.resetZoom).keyboardShortcut(keys(.actualSize))
        if !prefs.developerMenu {
            Divider()
            InspectorItems(browser: browser, keys: keys)
        }
    }

    @ViewBuilder
    private var tabs: some View {
        Button("Back", action: browser.back).keyboardShortcut(keys(.back)).disabled(!browser.canGoBack)
        Button("Forward", action: browser.forward).keyboardShortcut(keys(.forward)).disabled(browser.active?.canGoForward != true)
        Divider()
        Button("Next Tab") { browser.step(1) }.keyboardShortcut(keys(.nextTab))
        Button("Previous Tab") { browser.step(-1) }.keyboardShortcut(keys(.previousTab))
        Button("Search Tabs…", action: shown { $0.summon() }).keyboardShortcut(keys(.switcher))
        Divider()
        if let tab = browser.active { TabHoldItems(browser: browser, tab: tab) }
        Button("Rename Tab") { if let tab = browser.active { browser.beginTabRename(tab) } }.disabled(browser.active == nil)
        Button("Duplicate Tab", action: browser.duplicate).keyboardShortcut(keys(.duplicateTab)).disabled(blank)
        Button("Unload Tab", action: browser.unloadActive).keyboardShortcut(keys(.unloadTab))
            .disabled(blank || browser.active?.asleep == true)
        Button("Copy Address", action: browser.copyAddress).keyboardShortcut(keys(.copyAddress)).disabled(blank)
        Button("Copy as Markdown Link", action: browser.copyMarkdownLink).disabled(blank)
        Button("Copy Links as Markdown", action: browser.copyLinks).keyboardShortcut(keys(.copyLinks))
        Button("Paste and Go", action: shown { $0.pasteAndGo() }).keyboardShortcut(keys(.pasteAndGo))
        Divider()
        Button("Close Other Tabs") { if let tab = browser.active { browser.closeOthers(but: tab) } }.disabled(browser.tabs.count < 2)
        Button("Close Unpinned Tabs", action: browser.closeUnpinned).keyboardShortcut(keys(.closeUnpinned))
            .disabled(!browser.tabs.contains { !$0.held })
        Button("Stop Sound in Tab", action: browser.pauseMedia).keyboardShortcut(keys(.pauseSound))
    }

    @ViewBuilder
    private var history: some View {
        Section("Recently Visited") {
            ForEach(browser.recentlyVisited) { place in
                Button(place.title.isEmpty ? place.key : place.title, action: shown { $0.open(place.url, foreground: true) })
            }
        }
        if !browser.ghosts.isEmpty {
            Section("Recently Closed") {
                ForEach(browser.ghosts.reversed().prefix(10)) { ghost in
                    Button(ghost.label) { browser.reopen(ghost) }
                }
            }
        }
        Divider()
        Button("Show History…", action: shown { $0.recalling = true }).keyboardShortcut(keys(.history))
        Button("Library…", action: shown { $0.toggleLibrary() }).keyboardShortcut(keys(.library))
        Button("Downloads…", action: shown { $0.showingDownloads = true }).keyboardShortcut(keys(.downloads))
        Divider()
        Button("Clear History…") {
            guard Dialogs.confirm("Clear all history?", "Every page you've been to is forgotten, on this Mac.", button: "Clear History") else { return }
            browser.clearHistory()
        }
    }
}

/// The sites' icons on History's pages: SwiftUI leaves pictures out of the
/// menu bar, so they go in after it, in the titles, as the bookmarks' do.
@MainActor
enum HistoryMenuIcons {
    static let shared = MenuBarAdditions(
        find: { NSApp.mainMenu?.items.first { $0.title == "History" }?.submenu },
        after: { menu in
            var hosts: [String: String] = [:]
            for browser in Windows.shared.all {
                for place in browser.recentlyVisited { hosts[place.title.isEmpty ? place.key : place.title] = place.url.host() }
                for ghost in browser.ghosts { hosts[ghost.label] = ghost.url.host() }
            }
            for item in menu.items {
                // Without the icon of a title already given one.
                let title = item.title.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FFFC}").union(.whitespaces))
                guard let host = hosts[title] else { continue }
                item.attributedTitle = BookmarkMenu.title(title, icon: BookmarkMenu.icon(host: host) ?? BookmarkMenu.globe)
            }
        })
}
