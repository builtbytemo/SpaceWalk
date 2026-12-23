import AppKit
import ApplicationServices
import FreefallClient
import SpaceWalkCore

/// Reads the app in front through Accessibility. Ids stay with an element for as
/// long as it exists, so an id planned on an old screen never lands on a new thing.
public final class ScreenReader: @unchecked Sendable {
    public var excluded: Set<String> = ScreenReader.privateApps
    public var maxNodes = 1400
    public var maxMs = 260.0
    /// Local text recognition for windows that expose nothing.
    public var ocr: ((ScreenState) async -> [(String, CGRect)])?

    /// Never read, never captured, unless the user removes them.
    public static let privateApps: Set<String> = [
        "com.apple.keychainaccess", "com.apple.passwords", "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "com.lastpass.lastpass", "com.dashlane.dashlanephonefinal", "org.keepassxc.keepassxc", "in.sinew.enpass-desktop", "com.apple.wallet",
    ]

    struct Key: Hashable {
        let e: AXUIElement
        static func == (a: Key, b: Key) -> Bool { CFEqual(a.e, b.e) }
        func hash(into h: inout Hasher) { h.combine(CFHash(e)) }
    }
    private let queue = DispatchQueue(label: "spacewalk.reader", qos: .userInteractive)
    private let lock = NSLock()
    private var ids: [Key: String] = [:]
    private var nodes: [String: AXUIElement] = [:]
    private var next = 1
    private var ocrSeen: [(id: String, text: String, frame: CGRect)] = []
    private var ocrNext = 1
    private var awake: Set<pid_t> = []

    /// Replaced only by tests that act out a permission being taken away.
    public var trusted: () -> Bool = { AXIsProcessTrusted() }
    public init() {
        // On the system-wide element this is the limit for every call this process makes to any app.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.35)
    }

    /// The live element behind an id, for the hands.
    public func node(_ id: String) -> AXNode? { lock.lock(); defer { lock.unlock() }; return nodes[id].map(AXNode.init) }

    private func id(for e: AXUIElement) -> String {
        lock.lock(); defer { lock.unlock() }
        let k = Key(e: e)
        if let i = ids[k] { return i }
        if ids.count > 6000 { ids = [:]; nodes = [:] }
        let i = "e\(next)"
        next += 1
        if next > 99_999 { next = 1 }
        ids[k] = i
        nodes[i] = e
        return i
    }

    public func read() async -> ScreenState {
        let (s, thin) = await withCheckedContinuation { k in queue.async { k.resume(returning: self.readNow()) } }
        guard thin, !s.incomplete, !s.elements.contains(where: \.secure), s.hidden == nil, let ocr else { return s }
        var out = s
        let found = await ocr(s)
        guard !found.isEmpty else { return s }
        out.usedOCR = true
        out.elements += place(found, s)
        return out
    }

    /// Recognised words keep their id while they stay in place.
    private var context = ""
    private func place(_ found: [(String, CGRect)], _ s: ScreenState) -> [Element] {
        lock.lock(); defer { lock.unlock() }
        let identity = "\(s.pid)|\(s.window)|\(s.windowFrame)|\(s.url ?? "")"
        if context != identity { ocrSeen.removeAll(); context = identity }
        var fresh: [(id: String, text: String, frame: CGRect)] = []
        for (t, f) in found {
            let old = ocrSeen.first { $0.text == t && abs($0.frame.midX - f.midX) < 6 && abs($0.frame.midY - f.midY) < 6 }
            let id = old?.id ?? { ocrNext += 1; return "o\(ocrNext)" }()
            fresh.append((id, t, f))
        }
        ocrSeen = fresh
        return fresh.map { Element(id: $0.id, role: "ocrtext", label: $0.text, frame: $0.frame) }
    }

    /// The app the user is working in. SpaceWalk itself never counts.
    public static func front() -> NSRunningApplication? {
        let me = ProcessInfo.processInfo.processIdentifier
        if let f = NSWorkspace.shared.frontmostApplication, f.processIdentifier != me { return f }
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in info {
            guard w[kCGWindowLayer as String] as? Int == 0, let p = w[kCGWindowOwnerPID as String] as? pid_t, p != me,
                  let a = NSRunningApplication(processIdentifier: p), a.activationPolicy == .regular else { continue }
            return a
        }
        return nil
    }

    /// Chrome and Electron build their tree only when asked.
    private func wake(_ app: AXNode, _ pid: pid_t) {
        guard !awake.contains(pid) else { return }
        awake.insert(pid)
        app.set("AXManualAccessibility", kCFBooleanTrue)
    }
    /// Leave other apps as they were found.
    public func restore() {
        queue.async {
            for p in self.awake { AXNode.application(pid: p).set("AXManualAccessibility", kCFBooleanFalse) }
            self.awake = []
        }
    }

