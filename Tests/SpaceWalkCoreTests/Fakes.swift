import CoreGraphics
import Foundation
@testable import SpaceWalkCore

/// A pretend Mac: an app launcher, a train search form and a mail window.
final class FakeWorld: World, @unchecked Sendable {
    var state = ScreenState()
    var performed: [String] = []
    var sent: [String] = []
    var delayMs: UInt64 = 0
    var fail: Set<String> = []
    var onPerform: ((Action) -> Void)?
    let appNames = ["safari": "Safari", "mail": "Mail", "notes": "Notes", "trains": "Trains"]

    init() { finder() }
    func finder() { state.app = "Finder"; state.bundle = "com.apple.finder"; state.window = "Desktop"; state.pid = 1; state.elements = [] }
    func trains() {
        state.app = "Trains"; state.bundle = "lab.trains"; state.window = "Trains"; state.pid = 2
        state.elements = [Element(id: "e1", role: "textfield", label: "From"), Element(id: "e2", role: "textfield", label: "To"),
                          Element(id: "e3", role: "textfield", label: "Date"), Element(id: "e4", role: "button", label: "Search trains"),
                          Element(id: "e5", role: "button", label: "Buy ticket")]
    }
    func mail(to: String = "ann@example.com") {
        state.app = "Mail"; state.bundle = "com.apple.mail"; state.window = "New Message"; state.pid = 3
        state.elements = [Element(id: "e1", role: "textfield", label: "To", value: to), Element(id: "e2", role: "textarea", label: "Body", value: "Hi", multiline: true),
                          Element(id: "e3", role: "button", label: "Send"), Element(id: "e9", role: "textfield", label: "Password", secure: true)]
    }
    func observe() async -> ScreenState { state.at = Clock.ms(); return state }
    func images(_ snapshot: ScreenState, around focus: CGRect?) async -> [Data] { [] }
    func isBrowser(_ b: String) -> Bool { b == "com.apple.Safari" }

    func perform(_ a: Action, on e: Element?, to other: Element?, screen: ScreenState, token: DispatchGate.Token, gate: DispatchGate) async -> Outcome {
        if delayMs > 0 { try? await Task.sleep(nanoseconds: delayMs * 1_000_000) }
        do { try gate.post(token, "\(a)") {} } catch { return Outcome(ok: false, effect: "\(error)", closed: true) }
        onPerform?(a)
        if fail.contains(e?.label ?? "") { return Outcome(ok: false, effect: "it did not react") }
        performed.append(Engine.describe(a, e, other))
        switch a {
        case .openApp(let n):
            if n == "Mail" { mail() } else if n == "Trains" { trains() } else { state.app = n; state.bundle = "com.apple.\(n)"; state.window = n; state.elements = [] }
        case .type(_, let t, _): if let i = state.elements.firstIndex(where: { $0.id == e?.id }) { state.elements[i].value = t }
        case .click:
            if e?.label == "Send" { sent.append("\(state.elements[0].value): \(state.elements[1].value)"); state.window = "Sent"; state.elements = [Element(id: "e8", role: "text", label: "Message sent")] }
            if e?.label == "Search trains" {
                state.elements.removeAll { $0.id.hasPrefix("e1") && $0.id.count > 2 }
                state.elements.append(Element(id: "e11", role: "row", label: "07:04 direct \(state.elements[2].value)"))
            }
        default: break
        }
        return Outcome(ok: true, effect: "")
    }
}

/// Answers with whatever the script says for the request it is shown.
final class ScriptedPlanner: PlannerModel, @unchecked Sendable {
    let name = "scripted", sees = false
    var compact = false
    var latencyMs: UInt64 = 5
    var lineMs: UInt64 = 1
    var asked: [String] = []
    var requests: [PlanRequest] = []
    let answer: (String, Int) throws -> [String]
    init(_ a: @escaping (String, Int) throws -> [String]) { answer = a }
    func stream(_ r: PlanRequest) -> AsyncThrowingStream<PlanEvent, Error> {
        asked.append(r.user)
        requests.append(r)
        let n = asked.count
        return AsyncThrowingStream { c in
            let t = Task {
                do {
                    try await Task.sleep(nanoseconds: self.latencyMs * 1_000_000)
                    for l in try self.answer(r.user, n) {
                        if l == "DROP" { throw ProviderFailure.truncated }
                        c.yield(.text(l + "\n"))
                        try await Task.sleep(nanoseconds: self.lineMs * 1_000_000)
                    }
                    c.finish()
                } catch { c.finish(throwing: error) }
            }
            c.onTermination = { _ in t.cancel() }
        }
    }
}

@MainActor
final class Rig {
    let world = FakeWorld()
    let engine: Engine
    let planner: ScriptedPlanner
    var clock = 10_000.0
    var said: [String] = []
    var finished: [(Bool, String)] = []
    var events: [String] = []
    init(_ a: @escaping (String, Int) throws -> [String]) {
        planner = ScriptedPlanner(a)
        engine = Engine(world: world)
        engine.planner = planner
        engine.now = { [weak self] in self?.clock ?? 0 }
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 22; c.hour = 12
        let tuesday = Calendar.current.date(from: c)!
        engine.today = { tuesday }
        engine.onSay = { [weak self] in self?.said.append($0) }
        engine.onFinished = { [weak self] in self?.finished.append(($0, $1)) }
        engine.onTrace = { [weak self] in self?.events.append("\($0) \($1)") }
        engine.begin()
    }
    var transcript = ""
    /// Speak word by word, `gap` virtual ms apart, letting real tasks run in between.
    func speak(_ s: String, gap: Double = 220) async {
        for w in s.split(separator: " ") {
            transcript += (transcript.isEmpty ? "" : " ") + w
            clock += gap
            engine.hear(transcript)
            await breathe()
        }
    }
    func quiet(_ ms: Double) async {
        var left = ms
        while left > 0 { clock += 50; left -= 50; engine.tick(); await breathe(2) }
    }
    func breathe(_ ms: UInt64 = 12) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
    func until(_ what: () -> Bool) async { for _ in 0..<400 where !what() { await breathe(5) } }
}
