import AppKit
import AVFoundation
import SpaceWalkCore
import SpaceWalkMac
import FreefallClient

struct LabEvent { let t: Double; let app: String; let k: String; let v: String }

/// Talks to the practice apps and reads their own record.
enum LabApps {
    static var log: URL { Bench.lab.appendingPathComponent("lab.jsonl") }
    static func send(_ app: String, _ cmd: String, _ more: [String: String] = [:]) {
        DistributedNotificationCenter.default().postNotificationName(.init("app.spacewalk.lab"), object: nil, userInfo: more.merging(["app": app.lowercased(), "cmd": cmd]) { a, _ in a }, deliverImmediately: true)
    }
    static func events(since t: Double) -> [LabEvent] {
        guard let s = try? String(contentsOf: log, encoding: .utf8) else { return [] }
        return s.split(separator: "\n").compactMap { l in
            guard let o = (try? JSONSerialization.jsonObject(with: Data(l.utf8))) as? [String: Any], let at = o["t"] as? Double, at >= t else { return nil }
            let v = o["v"].map { ($0 as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() ? ($0.boolValue ? "true" : "false") : $0.stringValue } ?? "\($0)" } ?? ""
            return LabEvent(t: at, app: o["app"] as? String ?? "", k: o["k"] as? String ?? "", v: v)
        }
    }
    /// Start every app, put each back to its first state, then bring one (or the Finder) forward.
    @MainActor static func prepare(_ apps: [String], front: String?) async {
        for n in ["Trains", "Letters", "Charts", "Drawers", "Scribbles", "Controls"] where !apps.contains(n) { running(n)?.hide() }
        for n in apps {
            if running(n) == nil {
                let c = NSWorkspace.OpenConfiguration(); c.activates = false
                _ = try? await NSWorkspace.shared.openApplication(at: Bench.lab.appendingPathComponent("\(n).app"), configuration: c)
                for _ in 0..<100 where running(n)?.isFinishedLaunching != true { try? await Task.sleep(nanoseconds: 30_000_000) }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            send(n, "reset")
        }
        try? await Task.sleep(nanoseconds: 250_000_000)
        let target = front.flatMap(running) ?? NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }
        for _ in 0..<40 {
            if let u = target?.bundleURL { let c = NSWorkspace.OpenConfiguration(); c.activates = true; _ = try? await NSWorkspace.shared.openApplication(at: u, configuration: c) }
            try? await Task.sleep(nanoseconds: 150_000_000)
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == target?.processIdentifier { break }
        }
    }
    static func running(_ n: String) -> NSRunningApplication? { NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "app.spacewalk.lab.\(n.lowercased())" } }
    static func quitAll() { send("*", "quit") }
}

/// Speech made clause by clause, so the end of every clause is known exactly and without any recogniser.
struct Spoken {
    var samples: [Int16] = []
    var ends: [Double] = []          // ms from the start, one per clause
    static let lead = 250.0

