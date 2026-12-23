import AppKit
import FreefallCore
import SpaceWalkCore
@testable import SpaceWalkMac
import Testing

@Suite(.serialized) struct MacTests {
    func watch(busy: Bool = true, acting: Bool = true) -> (InputWatch, DispatchGate, Got) {
        let g = DispatchGate(); g.open()
        let w = InputWatch(gate: g), got = Got()
        w.onTakeover = { got.add("takeover") }; w.onStop = { _ in got.add("stop") }
        w.set(busy: busy, acting: acting)
        return (w, g, got)
    }
    func now() -> Double { Clock.ms() / 1000 }

    @Test func movingTheMouseWhileItWorksTakesOver() {
        let (w, g, got) = watch()
        let t = now()
        for i in 0..<12 { w.handle(ObservedInput(kind: .mouseMove, time: t + Double(i) * 0.02, x: 100 + Double(i) * 15, y: 100)) }
        #expect(got.all.contains("takeover") && !g.isOpen)
    }
    @Test func itsOwnEventsAndAnIdleMouseDoNot() {
        let (w, g, got) = watch()
        for i in 0..<12 { w.handle(ObservedInput(kind: .mouseMove, userData: Freefall.eventTag, time: now() + Double(i) * 0.02, x: Double(i) * 30, y: 9)) }
        w.set(busy: true, acting: false)
        for i in 0..<12 { w.handle(ObservedInput(kind: .mouseMove, time: now() + Double(i) * 0.02, x: Double(i) * 30, y: 9)) }
        #expect(got.all.isEmpty && g.isOpen)
    }
    @Test func aRealClickTakesOverButNotOnOurOwnWindow() {
        let (w, g, got) = watch()
        w.set(ownWindows: [CGRect(x: 0, y: 0, width: 200, height: 100)], typing: false)
        w.handle(ObservedInput(kind: .mouseDown, time: now(), x: 50, y: 50))
        #expect(got.all.isEmpty && g.isOpen)
        w.handle(ObservedInput(kind: .mouseDown, time: now(), x: 500, y: 50))
        #expect(got.all == ["takeover"] && !g.isOpen)
    }
    @Test func escapeTwiceWithinASecondStopsEvenWhenNothingIsWatched() {
        let (w, g, got) = watch(busy: false, acting: false)
        let t = now(), tok = g.token
        w.handle(ObservedInput(kind: .keyDown, keyCode: 53, time: t)); w.handle(ObservedInput(kind: .keyUp, keyCode: 53, time: t + 0.05))
        #expect(got.all.isEmpty)
        w.handle(ObservedInput(kind: .keyDown, keyCode: 53, time: t + 0.6))
        #expect(got.all == ["stop"] && !g.valid(tok))
    }
    @Test func twoSlowEscapesDoNotStop() {
        let (w, _, got) = watch(busy: false, acting: false)
        let t = now()
        w.handle(ObservedInput(kind: .keyDown, keyCode: 53, time: t)); w.handle(ObservedInput(kind: .keyUp, keyCode: 53, time: t + 0.05))
        w.handle(ObservedInput(kind: .keyDown, keyCode: 53, time: t + 1.4))
        #expect(got.all.isEmpty)
    }

    @Test func shortcutsThatMacOSUsesAreRefused() {
        #expect(HotKey.conflict(Shortcut(keyCode: 49, modifiers: [.cmd])) != nil)      // Spotlight
        #expect(HotKey.conflict(Shortcut(keyCode: 0, modifiers: [])) != nil)           // a bare letter
        #expect(HotKey.conflict(HotKey.fallback) == nil)
    }

