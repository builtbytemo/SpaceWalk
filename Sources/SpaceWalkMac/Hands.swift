import AppKit
import ApplicationServices
import FreefallClient
import FreefallCore
import SpaceWalkCore

/// Does one step at a time. Accessibility first; tagged input events when an app offers nothing better.
/// Every event is posted inside the gate, so nothing leaves after a stop.
public final class Hands: @unchecked Sendable {
    let reader: ScreenReader
    let apps: AppIndex
    let poster: EventPoster
    private let queue = DispatchQueue(label: "spacewalk.hands", qos: .userInteractive)
    private let lock = NSLock()
    private var held: (button: MouseButton, from: CGPoint)?
    /// "%s" is the query. The user can choose another engine.
    public var searchURL = "https://www.google.com/search?q=%s"
    /// Set by tests: false means no web page is ever opened.
    public var mayOpenWeb = true
    /// True while the hands use the real pointer.
    public private(set) var usingPointer = false

    public init(reader: ScreenReader, apps: AppIndex, poster: EventPoster = CGEventPoster()) {
        self.reader = reader; self.apps = apps; self.poster = poster
    }

    /// Called by the gate the moment it closes. A half-finished drag goes back to where it started before letting go.
    public func letGo() {
        lock.lock()
        let h = held
        held = nil
        lock.unlock()
        guard let h else { return }
        try? poster.post(OSEvent(.mouseDrag, x: h.from.x, y: h.from.y, button: h.button), to: .system)
        try? poster.post(OSEvent(.mouseUp, x: h.from.x, y: h.from.y, button: h.button), to: .system)
    }
    public var isHolding: Bool { lock.lock(); defer { lock.unlock() }; return held != nil }

    struct Trouble: Error { let why: String }

    public func perform(_ a: Action, on e: Element?, to other: Element?, screen: ScreenState, token: DispatchGate.Token, gate: DispatchGate) async -> Outcome {
        await withCheckedContinuation { k in
            queue.async {
                InjectedInput.shared.begin()
                defer { InjectedInput.shared.end(); self.usingPointer = false }
                do { k.resume(returning: Outcome(ok: true, effect: try self.act(a, e, other, screen, token, gate))) }
                catch is DispatchGate.Closed { self.letGo(); k.resume(returning: Outcome(ok: false, effect: "stopped", closed: true)) }
                catch let t as Trouble { self.letGo(); k.resume(returning: Outcome(ok: false, effect: t.why)) }
                catch { self.letGo(); k.resume(returning: Outcome(ok: false, effect: "\(error)")) }
            }
        }
    }

    // MARK: helpers (hands queue)

