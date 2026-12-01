import AppKit
import Combine
import MoteCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// Actions on the page showing and on the window's data: zoom, reader,
// copying, printing, bookmarks, imports and clearing.
extension Browser {
    /// A PDF zooms in Mote's reader, the page in WebKit.
    func zoom(by factor: CGFloat) {
        if let pdf = active?.pdf { pdf.zoom(by: factor) } else { active?.magnify(by: factor) }
    }

    func resetZoom() {
        if let pdf = active?.pdf { pdf.zoom(.automatic) } else { active?.resetZoom() }
    }
    func reload() { active?.reload() }
    func reloadFromOrigin() { active?.reloadFromOrigin() }

    /// ⌘O: pages, PDFs and pictures from the Mac, each in a tab.
    func openFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.html, .pdf, .image, .plainText, .webArchive, .svg]
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { open(url, foreground: true) }
    }

    func toggleCompact() {
        let on = !(prefs.sideHides && prefs.toolbarMode == .hover)
        if on { Self.beforeCompact = (prefs.sideHides, prefs.toolbarMode == .hover ? .shown : prefs.toolbarMode) }
        prefs.sideHides = on ? true : Self.beforeCompact.sideHides
        prefs.toolbarMode = on ? .hover : Self.beforeCompact.toolbar
    }

    /// How the sidebar and toolbar were before compact mode, to go back to.
    private static var beforeCompact: (sideHides: Bool, toolbar: ToolbarMode) = (false, .shown)

    /// ⌃⌥T: the toolbar always there, or on hover.
    func toggleToolbar() {
        prefs.toolbarMode = prefs.toolbarMode == .shown ? .hover : .shown
    }
    func back() { if let tab = active { back(tab) } }

    /// The page before, or the tab that opened this one, by any way of going
    /// back: the button, a key, a mouse's side button, a swipe.
    func back(_ tab: Tab) {
        // Out of the reader, to the page under it.
        if tab.reader != nil { return tab.toggleReader { _ in } }
        if tab.canGoBack { return tab.back() }
        guard let opener = backCloses(tab) else { return }
        select(opener)
        close(tab)
    }

    /// The tab Back returns to by closing `tab`, when it would.
    func backCloses(_ tab: Tab) -> Tab? {
        guard prefs.backCloses, !tab.canGoBack, !tab.held, let opener = tab.opener.flatMap(self.tab), opener !== tab else { return nil }
        return opener
    }

    /// Back has somewhere to go: the page before, or the tab that opened this one.
    var canGoBack: Bool { active.map { $0.reader != nil || $0.canGoBack || backCloses($0) != nil } ?? false }
    func forward() { active?.forward() }

    /// ⌘F. There is nothing to find on a blank tab.
    func openFind() {
        if let pdf = active?.pdf { return pdf.findAsked += 1 }
        if active?.isBlank == false { finder.show() }
    }

    /// ⌘⇧R.
    func toggleReader() {
        active?.toggleReader { [weak self] worked in
            if !worked { self?.announce("Nothing to read on this page") }
        }
    }

    /// ⌘⇧M: pauses everything playing in this tab.
    func pauseMedia() {
        guard let tab = active else { return }
        tab.web.pauseAllMediaPlayback()
        announce("Paused")
    }

    /// ⇧⌘S: tabs across the top or down the side.
    func toggleSidebar() {
        dissolvingPage { withAnimation(Motion.glide) { self.prefs.sidebar.toggle() } }
    }

    /// ⌘⇧C.
    func copyAddress() {
        guard let url = active?.address else { return }
        copyText(url.absoluteString)
        announce(Announcement("Address copied", symbol: "link", action: .init(title: "Share") { [weak self] in self?.share() }))
    }

    func copyMarkdownLink() {
        guard let tab = active, let url = tab.address else { return }
        copyText(Clippings.markdownLink(title: tab.label, url: url))
        announce("Link copied")
    }

    /// ⌥⇧⌘C: the selected tabs' links, or the one in front's, as a Markdown list.
    func copyLinks() {
        let picked = tabs.filter { picks.ids.contains($0.id) }
        let chosen = (picked.isEmpty ? active.map { [$0] } ?? [] : picked).filter { $0.address != nil }
        guard !chosen.isEmpty else { return }
        copyText(chosen.compactMap { tab in tab.address.map { "- " + Clippings.markdownLink(title: tab.label, url: $0) } }.joined(separator: "\n"))
        announce(chosen.count == 1 ? "Link copied" : "\(chosen.count) links copied")
    }

    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// ⌘P: the system print sheet, which also saves PDFs.
    func printPage() {
        if let pdf = active?.pdf { return pdf.print() }
        guard let tab = active, !tab.isBlank, let window = NSApp.keyWindow else { return }
        let info = NSPrintInfo.shared
        info.horizontalPagination = .fit
        info.isHorizontallyCentered = false
        let job = tab.web.printOperation(with: info)
        job.view?.frame = tab.web.bounds
        job.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    // MARK: - Bookmarks and history

    /// ⇧⌘B.
    func bookmarkCurrent() {
        guard let tab = active, let url = tab.address else { return }
        guard !bookmarks.contains(url) else { return announce("Already a bookmark") }
        bookmarks.add(url, title: tab.title)
        announce("Bookmarked")
    }

    /// Brings in another browser's bookmarks, then its cached icons for them
    /// in the background. Returns how many bookmarks came.
    @discardableResult
    func takeBookmarks(from source: ChromiumImporter.Source, saying: Bool = true) -> Int {
        let found = ChromiumImporter.bookmarks(in: source)
        bookmarks.take(found, from: source.name)
        let count = BookmarkTree.count(found)
        if saying { announce(count == 0 ? "No bookmarks in \(source.name)" : "\(count) bookmarks from \(source.name)") }
        let urls = BookmarkTree.urls(found)
        Task {
            let icons = await Task.detached(priority: .utility) { ChromiumImporter.icons(in: source, for: urls) }.value
            for (host, data) in icons { await Favicons.shared.adopt(data, for: host) }
            objectWillChange.send()
        }
        return count
    }

    /// A bookmarks file another browser exported (its HTML), in a folder
    /// named after the file.
    func takeBookmarksFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html]
        panel.message = "Choose a bookmarks file another browser exported"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? (try? String(contentsOf: file, encoding: .isoLatin1)) ?? ""
        let found = BookmarkFile.bookmarks(in: text)
        guard !found.isEmpty else { return announce("No bookmarks in \(file.lastPathComponent)") }
        bookmarks.take(found, from: file.deletingPathExtension().lastPathComponent)
        let count = BookmarkTree.count(found)
        announce(count == 1 ? "1 bookmark from \(file.lastPathComponent)" : "\(count) bookmarks from \(file.lastPathComponent)")
    }

    /// Brings in another browser's history, read off the main actor.
    func takePlaces(from source: ChromiumImporter.Source) async -> Int {
        let places = await Task.detached(priority: .userInitiated) { ChromiumImporter.places(in: source) }.value
        // Into the profile an import is bringing things into, or this Mote's.
        let history = Profiles.shared.history(for: importingInto)
        for place in places { history.merge(place.url, title: place.title, count: place.count, last: place.last) }
        history.scheduleSave()
        return places.count
    }

    // MARK: - Clearing

    /// Removes every site's cookies, caches and storage in every space.
    func clearSites() {
        removeData(WKWebsiteDataStore.allWebsiteDataTypes())
        announce("Signed out of everything")
    }

    /// Removes caches only, keeping sign-ins and storage.
    func clearCache() {
        removeData(WebsiteData.caches)
        announce("Cache cleared")
    }

    private func removeData(_ types: Set<String>) {
        for space in spaces { Spaces.store(for: space.id).removeData(ofTypes: types, modifiedSince: .distantPast) {} }
    }

    func clearHistory() {
        history.clear()
        announce("History cleared")
    }

    func forgetSitePermissions() {
        permissions.forgetAll()
        announce("Camera, microphone and notification choices forgotten")
    }
}
