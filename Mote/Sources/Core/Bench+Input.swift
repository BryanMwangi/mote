import AppKit
import Combine
import MoteCore
import WebKit

// Bench commands that press keys, click, swipe and resize, most of them
// timing what follows. A test window in the background gets no events from
// the system, so these hand them straight to the views that would.

extension Bench {
    var inputCommands: [String: Command] {
        [
            "press": Self.press, "key": Self.key, "keyeq": Self.keyEquivalent, "hit": Self.hit, "field": Self.field,
            "bookmark": Self.bookmark, "menu": Self.menu,
            "menubar": Self.menuBar, "pull": Self.pull, "resize": Self.resize, "move": Self.move,
            "tabdrag": Self.tabDrag,
            "pagedrag": Self.pageDrag, "wiggle": Self.wiggle,
        ]
    }

    /// The pointer sweeping fast and wide across the window (a width about a
    /// second, up and down quicker), the sidebar's rows included,
    /// through the app's event queue as a hand's moves come, RATE moves a
    /// second (120; a gaming mouse sends 1000): what moving it costs.
    private static func wiggle(_ call: BenchCall) {
        guard call.testRun("it would move the pointer in your browser"), let window = call.browser.window else { return }
        let seconds = min(20, max(1, call.request.double("seconds") ?? 5))
        let rate = min(2000, max(30, call.request.double("rate") ?? 120))
        let size = window.frame.size
        let start = CACurrentMediaTime()
        var moves = 0
        // Ticks of 1/120 s, each with its share of the moves.
        let each = max(1, Int((rate / 120).rounded()))
        func step() {
            let t = CACurrentMediaTime() - start
            guard t < seconds else { return call.answer(["moves": moves]) }
            for n in 0..<each {
                let s = t + Double(n) / rate
                let point = NSPoint(
                    x: size.width * (0.5 + 0.45 * sin(s * 3.1)), y: size.height * (0.5 + 0.4 * sin(s * 7.3)))
                BenchInput.mouse(.mouseMoved, at: point, in: window).map { NSApp.postEvent($0, atStart: false) }
                moves += 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 120) { step() }
        }
        step()
    }

    /// A key on the whole app, through its event queue, so app shortcuts see
    /// it first; "repeat" among the modifiers makes it an auto-repeat.
    private static func press(_ call: BenchCall) {
        guard call.testRun("it would press keys in your browser") else { return }
        guard let code = call.request.int("code"), let characters = call.request.string("chars") else {
            return call.fail("press needs a key code and the characters it types")
        }
        let mods = call.request.modifiers
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            let event = BenchInput.key(
                kind, characters, code: UInt16(code), flags: BenchInput.flags(mods), in: NSApp.keyWindow ?? AppDelegate.window,
                repeats: mods.contains("repeat"))
            event.map { NSApp.postEvent($0, atStart: false) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            call.answer(["active": call.browser.active.map { BenchWire.short($0.id) } ?? ""])
        }
    }

