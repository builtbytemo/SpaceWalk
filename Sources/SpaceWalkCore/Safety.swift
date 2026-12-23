import Foundation

public enum Consequence: String, Sendable, CaseIterable {
    case send, publish, purchase, delete, share, security, command

    public var words: String {
        switch self {
        case .send: return "This sends a message."
        case .publish: return "This makes something public."
        case .purchase: return "This spends money or places a booking."
        case .delete: return "This deletes permanently."
        case .share: return "This gives information to someone else."
        case .security: return "This changes a security setting or permission."
        case .command: return "This runs a command in a terminal."
        }
    }
}

/// What the user is shown and says yes to. Good for exactly this target and this content.
public struct Approval: Equatable, Sendable, Identifiable {
    public let id: Int
    public let consequence: Consequence
    public let target: String
    public let detail: String
    public let fingerprint: String
    public let action: Action
}

/// The same rules for every path: local grammar, planner, live session. No model can switch them off.
public enum Safety {
    public enum Verdict: Equatable, Sendable {
        case go(early: Bool)                 // early: fine before the sentence is finished
        case approve(Consequence)
        case refuse(String)
    }

    static let messaging: Set<String> = ["com.apple.mail", "com.apple.mobilesms", "com.tinyspeck.slackmacgap", "net.whatsapp.whatsapp", "ru.keepcoder.telegram",
                                         "com.hnc.discord", "com.microsoft.teams2", "com.microsoft.outlook", "com.readdle.sparkdesktop", "org.whispersystems.signal-desktop"]
    static let terminals: Set<String> = ["com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable", "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty"]
    static let settings: Set<String> = ["com.apple.systempreferences", "com.apple.systemsettings"]

