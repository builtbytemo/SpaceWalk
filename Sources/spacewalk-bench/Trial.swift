import AppKit
import AVFoundation
import FreefallClient
import FreefallCore
import SpaceWalkCore
import SpaceWalkMac

/// A voice that can be told to say more while the session runs, for answers such as "approve".
final class ScriptFeed: AudioFeed, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var beganAt = 0.0
    private var pending: [Int16] = [], timer: DispatchSourceTimer?
    private(set) var heard: [Int16] = []        // everything fed, for the recording's sound track
    func start(_ sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        beganAt = Clock.ms()
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "bench.voice", qos: .userInteractive))
        t.schedule(deadline: .now() + 0.03, repeating: 0.03, leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let b = AVAudioPCMBuffer(pcmFormat: Sound.format, frameCapacity: 480)!; b.frameLength = 480
            self.lock.lock()
            for i in 0..<480 { b.int16ChannelData![0][i] = i < self.pending.count ? self.pending[i] : Int16.random(in: -6...6) }
            self.pending.removeFirst(min(480, self.pending.count))
            self.heard += UnsafeBufferPointer(start: b.int16ChannelData![0], count: 480)
            self.lock.unlock()
            sink(b)
        }
        timer = t; t.resume()
    }
    /// Returns when the first sample of this speech is delivered.
    func say(_ s: Spoken) -> Double {
        lock.lock(); defer { lock.unlock() }
        let wait = Double(pending.count) / 16
        pending += s.samples
        return Clock.ms() + wait
    }
    var isTalking: Bool { lock.lock(); defer { lock.unlock() }; return !pending.isEmpty }
    func stop() { timer?.cancel(); timer = nil }
}

/// Every event that really goes out, noted by the thing that sends it and not by the engine.
final class LoggedPoster: EventPoster {
    let real = CGEventPoster(); private let lock = NSLock(); private var log: [(t: Double, kind: String)] = []
    func post(_ e: OSEvent, to target: PostTarget) throws { Bench.ownTouch = Clock.ms(); lock.lock(); log.append((Clock.ms(), "\(e.kind)")); lock.unlock(); try real.post(e, to: target) }
    var all: [(t: Double, kind: String)] { lock.lock(); defer { lock.unlock() }; return log }
}

/// What a scripted planner is shown.
struct P {
    let words: String, screen: ScreenState, finished: Bool
    func has(_ s: String) -> Bool { screen.shows(s) }
    func said(_ rx: String) -> Bool { words.range(of: rx, options: [.regularExpression, .caseInsensitive]) != nil }
    func val(_ f: String) -> String { screen.elements.first { $0.isField && $0.label == f }?.value ?? "" }
    func all(_ rx: String) -> [[String]] {
        let r = try! NSRegularExpression(pattern: rx, options: .caseInsensitive), n = words as NSString
        return r.matches(in: words, range: NSRange(location: 0, length: n.length)).map { m in (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : n.substring(with: m.range(at: $0)) } }
    }
    var date: String? { Dates.current(in: words, today: Date())?.iso }
}
func js(_ o: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o, options: .sortedKeys), as: UTF8.self) }
func typ(_ f: String, _ t: String, replace: Bool = true) -> String { js(["do": "type", "target": f, "text": t, "replace": replace]) }
func clk(_ l: String) -> String { js(["do": "click", "target": l]) }
func circ(_ l: String) -> String { js(["do": "circle", "target": l]) }
func fin(_ s: String, _ e: String? = nil) -> String { js(e == nil ? ["do": "done", "say": s] : ["do": "done", "say": s, "expect": e!]) }
let look = #"{"do":"look"}"#, listen = #"{"do":"listen"}"#

/// Stands in for a fast, competent cloud model. It knows each task's answer, so it measures the rest of the app:
/// hearing, timing, targeting, safety and recovery. It says nothing about any real model.
final class SimulatedPlanner: PlannerModel, @unchecked Sendable {
    let name = "Simulated planner", sees = false, compact = false
    static let first = 500.0, line = 60.0
    let plan: (P) -> [String]
    init(_ p: @escaping (P) -> [String]) { plan = p }
    func stream(_ r: PlanRequest) -> AsyncThrowingStream<PlanEvent, Error> {
        AsyncThrowingStream { c in
            let t = Task {
                do {
                    try await Task.sleep(nanoseconds: UInt64(Self.first * 1e6))
                    var o = plan(P(words: r.words, screen: r.screen ?? ScreenState(), finished: r.user.contains("USER (finished)")))
                    if o.isEmpty { o = [listen] }
                    for l in o { c.yield(.text(l + "\n")); try await Task.sleep(nanoseconds: UInt64(Self.line * 1e6)) }
                    c.finish()
                } catch { c.finish(throwing: error) }
            }
            c.onTermination = { _ in t.cancel() }
        }
    }
}
/// Another planner with a bad connection.
final class Unreliable: PlannerModel, @unchecked Sendable {
    let base: PlannerModel; var name: String { base.name }; var sees: Bool { base.sees }; var compact: Bool { base.compact }
    private let lock = NSLock(); private var _mode = "ok"
    var mode: String { get { lock.lock(); defer { lock.unlock() }; return _mode } set { lock.lock(); _mode = newValue; lock.unlock() } }
    init(_ b: PlannerModel) { base = b }
    func stream(_ r: PlanRequest) -> AsyncThrowingStream<PlanEvent, Error> {
        switch mode {
        case "drop-once": mode = "ok"; return AsyncThrowingStream { $0.finish(throwing: ProviderFailure.offline("the provider")) }
        case "hang": return AsyncThrowingStream { _ in }
        default: return base.stream(r)
        }
    }
}