    @Test func keysLiveInTheKeychainOnly() {
        Vault.service = "app.spacewalk.tests"
        defer { Vault.delete("unit"); Vault.service = "app.spacewalk.keys" }
        #expect(Vault.save("  made-up-value\n", for: "unit"))
        #expect(Vault.read("unit") == "made-up-value" && Vault.has("unit"))
        #expect(Vault.save("second", for: "unit") && Vault.read("unit") == "second")
        #expect(Vault.delete("unit") && !Vault.has("unit"))
    }
    @Test func settingsSurviveARestartAndHoldNoKeys() throws {
        let name = "app.spacewalk.tests.settings", d = try #require(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        var s = SpaceWalkMac.Settings()
        s.active = "gemini"; s.speed = .deliberate; s.preferredApps = ["Email": "Mail"]; s.instructions = "Write in British English."
        s.save(d)
        #expect(SpaceWalkMac.Settings.load(d) == s)
        #expect(s.guidance == "Use Mail for email.\nWrite in British English.")
        let raw = String(decoding: try JSONEncoder().encode(s), as: UTF8.self).lowercased()
        #expect(!raw.contains("apikey") && !raw.contains("secret"))
    }

    @MainActor @Test func aLeakyLocalProfileRefusesToStart() {
        var s = SpaceWalkMac.Settings()
        var p = Profile.defaults.first { $0.id == "local" }!
        p.fallback = Endpoint(.openai)
        s.profiles = [p]; s.active = "local"
        let x = Session()
        x.start(s)
        #expect(!x.on && x.trouble?.contains("api.openai.com") == true && x.engine.planner == nil)
    }

    @Test func passwordsAreBlackedOutBeforeAnythingLeaves() throws {
        let c = try #require(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        let win = CGRect(x: 500, y: 300, width: 100, height: 50)      // Retina: two pixels per point
        let out = NSBitmapImageRep(cgImage: Eyes.masked(c.makeImage()!, window: win, secure: [CGRect(x: 520, y: 310, width: 30, height: 10)])!)
        #expect(out.colorAt(x: 70, y: 30)!.brightnessComponent < 0.05)      // inside the field
        #expect(out.colorAt(x: 180, y: 90)!.brightnessComponent > 0.95)
    }
    @Test func textInPicturesIsReadOnThisMac() throws {
        let i = NSImage(size: .init(width: 400, height: 120), flipped: false) { r in NSColor.white.setFill(); r.fill(); ("Departs 07:04" as NSString).draw(at: .init(x: 20, y: 40), withAttributes: [.font: NSFont.systemFont(ofSize: 36), .foregroundColor: NSColor.black]); return true }
        let cg = try #require(i.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let w = Eyes.recognise(cg, in: CGRect(x: 1000, y: 200, width: 400, height: 120))
        #expect(w.contains { $0.0.contains("07:04") && $0.1.minX >= 1000 && $0.1.maxY <= 320 })
    }

    @Test @MainActor func wordsNobodySaidDoNotCountButAQuietStopDoes() {
        let x = Session()
        x.engine.voiceAt = nil
        #expect(!x.spoken("approve") && !x.spoken("yes") && !x.spoken("send it"))
        #expect(x.spoken("stop") && x.spoken("Open Mail and wait."))
        #expect(!x.spoken("no"))
        x.engine.voiceAt = Clock.ms() - 9000
        #expect(!x.spoken("approve"))
        x.engine.voiceAt = Clock.ms() - 300
        #expect(x.spoken("approve"))
    }

    @Test func anExpectedSecondGuessWins() {
        guard #available(macOS 26.0, *) else { return }
        let e: Set<String> = ["lyon", "mail"]
        #expect(DictationEars.pick("Leon ", ["Leon ", "Lyon "], expected: e) == "Lyon ")
        #expect(DictationEars.pick("Lyon ", ["Lyon ", "lion "], expected: e) == "Lyon ")
        #expect(DictationEars.pick("Madrid", ["Madrid", "Mad rid"], expected: e) == "Madrid")
    }

    @Test func aCaptureThatNeverAnswersDoesNotHoldUpTheWork() async {
        let t = Clock.ms()
        let r: Int? = await Eyes.within(120) { try? await Task.sleep(nanoseconds: 5_000_000_000); return 1 }
        #expect(r == nil && Clock.ms() - t < 1000)
        #expect(await Eyes.within(500) { 7 } == 7)
    }
}
