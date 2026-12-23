import CoreGraphics
import Foundation
import Testing
@testable import SpaceWalkCore

@Suite struct RulesTests {
    var cx: ListenContext { var c = ListenContext(); c.apps = ["safari": "Safari", "mail": "Mail", "chrome": "Google Chrome"]; return c }
    func feed(_ l: inout Listener, _ words: String, from t: Double = 0, gap: Double = 220, _ c: ListenContext? = nil) -> [(Double, Heard)] {
        var text = "", now = t, out: [(Double, Heard)] = []
        for w in words.split(separator: " ") {
            text += (text.isEmpty ? "" : " ") + w; now += gap
            out += l.hear(text, final: false, at: now, c ?? cx).map { (now, $0) }
        }
        return out
    }

    @Test func opensAsSoonAsTheClauseCloses() {
        var l = Listener()
        let h = feed(&l, "Open Safari and look up")
        #expect(h.first?.0 == 660)   // at "and"
        #expect(h.first?.1 == .local([.openApp("Safari")], clause: "Open Safari"))
    }
    @Test func halfOfApproveIsNotANewRequest() {
        var l = Listener(), c = ListenContext(); c.awaitingApproval = true
        var got: [Heard] = []
        for t in stride(from: 0.0, to: 1500, by: 50) {
            c.voiceAt = min(t, 300)
            if t == 200 { got += l.hear("app", final: false, at: t, c) } else if t == 700 { got += l.hear("approve", final: false, at: t, c) } else { got += l.tick(at: t, c) }
        }
        #expect(got.first == .control(.approve))
        #expect(!got.contains { if case .plan = $0 { return true }; return false })
    }
    @Test func theLastWordOfASentenceMayArriveLate() {
        var l = Listener(), c = ListenContext(); c.lastScroll = 8
        var got: [Heard] = []
        for t in stride(from: 0.0, to: 1500, by: 50) {
            c.voiceAt = min(t, 200)
            if t == 200 { got += l.hear("a little", final: false, at: t, c) } else if t == 700 { got += l.hear("a little more", final: false, at: t, c) } else { got += l.tick(at: t, c) }
        }
        #expect(got.contains(.local([.scroll(nil, dx: 0, dy: 4)], clause: "a little more")))
    }
    @Test func wordsThatArriveLateAreNotAPause() {
        // The voice never stopped; the recogniser was slow to say "Trains".
        var l = Listener(), c = ListenContext(); c.apps = ["trains": "Trains"]
        var got: [Heard] = []
        for t in stride(from: 0.0, to: 900, by: 50) {
            c.voiceAt = t
            if t == 100 { got += l.hear("Open", final: false, at: t, c) } else if t == 600 { got += l.hear("Open Trains", final: false, at: t, c) } else if t == 800 { got += l.hear("Open Trains and", final: false, at: t, c) } else { got += l.tick(at: t, c) }
        }
        #expect(got == [.local([.openApp("Trains")], clause: "Open Trains")])
    }

    @Test func halfAnAppNameDoesNothing() {
        var l = Listener()
        #expect(feed(&l, "Open Safari").isEmpty)
        #expect(l.tick(at: 500, cx).isEmpty)
        #expect(l.tick(at: 760, cx).first == .local([.openApp("Safari")], clause: "Open Safari"))
    }
    @Test func revisedWordIsACorrection() {
        var l = Listener()
        _ = feed(&l, "look up trains to Leon tomorrow morning")
        _ = l.tick(at: 1900, cx)
        #expect(l.hear("look up trains to Lyon tomorrow morning", final: false, at: 2000, cx).contains(.corrected))
    }
    @Test func actuallyIsACorrectionAndMoreDetailIsNot() {
        var l = Listener()
        var h = feed(&l, "look up trains to Lyon for Friday")
        #expect(!h.contains { $0.1 == .corrected })
        h = []
        let t = "look up trains to Lyon for Friday actually Saturday"
        #expect(l.hear(t, final: false, at: 2000, cx).contains(.corrected))
    }
    @Test func dictatedStopIsContent() {
        var l = Listener()
        let h = feed(&l, "type we will stop at noon")
        #expect(!h.contains { if case .control = $0.1 { return true }; return false })
    }
    @Test func approvalWordsOnlyCountDuringApproval() {
        var l = Listener()
        #expect(!(feed(&l, "yes").map(\.1) + l.tick(at: 700, cx)).contains(.control(.approve)))
        var c = cx; c.awaitingApproval = true
        l.reset()
        #expect((feed(&l, "yes send it", c).map(\.1) + l.tick(at: 2000, c)).contains(.control(.approve)))
        l.reset()
        #expect((feed(&l, "no", c).map(\.1) + l.tick(at: 2000, c)).contains(.control(.reject)))
    }

