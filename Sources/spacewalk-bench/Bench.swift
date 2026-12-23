import AppKit
import SpaceWalkCore
import SpaceWalkMac

enum Bench {
    static let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    static let lab = root.appendingPathComponent("build/lab")

    static func value(_ a: [String], _ k: String) -> String? { a.firstIndex(of: k).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }

    /// Real mouse and keyboard events are sent, so never start while someone is using the Mac.
    /// When the bench itself last moved something, and when a person last did.
    nonisolated(unsafe) static var ownTouch = 0.0
    nonisolated(unsafe) static var realTouch = 0.0
    /// Did a person touch this Mac since `t`? Judged by the system's own clock of the last input, minus the bench's.
    static func touched(since t: Double) -> Bool {
        let last = Clock.ms() - CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!) * 1000
        return last > ownTouch + 400 && last > t + 50
    }
    /// The pointer is only borrowed once nobody has touched this Mac for a good while. The bench's own events do not count.
    static func whenIdle(_ seconds: Double = 60) async {
        var told = false
        while true {
            let last = Clock.ms() - CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!) * 1000
            if last > ownTouch + 400 { realTouch = max(realTouch, last) }
            if Clock.ms() - realTouch >= seconds * 1000 { return }
            if !told { print("waiting until nobody has used the Mac for \(Int(seconds)) s"); told = true }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    @MainActor static func main(_ a: [String]) async throws {
        switch a.first {
        case "see": try await see(a.count > 1 ? a[1] : "Trains")
        case "ask": try await ask(a[1], a[2])
        case "talk": try await talk(a[1], Array(a.dropFirst(2)))
        case "hear": try await hear(a[1])
        case "demo": try await demo(a[1], Array(a.dropFirst(2)))
        case "idle": await whenIdle()
        case "facts": try facts()
        case "keys": keys(a.count > 1 ? a[1] : "read")
        case "run": try await suite(Array(a.dropFirst()))
        default: print("usage: spacewalk-bench see <App>")
        }
    }

    /// Checks key storage with a made-up key in an account of its own: keys save, then, from another build, keys read; keys delete.
    static func keys(_ what: String) {
        let a = "selftest"
        switch what {
        case "save": print("saved", Vault.save("made-up-value", for: a))
        case "delete": print("deleted", Vault.delete(a), "left", Vault.has(a))
        default: print("has", Vault.has(a), "read", Vault.read(a) == "made-up-value")
        }
    }

    /// What the on-device planner answers for a sentence on a given app. Nothing is carried out.
    @MainActor static func ask(_ name: String, _ words: String) async throws {
        await whenIdle(4)
        await LabApps.prepare([name], front: name)
        let w = MacWorld()
        var i = Prompt.Input()
        if name == "Trains", words.hasPrefix("+") {
            LabApps.send("Trains", "search", ["From": "Paris", "To": "Lyon", "Date": "2026-12-26"])
            try? await Task.sleep(nanoseconds: 300_000_000)
            i.done = ["- Type “Paris” in “From” → it now says “Paris”", "- Type “Lyon” in “To” → it now says “Lyon”", "- Type “2026-12-26” in “Date” → it now says “2026-12-26”", "- Click “Search trains” → pressed"]
        }
        i.request = words.trimmingCharacters(in: ["+"]); i.screen = await w.observe()
        let m = AppleModel(); m.prewarm()
        for f in [true, false, false, false, false] {
            var rq = PlanRequest(system: Prompt.system(compact: true), user: Prompt.user(i, compact: true), maxTokens: 350, screen: i.screen, words: words)
            rq.mayLook = f
            rq.user = Prompt.user(i, compact: true)
            if words.hasPrefix("+") { rq.handled = Set(i.screen.elements.filter { $0.isField || $0.label == "Search trains" }.map(\.id)) }
            let t = Clock.ms()
            do { for try await e in m.stream(rq) { if case .text(let x) = e { print(Int(Clock.ms() - t), x, terminator: "") } } } catch { print("error", error) }
            print(Int(Clock.ms() - t), "end\n")
        }
    }

    @MainActor static func see(_ name: String) async throws {
        let w = MacWorld()
        w.apps.folders = [lab.path]
        await whenIdle()
        let g = DispatchGate(); g.open()
        let t0 = Clock.ms()
        let o = await w.perform(.openApp(name), on: nil, to: nil, screen: ScreenState(), token: g.token, gate: g)
        print("open:", o, Int(Clock.ms() - t0), "ms")
        for _ in 0..<3 { let t = Clock.ms(); let s = await w.observe(); print("read \(s.elements.count) elements in \(Int(Clock.ms() - t)) ms") }
        let s = await w.observe()
        print(s.describe())
        print("frame", s.windowFrame, "default", s.defaultButton ?? "-", "ocr", s.usedOCR)
        let t = Clock.ms(); let p = await w.images(s, around: nil); print("picture", p.map(\.count), Int(Clock.ms() - t), "ms")
    }
}