    private func sleep(_ ms: Double) { usleep(useconds_t(ms * 1000)) }
    private func until(_ ms: Double, every: Double = 8, _ t: DispatchGate.Token, _ g: DispatchGate, _ ok: () -> Bool) -> Bool {
        let end = Clock.ms() + ms
        repeat { if ok() { return true }; if !g.valid(t) { return false }; sleep(every) } while Clock.ms() < end
        return ok()
    }
    /// The element's place right now, not where it was when the plan was made.
    private func spot(_ e: Element, _ pid: pid_t) throws -> CGPoint {
        var f = e.frame
        if let n = reader.node(e.id) {
            guard let now = n.frame, now.width > 0 else { throw Trouble(why: "it is no longer on screen") }
            f = now
        }
        return CGPoint(x: f.midX, y: f.midY)
    }
    private static let controls: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXLink", "AXMenuItem", "AXTextField", "AXTextArea", "AXSlider", "AXDisclosureTriangle", "AXComboBox"]
    private static func above(_ n: AXNode, _ limit: Int) -> [AXNode] {
        var out: [AXNode] = [], c = n.parent
        while let x = c, out.count < limit, x.role != "AXApplication" { out.append(x); c = x.parent }
        return out
    }
    /// Where to press for this element, and proof that pressing there reaches it and nothing else.
    /// A row that is scrolled away still has a place, and a button may be drawn over it.
    private func aim(_ e: Element, _ pid: pid_t, _ t: DispatchGate.Token, _ g: DispatchGate) throws -> CGPoint {
        var p = try spot(e, pid)
        let node = reader.node(e.id)
        if let node {
            let around = Self.above(node, 40)
            func view() -> CGRect { around.filter { $0.role == "AXScrollArea" }.compactMap(\.frame).reduce(CGRect.infinite) { $0.isInfinite ? $1 : $0.intersection($1) } }
            var v = view()
            if !v.isInfinite, !v.contains(p) {
                try g.admit(t, "scroll into view")
                if !node.perform("AXScrollToVisible") { _ = node.children.first?.perform("AXScrollToVisible") }
                _ = until(350, t, g) { node.frame.map { v.contains(CGPoint(x: $0.midX, y: $0.midY)) } ?? false }
                v = view()
                // Not every list knows how to do that. Turn the wheel over it instead, looking after each notch.
                var last = CGFloat.infinity
                for _ in 0..<60 {
                    guard let f = node.frame, !v.contains(CGPoint(x: f.midX, y: f.midY)), !v.isNull, v.height > 12 else { break }
                    let off = f.midY - v.midY
                    if abs(off) >= last { break }       // it no longer gets closer
                    last = abs(off)
                    usingPointer = true
                    try clear(CGPoint(x: v.midX, y: v.midY), pid)
                    try g.post(t, "scroll into view") { try poster.post(OSEvent(.scroll, x: v.midX, y: v.midY, dx: 0, dy: -Int(max(-6, min(6, (off / 20).rounded(.awayFromZero))))), to: .system) }
                    let y = f.midY
                    _ = until(150, t, g) { node.frame.map { abs($0.midY - y) > 1 } ?? true }
                    sleep(30)
                }
                guard let f = node.frame else { throw Trouble(why: "it is no longer on screen") }
                let seen = f.intersection(v)
                guard !seen.isNull, seen.width >= 6, seen.height >= 6 else { throw Trouble(why: "it is scrolled out of sight; scroll to it first") }
                p = CGPoint(x: seen.midX, y: seen.midY)
            }
        }
        guard let hit = AXNode.application(pid: pid).element(at: p) else { return p }
        let chain = [hit] + Self.above(hit, 12)
        guard let c = chain.first(where: { Self.controls.contains($0.role) }) else { return p }
        // The last look before the button goes down. If a serious control is what would be pressed, it must be the very thing
        // the rules were asked about, and not something around it, inside it, or a picture of it.
        let name = c.title.isEmpty ? (c.string(kAXDescriptionAttribute) ?? "") : c.title
        let itself = node.map { CFEqual($0.element, c.element) } ?? false
        let box = chain.first { $0.role == "AXSheet" || ["AXDialog", "AXSystemDialog"].contains($0.subrole ?? "") }
        let real = Element(id: "", role: c.role == "AXLink" ? "link" : "button", label: name, dialog: box.map { ScreenReader.words(under: $0.element, limit: 60) })
        if !itself, Safety.consequence(of: real, on: ScreenState()) != nil { throw Trouble(why: "“\(name)” is at that spot; click that button itself if you mean it") }
        if let node, !chain.contains(where: { CFEqual($0.element, node.element) }), !Self.above(node, 12).contains(where: { CFEqual($0.element, c.element) }) {
            throw Trouble(why: "“\(name.isEmpty ? c.role : name)” is at that spot instead")
        }
        return p
    }
    /// Something else on top would get the click instead.
    private func clear(_ p: CGPoint, _ pid: pid_t) throws {
        let me = ProcessInfo.processInfo.processIdentifier
        if let owner = Apps.pidAt(p, excluding: [me]), owner != pid { throw Trouble(why: "another window covers it") }
    }
    private func frontPid() -> pid_t? { AXNode.systemWide.attr(kAXFocusedApplicationAttribute).flatMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? AXNode($0 as! AXUIElement).pid : nil } ?? NSWorkspace.shared.frontmostApplication?.processIdentifier }

    private func keys(_ k: [String], _ t: DispatchGate.Token, _ g: DispatchGate) throws {
        var none = HeldState()
        let plan = try EventPlanner.plan(.press(keys: k), mapping: nil, held: &none)
        // The whole chord goes out under one lock: a stop can never leave a key down.
        try g.post(t, "press \(k.joined(separator: "+"))") { try postBalanced(plan) }
    }
    private func postBalanced(_ events: [OSEvent]) throws {
        var down = [OSEvent]()
        do {
            for event in events {
                if event.kind == .keyDown || event.kind == .mouseDown { down.append(event) }
                try poster.post(event, to: .system)
                if event.kind == .keyUp || event.kind == .mouseUp {
                    down.removeAll { $0.keyCode == event.keyCode && $0.button == event.button }
                }
            }
        } catch {
            for var event in down.reversed() {
                event.kind = event.kind == .keyDown ? .keyUp : .mouseUp
                event.flags = 0
                try? poster.post(event, to: .system)
            }
            throw error
        }
    }

    private func click(_ p: CGPoint, _ b: MouseButton, _ n: Int, _ t: DispatchGate.Token, _ g: DispatchGate) throws {
        usingPointer = true
        try g.post(t, "move") { try poster.post(OSEvent(.mouseMove, x: p.x, y: p.y), to: .system) }
        sleep(12)
        for i in 1...n {
            try g.post(t, "click") {
                try postBalanced([OSEvent(.mouseDown, x: p.x, y: p.y, button: b, clickState: i),
                                  OSEvent(.mouseUp, x: p.x, y: p.y, button: b, clickState: i)])
            }
            if i < n { sleep(40) }
        }
    }

    // MARK: steps

    private func act(_ a: Action, _ e: Element?, _ other: Element?, _ s: ScreenState, _ t: DispatchGate.Token, _ g: DispatchGate) throws -> String {
        switch a {
        case .openApp(let name): return try open(name, t, g)
        case .openURL(let u): return try openURL(URL(string: u)!, s, t, g)
        case .webSearch(let q):
            let enc = q.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))) ?? q
            guard let u = URL(string: searchURL.replacingOccurrences(of: "%s", with: enc)) else { throw Trouble(why: "the search address is not valid") }
            return try openURL(u, s, t, g)
        case .openPath(let raw):
            let p = (raw as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: p) else { throw Trouble(why: "there is no file at \(raw)") }
            let ext = (p as NSString).pathExtension.lowercased()
            var dir: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: p, isDirectory: &dir)
            if ["command", "sh", "zsh", "tool", "terminal", "workflow", "scpt", "applescript", "pkg", "mpkg", "dmg", "jar", "py", "rb", "pl"].contains(ext) || (!dir.boolValue && FileManager.default.isExecutableFile(atPath: p)) {
                throw Trouble(why: "that file would run or install something, so open it yourself")
            }
            try g.admit(t, "open path")
            guard NSWorkspace.shared.open(URL(fileURLWithPath: p)) else { throw Trouble(why: "no app could open it") }
            return "opened"
        case .focusWindow(let title): return try focus(title, t, g)
        case .click(_, let b, let n):
            guard let e else { throw Trouble(why: "nothing to click") }
            return try press(e, b == "right" ? .right : .left, n, s, t, g)
        case .hover:
            guard let e else { throw Trouble(why: "nothing to point at") }
            let p = try spot(e, s.pid)
            usingPointer = true
            try g.post(t, "hover") { try poster.post(OSEvent(.mouseMove, x: p.x, y: p.y), to: .system) }
            sleep(120)
            return "pointer is there"
        case .scroll(_, let dx, let dy): return try scroll(e, dx, dy, s, t, g)
        case .drag:
            guard let e, let other else { throw Trouble(why: "nothing to drag") }
            return try drag(e, try aim(e, s.pid, t, g), try spot(other, s.pid), s, t, g)
        case .dragBy(_, let dx, let dy):
            guard let e else { throw Trouble(why: "nothing to drag") }
            let p = try aim(e, s.pid, t, g)
            return try drag(e, p, CGPoint(x: p.x + dx, y: p.y + dy), s, t, g)
        case .resizeWindow(let w, let h):
            guard let win = ScreenReader.window(of: .application(pid: s.pid)) else { throw Trouble(why: "there is no window") }
            try g.admit(t, "resize")
            var z = CGSize(width: w, height: h)
            guard win.set(kAXSizeAttribute, AXValueCreate(.cgSize, &z)!) else { throw Trouble(why: "this window cannot be resized") }
            let now = win.frame?.size ?? .zero
            return "window is now \(Int(now.width)) by \(Int(now.height))"
        case .moveWindow(let x, let y):
            guard let win = ScreenReader.window(of: .application(pid: s.pid)) else { throw Trouble(why: "there is no window") }
            try g.admit(t, "move window")
            var p = CGPoint(x: x, y: y)
            guard win.set(kAXPositionAttribute, AXValueCreate(.cgPoint, &p)!) else { throw Trouble(why: "this window cannot be moved") }
            return "window moved"
        case .type(_, let text, let replace): return try type(text, e, replace, s, t, g)
        case .select(_, let text):
            guard let e else { throw Trouble(why: "nothing to select") }
            return try select(e, text, s, t, g)
        case .press(let k):
            if frontPid() != s.pid { throw Trouble(why: "another app came to the front") }
            try keys(k, t, g)
            return "pressed"
        case .menu(let path): return try menu(path, s, t, g)
        case .wait(let ms, _): sleep(Double(min(ms, 50))); return ""
        case .say, .mark, .clearMarks, .ask, .answer, .blocked, .already, .done, .listen, .look: return ""
        }
    }

    private func open(_ name: String, _ t: DispatchGate.Token, _ g: DispatchGate) throws -> String {
        guard let url = apps.url(name) else { throw Trouble(why: "\(name) is not installed") }
        try g.admit(t, "open \(name)")
        if let r = apps.running(name), !r.isTerminated, r.bundleURL?.pathExtension != "app" {
            r.activate()      // a program that is not in a bundle can only be brought forward
        } else {
            let c = NSWorkspace.OpenConfiguration()
            c.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: c)
        }
        let up = until(8000, t, g) { apps.running(name).map { $0.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier || $0.isActive } ?? false }
        if !g.valid(t) { throw DispatchGate.Closed.stale }
        guard up, apps.running(name) != nil else { throw Trouble(why: "\(name) did not come to the front") }
        return "\(name) is in front"
    }

    private func openURL(_ u: URL, _ s: ScreenState, _ t: DispatchGate.Token, _ g: DispatchGate) throws -> String {
        guard mayOpenWeb else { throw Trouble(why: "there is no web here; use the app on screen") }
        let inBrowser = AppIndex.isBrowser(s.bundle)
        try g.admit(t, "open page")
        let c = NSWorkspace.OpenConfiguration()
        c.activates = true
        if inBrowser, let app = NSRunningApplication(processIdentifier: s.pid)?.bundleURL {
            NSWorkspace.shared.open([u], withApplicationAt: app, configuration: c)
        } else { NSWorkspace.shared.open(u, configuration: c) }
        let ok = until(6000, every: 25, t, g) {
            guard let f = NSWorkspace.shared.frontmostApplication, AppIndex.isBrowser(f.bundleIdentifier ?? "") else { return false }
            guard let w = ScreenReader.window(of: .application(pid: f.processIdentifier)) else { return false }
            let page = Self.webURL(w) ?? w.string(kAXDocumentAttribute).flatMap(URL.init(string:))
            return page?.standardized == u.standardized
        }
        if !g.valid(t) { throw DispatchGate.Closed.stale }
        guard ok else { throw Trouble(why: "could not verify the requested page") }
        return "page is open"
    }
    static func webURL(_ w: AXNode) -> URL? {
        guard let a = w.first(maxNodes: 250, where: { $0.role == "AXWebArea" }), let v = a.attr(kAXURLAttribute) else { return nil }
        return ((v as? URL) ?? (v as? String).flatMap(URL.init(string:)))
    }

    private func focus(_ title: String, _ t: DispatchGate.Token, _ g: DispatchGate) throws -> String {
        let want = ScreenState.fold(title).replacingOccurrences(of: "“", with: "")
        let me = ProcessInfo.processInfo.processIdentifier
        var hits: [(NSRunningApplication, AXNode, String)] = []
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && app.processIdentifier != me && !reader.excluded.contains(app.bundleIdentifier ?? "") {
            let ax = AXNode.application(pid: app.processIdentifier)
            AXUIElementSetMessagingTimeout(ax.element, 0.2)
            for w in ax.windows {
                let n = ScreenState.fold(w.title), full = ScreenState.fold("\(app.localizedName ?? ""): \(w.title)")
                if n == want || full == want { hits.insert((app, w, w.title), at: 0) } else if !want.isEmpty, full.contains(want) { hits.append((app, w, w.title)) }
            }
        }
        guard let h = hits.first else { throw Trouble(why: "no window is called “\(title)”") }
        try g.admit(t, "focus window")
        h.1.set(kAXMainAttribute, kCFBooleanTrue)
        h.1.perform(kAXRaiseAction)
        h.0.activate()
        let ok = until(1500, t, g) { NSWorkspace.shared.frontmostApplication?.processIdentifier == h.0.processIdentifier || h.0.isActive }
        if !ok { throw Trouble(why: "the window did not come forward") }
        return "“\(h.2)” is in front"
    }

    private func press(_ e: Element, _ b: MouseButton, _ n: Int, _ s: ScreenState, _ t: DispatchGate.Token, _ g: DispatchGate) throws -> String {
        let node = reader.node(e.id)
        if let node, b == .left, n == 1, ["button", "checkbox", "radio", "menuitem", "tab", "switch", "popup", "link", "stepper", "columnheader"].contains(e.role), node.actions.contains(kAXPressAction) {
            guard node.frame != nil else { throw Trouble(why: "it is no longer on screen") }
            if !node.enabled { throw Trouble(why: "it is disabled") }
            let before = node.value
            try g.admit(t, "press")
            AXUIElementSetMessagingTimeout(node.element, 1.0)
            let r = AXUIElementPerformAction(node.element, kAXPressAction as CFString)
            // A button that opens a dialog answers late; that is not a failure.
            if r == .success || r == .cannotComplete {
                if ["checkbox", "switch", "radio"].contains(e.role) {
                    _ = until(250, t, g) { node.value != before }
                    return "now \(node.value == "1" ? "on" : "off")"
                }
                return "pressed"
            }
            if r == .invalidUIElement { throw Trouble(why: "it is no longer on screen") }
        }
        let p = try aim(e, s.pid, t, g)
        try clear(p, s.pid)
        try click(p, b, n, t, g)
        return b == .right ? "menu requested" : "clicked"
    }

    private func scroll(_ e: Element?, _ dx: Int, _ dy: Int, _ s: ScreenState, _ t: DispatchGate.Token, _ g: DispatchGate) throws -> String {
        let live = ScreenReader.window(of: .application(pid: s.pid))?.frame ?? s.windowFrame
        var p = CGEvent(source: nil)?.location ?? .zero
        if let e { p = try spot(e, s.pid) } else if !live.contains(p) || (Apps.pidAt(p) ?? s.pid) != s.pid { p = CGPoint(x: live.midX, y: live.midY) }
        if p != CGEvent(source: nil)?.location {
            usingPointer = true
            try g.post(t, "move") { try poster.post(OSEvent(.mouseMove, x: p.x, y: p.y), to: .system) }
            sleep(10)
        }
        var x = dx, y = dy
        while x != 0 || y != 0 {
            let sx = max(-6, min(6, x)), sy = max(-6, min(6, y))
            // Positive wheel deltas move the content down on screen; ours mean "further down the page".
            try g.post(t, "scroll") { try poster.post(OSEvent(.scroll, x: p.x, y: p.y, dx: -sx, dy: -sy), to: .system) }
            x -= sx; y -= sy
            if x != 0 || y != 0 { sleep(12) }
        }
        return "scrolled"
    }

    private func drag(_ e: Element, _ a: CGPoint, _ b: CGPoint, _ s: ScreenState, _ t: DispatchGate.Token, _ g: DispatchGate) throws -> String {
        try clear(a, s.pid)
        usingPointer = true
        try g.post(t, "move") { try poster.post(OSEvent(.mouseMove, x: a.x, y: a.y), to: .system) }
        sleep(20)
        try g.post(t, "drag start") {
            lock.lock(); held = (.left, a); lock.unlock()
            try poster.post(OSEvent(.mouseDown, x: a.x, y: a.y), to: .system)
        }
        sleep(60)
        let steps = max(12, min(40, Int(hypot(b.x - a.x, b.y - a.y) / 12)))
        for i in 1...steps {
            let k = Double(i) / Double(steps)
            try g.post(t, "drag") { try poster.post(OSEvent(.mouseDrag, x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k), to: .system) }
            sleep(10)
        }
        sleep(60)
        try g.post(t, "drop") {
            try poster.post(OSEvent(.mouseUp, x: b.x, y: b.y), to: .system)
            lock.lock(); held = nil; lock.unlock()
        }
        sleep(60)
        if let now = reader.node(e.id)?.frame { return "now at \(Int(now.midX)), \(Int(now.midY))" }
        return "dropped"
    }

    /// Characters go out in small pieces, each checked against the gate and the app in front.
    private func type(_ text: String, _ e: Element?, _ replace: Bool, _ s: ScreenState, _ t: DispatchGate.Token, _ g: DispatchGate) throws -> String {
        let app = AXNode.application(pid: s.pid)
        let target = e.flatMap { reader.node($0.id) }
        if let e, target == nil || app.focused.map({ CFEqual($0.element, target?.element) }) != true {
            if let target {
                try g.admit(t, "focus")
                target.set(kAXFocusedAttribute, kCFBooleanTrue)
            }
            if target == nil || !until(120, t, g, { app.focused.map { CFEqual($0.element, target?.element) } == true }) {
                let p = try aim(e, s.pid, t, g)
                try clear(p, s.pid)
                try click(p, .left, 1, t, g)
                sleep(80)
            }
        }
        guard let node = target ?? app.focused else { throw Trouble(why: "no focused field") }
        func safe() -> Bool {
            frontPid() == s.pid && app.focused.map { !$0.isSecure && CFEqual($0.element, node.element) } == true
        }
        guard until(250, t, g, safe), !node.isSecure, let before = node.value else { throw Trouble(why: "could not confirm a readable, unprotected field") }
        let expected = replace ? text : before + text
        if before == expected { return "already entered" }
        // Set the selection explicitly so insertion cannot overwrite a preselected value.
        var range = CFRange(location: replace ? 0 : before.utf16.count, length: replace ? before.utf16.count : 0)
        guard let selection = AXValueCreate(.cfRange, &range) else { throw Trouble(why: "cannot select text") }
        try g.post(t, "select text") {
            guard safe(), before.isEmpty || node.set(kAXSelectedTextRangeAttribute, selection) else { throw Trouble(why: "could not select the intended text") }
        }
        if text.isEmpty || text.contains(where: \.isNewline) {
            try g.post(t, "insert text") {
                guard safe(), node.set(kAXSelectedTextAttribute, text as CFString) else { throw Trouble(why: "the field refused direct insertion") }
            }
        } else {
            var none = HeldState()
            for ev in try EventPlanner.plan(.type(text: text), mapping: nil, held: &none) {
                guard safe() else { throw Trouble(why: "focus changed during typing") }
                try g.post(t, "type") { try poster.post(ev, to: .system) }
                sleep(4)
            }
        }
        guard until(700, t, g, { node.value == expected }) else { throw Trouble(why: "could not verify the field contents") }
        return "it now says “\(expected.prefix(80))”"
    }

    private func select(_ e: Element, _ text: String?, _ s: ScreenState, _ t: DispatchGate.Token, _ g: DispatchGate) throws -> String {
        if let node = reader.node(e.id) {
            if let text, let v = node.value {
                let r = (v as NSString).range(of: text, options: .caseInsensitive)
                if r.location != NSNotFound {
                    try g.admit(t, "select text")
                    node.set(kAXFocusedAttribute, kCFBooleanTrue)
                    var c = CFRange(location: r.location, length: r.length)
                    if node.set(kAXSelectedTextRangeAttribute, AXValueCreate(.cfRange, &c)!), node.string(kAXSelectedTextAttribute)?.lowercased() == text.lowercased() { return "selected" }
                } else { throw Trouble(why: "“\(text.prefix(40))” is not in that text") }
            }
            if text == nil, ["row", "cell", "radio", "tab"].contains(e.role), node.isSettable(kAXSelectedAttribute) {
                try g.admit(t, "select")
                if node.set(kAXSelectedAttribute, kCFBooleanTrue) { return "selected" }
            }
        }
        let p = try aim(e, s.pid, t, g)
        try clear(p, s.pid)
        try click(p, .left, text == nil && e.isField ? 3 : text == nil ? 1 : text!.contains(" ") ? 3 : 2, t, g)
        return "selected"
    }

    private func menu(_ path: [String], _ s: ScreenState, _ t: DispatchGate.Token, _ g: DispatchGate) throws -> String {
        func same(_ a: String, _ b: String) -> Bool {
            func f(_ x: String) -> String { ScreenState.fold(x.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")) }
            return f(a) == f(b)
        }
        let app = AXNode.application(pid: s.pid)
        guard let bar = app.attr(kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { throw Trouble(why: "this app has no menus") }
        var level = AXNode(bar as! AXUIElement).children
        var item: AXNode?
        for (i, name) in path.enumerated() {
            guard let hit = level.first(where: { same($0.title, name) }) else { throw Trouble(why: "there is no “\(name)” in \(i == 0 ? "the menu bar" : path[i - 1])") }
            item = hit
            if i < path.count - 1 { level = hit.children.first { $0.role == "AXMenu" }?.children ?? [] }
        }
        guard let item, item.enabled else { throw Trouble(why: "“\(path.last!)” is not available now") }
        try g.admit(t, "menu")
        AXUIElementSetMessagingTimeout(item.element, 1.0)
        let r = AXUIElementPerformAction(item.element, kAXPressAction as CFString)
        guard r == .success || r == .cannotComplete else { throw Trouble(why: "the menu did not react") }
        return "chosen"
    }
}