    /// Keys straight to a tab's page, counting those the page left unused
    /// and WebKit sent back to the app.
    private static func key(_ call: BenchCall) {
        guard call.testRun("it would type into your page"), let tab = call.tab() else { return }
        guard let text = call.request.string("text") else { return call.fail("key needs some text") }
        BenchRoom.house(tab)
        let view = tab.web
        view.window?.makeFirstResponder(view)
        let quietedBefore = PageView.quieted
        var pressed: [NSEvent] = []
        var sentBack = 0
        let watch = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if pressed.contains(where: { PageView.same($0, event) }) { sentBack += 1 }
            return event
        }
        // Arrows as the keyboard sends them: function-key characters.
        let arrows: [Character: (String, UInt16)] = [
            "←": ("\u{F702}", 123), "→": ("\u{F703}", 124), "↑": ("\u{F700}", 126), "↓": ("\u{F701}", 125),
        ]
        let sunkBefore = PageKeySink.caught
        for character in text {
            let (chars, code) = arrows[character] ?? (String(character), BenchWire.keyCode(for: character))
            let flags: NSEvent.ModifierFlags = arrows[character] == nil ? [] : [.function, .numericPad]
            if let down = BenchInput.key(.keyDown, chars, code: code, flags: flags, in: view.window) {
                pressed.append(down)
                view.keyDown(with: down)
            }
            BenchInput.key(.keyUp, chars, code: code, flags: flags, in: view.window).map(view.keyUp)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            watch.map(NSEvent.removeMonitor)
            call.answer([
                "typed": text, "sentBackUnused": sentBack, "quieted": PageView.quieted - quietedBefore,
                "beepsSpared": PageKeySink.caught - sunkBefore,
            ])
        }
    }

    /// ⌘ and a key while the page has the keyboard, as AppKit would send it
    /// to a key window: the app's handling first, then the page's. Says who
    /// took it and what changed.
    private static func keyEquivalent(_ call: BenchCall) {
        guard call.testRun() else { return }
        let browser = call.browser
        guard let web = browser.active?.built, let window = web.window, let characters = call.request.string("chars"),
            let code = call.request.int("code")
        else { return call.fail("keyeq needs a loaded tab, the characters and the key code") }
        window.makeFirstResponder(web)
        let flags = BenchInput.flags(call.request.modifiers.union(["cmd"]))
        guard let event = BenchInput.key(.keyDown, characters, code: UInt16(code), flags: flags, in: window) else {
            return call.fail("no event")
        }
        let before = (finding: browser.finder.showing, field: browser.editing, folded: browser.folded)
        var firstPass = "app"
        if ContentView.keyHook?(event) != nil {
            firstPass = "page"
            _ = web.performKeyEquivalent(with: event)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            web.evaluateJavaScript("JSON.stringify(window.__keys || [])") { seen, _ in
                MainActor.assumeIsolated {
                    call.answer([
                        "firstPass": firstPass, "pageSaw": seen as? String ?? "", "finding": [before.finding, browser.finder.showing],
                        "fieldUp": [before.field, browser.editing], "folded": [before.folded, browser.folded],
                    ])
                }
            }
        }
    }

    /// What's under a point of the window (from its top left), and whether
    /// dragging there moves the window; or a middle click or double click there.
    private static func hit(_ call: BenchCall) {
        guard let window = AppDelegate.window, let frame = window.contentView?.superview, let x = call.request.double("x"),
            let y = call.request.double("y")
        else { return call.fail("hit needs an x and a y") }
        let point = NSPoint(x: x, y: Double(window.frame.height) - y)
        let hit = frame.hitTest(frame.convert(point, from: nil))
        let name = hit.map { String("\(type(of: $0))".prefix(60)) } ?? ""
        if call.request.flag("middle") { return middleClick(call, at: point, in: window, frame: frame) }
        if let pick = call.request.string("menu") { return contextMenu(call, at: point, in: window, picking: pick) }
        // A press held a fifth of a second, as a hand's click: when the tab
        // in front changed after it went down, and whether before it came up.
        if call.request.flag("hold") {
            guard call.testRun(), let down = BenchInput.mouse(.leftMouseDown, at: point, in: window, clicks: 1) else { return }
            let browser = call.browser, before = browser.activeID, start = CACurrentMediaTime()
            var switched: Double?
            let watch = browser.$activeID.dropFirst().sink { _ in switched = switched ?? (CACurrentMediaTime() - start) * 1000 }
            window.sendEvent(down)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                let held = switched
                BenchInput.mouse(.leftMouseUp, at: point, in: window, clicks: 1).map(window.sendEvent)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    watch.cancel()
                    call.answer([
                        "view": name, "switched": browser.activeID != before, "whileHeldMs": held.map { Int($0) } ?? -1,
                        "afterMs": switched.map { Int($0) } ?? -1,
                    ])
                }
            }
            return
        }
        // Pressed there and dragged 60 points down by hand: the order of the
        // tabs before and after, to see the row went along.
        if call.request.flag("drag") {
            guard call.testRun() else { return }
            let browser = call.browser, before = browser.tabs.map(\.id)
            let steps: [(NSEvent.EventType, CGFloat)] =
                [(.leftMouseDown, 0)] + (1...12).map { (.leftMouseDragged, CGFloat($0) * 60 / 12) } + [(.leftMouseUp, 60)]
            for (n, (kind, dy)) in steps.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(n) / 60) {
                    let at = NSPoint(x: point.x, y: point.y - dy)
                    // The pointer goes along: a drag asks it whether the tab left its list.
                    let screen = window.convertPoint(toScreen: at)
                    CGWarpMouseCursorPosition(CGPoint(x: screen.x, y: (window.screen?.frame.maxY ?? 0) - screen.y))
                    BenchInput.mouse(kind, at: at, in: window, clicks: 1).map(window.sendEvent)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(steps.count) / 60 + 0.6) {
                call.answer(["view": name, "moved": browser.tabs.map(\.id) != before])
            }
            return
        }
        if call.request.flag("double") || call.request.flag("click") {
            guard call.testRun() else { return }
            let before = window.frame
            // Through the window, as a person's clicks come, so event monitors
            // see them too; `direct` hands them to the view underneath.
            for clicks in call.request.flag("click") ? [1] : [1, 2] {
                for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = BenchInput.mouse(kind, at: point, in: window, clicks: clicks) else { continue }
                    if call.request.flag("direct") {
                        kind == .leftMouseDown ? hit?.mouseDown(with: event) : hit?.mouseUp(with: event)
                    } else {
                        window.sendEvent(event)
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                let after = window.frame
                call.answer([
                    "view": name, "before": [Int(before.width), Int(before.height)], "after": [Int(after.width), Int(after.height)],
                    "zoomed": window.isZoomed,
                ])
            }
            return
        }
        call.answer([
            "view": name, "canMoveWindow": hit?.mouseDownCanMoveWindow ?? false, "windowMovable": window.isMovable,
            "titleBar": y <= Double(window.frame.height - window.contentLayoutRect.height),
        ])
    }

    /// A right click there, and the item of its menu titled `pick` chosen as
    /// a click on it would: the menu's tracking ends, then the item's action
    /// is sent. Answers with the menus that opened meanwhile, and where the
    /// share menu pointed if it was Share… (Browser.sharedAt).
    private static func contextMenu(_ call: BenchCall, at point: NSPoint, in window: NSWindow, picking pick: String) {
        guard call.testRun() else { return }
        var picked = "no menu"
        // Every menu that opens meanwhile, and whether it has closed: the
        // share menu is one too.
        var menus: [(menu: NSMenu, opened: String, closed: String?)] = []
        let stamp = { String(format: "%.3f", Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1000)) }
        let center = NotificationCenter.default
        let begin = center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            nonisolated(unsafe) let menu = note.object as? NSMenu
            MainActor.assumeIsolated {
                guard let menu, menu.supermenu == nil else { return }
                menus.append((menu, stamp(), nil))
                // The right click's menu only, not the ones it opens.
                guard menus.count == 1 else { return }
                // As a person takes a moment to pick; a run loop timer, as the
                // main queue waits while a menu tracks. Looked for then: the
                // page's items go in after tracking begins.
                let timer = Timer(timeInterval: 0.25, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        // "Item", or "Submenu>Item".
                        let path = pick.split(separator: ">", maxSplits: 1).map(String.init)
                        guard let index = menu.items.firstIndex(where: { $0.title.hasPrefix(path[0]) }) else {
                            // What it has: ▣ an image (◻ a template one), ◧ an icon in the title.
                            let has: [String] = menu.items.map { item in
                                let image = item.image.map { $0.isTemplate ? "◻ " : "▣ " } ?? ""
                                let titled = item.attributedTitle ?? NSAttributedString()
                                let inTitle = titled.containsAttachments(in: NSRange(location: 0, length: titled.length)) ? "◧ " : ""
                                let id = item.identifier.map { " [\($0.rawValue)]" } ?? ""
                                return image + inTitle + item.title + id + " " + String(describing: type(of: item))
                            }
                            picked = "no \(pick); has \(has)"
                            return menu.cancelTracking()
                        }
                        menu.cancelTracking()
                        guard path.count == 2 else {
                            picked = menu.items[index].title
                            return menu.performActionForItem(at: index)
                        }
                        let sub = menu.items[index].submenu
                        guard let sub, let inner = sub.items.firstIndex(where: { $0.title.hasPrefix(path[1]) }) else {
                            picked = "no \(pick); has \(sub?.items.map(\.title) ?? [])"
                            return
                        }
                        picked = "\(menu.items[index].title)>\(sub.items[inner].title)"
                        sub.performActionForItem(at: inner)
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        let end = center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: nil) { note in
            nonisolated(unsafe) let menu = note.object as? NSMenu
            MainActor.assumeIsolated {
                if let index = menus.lastIndex(where: { $0.menu === menu && $0.closed == nil }) { menus[index].closed = stamp() }
            }
        }
        Browser.sharedAt = ""
        // The answer from a run loop timer too, as the share menu may still be
        // tracking; then whatever is still open is closed.
        let answer = Timer(timeInterval: 2, repeats: false) { _ in
            MainActor.assumeIsolated {
                center.removeObserver(begin)
                center.removeObserver(end)
                call.answer([
                    "picked": picked, "sharedAt": Browser.sharedAt,
                    "menus": menus.map { "\($0.menu.items.first?.title ?? "?"): opened \($0.opened), closed \($0.closed ?? "STILL OPEN")" },
                ])
                for open in menus where open.closed == nil { open.menu.cancelTracking() }
            }
        }
        RunLoop.main.add(answer, forMode: .common)
        for kind in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            BenchInput.mouse(kind, at: point, in: window).map(window.sendEvent)
        }
    }

    /// To the topmost middle-click catcher there (MiddleClick in TabGestures).
    private static func middleClick(_ call: BenchCall, at point: NSPoint, in window: NSWindow, frame: NSView) {
        guard call.testRun() else { return }
        func catcher(in view: NSView) -> NSView? {
            for sub in view.subviews.reversed() { if let found = catcher(in: sub) { return found } }
            return String(describing: type(of: view)).contains("Catch") && view.convert(view.bounds, to: nil).contains(point) ? view : nil
        }
        guard let target = catcher(in: frame) else { return call.fail("nothing catches the middle button there") }
        let before = call.browser.tabs.count
        BenchInput.mouse(.otherMouseDown, at: point, in: window).map(target.otherMouseDown)
        BenchInput.mouse(.otherMouseUp, at: point, in: window).map(target.otherMouseUp)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { call.answer(["tabsBefore": before, "tabsAfter": call.browser.tabs.count]) }
    }

    /// Text into the address field, pasted whole or typed a character at a
    /// time, timing each until the run loop next rests (SwiftUI and the Core
    /// Animation commit included); with go, then submitted and timed until
    /// the page starts loading.
    private static func field(_ call: BenchCall) {
        guard call.testRun("it would type into your browser") else { return }
        guard let text = call.request.string("text"), !text.isEmpty else { return call.fail("field needs some text") }
        let browser = call.browser
        let pieces = call.request.flag("type") ? text.map(String.init) : [text]
        if browser.fieldShowing { browser.field.askFocus() } else { browser.edit() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            guard let field = BenchInput.addressField(in: AppDelegate.window?.contentView),
                let editor = field.currentEditor() as? NSTextView
            else {
                return call.fail("the address field has no editor")
            }
            var times: [[Double]] = []
            @MainActor func next(_ index: Int) {
                guard index < pieces.count else {
                    let out: [String: Any] = [
                        "field": field.stringValue, "typed": browser.field.typed, "offers": browser.field.offers.map(\.key), "ms": times,
                    ]
                    return call.request.flag("go") ? submit(call, adding: out) : call.answer(out)
                }
                let start = CACurrentMediaTime()
                editor.insertText(pieces[index], replacementRange: NSRange(location: NSNotFound, length: 0))
                let inserted = (CACurrentMediaTime() - start) * 1000
                BenchInput.whenResting(since: start) { rested in
                    times.append([inserted, rested])
                    DispatchQueue.main.async { next(index + 1) }
                }
            }
            next(0)
        }
    }

    private static func submit(_ call: BenchCall, adding out: [String: Any]) {
        guard let tab = call.browser.active else { return call.answer(out) }
        var out = out
        out["viewWasBuilt"] = tab.built != nil
        BenchInput.timeLoad(of: tab, doing: { call.browser.submit() }) { returned, rested, loading in
            out["returned"] = returned
            out["rested"] = rested
            out["loading"] = loading
            call.answer(out)
        }
    }

    /// A bookmark opened the way the bookmarks list opens it, timed; "new"
    /// opens it in a new tab with no page yet.
    private static func bookmark(_ call: BenchCall) {
        guard call.testRun("it would load a page in your tab") else { return }
        guard let url = call.request.string("url").flatMap(Address.url(from:)) else { return call.fail("bookmark needs a url") }
        let browser = call.browser
        if call.request.flag("new") { browser.newTab() }
        guard let tab = browser.active else { return call.fail("no tab to open it in") }
        browser.bookmarksOpen = true
        let built = tab.built != nil
        BenchInput.timeLoad(of: tab, doing: { browser.pickBookmark(url) }) { returned, rested, loading in
            call.answer([
                "returned": returned, "loading": loading, "rested": rested, "viewWasBuilt": built, "listStillOpen": browser.bookmarksOpen,
                "sameTab": browser.active?.id == tab.id,
            ])
        }
    }

    /// The Bookmarks menu as it's about to open, and its first folder; with
    /// open, that folder's first bookmark picked.
    private static func menu(_ call: BenchCall) {
        guard call.testRun() else { return }
        guard let main = NSApp.mainMenu, let menu = main.items.first(where: { $0.title == "Bookmarks" })?.submenu else {
            return call.fail("no Bookmarks menu")
        }
        let before = menu.items.count
        let start = CACurrentMediaTime()
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: main)
        let filled = (CACurrentMediaTime() - start) * 1000
        menu.delegate?.menuNeedsUpdate?(menu)
        let folder = menu.items.first { $0.submenu != nil && $0.tag != 0 }?.submenu
        folder.map { $0.delegate?.menuNeedsUpdate?($0) }
        if call.request.flag("open"), let folder, let first = folder.items.firstIndex(where: { $0.representedObject is URL }) {
            folder.performActionForItem(at: first)
        }
        call.answer([
            "delegate": menu.delegate.map { "\(type(of: $0))" } ?? "none", "before": before, "after": menu.items.count,
            "ours": BookmarkMenu.shared.count, "fillMs": filled, "titles": menu.items.prefix(8).map { $0.isSeparatorItem ? "—" : name($0) },
            "firstFolder": folder?.items.prefix(4).map(name) ?? [], "active": call.browser.active?.address?.absoluteString ?? "",
        ])
    }

    /// A menu of the menu bar by title: its items, and each submenu's. `pick`,
    /// a path such as "User Agent>Firefox — macOS", chooses that item.
    private static func menuBar(_ call: BenchCall) {
        guard call.testRun() else { return }
        let title = call.request.string("title") ?? ""
        guard let main = NSApp.mainMenu, let menu = main.items.first(where: { $0.title == title })?.submenu else {
            return call.fail("no \(title) menu")
        }
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: main)
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        let list = { (menu: NSMenu) -> [String] in
            menu.items.map { item -> String in
                guard !item.isSeparatorItem else { return "—" }
                // ▣ an image, ◧ an icon in the title (BookmarkMenu.title).
                let titled = item.attributedTitle ?? NSAttributedString()
                let inTitle: Bool = titled.containsAttachments(in: NSRange(location: 0, length: titled.length))
                let marks = (item.state == .on ? "✓ " : "") + (item.image == nil ? "" : "▣ ") + (inTitle ? "◧ " : "")
                return marks + name(item) + (item.isEnabled ? "" : " (off)")
            }
        }
        var subs: [String: [String]] = [:]
        for item in menu.items { if let sub = item.submenu { sub.delegate?.menuNeedsUpdate?(sub); subs[name(item)] = list(sub) } }
        if let pick = call.request.string("pick"), !pick.isEmpty {
            var at = menu
            let steps = pick.split(separator: ">").map(String.init)
            for (index, step) in steps.enumerated() {
                guard let found = at.items.firstIndex(where: { name($0) == step }) else { return call.fail("no item \(step)") }
                if index == steps.count - 1 { at.performActionForItem(at: found) } else if let sub = at.items[found].submenu { at = sub }
            }
        }
        let delegate: String = menu.delegate.map { String(describing: type(of: $0)) } ?? "none"
        call.answer(["items": list(menu), "submenus": subs, "delegate": delegate])
    }

    /// An item's title without the icon leading it (BookmarkMenu.title).
    private static func name(_ item: NSMenuItem) -> String {
        item.title.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FFFC}").union(.whitespaces))
    }

    /// A sideways two-finger swipe on the page: `dx` points in `steps`
    /// phased scroll events over `ms`. Says the address before and after.
    private static func pull(_ call: BenchCall) {
        guard call.testRun() else { return }
        guard let tab = call.browser.active, let web = tab.built, let dx = call.request.double("dx") else {
            return call.fail("pull needs a loaded tab and a distance")
        }
        let steps = max(2, call.request.int("steps") ?? 10)
        let seconds = max(1, call.request.double("ms") ?? 200) / 1000
        let before = tab.address?.absoluteString ?? ""
        BenchInput.scroll(web, phase: .began, by: 0)
        for n in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds * Double(n) / Double(steps)) {
                BenchInput.scroll(web, phase: .changed, by: dx / Double(steps))
                if n == steps { BenchInput.scroll(web, phase: .ended, by: 0) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 1.2) {
            call.answer(["before": before, "after": tab.address?.absoluteString ?? ""])
        }
    }

    /// The window's top left corner put at X, Y on the main screen (from its
    /// top left), without bringing the app forward.
    private static func move(_ call: BenchCall) {
        guard call.testRun("it would move your window") else { return }
        guard let window = AppDelegate.window, let screen = NSScreen.screens.first, let x = call.request.double("x"),
            let y = call.request.double("y")
        else { return call.fail("move needs a window and a place") }
        window.setFrameTopLeftPoint(NSPoint(x: screen.frame.minX + x, y: screen.frame.maxY - y))
        window.orderFrontRegardless()
        call.answer(["frame": [Int(window.frame.minX), Int(window.frame.minY), Int(window.frame.width), Int(window.frame.height)]])
    }

    /// A tab dragged along the strip or the sidebar by DISTANCE points, through
    /// the same steps as a pointer's drag (ScriptedDrag): a background window
    /// takes no gestures, and bringing it forward would take the keyboard.
    private static func tabDrag(_ call: BenchCall) {
        guard call.testRun("it would reorder your tabs") else { return }
        guard let tab = call.tab(), let distance = call.request.double("distance") else {
            return call.fail("tabdrag needs a tab and a distance")
        }
        let seconds = max(0.05, (call.request.double("ms") ?? 700) / 1000)
        // Along a row or a column, whichever the tab is in.
        ScriptedDrag.shared.play(tab.id, by: CGSize(width: distance, height: distance), over: seconds) {
            call.answer(["order": call.browser.tabs.map { BenchWire.short($0.id) }])
        }
    }

    /// A tab dragged from its list onto the page, to X, Y from the window's
    /// top left, and let go there: where it splits in, as a pointer's would.
    private static func pageDrag(_ call: BenchCall) {
        guard call.testRun("it would split your tabs") else { return }
        guard let tab = call.tab(), let x = call.request.double("x"), let y = call.request.double("y"), let window = call.browser.window,
            let content = window.contentView
        else { return call.fail("pagedrag needs a tab and a place") }
        let screen = { (x: CGFloat, y: CGFloat) in window.convertPoint(toScreen: NSPoint(x: x, y: content.bounds.height - y)) }
        let from = screen(40, y), to = screen(x, y)
        let seconds = max(0.05, (call.request.double("ms") ?? 700) / 1000)
        var shown = ""
        ScriptedDrag.shared.play(
            tab.id, by: CGSize(width: 0, height: 8), over: seconds,
            along: { part in
                if let hover = call.browser.splitHover { shown = "\(hover.side) of \(BenchWire.short(hover.target))" }
                return NSPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)
            }
        ) {
            ScriptedDrag.shared.pointer = nil
            let group = call.browser.group(of: tab.id).flatMap { call.browser.splits[$0] }
            call.answer([
                "active": call.browser.active.map { BenchWire.short($0.id) } ?? "",
                "split": group?.ids.map { id in call.browser.tab(id).map { $0.isBlank ? "new" : BenchWire.short(id) } ?? "?" } ?? [],
                "fieldAsked": call.browser.field.focusRequest,
                // Where the page said it would go, last.
                "shown": shown,
            ])
        }
    }

    /// The window dragged to a size a frame at a time, as a live resize.
    private static func resize(_ call: BenchCall) {
        guard call.testRun("it would move your window") else { return }
        guard let window = AppDelegate.window, let width = call.request.double("width"), let height = call.request.double("height") else {
            return call.fail("resize needs a width and a height")
        }
        let steps = max(1, call.request.int("steps") ?? 12)
        let from = window.frame
        func step(_ n: Int) {
            window.setFrame(BenchWire.resized(from, to: CGSize(width: width, height: height), CGFloat(n) / CGFloat(steps)), display: true)
            guard n == steps else { return DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { step(n + 1) } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                call.answer(["size": [Int(window.frame.width), Int(window.frame.height)], "lights": BenchCall.lights(of: window)])
            }
        }
        step(1)
    }
}