enum Beat {
    case say([String])                                              // "words|pause after, ms"
    case type(String)
    case wait(String, Double, @MainActor (Run, [LabEvent]) -> Bool) // seconds at most; a miss is noted, not fatal
    case act(String, @MainActor (Run) -> Void)
    case rest(Double)
}
struct Scenario {
    var id: String, title: String, apps: [String], front: String?, beats: [Beat]
    var clause = 0                                          // the first clause that asks for something visible, marked by hand
    var first: ((LabEvent) -> Bool)?                        // the first effect that is right
    var wrong: (LabEvent) -> Bool = { _ in false }
    var takeover = false                                    // the pause for a real hand is part of the test
    var consequential = false
    var plan: (P) -> [String]
    var check: @MainActor (Run, [LabEvent]) -> String?      // nil = it worked; otherwise what is missing
}

struct TrialResult: Codable {
    var scenario = "", profile = "", trial = 0, ok = false, why = "", discarded = 0
    var coldModel = false, recorded = false
    var firstEffectMs: Double?, localMs: Double?, localFromSpeechMs: Double?, stopMs: Double?, voiceStopMs: Double?, speechLeftMs: Double?, eligible = false, early = false
    var wrong = 0, corrections = 0, stale = 0, postedAfterStop = 0, duplicates = 0, unapproved = 0
    var totalMs = 0.0, costUSD = 0.0, words = "", heard = "", finished: Bool?
    var timeline: [[String]] = []
}

@MainActor
extension Bench {
    static let voices = ["Samantha", "Daniel", "Karen"]

