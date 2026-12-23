import Foundation
import CoreGraphics

/// One thing on screen. Ids stay with the element for as long as it lives.
public struct Element: Equatable, Sendable {
    public var id: String
    public var role: String          // short: button, textfield, link, tab, row, menuitem, checkbox, text, image...
    public var label: String
    public var value: String
    public var frame: CGRect         // global points, top-left origin
    public var enabled = true
    public var focused = false
    public var selected = false
    public var secure = false
    public var multiline = false
    public var dialog: String?       // text of the dialog or sheet it sits in
    public var web = false
    public var outOfSight = false   // scrolled away: it has a place, but something else may be drawn there

    public init(id: String, role: String, label: String, value: String = "", frame: CGRect = .zero, enabled: Bool = true,
                focused: Bool = false, selected: Bool = false, secure: Bool = false, multiline: Bool = false, dialog: String? = nil, web: Bool = false) {
        self.id = id; self.role = role; self.label = label; self.value = value; self.frame = frame; self.enabled = enabled
        self.focused = focused; self.selected = selected; self.secure = secure; self.multiline = multiline; self.dialog = dialog; self.web = web
    }
    public var isField: Bool { ["textfield", "textarea", "searchfield", "combobox"].contains(role) }
    public var isPressable: Bool { ["button", "link", "menuitem", "checkbox", "radio", "popup", "tab", "row", "cell", "switch", "image", "columnheader"].contains(role) }
}

public struct ScreenState: Equatable, Sendable {
    public var at: Double = 0            // Clock.ms() when it was read
    public var app = ""
    public var bundle = ""
    public var pid: Int32 = 0
    public var window = ""
    public var windowFrame: CGRect = .zero
    public var url: String?
    public var elements: [Element] = []
    public var windows: [String] = []    // other windows, "App: title"
    public var apps: [String] = []       // running apps with windows
    public var selection: String?
    public var pointer: CGPoint = .zero
    public var underPointer: String?     // element id
    public var defaultButton: String?    // element id that Return presses
    public var hidden: String?           // why nothing is shown (private app, protected field)
    public var incomplete = false
    public var usedOCR = false
    public static let noPermission = "Accessibility permission is missing"

    public init() {}
    public var focused: Element? { elements.first { $0.focused } }
    /// The smallest thing drawn at a point.
    public func top(at p: CGPoint) -> Element? {
        elements.filter { !$0.outOfSight && $0.frame.contains(p) }.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }
    public func element(_ id: String) -> Element? { elements.first { $0.id == id } }

    /// Every visible word, for checking an outcome.
    public var text: String {
        ([window, url ?? "", selection ?? ""] + elements.flatMap { [$0.label, $0.value] }).joined(separator: "\n")
    }
    public func shows(_ s: String) -> Bool {
        let want = Self.fold(s)
        guard !want.isEmpty else { return false }
        // The app in front counts by its whole name: "WhatsApp is open" is proven by WhatsApp being in front.
        return Self.fold(text).contains(want) || (!app.isEmpty && AppName.same(s, app))
    }
    public static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public enum Resolution: Equatable { case one(Element), none, many([Element]) }
    /// A visible label to exactly one element. Two equally good matches are ambiguous, never a coin toss.
    public func resolve(label: String) -> Resolution {
        let want = Self.fold(label)
        let live = elements.filter { !$0.label.isEmpty || !$0.value.isEmpty }
        func pick(_ m: [Element]) -> Resolution? {
            if m.isEmpty { return nil }
            if m.count == 1 { return .one(m[0]) }
            let act = m.filter { $0.isPressable || $0.isField }
            if act.count == 1 { return .one(act[0]) }
            return .many(act.isEmpty ? m : act)
        }
        guard !want.isEmpty else { return .none }
        var matches = [[Element]](repeating: [], count: 4)
        for e in live {
            let l = Self.fold(e.label)
            if l == want { matches[0].append(e) }
            else if !e.value.isEmpty && Self.fold(e.value) == want { matches[1].append(e) }
            else if l.hasPrefix(want) { matches[2].append(e) }
            else if l.contains(want) { matches[3].append(e) }
        }
        return matches.lazy.compactMap(pick).first ?? .none
    }

    /// What identifies the thing being approved: the window and everything typed in it.
    /// Any edit to a recipient, a body or the window changes it.
    public var fingerprint: String {
        var fields = [String(pid), bundle, window, url ?? "", defaultButton ?? "", hidden ?? ""]
        for e in elements where e.isField || e.isPressable || e.dialog != nil {
            fields += [e.id, e.role, e.label, e.value, e.dialog ?? "", String(e.enabled), String(e.selected), NSStringFromRect(e.frame)]
        }
        return fields.map { "\($0.utf8.count):\($0)" }.joined()
    }

    /// The list a planner reads. Protected values are never written.
    public func describe(maxElements: Int = 160, maxValue: Int = 140) -> String {
        if let hidden { return "app=\(app)\n(screen hidden: \(hidden))" }
        func q(_ s: String, _ n: Int) -> String {
            let one = s.split(whereSeparator: \.isNewline).joined(separator: " / ")
            return "\"" + (one.count > n ? one.prefix(n) + "…" : Substring(one)).replacingOccurrences(of: "\"", with: "'") + "\""
        }
        var out = ["app=\(app) window=\(q(window, 100))" + (url.map { " url=\($0.prefix(200))" } ?? "")]
        var buckets = [[Int]](repeating: [], count: 4)
        for (index, e) in elements.enumerated() { buckets[Self.rank(e)].append(index) }
        let ranked = buckets.joined().prefix(max(0, maxElements)).sorted().map { ($0, elements[$0]) }
        for (_, e) in ranked {
            var l = "\(e.id) \(e.role) \(q(e.label, maxValue))"
            if e.secure { l += " (protected: the user types this)" } else if !e.value.isEmpty && e.value != e.label { l += " value=\(q(e.value, maxValue))" }
            if e.isField && e.value.isEmpty && !e.secure { l += " empty" }
            if e.focused { l += " focused" }
            if e.selected { l += " selected" }
            if !e.enabled { l += " disabled" }
            if e.id == underPointer { l += " <pointer" }
            if e.dialog != nil { l += " in-dialog" }
            if e.outOfSight { l += " scrolled-away" }
            out.append(l)
        }
        if elements.count > maxElements { out.append("(\(elements.count - maxElements) more not listed; scroll to reveal)") }
        if let s = selection, !s.isEmpty { out.append("selected text: \(q(s, 300))") }
        if !windows.isEmpty { out.append("other windows: " + windows.prefix(12).map { q($0, 60) }.joined(separator: ", ")) }
        return out.joined(separator: "\n")
    }
    private static func rank(_ e: Element) -> Int {
        if e.dialog != nil || e.focused { return 0 }
        if e.outOfSight { return 3 }
        if e.isField || e.isPressable { return 1 }
        return 2
    }
}