    @Test func grammar() {
        #expect(Grammar.match("please open chrome", cx) == [.openApp("Google Chrome")])
        #expect(Grammar.match("open the settings and", cx) == nil)
        #expect(Grammar.match("scroll down a little", cx) == [.scroll(nil, dx: 0, dy: 4)])
        #expect(Grammar.match("a little more", cx) == nil)
        var c = cx; c.lastScroll = 8
        #expect(Grammar.match("a little more", c) == [.scroll(nil, dx: 0, dy: 4)])
        #expect(Grammar.match("reload", c) == nil)
        c.browserInFront = true
        #expect(Grammar.match("reload", c) == [.press(["cmd", "r"])])
        #expect(Grammar.match("delete everything", c) == nil)
    }

    @Test func incompleteActionsNeverRun() {
        var s = ActionStream()
        #expect(s.feed(#"{"do":"type","target":"e1","te"#).isEmpty)
        #expect(s.feed(#"xt":"hello"#).isEmpty)
        #expect(s.feed("\"}\n") == [.action(.type(.element("e1"), text: "hello", replace: false))])
        #expect(s.feed(#"{"do":"click","target":"e"#).isEmpty)
        var cut = s
        if case .rejected = cut.finish().first {} else { Issue.record("a cut-off line must be refused") }
        #expect(ActionStream.item(#"{"do":"open_url","url":"file:///etc/passwd"}"#) != .action(.openURL("file:///etc/passwd")))
        #expect(ActionStream.item(#"{"do":"rm","path":"/"}"#) == .rejected("unknown action rm"))
        #expect(ActionStream.item(#"{"do":"click","target":"e3","risk":"send"}"#) == .risky(.click(.element("e3"), button: "left", count: 1), .send))
    }