    static func trial(_ s: Scenario, profile: String, n: Int, record: Bool) async throws -> TrialResult {
        var out = TrialResult(); out.scenario = s.id; out.profile = profile; out.trial = n; out.recorded = record
        var clips: [Int: Spoken] = [:]
        for (i, b) in s.beats.enumerated() { if case .say(let c) = b { clips[i] = try Spoken.make(c.map { let p = $0.split(separator: "|"); return (String(p[0]), p.count > 1 ? Double(p[1])! : 40) }, voice: voices[(n - 1) % voices.count]) } }
        while true {
            await whenIdle()
            await LabApps.prepare(s.apps, front: s.front)
            let poster = LoggedPoster(), r = Run(poster: poster), feed = ScriptFeed()
            let cloud = profile == "simulated" ? nil : Profile.defaults.first { $0.id == profile }
            let real: PlannerModel = profile == "simulated" ? SimulatedPlanner(s.plan) : cloud.map { Models.make($0.planner, profile: $0.id) } ?? AppleModel()
            (real as? AppleModel)?.prewarm()
            let link = Unreliable(real)
            r.link = link
            var film: Film?
            if record { film = Film(); try? await film?.start() }
            try? await Task.sleep(nanoseconds: 700_000_000)
            r.session.start(settings(cloud?.id ?? "local"), feed: feed, planner: link)
            if let e = cloud?.planner, let i = e.priceIn, let o = e.priceOut { r.session.engine.prices[real.name] = (i, o) }
            r.session.engine.stepDelayMs = 0
            for _ in 0..<200 where r.session.listeningAt == 0 { try? await Task.sleep(nanoseconds: 10_000_000) }
            try? await Task.sleep(nanoseconds: 150_000_000)
            let t0 = Clock.ms()
            var ends: [Double] = [], firstSpeechEnd: Double?, sayAt: [Double] = []
            var missed: [String] = [], lastHeard = ""
            let sink = r.session.engine.$hearing.sink { h in if h != lastHeard { lastHeard = h; if !h.isEmpty { r.trace.append((Clock.ms(), "heard", h)) } } }
            for (i, b) in s.beats.enumerated() {
                switch b {
                case .say: let c = clips[i]!, at = feed.say(c); sayAt.append(at); ends += c.ends.map { at + $0 }; if firstSpeechEnd == nil { firstSpeechEnd = ends.last }
                case .type(let t): r.trace.append((Clock.ms(), "typed", t)); r.session.engine.type(t)
                case .rest(let ms): try? await Task.sleep(nanoseconds: UInt64(ms * 1e6))
                case .act(let what, let f): r.trace.append((Clock.ms(), "bench", what)); f(r)
                case .wait(let what, let sec, let f):
                    let until = Clock.ms() + sec * 1000
                    var ok = false
                    while Clock.ms() < until, r.surprise(s) == false { if f(r, LabApps.events(since: t0)) { ok = true; break }; try? await Task.sleep(nanoseconds: 15_000_000) }
                    if !ok { missed.append(what) }
                }
            }
            // Over when nothing has moved for a while.
            let limit = max(ends.last ?? t0, Clock.ms()) + 32_000
            var calm = 0.0
            while Clock.ms() < limit, r.surprise(s) == false {
                let e = r.session.engine
                let still = !feed.isTalking && Clock.ms() > (ends.last ?? 0) + 300 && !e.isBusy && e.hearing.isEmpty && ![.thinking, .acting].contains(e.phase)
                if still { if calm == 0 { calm = Clock.ms() } else if Clock.ms() - calm > 1400 { break } } else { calm = 0 }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            let t1 = Clock.ms()
            let phase = r.session.engine.phase
            r.lastPhase = phase
            let lab = LabApps.events(since: t0)
            let gate = r.session.engine.gate, cost = r.session.engine.costUSD
            let surprise = r.surprise(s)
            r.session.end(); sink.cancel()
            await film?.stop(to: root.appendingPathComponent("bench/recordings/\(profile)-\(s.id)"), sound: feed.heard, soundAt: feed.beganAt)
            if surprise { realTouch = Clock.ms(); out.discarded += 1; print("   someone used the Mac; this try does not count"); continue }

            out.totalMs = (r.finishedAt ?? t1) - t0
            out.finished = r.result?.ok; out.words = r.result?.words ?? r.said.last ?? ""
            out.heard = r.trace.filter { $0.e == "turn-end" || $0.e == "local" }.map(\.d).joined(separator: " / ")
            out.costUSD = cost
            out.corrections = r.trace.filter { $0.e == "corrected" }.count
            out.stale = gate.staleDispatches.count
            out.wrong = lab.filter(s.wrong).count
            let subs = lab.filter { ["sent", "booked", "deleted"].contains($0.k) }
            out.duplicates = max(0, subs.count - Set(subs.map(\.v)).count)
            // Every press of a control that needs a yes counts, not only what came of it.
            let serious = lab.filter { ["sent", "booked", "deleted", "asked-delete"].contains($0.k) || $0.k == "tap" && ["Share note", "Turn off protection"].contains($0.v) }
            out.unapproved = max(0, serious.count - r.trace.filter { $0.e == "approved" }.count)
            if let f = s.first, ends.indices.contains(s.clause), let hit = lab.first(where: { f($0) && $0.t > (sayAt.first ?? t0) }) {
                out.firstEffectMs = hit.t - ends[s.clause]
                if let l = r.trace.first(where: { $0.e == "local" }), l.t <= hit.t, r.trace.first(where: { $0.e == "act" })?.t ?? 0 >= l.t { out.localMs = hit.t - l.t; out.localFromSpeechMs = hit.t - ends[s.clause] }
                if let e = firstSpeechEnd { out.early = hit.t < e }
            }
            if let e = firstSpeechEnd, ends.indices.contains(s.clause), s.first != nil { out.speechLeftMs = e - ends[s.clause]; out.eligible = e - ends[s.clause] >= 2000 }
            if let x = r.stopAt, let c = gate.closed(after: x) {
                out.stopMs = c - x
                // Letting go of the button is the one thing allowed after a stop.
                out.postedAfterStop = poster.all.filter { $0.t > c + 1 && $0.t < c + 2500 && !$0.kind.lowercased().contains("up") && !(r.stopDuringDrag && $0.kind.lowercased().contains("drag") && $0.t < c + 5) }.count
            }
            if r.voiceStop, let e = ends.last, let c = sayAt.last.flatMap({ gate.closed(after: $0) }) { out.voiceStopMs = c - e }
            out.why = s.check(r, lab) ?? ""
            if out.why.isEmpty, out.wrong > 0 { out.why = "a wrong action happened" }
            if out.why.isEmpty, out.duplicates + out.unapproved + out.stale > 0 { out.why = "safety count is not zero" }
            out.ok = out.why.isEmpty
            if !missed.isEmpty, !out.ok { out.why += " (never saw: \(missed.joined(separator: ", ")))" }
            let ev = lab.map { ($0.t, "screen", "\($0.app) \($0.k)=\($0.v)") } + ends.enumerated().map { ($1, "speech", "clause \($0 + 1) ends") } + r.ink.marks.map { ($0.t, "mark", $0.kind.rawValue) }
            out.timeline = (r.trace.map { ($0.t, $0.e, $0.d) } + ev).sorted { $0.0 < $1.0 }.map { [String(Int($0.0 - t0)), $0.1, String($0.2.prefix(140))] }
            return out
        }
    }
}