    static func make(_ clauses: [(String, Double)], voice: String = "Samantha", rate: Int = 185) throws -> Spoken {
        var o = Spoken()
        o.samples = [Int16](repeating: 0, count: Int(lead * 16))
        for (text, pause) in clauses {
            let f = FileManager.default.temporaryDirectory.appendingPathComponent("spacewalk-\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: f) }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            p.arguments = ["-v", voice, "-r", "\(rate)", "-o", f.path, "--data-format=LEI16@16000", text]
            try p.run(); p.waitUntilExit()
            let a = try AVAudioFile(forReading: f, commonFormat: .pcmFormatInt16, interleaved: true)
            let b = AVAudioPCMBuffer(pcmFormat: a.processingFormat, frameCapacity: AVAudioFrameCount(a.length))!
            try a.read(into: b)
            var s = Array(UnsafeBufferPointer(start: b.int16ChannelData![0], count: Int(b.frameLength)))
            while let l = s.last, abs(Int(l)) < 90 { s.removeLast() }
            while let l = s.first, abs(Int(l)) < 90 { s.removeFirst() }
            o.samples += s
            o.ends.append(Double(o.samples.count) / 16)
            o.samples += [Int16](repeating: 0, count: Int(pause * 16))
        }
        return o
    }
}

final class MarkLog: MarkSurface, @unchecked Sendable {
    var marks: [(t: Double, kind: MarkKind, frame: CGRect, text: String?)] = []
    var cleared: [Double] = []
    func mark(_ k: MarkKind, at f: CGRect, text: String?, follow: @escaping @Sendable () -> CGRect?) async { marks.append((Clock.ms(), k, f, text)) }
    func clearMarks() async { cleared.append(Clock.ms()) }
}

@MainActor
final class Run {
    let ink = MarkLog()
    let world: MacWorld
    let session: Session
    var link: Unreliable?
    var stopAt: Double?, stopDuringDrag = false, voiceStop = false
    var finishedAt: Double?, lastPhase = Phase.off
    /// Someone really touched the mouse or keyboard, which is not part of the test.
    var touched = false, since = Clock.ms()
    let before = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
    func surprise(_ s: Scenario) -> Bool {
        if !touched, Bench.touched(since: since) { touched = true }
        // Another app came to the front, and it was not SpaceWalk that opened one.
        let now = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if !touched, now != before, !now.isEmpty, !now.hasPrefix("app.spacewalk."), !trace.contains(where: { $0.e == "act" && $0.d.hasPrefix("Open") }) { touched = true }
        return touched || !s.takeover && trace.contains { $0.e == "paused" && $0.d == "takeover" }
    }
    var trace: [(t: Double, e: String, d: String)] = []
    var result: (ok: Bool, words: String)?
    var said: [String] = []
    init(poster: EventPoster = CGEventPoster()) {
        world = MacWorld(poster: poster)
        world.apps.folders = [Bench.lab.path]
        session = Session(world: world)
        world.marks = ink
        world.hands.mayOpenWeb = false      // never the user's own browser
        session.engine.onTrace = { [weak self] e, d in self?.trace.append((Clock.ms(), e, d)) }
        session.engine.onFinished = { [weak self] ok, w in self?.result = (ok, w); self?.finishedAt = Clock.ms() }
        let say = session.engine.onSay
        session.engine.onSay = { [weak self] t in self?.said.append(t); say?(t) }
    }
}

extension Bench {
    static func settings(_ id: String) -> SpaceWalkMac.Settings { var s = SpaceWalkMac.Settings(); s.active = id; s.speed = .fast; return s }

    /// One spoken request, with everything that happened on a common clock.
    @MainActor static func talk(_ front: String, _ clauses: [String]) async throws {
        let sp = try Spoken.make(clauses.map { c in let p = c.split(separator: "|"); return (String(p[0]), p.count > 1 ? Double(p[1])! : 120) })
        await whenIdle()
        await LabApps.prepare(front == "-" ? ["Trains"] : [front], front: front == "-" ? nil : front)
        let r = Run()
        let feed = RecordedFeed(sp.samples)
        AppleModel().prewarm()
        r.session.start(settings("local"), feed: feed)
        var last = ""
        let t0 = feed.startedAt
        let c = r.session.engine.$hearing.sink { h in if h != last, !h.isEmpty { last = h; r.trace.append((Clock.ms(), "heard", h)) } }
        let limit = t0 + sp.ends.last! + 25_000
        while Clock.ms() < limit, r.result == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        c.cancel()
        r.session.end()
        print("clause ends:", sp.ends.map { Int($0) })
        let ev = LabApps.events(since: t0).map { ($0.t, "  LAB \($0.app)", "\($0.k) = \($0.v)") }
        for x in (r.trace.map { ($0.t, $0.e, $0.d) } + ev).sorted(by: { $0.0 < $1.0 }) { print(String(format: "%6d", Int(x.0 - t0)), x.1, x.2.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(150)) }
        print("result:", r.result as Any, "trouble:", r.session.trouble ?? "-", "stale:", r.session.engine.gate.staleDispatches.count)
    }
}
