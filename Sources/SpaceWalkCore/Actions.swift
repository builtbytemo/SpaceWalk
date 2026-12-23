import Foundation
import FreefallCore

/// Where an action lands. Models name elements by id; labels and points are fallbacks.
public enum Target: Equatable, Hashable, Sendable {
    case element(String)                 // "e12" from the screen list
    case label(String)                   // visible text, resolved against the newest screen
    case point(Double, Double)           // 0...1000 across the active window's screenshot (vision)

    public var words: String {
        switch self {
        case .element(let id): return id
        case .label(let l): return "“\(l)”"
        case .point(let x, let y): return "(\(Int(x)), \(Int(y)))"
        }
    }
}

public enum MarkKind: String, Sendable, CaseIterable { case point, circle, arrow, note }

/// One complete, validated step. Partial tool arguments never become one of these.
public enum Action: Equatable, Sendable {
    case openApp(String)
    case openURL(String)
    case openPath(String)
    case webSearch(String)
    case focusWindow(String)
    case click(Target, button: String, count: Int)
    case hover(Target)
    case scroll(Target?, dx: Int, dy: Int)      // lines; dy > 0 moves the content down
    case drag(Target, Target)
    case dragBy(Target, dx: Double, dy: Double) // points
    case resizeWindow(width: Double, height: Double)
    case moveWindow(x: Double, y: Double)
    case type(Target?, text: String, replace: Bool)
    case select(Target, text: String?)
    case press([String])
    case menu([String])
    case wait(ms: Int, until: String?)
    case mark(MarkKind, Target, text: String?)
    case clearMarks
    case say(String)
    // Turn control, never dispatched to the Mac.
    case ask(String)
    case answer(String)
    case blocked(String)
    case already(say: String, expect: String)
    case done(say: String, expect: String?)
    case listen
    case look

    public var isControl: Bool {
        switch self {
        case .ask, .answer, .blocked, .already, .done, .listen, .look: return true
        default: return false
        }
    }
    /// Draws or speaks only: changes nothing in any app.
    public var isGuidance: Bool {
        switch self {
        case .mark, .clearMarks, .say: return true
        default: return false
        }
    }
    public var mutates: Bool {
        switch self {
        case .wait: return false
        default: return !isControl && !isGuidance
        }
    }
    public var target: Target? {
        switch self {
        case .click(let t, _, _), .hover(let t), .drag(let t, _), .dragBy(let t, _, _), .select(let t, _), .mark(_, let t, _): return t
        case .scroll(let t, _, _), .type(let t, _, _): return t
        default: return nil
        }
    }
}

public struct ActionError: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ d: String) { description = d }
}

public enum ActionParser {
    public static let maxText = 4000

