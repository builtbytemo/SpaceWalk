import Foundation
import SpaceWalkCore
import SpaceWalkMac

extension Bench {
    /// run <local|simulated|openai|gemini|anthropic|openrouter> [--trials 3] [--only id,id] [--film] [--out file]
    @MainActor static func suite(_ a: [String]) async throws {
        let profile = a.first ?? "simulated", trials = Int(value(a, "--trials") ?? "3")!, only = value(a, "--only")?.split(separator: ",").map(String.init)
        if profile != "simulated" {
            guard let p = Profile.defaults.first(where: { $0.id == profile }) else { return print("no such profile: \(profile)") }
            if p.planner.kind != .apple {
                guard Models.key(p.planner, profile: p.id) != nil else { return print("There is no key for \(p.name). Add it in SpaceWalk: Settings › Models.") }
                print("Text read from the practice apps goes to \(p.name). It will cost money.")
            }
        }
        let out = root.appendingPathComponent(value(a, "--out") ?? "bench/results/\(profile).jsonl")
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: out.path) { FileManager.default.createFile(atPath: out.path, contents: nil) }
        let old = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
        let have = Set(old.split(separator: "\n").compactMap { try? JSONDecoder().decode(TrialResult.self, from: Data($0.utf8)) }.map { "\($0.scenario)#\($0.trial)" })
        let list = Scenarios.all.filter { only?.contains($0.id) ?? true }
        print("\(list.count) scenarios × \(trials), profile \(profile)")
        var first = true, good = 0, n = 0
        for t in 1...trials {
            for s in list where !have.contains("\(s.id)#\(t)") {
                var r = try await trial(s, profile: profile, n: t, record: a.contains("--film") && t == 1)
                r.coldModel = first; first = false
                n += 1; if r.ok { good += 1 }
                let h = try FileHandle(forWritingTo: out); h.seekToEndOfFile(); h.write(try JSONEncoder().encode(r) + Data("\n".utf8)); try h.close()
                func f(_ d: Double?) -> String { d.map { "\(Int($0))" } ?? "-" }
                print("\(r.ok ? "ok  " : "MISS") \(s.id)#\(t)  first \(f(r.firstEffectMs)) local \(f(r.localMs)) stop \(f(r.stopMs ?? r.voiceStopMs)) total \(Int(r.totalMs)) \(r.why)  [\(good)/\(n)]")
            }
        }
        LabApps.quitAll()
    }
}

extension Bench {
    /// Notes what the report needs to know about this Mac and the scenarios.
    @MainActor static func facts() throws {
        func sys(_ n: String) -> String { var s = 0; sysctlbyname(n, nil, &s, nil, 0); var b = [CChar](repeating: 0, count: max(1, s)); sysctlbyname(n, &b, &s, nil, 0); return String(cString: b) }
        let v = ProcessInfo.processInfo.operatingSystemVersion, day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "d MMMM yyyy"
        #if DEBUG
        let build = "debug"
        #else
        let build = "release"
        #endif
        let env = ["date": day.string(from: Date()), "hardware": sys("machdep.cpu.brand_string"), "memory": "\(ProcessInfo.processInfo.physicalMemory >> 30) GB",
                   "macos": "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)", "build": build]
        let dir = root.appendingPathComponent("bench/results")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (n, o) in [("environment", env), ("titles", Dictionary(uniqueKeysWithValues: Scenarios.all.map { ($0.id, $0.title) }))] {
            try JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]).write(to: dir.appendingPathComponent("\(n).json"))
        }
    }
}

import AVFoundation
extension Bench {
    /// What SpaceWalk's ears make of one sentence in each voice, and when.
    static func hear(_ text: String) async throws {
        guard #available(macOS 26.0, *) else { return }
        for v in voices {
            let s = try Spoken.make([(text, 40)], voice: v), feed = RecordedFeed(s.samples), e = Ears(feed: feed, recognizer: DictationEars())
            let t0 = Clock.ms()
            e.recognizer.onText = { t in print(v, Int(Clock.ms() - t0 - s.ends.last!), t) }
            try e.open(hints: await Session.hints([:]))
            try await Task.sleep(nanoseconds: UInt64((s.ends.last! + 2500) * 1e6))
            e.close()
        }
    }
}

extension Bench {
    /// demo <name> "clause|pause after" …   Films the real app (test build, already running) doing one spoken request in real time.
    @MainActor static func demo(_ name: String, _ clauses: [String]) async throws {
        let s = try Spoken.make(clauses.map { let p = $0.split(separator: "|"); return (String(p[0]), p.count > 1 ? Double(p[1])! : 40) })
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("spacewalk-demo.wav")
        try Sound.wav(s.samples.withUnsafeBytes { Data($0) }).write(to: wav)
        func tell(_ i: [String: String]) { DistributedNotificationCenter.default().postNotificationName(.init("app.spacewalk.bench"), object: nil, userInfo: i, deliverImmediately: true) }
        tell(["cmd": "use", "id": "local", "apps": lab.path])
        do {
            await whenIdle()
            await LabApps.prepare(["Trains"], front: nil)
            let film = Film()
            try await film.start()
            try await Task.sleep(nanoseconds: 800_000_000)
            let t0 = Clock.ms()
            tell(["cmd": "start", "wav": wav.path])
            try await Task.sleep(nanoseconds: UInt64((s.ends.last! + 14_000) * 1e6))
            tell(["cmd": "end"])
            await film.stop(to: root.appendingPathComponent("docs/\(name)"), sound: s.samples, soundAt: t0 + 30)
            for e in LabApps.events(since: t0) { print(Int(e.t - t0), e.app, e.k, e.v) }
        }
        try? FileManager.default.removeItem(at: wav)
        LabApps.quitAll()
    }
}