/// Events and timings for the bench.
@MainActor
enum BenchInput {
    static func flags(_ names: Set<String>) -> NSEvent.ModifierFlags {
        let known: [String: NSEvent.ModifierFlags] = [
            "cmd": .command, "shift": .shift, "ctrl": .control, "opt": .option, "fn": [.function, .numericPad],
        ]
        return names.reduce(into: []) { flags, name in
            if let flag = known[name] { flags.insert(flag) }
        }
    }

    static func key(
        _ kind: NSEvent.EventType, _ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = [], in window: NSWindow?,
        repeats: Bool = false
    ) -> NSEvent? {
        NSEvent.keyEvent(
            with: kind, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeats && kind == .keyDown,
            keyCode: code)
    }

    static func mouse(
        _ kind: NSEvent.EventType, at point: NSPoint, in window: NSWindow, flags: NSEvent.ModifierFlags = [], clicks: Int = 1
    ) -> NSEvent? {
        let down = [.leftMouseDown, .otherMouseDown].contains(kind)
        return NSEvent.mouseEvent(
            with: kind, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: clicks, pressure: down ? 1 : 0)
    }

    enum Phase: Int64 { case began = 1, changed = 2, ended = 4 }

    /// A trackpad scroll event, sideways.
    static func scroll(_ view: NSView, phase: Phase, by delta: Double) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: Int32(delta), wheel3: 0)
        else { return }
        // kCGScrollWheelEventIsContinuous, …ScrollPhase and …PointDeltaAxis2.
        event.setIntegerValueField(CGEventField(rawValue: 88)!, value: 1)
        event.setIntegerValueField(CGEventField(rawValue: 99)!, value: phase.rawValue)
        event.setIntegerValueField(CGEventField(rawValue: 97)!, value: Int64(delta))
        NSEvent(cgEvent: event).map(view.scrollWheel)
    }

    /// Every view of a kind under `view`, depth first.
    static func views<Kind: NSView>(of kind: Kind.Type, in view: NSView) -> [Kind] {
        view.subviews.flatMap { (($0 as? Kind).map { [$0] } ?? []) + views(of: kind, in: $0) }
    }

    /// Two fingers flicking down the page and letting go, a frame at a time:
    /// 150 ms of fingers, then a second of momentum, the phases a trackpad gives.
    static func flick(_ view: NSView, points: Double = 900) {
        var steps: [(dy: Double, phase: Int64, momentum: Int64)] = [(0, 1, 0)]
        for i in 1...18 { steps.append((-points * 0.4 / 9 * 0.64 * sin(Double(i) / 18 * .pi / 2), 2, 0)) }
        steps.append((0, 4, 0))
        // Momentum goes the way the fingers went, whichever way that is.
        let way: Double = points < 0 ? -1 : 1
        var speed = abs(points) * 0.6 * 0.05
        steps.append((-way * speed, 0, 1))
        while speed > 0.5 {
            speed *= 0.95
            steps.append((-way * speed, 0, 2))
        }
        steps.append((0, 0, 3))
        for (n, step) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(n) / 120) {
                guard
                    let event = CGEvent(
                        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(step.dy), wheel2: 0, wheel3: 0)
                else { return }
                // kCGScrollWheelEventIsContinuous, …ScrollPhase, …MomentumPhase and …PointDeltaAxis1.
                event.setIntegerValueField(CGEventField(rawValue: 88)!, value: 1)
                event.setIntegerValueField(CGEventField(rawValue: 99)!, value: step.phase)
                event.setIntegerValueField(CGEventField(rawValue: 123)!, value: step.momentum)
                event.setIntegerValueField(CGEventField(rawValue: 96)!, value: Int64(step.dy))
                let middle = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
                event.location =
                    view.window.map { window in
                        let point = window.convertPoint(toScreen: view.convert(middle, to: nil))
                        return CGPoint(x: point.x, y: (window.screen?.frame.maxY ?? 0) - point.y)
                    } ?? .zero
                // To the list itself: its scrolling timed, not how AppKit routes a
                // person's scroll to it (that needs the real pointer over it).
                NSEvent(cgEvent: event).map(view.scrollWheel)
            }
        }
    }

    /// The address field's text field, wherever it is in `view`.
    static func addressField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.delegate is AddressField.Coordinator { return field }
        return view.subviews.lazy.compactMap(addressField).first
    }

    /// Milliseconds from `start` until the main run loop next rests, after
    /// everything that runs before it waits (the Core Animation commit too).
    static func whenResting(since start: CFTimeInterval, _ then: @escaping @MainActor (Double) -> Void) {
        var observer: CFRunLoopObserver?
        observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max) { _, _ in
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            let rested = (CACurrentMediaTime() - start) * 1000
            MainActor.assumeIsolated { then(rested) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    /// Times `doing`: until it returns, until the run loop rests, and until
    /// the tab starts loading (-1 if it hadn't a second after resting).
    static func timeLoad(
        of tab: Tab, doing: () -> Void, then: @escaping @MainActor (_ returned: Double, _ rested: Double, _ loading: Double) -> Void
    ) {
        let start = CACurrentMediaTime()
        var loading: Double?
        let watch = tab.$loading.first(where: { $0 }).sink { _ in loading = (CACurrentMediaTime() - start) * 1000 }
        doing()
        let returned = (CACurrentMediaTime() - start) * 1000
        whenResting(since: start) { rested in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                watch.cancel()
                then(returned, rested, loading ?? -1)
            }
        }
    }
}
