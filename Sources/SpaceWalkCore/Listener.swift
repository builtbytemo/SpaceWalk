import Foundation

/// Words the app obeys itself, with no model and no network.
public enum Control: Equatable, Sendable {
    case freeze          // "wait": stop dispatching now, keep the task
    case unfreeze        // it turned out to be "wait for the page"
    case stop            // end the task
    case resume
    case approve, reject
    case mute, minimize, endSession, clearMarks
}

public enum Heard: Equatable, Sendable {
    case control(Control)
    case local([Action], clause: String)
    /// Enough is clear to plan with. `settled` leaves out a last word that may still change.
    case plan(settled: String)
    /// An earlier word changed or the user corrected themselves: older plans are wrong.
    case corrected
    case turnEnded(text: String)
}

public struct ListenContext: Sendable {
    public var apps: [String: String] = [:]     // folded spoken name -> app name
    public var paused = false
    public var awaitingApproval = false
    public var browserInFront = false
    /// When the microphone last heard a voice (same clock as `now`); nil = unknown.
    public var voiceAt: Double?
    public var lastScroll: Int?                 // signed lines of the last scroll, while recent
    public init() {}
}

/// Follows a revisable transcript word by word: finds clear commands early,
/// notices corrections, and never acts on half a clause.
public struct Listener: Sendable {
    public var closeMs = 300.0       // silence that closes a short clause
    public var planMs = 320.0
    public var endMs = 950.0         // silence that ends the turn

    private var words: [String] = []
    private var breaks: Set<Int> = []        // word indexes that follow a pause
    private var changedAt = 0.0
    private var consumed = 0                 // words handled locally
    private var acted: [String] = []         // those words, folded
    private var controlled = 0               // words already used by control phrases
    private var provisional: Int?            // word index of a freeze that may be a false alarm
    private var planned: [String] = []       // folded words the last plan saw
    public private(set) var quietPlanned = false
    private var examined = 0                 // words already searched for a change of mind
    private var ended = true
    private var final = false

    public init() {}

    private var sawHush = false, hushed = false
    public var text: String { words.joined(separator: " ") }
    public var isActive: Bool { !ended }

    public mutating func reset() {
        let keep = (closeMs, planMs, endMs)
        self = Listener()
        (closeMs, planMs, endMs) = keep
    }