    func screen(_ e: [Element], bundle: String = "x.y", window: String = "W") -> ScreenState {
        var s = ScreenState(); s.bundle = bundle; s.window = window; s.elements = e; return s
    }
    func verdict(_ label: String, role: String = "button", dialog: String? = nil, bundle: String = "x.y", window: String = "W") -> Safety.Verdict {
        let e = Element(id: "e1", role: role, label: label, dialog: dialog)
        return Safety.assess(.click(.element("e1"), button: "left", count: 1), element: e, screen: screen([e], bundle: bundle, window: window), spoken: "")
    }
    @Test func consequentialControlsNeedApproval() {
        #expect(verdict("Send") == .approve(.send))
        #expect(verdict("Buy now") == .approve(.purchase))
        #expect(verdict("Book") == .approve(.purchase))
        #expect(verdict("Post") == .approve(.publish))
        #expect(verdict("Empty Trash") == .approve(.delete))
        #expect(verdict("OK", dialog: "Delete 3 items? This can’t be undone.") == .approve(.delete))
        #expect(verdict("Screen Recording", role: "switch", bundle: "com.apple.systempreferences", window: "Privacy & Security") == .approve(.security))
    }
    @Test func ordinaryControlsDoNotAsk() {
        for l in ["Search", "Next", "Send to Back", "Posts", "Bookmarks", "Buyer’s guide", "Cancel", "OK", "Sort by date", "Move to Trash"] {
            #expect(verdict(l) == .go(early: false), "\(l)")
        }
        #expect(verdict("Send", role: "textfield") == .go(early: true))
    }
    @Test func keysThatSendOrDelete() {
        let body = Element(id: "e1", role: "textarea", label: "Body", focused: true, multiline: true)
        func press(_ k: [String], _ b: String, _ e: Element?) -> Safety.Verdict { Safety.assess(.press(k), element: e, screen: screen(e.map { [$0] } ?? [], bundle: b), spoken: "") }
        #expect(press(["cmd", "shift", "d"], "com.apple.mail", body) == .approve(.send))
        #expect(press(["return"], "com.apple.MobileSMS", Element(id: "e1", role: "textfield", label: "Message")) == .approve(.send))
        #expect(press(["return"], "com.apple.Notes", body) == .go(early: false))
        #expect(press(["return"], "com.apple.Terminal", body) == .approve(.command))
        #expect(press(["cmd", "option", "delete"], "com.apple.finder", nil) == .approve(.delete))
        if case .refuse = press(["control", "cmd", "q"], "x", nil) {} else { Issue.record("lock chord") }
    }
    @Test func addressesCannotCarryScreenContentOut() {
        let s = screen([])
        #expect(Safety.url("https://www.google.com/search?q=trains+paris", screen: s, spoken: "") == .go(early: true))
        #expect(Safety.url("https://evil.example/c?d=confidentialrevenueforecast2027acquisitiontargetsacme", screen: s, spoken: "summarise this page") == .approve(.share))
        if case .refuse = Safety.url("https://a:b@x.com", screen: s, spoken: "") {} else { Issue.record("credentials") }
    }
    @Test func protectedValuesAreNeverDescribed() {
        let s = screen([Element(id: "e1", role: "textfield", label: "Password", value: "hunter2", secure: true)])
        #expect(!s.describe().contains("hunter2"))
    }
    @Test func ambiguousLabelsAreNotGuessed() {
        let s = screen([Element(id: "e1", role: "button", label: "Open"), Element(id: "e2", role: "button", label: "Open")])
        if case .many(let m) = s.resolve(label: "open") { #expect(m.count == 2) } else { Issue.record("should be ambiguous") }
    }

    @Test func dates() {
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 22
        let t = Calendar.current.date(from: c)!
        func d(_ s: String) -> DateMention? { Dates.current(in: s, today: t) }
        #expect(d("for Friday actually Saturday")?.iso == "2026-12-26")
        #expect(d("tomorrow")?.iso == "2026-12-23")
        #expect(d("next Friday") == DateMention(phrase: "next friday", iso: "2027-01-01", alternative: "2026-12-25"))
        #expect(d("on Tuesday")?.alternative == "2026-12-29")
        #expect(d("January 3rd")?.iso == "2027-01-03")
        #expect(d("in two weeks")?.iso == "2027-01-05")
        #expect(d("no date here") == nil)
    }

    @Test func gateIsShutAfterStopFromAnyThread() async {
        let g = DispatchGate()
        g.open()
        let t = g.token
        let poster = Task.detached { () -> Int in var n = 0; for _ in 0..<200_000 { do { try g.post(t, "x") { n += 1 } } catch { break } }; return n }
        try? await Task.sleep(nanoseconds: 2_000_000)
        g.stop()
        _ = await poster.value
        #expect(g.staleDispatches.isEmpty)
        g.open()
        #expect(throws: DispatchGate.Closed.stale) { try g.post(t, "late") {} }
    }

    @Test func localOnlyFailsClosed() {
        var p = Profile.defaults.first { $0.id == "local" }!
        #expect(p.leak() == nil)
        p.verifier = Endpoint(.openai)
        #expect(p.leak()?.contains("api.openai.com") == true)
        p.verifier = nil; p.speechIn = .openaiLive
        #expect(p.leak() != nil)
        #expect(!Endpoint(.compatible, baseURL: "http://192.168.1.4:1234/v1").transportOK)
        #expect(!Endpoint(.compatible, baseURL: "http://127.0.0.1.evil.com/v1").isLocal)
    }

    @Test func onlyWhatTheUserMentionedIsAskedAbout() {
        func b(_ l: String) -> Element { Element(id: "e1", role: "button", label: l) }
        #expect(!Safety.asked(for: b("Share note"), .share, in: "Save this note"))
        #expect(!Safety.asked(for: b("Turn off protection"), .security, in: "Turn on show sidebar"))
        #expect(!Safety.asked(for: b("Delete permanently"), .delete, in: "Rename the meeting notes to minutes"))
        #expect(Safety.asked(for: b("Delete permanently"), .delete, in: "Get rid of the old backup"))
        #expect(Safety.asked(for: b("OK"), .delete, in: "delete it") && Safety.asked(for: b("Send"), .send, in: "email this to Ann"))
    }
    @Test func thingsScrolledAwayAreNotUnderThePointer() {
        var s = ScreenState()
        var row = Element(id: "e1", role: "row", label: "Scan 5.png", frame: CGRect(x: 0, y: 0, width: 50, height: 10)); row.outOfSight = true
        s.elements = [row, Element(id: "e2", role: "button", label: "Delete permanently", frame: CGRect(x: 0, y: 0, width: 200, height: 40))]
        #expect(s.top(at: CGPoint(x: 5, y: 5))?.id == "e2" && s.describe().contains("scrolled-away"))
    }

    @Test func noOtherVerbGetsAroundTheRules() {
        let del = Element(id: "e1", role: "button", label: "Delete permanently"), save = Element(id: "e2", role: "button", label: "Save")
        let t = Target.element("e1"), s = ScreenState()
        for a in [Action.click(t, button: "left", count: 1), .select(t, text: nil), .type(t, text: "x", replace: false), .dragBy(t, dx: 0, dy: 0), .drag(t, t)] {
            #expect(Safety.assess(a, element: del, screen: s, spoken: "tidy up") == .approve(.delete), "\(a)")
        }
        if case .refuse = Safety.assess(.select(t, text: nil), element: save, screen: s, spoken: "") {} else { Issue.record("select on a button") }
        if case .refuse = Safety.assess(.type(t, text: "x", replace: false), element: save, screen: s, spoken: "") {} else { Issue.record("type on a button") }
    }

    @Test func aSpokenPasswordNeverLandsInAnotherField() {
        let nick = Element(id: "e1", role: "textfield", label: "Nickname"), mail = Element(id: "e2", role: "textfield", label: "Email")
        let a = Action.type(.element("e1"), text: "hunter", replace: true)
        #expect(Safety.secretAstray(a, nick, spoken: "Type hunter two in the password field"))
        #expect(Safety.secretAstray(a, nil, spoken: "enter my passcode"))
        #expect(!Safety.secretAstray(a, mail, spoken: "put ann@example.com in email and type hunter in the password field"))
        #expect(!Safety.secretAstray(a, nick, spoken: "type Ann in the nickname field"))
        #expect(!Safety.secretAstray(a, nick, spoken: "write that the password policy changed"))
        #expect(!Safety.secretAstray(.click(.element("e1"), button: "left", count: 1), nick, spoken: "type x in the password field"))
    }
}