    // MARK: one pass

    static let batch: [String] = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPositionAttribute,
                                  kAXSizeAttribute, kAXEnabledAttribute, kAXFocusedAttribute, kAXChildrenAttribute, kAXSelectedAttribute, kAXPlaceholderValueAttribute]
    struct Raw {
        var role = "", sub = "", title = "", desc = "", place = ""
        var value: CFTypeRef?
        var frame: CGRect?
        var enabled = true, focused = false, selected = false
        var kids: [AXUIElement] = []
        var text: String { (value as? String) ?? (value as? NSNumber)?.stringValue ?? "" }
    }
    static func raw(_ e: AXUIElement) -> Raw? {
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, batch as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &out) == .success, let v = out as? [CFTypeRef], v.count == batch.count else { return nil }
        var r = Raw()
        func s(_ i: Int) -> String { (v[i] as? String) ?? "" }
        r.role = s(0); r.sub = s(1); r.title = s(2); r.desc = s(3); r.place = s(11)
        if r.sub != "AXSecureTextField", CFGetTypeID(v[4]) != AXValueGetTypeID() { r.value = v[4] }
        var p = CGPoint.zero, z = CGSize.zero
        if CFGetTypeID(v[5]) == AXValueGetTypeID(), CFGetTypeID(v[6]) == AXValueGetTypeID(),
           AXValueGetValue(v[5] as! AXValue, .cgPoint, &p), AXValueGetValue(v[6] as! AXValue, .cgSize, &z) { r.frame = CGRect(origin: p, size: z) }
        r.enabled = (v[7] as? Bool) ?? true
        r.focused = (v[8] as? Bool) ?? false
        r.kids = (v[9] as? [AXUIElement]) ?? []
        r.selected = (v[10] as? Bool) ?? false
        return r
    }

    static let roles: [String: String] = [
        "AXButton": "button", "AXLink": "link", "AXTextField": "textfield", "AXTextArea": "textarea", "AXComboBox": "combobox", "AXPopUpButton": "popup",
        "AXMenuButton": "popup", "AXCheckBox": "checkbox", "AXRadioButton": "radio", "AXMenuItem": "menuitem", "AXStaticText": "text", "AXHeading": "heading",
        "AXImage": "image", "AXRow": "row", "AXCell": "cell", "AXSlider": "slider", "AXDisclosureTriangle": "button", "AXIncrementor": "stepper",
        "AXTab": "tab", "AXSwitch": "switch", "AXProgressIndicator": "progress", "AXHandle": "handle", "AXDateTimeArea": "textfield",
    ]
    static func role(_ r: Raw) -> String? {
        switch r.sub {
        case "AXSearchField": return "searchfield"
        case "AXTabButton": return "tab"
        case "AXSortButton": return "columnheader"
        case "AXSwitch", "AXToggle": return "switch"
        default: return roles[r.role]
        }
    }

    private func readNow() -> (ScreenState, thin: Bool) {
        var s = ScreenState()
        s.at = Clock.ms()
        let deadline = s.at + maxMs
        s.pointer = CGEvent(source: nil)?.location ?? .zero
        guard let app = Self.front() else { return (s, false) }
        s.app = app.localizedName ?? ""
        s.bundle = app.bundleIdentifier ?? ""
        s.pid = app.processIdentifier
        if excluded.contains(s.bundle.lowercased()) || excluded.contains(s.bundle) {
            s.hidden = "\(s.app) is on your private list"
            return (s, false)
        }
        guard trusted() else { s.hidden = ScreenState.noPermission; return (s, false) }
        let ax = AXNode.application(pid: s.pid)
        AXUIElementSetMessagingTimeout(ax.element, 0.35)
        wake(ax, s.pid)
        s.windows = otherWindows(pid: s.pid)
        guard let win = Self.window(of: ax) else { return (s, false) }
        s.window = win.title
        s.windowFrame = win.frame ?? .zero
        s.url = win.string(kAXDocumentAttribute)

        var walker = Walk(deadline: deadline, limit: maxNodes, frame: s.windowFrame, id: { self.id(for: $0) })
        let dialogWindow = ["AXDialog", "AXSystemDialog"].contains(win.subrole) || win.role == "AXSheet"
        walker.visit(win.element, dialog: dialogWindow ? Self.words(under: win.element, limit: 60) : nil, web: false, depth: 0)
        // Open menus hang off the app, not the window.
        if let menu = Self.openMenu(ax) { walker.visit(menu, dialog: nil, web: false, depth: 0) }
        if s.url == nil || s.url!.isEmpty { s.url = walker.url }
        s.incomplete = walker.incomplete
        s.elements = Self.labelled(walker.out, walker.labels)

        if let f = ax.focused, !f.isSecure {
            let i = id(for: f.element)
            if let n = s.elements.firstIndex(where: { $0.id == i }) { s.elements[n].focused = true }
            if let t = f.string(kAXSelectedTextAttribute), !t.isEmpty { s.selection = String(t.prefix(2000)) }
        }
        if let b = win.attr(kAXDefaultButtonAttribute), CFGetTypeID(b) == AXUIElementGetTypeID() { s.defaultButton = id(for: b as! AXUIElement) }
        s.underPointer = s.top(at: s.pointer)?.id
        let named = s.elements.filter { !$0.label.isEmpty || !$0.value.isEmpty }.count
        return (s, named < 6 && s.windowFrame.width > 120)
    }

    static func window(of app: AXNode) -> AXNode? {
        func node(_ a: String) -> AXNode? {
            guard let v = app.attr(a), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
            return AXNode(v as! AXUIElement)
        }
        if let w = node(kAXFocusedWindowAttribute) ?? node(kAXMainWindowAttribute) { return w }
        return app.windows.first { $0.subrole == "AXStandardWindow" } ?? app.windows.first
    }
    static func openMenu(_ app: AXNode) -> AXUIElement? {
        guard let f = app.focused, ["AXMenu", "AXMenuItem"].contains(f.role) else { return nil }
        var n: AXNode? = f
        while let c = n, c.role != "AXMenu" { n = c.parent }
        return n?.element
    }

    static func words(under e: AXUIElement, limit: Int) -> String {
        var stack = [e], out: [String] = [], seen = 0
        while let n = stack.popLast(), seen < limit {
            seen += 1
            guard let r = raw(n) else { continue }
            if r.role == "AXStaticText" || r.role == "AXHeading" { let t = r.text.isEmpty ? (r.title.isEmpty ? r.desc : r.title) : r.text; if !t.isEmpty { out.append(t) } }
            stack.append(contentsOf: r.kids.reversed())
        }
        return out.joined(separator: " ")
    }

    struct Walk {
        let deadline: Double, limit: Int, frame: CGRect
        let id: (AXUIElement) -> String
        var out: [Element] = []
        var labels: [(String, CGRect)] = []       // plain texts, to name bare fields
        var incomplete = false
        var seen = 0
        var url: String?
        var clip = CGRect.infinite                // what the scroll areas around the current element let through

        /// Adds what matters under `e`. Things fully outside the window are skipped with everything in them.
        mutating func visit(_ e: AXUIElement, dialog: String?, web: Bool, depth: Int) {
            guard seen < limit, depth < 60, seen == 0 || Clock.ms() < deadline else { incomplete = true; return }
            seen += 1
            guard let r = ScreenReader.raw(e) else { incomplete = true; return }
            if r.sub == "AXSecureTextField", r.frame == nil || r.frame!.isEmpty {
                incomplete = true
                return
            }
            var dialog = dialog, web = web
            if r.role == "AXWebArea" {
                web = true
                if url == nil, let u = AXNode(e).attr(kAXURLAttribute) { url = (u as? URL)?.absoluteString ?? (u as? String) }
            }
            if r.role == "AXSheet" || ["AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog", "AXApplicationAlert"].contains(r.sub), depth > 0 {
                dialog = ScreenReader.words(under: e, limit: 60)
            }
            if let f = r.frame, frame.width > 0, f.width > 0, r.role != "AXWindow", r.role != "AXMenu", r.role != "AXMenuItem", !f.intersects(frame) { return }
            if r.role == "AXScrollBar" || r.role == "AXMenuBar" || ["AXCloseButton", "AXMinimizeButton", "AXFullScreenButton", "AXZoomButton"].contains(r.sub) { return }

            let outer = clip
            defer { clip = outer }
            if r.role == "AXScrollArea", let f = r.frame { clip = clip.isInfinite ? f : clip.intersection(f) }
            let away = r.frame.map { !clip.isInfinite && !clip.contains(CGPoint(x: $0.midX, y: $0.midY)) && $0.intersection(clip).height < 6 } ?? false

            if let role = ScreenReader.role(r), let f = r.frame, f.width > 1, f.height > 1 {
                var label = [r.title, r.desc].first { !$0.isEmpty } ?? ""
                var value = r.text
                let secure = r.sub == "AXSecureTextField"
                if secure { value = "" }
                var into = true
                switch role {
                case "text", "heading":
                    if label.isEmpty { label = value }
                    value = ""
                    if role == "heading", label.isEmpty { label = ScreenReader.words(under: e, limit: 12) }
                    if label.isEmpty { return }
                    labels.append((label, f))
                    into = false
                case "row", "cell":
                    if label.isEmpty { label = ScreenReader.words(under: e, limit: 40) }
                    // A row that is only text is one thing. One with controls keeps them too.
                    into = r.kids.count > 0
                case "button", "link", "popup", "tab", "menuitem", "radio", "columnheader":
                    if label.isEmpty { label = ScreenReader.words(under: e, limit: 14) }
                    if label.isEmpty { label = AXNode(e).string(kAXHelpAttribute) ?? "" }
                    if role != "popup" { value = role == "radio" || role == "tab" ? (value == "1" ? "on" : "") : "" }
                    into = role == "popup"
                case "checkbox", "switch":
                    if label.isEmpty { label = ScreenReader.words(under: e, limit: 14) }
                    value = value == "1" ? "on" : "off"
                    into = false
                case "textfield", "textarea", "searchfield", "combobox":
                    if label.isEmpty { label = r.place }
                    if label.isEmpty, let t = AXNode(e).attr(kAXTitleUIElementAttribute), CFGetTypeID(t) == AXUIElementGetTypeID(), let n = ScreenReader.raw(t as! AXUIElement) { label = n.text.isEmpty ? n.title : n.text }
                    into = false
                case "image" where label.isEmpty: into = true
                default: break
                }
                if role != "image" || !label.isEmpty || (r.kids.isEmpty && f.width > 24) {
                    out.append(Element(id: id(e), role: role, label: ScreenReader.clean(label), value: ScreenReader.clean(value), frame: f, enabled: r.enabled, focused: r.focused,
                                       selected: r.selected, secure: secure, multiline: role == "textarea", dialog: dialog, web: web))
                    out[out.count - 1].outOfSight = away
                }
                if !into { return }
                if role == "row" || role == "cell" {
                    let from = out.count
                    for k in r.kids { visit(k, dialog: dialog, web: web, depth: depth + 1) }
                    // The row already says these words.
                    let extra = out[from...].filter { !["text", "cell", "image", "heading"].contains($0.role) }
                    out.removeSubrange(from...)
                    out.append(contentsOf: extra)
                    return
                }
            } else if r.role == "AXGroup" || r.role == "AXLayoutItem" || r.role == "AXUnknown", !r.desc.isEmpty || !r.title.isEmpty, let f = r.frame, f.width > 8, f.height > 8, f.width < 700, f.height < 500 {
                // A custom control that only gives itself a name (a chart legend, a card).
                out.append(Element(id: id(e), role: "group", label: ScreenReader.clean(r.title.isEmpty ? r.desc : r.title), value: ScreenReader.clean(r.text), frame: f, enabled: r.enabled, dialog: dialog, web: web))
            }
            for k in r.kids { visit(k, dialog: dialog, web: web, depth: depth + 1) }
        }
    }

    static func clean(_ s: String) -> String { String(s.replacingOccurrences(of: "\u{fffc}", with: "").prefix(6000)) }

    /// A field with no name of its own is known by the text to its left, or just above.
    static func labelled(_ e: [Element], _ labels: [(String, CGRect)]) -> [Element] {
        e.map { x in
            guard x.isField || x.role == "popup" || x.role == "slider" || x.role == "checkbox", x.label.isEmpty else { return x }
            var x = x
            let left = labels.filter { abs($0.1.midY - x.frame.midY) < 14 && $0.1.maxX <= x.frame.minX + 4 && x.frame.minX - $0.1.maxX < 160 }.max { $0.1.maxX < $1.1.maxX }
            let above = labels.filter { $0.1.maxY <= x.frame.minY + 4 && x.frame.minY - $0.1.maxY < 26 && abs($0.1.minX - x.frame.minX) < 30 }.max { $0.1.maxY < $1.1.maxY }
            x.label = clean((left ?? above)?.0 ?? "").trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            return x
        }
    }

    private func otherWindows(pid: pid_t) -> [String] {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let me = ProcessInfo.processInfo.processIdentifier
        var out: [String] = [], front = true
        for w in info {
            guard w[kCGWindowLayer as String] as? Int == 0, let p = w[kCGWindowOwnerPID as String] as? pid_t, p != me, let owner = w[kCGWindowOwnerName as String] as? String else { continue }
            if p == pid, front { front = false; continue }
            guard let app = NSRunningApplication(processIdentifier: p), app.activationPolicy == .regular else { continue }
            if let b = app.bundleIdentifier, excluded.contains(b.lowercased()) || excluded.contains(b) { continue }
            // Titles hold names, subjects and searches. Only the app in front gives its own; the rest are just app names.
            let name = p == pid ? w[kCGWindowName as String] as? String ?? "" : ""
            let line = name.isEmpty ? owner : "\(owner): \(name)"
            if !out.contains(line) { out.append(line) }
        }
        return out
    }
}