    static func fold(_ w: String) -> String {
        w.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "'")).inverted)
    }

    /// `text` is the whole turn so far, as currently understood.
    public mutating func hear(_ text: String, final isFinal: Bool, at now: Double, _ cx: ListenContext) -> [Heard] {
        let new = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !new.isEmpty else { return [] }
        if ended { reset(); ended = false; changedAt = now }
        var out: [Heard] = []
        final = isFinal
        if new != words {
            let old = words.map(Self.fold), fresh = new.map(Self.fold)
            if fresh.count > old.count, Array(fresh.prefix(old.count)) == old, now - changedAt >= 450, sawHush || cx.voiceAt == nil, !old.isEmpty { breaks.insert(old.count) }
            words = new
            if old != fresh { changedAt = now; quietPlanned = false; sawHush = false }
            // A word already acted on turned into another one.
            if acted.count > fresh.count || Array(fresh.prefix(acted.count)) != acted {
                consumed = 0; acted = []; planned = []; examined = 0
                out.append(.corrected)
            } else if !planned.isEmpty {
                let from = consumed
                let was = planned
                let isNow = Array(fresh.dropFirst(from))
                if isNow.count < was.count || Array(isNow.prefix(was.count)) != was {
                    planned = []; examined = 0
                    out.append(.corrected)
                } else if Self.corrects(fresh.dropFirst(max(from + was.count, examined)).joined(separator: " ")) {
                    examined = fresh.count
                    quietPlanned = false
                    out.append(.corrected)
                }
            }
        }
        out += advance(now, cx)
        return out
    }

    /// Call every ~50 ms while listening: silence closes clauses and turns.
    public mutating func tick(at now: Double, _ cx: ListenContext) -> [Heard] {
        ended ? [] : advance(now, cx)
    }

    private struct Clause { var from: Int; var to: Int; var closed: Bool }

    private func clauses(from start: Int, quiet: Bool) -> [Clause] {
        var out: [Clause] = []
        var i = start, begin = start
        func push(_ to: Int, closed: Bool) { if to > begin { out.append(Clause(from: begin, to: to, closed: closed)) } }
        while i < words.count {
            let f = Self.fold(words[i])
            if i > begin, breaks.contains(i) { push(i, closed: true); begin = i }
            if f == "and" || f == "then" || f.isEmpty {
                push(i, closed: true)
                begin = i + 1
            } else if let l = words[i].last, ".,;:!?…".contains(l), i + 1 < words.count || quiet {
                push(i + 1, closed: true)
                begin = i + 1
            }
            i += 1
        }
        push(words.count, closed: quiet)
        return out
    }
    private func phrase(_ c: Clause) -> String { words[c.from..<c.to].map(Self.fold).filter { !$0.isEmpty }.joined(separator: " ") }

    private mutating func advance(_ now: Double, _ cx: ListenContext) -> [Heard] {
        var out: [Heard] = []
        let still = now - changedAt
        // The recogniser runs a little behind the voice. While someone is still speaking, nothing is over,
        // except when a noisy room would keep that up for ever.
        let hush = cx.voiceAt.map { now - $0 } ?? .infinity
        // A pause is silence and then a voice again. Silence alone may just mean that the last words arrive late.
        if hush >= 250 { hushed = true } else if hushed { hushed = false; sawHush = true }
        let quiet = final || (still >= closeMs && hush >= 200) || still >= 1200

        // 1. Control words: at the start of any clause not used yet.
        for c in clauses(from: max(controlled, 0), quiet: quiet) {
            let p = phrase(c)
            if let at = provisional, at == c.from {
                switch Self.settleFreeze(p, closed: c.closed) {
                case .some(let ctl):
                    provisional = nil
                    out.append(.control(ctl))
                    if ctl != .unfreeze { use(c) } else if ctl == .unfreeze { controlled = c.to }
                case .none: break
                }
                continue
            }
            if ["wait", "stop", "freeze", "pause"].contains(p) || p == "hold on" || p == "hang on" {
                out.append(.control(.freeze))
                if c.closed { out.append(contentsOf: p == "stop" ? [.control(.stop)] : []); use(c) } else { provisional = c.from }
                continue
            }
            if let ctl = Self.control(p, cx), c.closed || Self.immediate.contains(p) {
                out.append(.control(ctl))
                use(c)
            }
        }
        if provisional != nil { return out }

        // 2. Local commands: only from the front, only whole closed clauses.
        for c in clauses(from: consumed, quiet: quiet) {
            guard c.closed, let a = Grammar.match(phrase(c), cx) else { break }
            out.append(.local(a, clause: words[c.from..<c.to].joined(separator: " ")))
            use(c)
        }

        // 3. The rest is for a planner.
        while consumed < words.count, ["and", "then", ""].contains(Self.fold(words[consumed])) { consumed += 1; acted.append(Self.fold(words[consumed - 1])) }
        var rest = Array(words.dropFirst(consumed))
        // "Open Notes, um" or "…, thanks": the command is done and the tail asks for nothing.
        if consumed > 0, rest.allSatisfy({ Self.filler.contains(Self.fold($0)) }) { rest = [] }
        if !rest.isEmpty {
            let settledWords = quiet ? rest : Array(rest.dropLast())
            let grown = settledWords.count - planned.count
            // "…Friday, actually" is about to change: wait for what follows.
            let hanging = still < endMs && ["actually", "no", "wait", "sorry", "rather", "mean", "meant", "instead", "make", "make it", "to", "from", "the", "a", "for", "in", "on", "at"].contains(settledWords.last.map(Self.fold) ?? "")
            let ripe = !hanging && ((still >= planMs && !quietPlanned) || (grown >= 3 && settledWords.count >= 4))
            // While it waits for a yes, half of "approve" is not a new request.
            let answering = cx.awaitingApproval && settledWords.count < 3 && still < endMs
            if ripe, !answering, settledWords.count >= 2 || quiet, settledWords.map(Self.fold) != planned {
                planned = settledWords.map(Self.fold)
                quietPlanned = quiet
                out.append(.plan(settled: settledWords.joined(separator: " ")))
            }
        }

        // 4. Silence ends the turn.
        if (still >= endMs && hush >= 600) || still >= 3500 {
            out.append(.turnEnded(text: rest.joined(separator: " ")))
            ended = true
        }
        return out
    }

    private mutating func use(_ c: Clause) {
        controlled = max(controlled, c.to)
        if c.from <= consumed || phraseIsBefore(c) {
            consumed = max(consumed, c.to)
            acted = words.prefix(consumed).map(Self.fold)
            planned = []
        }
    }
    private func phraseIsBefore(_ c: Clause) -> Bool {
        words[min(consumed, c.from)..<c.from].allSatisfy { ["and", "then", ""].contains(Self.fold($0)) }
    }

    /// nil = still unclear. "wait for the results" is not an order to freeze.
    static func settleFreeze(_ p: String, closed: Bool) -> Control? {
        if p == "stop" { return closed ? .stop : nil }
        if stopPhrases.contains(p) { return .stop }
        if ["wait", "freeze", "pause", "hold on", "hang on", "hold"].contains(p) { return closed ? .freeze : nil }
        let w = p.split(separator: " ").map(String.init)
        if w.first == "wait", w.count >= 2, !["for", "until", "till"].contains(w[1]) { return .freeze }
        if w.first == "stop", w.count == 2, ["it", "that", "now", "right", "everything", "please"].contains(w[1]) { return .stop }
        return .unfreeze
    }
    static let stopPhrases: Set<String> = ["stop", "stop it", "stop that", "stop now", "stop everything", "stop right there", "stop please", "please stop",
                                           "cancel that", "never mind", "nevermind", "abort"]
    static let immediate: Set<String> = ["stop it", "stop that", "stop now", "stop everything", "stop right there", "never mind", "nevermind"]

    static func control(_ p: String, _ cx: ListenContext) -> Control? {
        if cx.awaitingApproval {
            if ["approve", "approved", "yes", "yes send it", "yes do it", "yes please", "send it", "confirm", "go ahead", "yes go ahead", "do it", "yes delete it", "yes approve"].contains(p) { return .approve }
            if ["no", "don't", "do not", "reject", "cancel", "no don't", "don't send it", "do not send it", "don't do it", "no don't send it"].contains(p) { return .reject }
        }
        if stopPhrases.contains(p) || p == "cancel" { return .stop }
        if cx.paused, ["continue", "resume", "keep going", "go on", "carry on", "go ahead", "please continue", "okay continue", "ok continue"].contains(p) { return .resume }
        switch p {
        case "mute", "mute yourself", "stop listening", "mute the mic", "mute the microphone": return .mute
        case "minimize yourself", "hide yourself", "get out of the way": return .minimize
        case "end session", "end the session", "goodbye spacewalk", "quit spacewalk", "goodbye space walk", "quit space walk": return .endSession
        case "clear the drawings", "clear the notes", "clear the pointers", "clear the annotations", "clear that arrow", "remove the arrow", "clear the arrows", "clear drawings", "clear annotations": return .clearMarks
        default: return nil
        }
    }

    static let filler: Set<String> = ["", "um", "uh", "uhm", "umm", "er", "erm", "hm", "hmm", "mm", "ah", "oh", "please", "ok", "okay", "thanks", "thank", "you", "yeah", "cool", "great", "nice", "perfect", "now", "so", "and", "then"]

    static func corrects(_ added: String) -> Bool {
        added.range(of: #"\b(actually|no wait|i mean|i meant|scratch that|make (?:that|it)|not that|sorry|rather|instead|correction|change (?:that|it) to)\b|^no\b"#,
                    options: .regularExpression) != nil
    }
}