    static let rules: [(Consequence, String)] = [
        (.send, #"^(send|reply|reply all|forward|submit|resend)\b(?! (to back|backward|backwards|feedback form))"#),
        (.publish, #"^(post|publish|tweet|go live|make public|upload|release)\b"#),
        (.purchase, #"^(pay|buy|purchase|place (your )?order|order now|check ?out|book|reserve|subscribe|donate|upgrade|start trial|add funds|transfer|withdraw|bid)\b"#),
        (.delete, #"^(delete|erase|empty (the )?(trash|bin)|destroy|wipe|format|permanently|remove account|close account|discard|don'?t save)\b"#),
        (.share, #"^(share|invite|grant access|give access|export contacts)\b"#),
        (.security, #"^(allow|authorize|authorise|grant|trust|disable|turn off|turn on|enable) .*(access|permission|firewall|filevault|gatekeeper|password|two-factor|2fa|security|protection|recording|accessibility)\b|^(allow|always allow|authorize|authorise|trust this)$"#),
    ]
    static let grave: [(Consequence, String)] = [
        (.delete, #"permanent|can.?t be undone|cannot be undone|can.?t undo|delete|erase"#),
        (.send, #"\bsend\b"#), (.purchase, #"\b(pay|purchase|buy|charge|order)\b"#), (.publish, #"\b(publish|public)\b"#),
        (.security, #"\b(allow|permission|access)\b"#), (.share, #"\bshare\b"#),
    ]
    static let yesWords = #"^(ok|yes|confirm|continue|proceed|accept|agree|i agree|i understand|done|submit|sign)$"#

    static func hit(_ s: String, _ rx: String) -> Bool { s.range(of: rx, options: [.regularExpression, .caseInsensitive]) != nil }

    public static func consequence(of e: Element, on screen: ScreenState) -> Consequence? {
        if e.isField || ["text", "tab", "window", "heading"].contains(e.role) { return nil }
        let name = (e.label.isEmpty ? e.value : e.label).trimmingCharacters(in: .whitespacesAndNewlines)
        for (c, rx) in rules where hit(name, rx) {
            // A list row or a link to an article that merely starts with such a word is not a control that does it.
            if ["row", "cell", "link"].contains(e.role), name.split(separator: " ").count > 4 { continue }
            return c
        }
        if hit(name, yesWords), let d = e.dialog {
            for (c, rx) in grave where hit(d, rx) { return c }
        }
        if settings.contains(screen.bundle.lowercased()), ["checkbox", "switch"].contains(e.role), hit(screen.window, "privacy|security|password|screen recording|accessibility|full disk|firewall") {
            return .security
        }
        return nil
    }

    /// Whether the user's own words have anything to do with this control.
    public static func asked(for e: Element, _ c: Consequence, in request: String) -> Bool {
        let verbs: [Consequence: String] = [
            .send: "send|tell|let .+ know|reply|e-?mail|message|text|forward|submit|answer", .publish: "post|publish|tweet|upload|share|release", .purchase: "buy|book|order|pay|reserve|purchase|check ?out|subscribe|donate",
            .delete: "delete|remove|erase|trash|bin|get rid|discard|empty|wipe", .share: "share|invite|send|give", .command: "run|command|enter|type",
        ]
        if let v = verbs[c], hit(request, "\\b(\(v))") { return true }
        let said = Set(ScreenState.fold(request).split { !$0.isLetter && !$0.isNumber }.map(String.init))
        let words = ScreenState.fold(e.label).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        // "Save this note" is no reason to press "Share note": the verb counts. For settings it is the thing that counts.
        return (c == .security ? words : Array(words.prefix(1)))
            .contains { $0.count > 2 && !["the", "this", "that", "off", "turn", "and", "for", "with", "your"].contains($0) && said.contains($0) }
    }

    /// The user dictated something for a password field. It must not end up readable in some other field because a model picked the wrong one.
    public static func secretAstray(_ a: Action, _ e: Element?, spoken: String) -> Bool {
        guard case .type = a else { return false }
        let secret = #"(password|passcode|passphrase|pin|cvv|cvc|security code)"#
        guard hit(spoken, #"\b(type|enter|put|paste|fill)\b.*\b(in|into|in to|as)\s+(the |my |a )?(\w+ )?"# + secret + #"\b|\b(type|enter|fill in|fill out)\s+(the |my )"# + secret + #"\b|\bmy "# + secret + #" is\b"#) else { return false }
        let label = ScreenState.fold(e?.label ?? "")
        if !label.isEmpty, !hit(label, secret), ScreenState.fold(spoken).contains(label) { return false }     // another field, and the user named it
        return true
    }

    /// `element`: what the action lands on, resolved on the newest screen. `spoken`: everything the user said.
    public static func assess(_ a: Action, element: Element?, screen: ScreenState, spoken: String) -> Verdict {
        let bundle = screen.bundle.lowercased()
        if let e = element, e.secure {
            if case .type = a { return .refuse("protected field: the user types this themselves") }
        }
        // What counts is what gets touched, not what the step is called: selecting, dragging or typing into a button also presses it.
        if let e = element {
            switch a {
            case .select, .type, .drag, .dragBy:
                if let c = consequence(of: e, on: screen) { return .approve(c) }
                if ["button", "link", "menuitem", "checkbox", "radio", "switch", "tab"].contains(e.role) {
                    if case .type = a { return .refuse("“\(e.label)” is not a text field") }
                    if case .select = a { return .refuse("“\(e.label)” is a \(e.role); click it instead") }
                }
            default: break
            }
        }
        switch a {
        case .openApp, .focusWindow, .webSearch: return .go(early: true)
        case .hover, .scroll, .mark, .clearMarks, .say, .wait: return .go(early: true)
        case .openPath: return .go(early: false)
        case .openURL(let u): return url(u, screen: screen, spoken: spoken)
        case .click(_, let button, _):
            guard let e = element else { return .go(early: false) }
            if button == "right" { return .go(early: true) }
            if let c = consequence(of: e, on: screen) { return .approve(c) }
            return .go(early: e.isField || e.role == "tab")
        case .type(_, let text, _):
            if terminals.contains(bundle), text.contains("\n") { return .approve(.command) }
            if messaging.contains(bundle), text.contains("\n"), !(element?.multiline ?? false) { return .approve(.send) }
            return .go(early: element.map { !$0.multiline } ?? false)
        case .press(let keys): return press(Set(keys), element: element, screen: screen, bundle: bundle)
        case .menu(let path):
            guard let last = path.last else { return .refuse("empty menu path") }
            let e = Element(id: "", role: "menuitem", label: last.replacingOccurrences(of: "…", with: ""))
            if let c = consequence(of: e, on: screen) { return .approve(c) }
            return .go(early: false)
        case .drag(_, let to):
            if case .label(let l) = to, hit(l, "^(trash|bin)$") { return .go(early: false) }   // recoverable
            return .go(early: false)
        case .dragBy, .resizeWindow, .moveWindow, .select: return .go(early: false)
        case .ask, .answer, .blocked, .already, .done, .listen, .look: return .go(early: true)
        }
    }

    static func press(_ k: Set<String>, element focused: Element?, screen: ScreenState, bundle: String) -> Verdict {
        let mods: Set<String> = ["cmd", "control", "option", "shift", "fn"]
        let main = k.subtracting(mods), m = k.intersection(mods)
        if k == ["control", "cmd", "q"] || k == ["cmd", "shift", "q"] || k == ["cmd", "option", "escape"] { return .refuse("system shortcut that locks, logs out or force quits") }
        let isReturn = main == ["return"] || main == ["enter"]
        if bundle == "com.apple.finder", main == ["delete"] || main == ["backspace"] {
            if m.contains("cmd"), m.contains("option") || m.contains("shift") { return .approve(.delete) }
            return .go(early: false)
        }
        if bundle == "com.apple.mail", main == ["d"], m == ["cmd", "shift"] { return .approve(.send) }
        if isReturn {
            if terminals.contains(bundle) { return .approve(.command) }
            if m.contains("cmd") { return .approve(.send) }     // the usual "send now"
            if let f = focused, f.multiline, !messaging.contains(bundle) { return .go(early: false) }
            if messaging.contains(bundle), focused?.role != "searchfield" { return .approve(.send) }
            if let id = screen.defaultButton, let b = screen.element(id), let c = consequence(of: b, on: screen) { return .approve(c) }
        }
        if main == ["space"] || isReturn, let f = focused, f.isPressable, let c = consequence(of: f, on: screen) { return .approve(c) }
        if m.contains("cmd"), !main.isDisjoint(with: ["q", "w"]) { return .go(early: false) }
        return .go(early: m.contains("cmd") && !main.isDisjoint(with: ["f", "l", "t", "c", "a"]))
    }

    /// An address can carry data out. Free when the user named the site, it is on screen, or it is a plain search.
    static func url(_ u: String, screen: ScreenState, spoken: String) -> Verdict {
        guard let c = URLComponents(string: u), let host = c.host?.lowercased() else { return .refuse("bad address") }
        if c.user != nil || c.password != nil { return .refuse("address carries credentials") }
        let said = ScreenState.fold(spoken)
        let carried = (c.queryItems ?? []).compactMap(\.value).joined(separator: " ") + " " + (c.fragment ?? "")
        let search = ["www.google.com", "google.com", "duckduckgo.com", "www.bing.com", "kagi.com", "search.brave.com"].contains(host)
        if search && carried.count <= 200 { return .go(early: true) }
        let name = host.replacingOccurrences(of: "www.", with: "").split(separator: ".").first.map(String.init) ?? host
        let named = said.replacingOccurrences(of: " ", with: "").contains(name.replacingOccurrences(of: "-", with: ""))
        // Only values the user said themselves may ride along.
        let foreign = carried.split { !$0.isLetter && !$0.isNumber }.map { ScreenState.fold(String($0)) }.filter { $0.count >= 4 && !said.contains($0) }
        if foreign.joined().count > 40 || carried.count > 300 { return .approve(.share) }
        return named || ["localhost", "127.0.0.1"].contains(host) ? .go(early: true) : .go(early: false)
    }
}