    /// One JSON object to one action. Anything missing, mistyped or unknown is refused, never guessed.
    public static func parse(_ json: [String: Any]) throws -> Action {
        guard let verb = json["do"] as? String else { throw ActionError("missing \"do\"") }
        func str(_ k: String) throws -> String {
            guard let s = json[k] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ActionError("\(verb): missing \(k)") }
            guard s.count <= maxText else { throw ActionError("\(verb): \(k) is too long") }
            return s
        }
        func opt(_ k: String) -> String? {
            guard let s = json[k] as? String, !s.isEmpty, s.count <= maxText else { return nil }
            return s
        }
        func num(_ k: String) -> Double? {
            guard let n = json[k] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
            return n.doubleValue
        }
        func target(_ k: String) throws -> Target? {
            guard let raw = json[k] else { return nil }
            if let s = raw as? String {
                let t = s.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { return nil }
                return isID(t) ? .element(t) : .label(t)
            }
            if let a = raw as? [NSNumber], a.count == 2, a.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() }) {
                let x = a[0].doubleValue, y = a[1].doubleValue
                guard (0...1000).contains(x), (0...1000).contains(y) else { throw ActionError("\(verb): point outside 0...1000") }
                return .point(x, y)
            }
            throw ActionError("\(verb): bad \(k)")
        }
        func need(_ k: String) throws -> Target {
            guard let t = try target(k) else { throw ActionError("\(verb): missing \(k)") }
            return t
        }
        switch verb {
        case "open_app": return .openApp(try str("name"))
        case "open_url":
            let u = try str("url")
            guard let c = URLComponents(string: u), let s = c.scheme?.lowercased(), ["http", "https"].contains(s), c.host?.isEmpty == false
            else { throw ActionError("open_url: only http and https addresses") }
            return .openURL(u)
        case "open_path": return .openPath(try str("path"))
        case "web_search": return .webSearch(try str("query"))
        case "focus_window": return .focusWindow(try str("title"))
        case "click":
            let b = opt("button") ?? "left"
            guard ["left", "right"].contains(b) else { throw ActionError("click: bad button") }
            guard let n = Int(exactly: num("count") ?? 1), (1...3).contains(n) else { throw ActionError("click: bad count") }
            return .click(try need("target"), button: b, count: n)
        case "hover": return .hover(try need("target"))
        case "scroll":
            let n = Int(max(1, min(60, abs(num("amount") ?? 5))))
            let t = try target("target")
            switch (json["direction"] as? String) ?? "down" {
            case "down": return .scroll(t, dx: 0, dy: n)
            case "up": return .scroll(t, dx: 0, dy: -n)
            case "right": return .scroll(t, dx: n, dy: 0)
            case "left": return .scroll(t, dx: -n, dy: 0)
            default: throw ActionError("scroll: bad direction")
            }
        case "drag":
            if let to = try target("to") { return .drag(try need("target"), to) }
            guard let dx = num("dx"), let dy = num("dy"), abs(dx) <= 5000, abs(dy) <= 5000 else { throw ActionError("drag: needs to, or dx and dy") }
            return .dragBy(try need("target"), dx: dx, dy: dy)
        case "resize_window":
            guard let w = num("width"), let h = num("height"), w >= 100, h >= 80, w < 10000, h < 10000 else { throw ActionError("resize_window: bad size") }
            return .resizeWindow(width: w, height: h)
        case "move_window":
            guard let x = num("x"), let y = num("y"), abs(x) < 20000, abs(y) < 20000 else { throw ActionError("move_window: bad position") }
            return .moveWindow(x: x, y: y)
        case "type":
            guard let text = json["text"] as? String, text.count <= maxText else { throw ActionError("type: missing text") }
            return .type(try target("target"), text: text, replace: (json["replace"] as? Bool) ?? false)
        case "select": return .select(try need("target"), text: opt("text"))
        case "press":
            let raw = try str("keys")
            guard let k = Keys.parseCombo(raw), !k.isEmpty else { throw ActionError("press: unknown keys \(raw)") }
            return .press(k)
        case "menu":
            guard let p = json["path"] as? [String], (1...6).contains(p.count), p.allSatisfy({ !$0.isEmpty }) else { throw ActionError("menu: bad path") }
            return .menu(p)
        case "wait": return .wait(ms: Int(max(50, min(8000, num("ms") ?? 500))), until: opt("until"))
        case "point", "circle", "arrow":
            return .mark(MarkKind(rawValue: verb)!, try need("target"), text: opt("text"))
        case "note": return .mark(.note, try need("target"), text: try str("text"))
        case "clear_marks": return .clearMarks
        case "say": return .say(try str("text"))
        case "answer": return .answer(try str("text"))
        case "blocked": return .blocked(try str("reason"))
        case "already": return .already(say: try str("say"), expect: try str("expect"))
        case "ask": return .ask(try str("text"))
        case "done": return .done(say: opt("say") ?? "Done", expect: opt("expect"))
        case "listen": return .listen
        case "look": return .look
        default: throw ActionError("unknown action \(verb)")
        }
    }

    static func isID(_ s: String) -> Bool {
        guard let f = s.first, f == "e" || f == "o", s.count > 1, s.count < 7 else { return false }
        return s.dropFirst().allSatisfy(\.isNumber)
    }
}

/// Turns a model's text stream into actions, one finished line at a time.
/// A line is parsed only when its newline (or the end of the stream) has arrived.
public struct ActionStream {
    public enum Item: Equatable, Sendable { case action(Action), risky(Action, Consequence), rejected(String) }
    private var buffer = ""
    public init() {}

    public mutating func feed(_ s: String) -> [Item] {
        buffer += s
        var out: [Item] = []
        while let nl = buffer.firstIndex(of: "\n") {
            let line = String(buffer[..<nl])
            buffer.removeSubrange(...nl)
            if let i = Self.item(line) { out.append(i) }
        }
        // Many models emit the last brace without a newline; a balanced object is complete.
        if let i = Self.completeObject(buffer) {
            buffer = ""
            out.append(i)
        }
        return out
    }

    /// End of a clean stream. A cut-off stream must not call this: its tail is dropped.
    public mutating func finish() -> [Item] {
        defer { buffer = "" }
        return Self.item(buffer).map { [$0] } ?? []
    }

    static func completeObject(_ raw: String) -> Item? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("{"), t.hasSuffix("}"), object(t) != nil else { return nil }
        return item(t)
    }
    static func object(_ s: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
    }
    static func item(_ raw: String) -> Item? {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t.hasPrefix("```") || t == "[" || t == "]" { return nil }
        if t.hasSuffix(",") { t.removeLast() }
        guard t.hasPrefix("{") else { return nil }   // prose around the actions is ignored
        guard let o = object(t) else { return .rejected("not valid JSON: \(t.prefix(80))") }
        do {
            let a = try ActionParser.parse(o)
            // A model may add caution, never remove it.
            if let r = (o["risk"] as? String).flatMap(Consequence.init(rawValue:)) { return .risky(a, r) }
            return .action(a)
        } catch { return .rejected("\(error)") }
    }
}