/// Small, exact phrases that need no model. Anything longer or fuzzier returns nil.
public enum Grammar {
    static let polite = #"^(?:(?:please|hey|ok|okay|now|so|um|uh|just|space ?walk|can you|could you|would you|i want you to|let's|go ahead and)\s+)+"#
    static let numbers = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "ten": 10]

    public static func match(_ raw: String, _ cx: ListenContext) -> [Action]? {
        var p = raw.replacingOccurrences(of: polite, with: "", options: .regularExpression)
        if p.hasSuffix(" please") { p.removeLast(7) }
        guard !p.isEmpty else { return nil }

        // Escape dismisses the overview. A toggle could open it again.
        if p.range(of: #"^(?:close|exit|dismiss|leave|get out of) (?:the )?(?:mission|machine) control$"#, options: .regularExpression) != nil {
            return [.press(["escape"])]
        }

        for v in ["open up ", "open ", "launch ", "start ", "switch to ", "go to ", "bring up ", "show me "] where p.hasPrefix(v) {
            var name = String(p.dropFirst(v.count))
            for a in ["the ", "my "] where name.hasPrefix(a) { name.removeFirst(a.count) }
            let whole = name
            for a in [" app", " application"] where name.hasSuffix(a) { name.removeLast(a.count) }
            if let app = cx.apps[name] ?? cx.apps.first(where: { AppName.same($0.key, name) || AppName.same($0.key, whole) })?.value { return [.openApp(app)] }
            break
        }
        func n(_ s: String) -> Int? { Int(s) ?? numbers[s] }
        if let m = groups(p, #"^(?:scroll|go|move) (up|down)(?: (?:by )?(\w+) (?:lines|times|notches))?(?: (a little|a bit|a little bit|a lot|more|a page|one page|half a page|some more))?$"#) {
            let sign = m[1] == "up" ? -1 : 1
            var lines = 8
            if let c = n(m[2]) { lines = min(60, c * 3) }
            switch m[3] {
            case "a little", "a bit", "a little bit": lines = 4
            case "a lot": lines = 30
            case "a page", "one page": lines = 18
            case "half a page": lines = 9
            default: break
            }
            return [.scroll(nil, dx: 0, dy: sign * lines)]
        }
        if let last = cx.lastScroll {
            if ["again", "more", "keep scrolling", "a bit more", "scroll more"].contains(p) { return [.scroll(nil, dx: 0, dy: last)] }
            if ["a little more", "a tiny bit more", "little more", "just a little more"].contains(p) {
                return [.scroll(nil, dx: 0, dy: last.signum() * max(1, abs(last) / 2))]
            }
        }
        switch p {
        case "scroll to the top", "go to the top", "top of the page": return [.press(["cmd", "up"])]
        case "scroll to the bottom", "go to the bottom", "bottom of the page": return [.press(["cmd", "down"])]
        case "undo", "undo that", "undo it": return [.press(["cmd", "z"])]
        case "redo", "redo that": return [.press(["cmd", "shift", "z"])]
        case "copy", "copy that", "copy this": return [.press(["cmd", "c"])]
        case "select all", "select everything": return [.press(["cmd", "a"])]
        case "zoom in": return [.press(["cmd", "="])]
        case "zoom out": return [.press(["cmd", "-"])]
        case "next window", "other window", "the other window", "switch windows": return [.press(["cmd", "`"])]
        default: break
        }
        guard cx.browserInFront else { return nil }
        switch p {
        case "next tab", "go to the next tab", "switch to the next tab": return [.press(["control", "tab"])]
        case "previous tab", "last tab", "go to the previous tab": return [.press(["control", "shift", "tab"])]
        case "new tab", "open a new tab", "open new tab": return [.press(["cmd", "t"])]
        case "go back", "back": return [.press(["cmd", "["])]
        case "go forward", "forward": return [.press(["cmd", "]"])]
        case "reload", "refresh", "reload the page", "refresh the page", "refresh this page": return [.press(["cmd", "r"])]
        default: return nil
        }
    }

    static func groups(_ s: String, _ rx: String) -> [String]? {
        guard let r = try? NSRegularExpression(pattern: rx) else { return nil }
        let ns = s as NSString
        guard let m = r.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }
}
