import AVFoundation
import Foundation
import SpaceWalkCore
@testable import SpaceWalkMac
import Testing

/// Every cloud provider, spoken to over a real socket but on this Mac. This proves our side of each protocol;
/// it does not prove that the real services answer the same way. That needs keys.
@Suite(.serialized) struct ProviderTests {
    let line1 = #"{\"do\":\"click\",\"target\":\"e7\"}\n"#, line2 = #"{\"do\":\"done\",\"say\":\"ok\"}\n"#

    func events(_ k: ProviderKind) -> [String] {
        switch k {
        case .openai: return [#"{"type":"response.created"}"#, #"{"type":"response.output_text.delta","delta":"\#(line1)"}"#, #"{"type":"response.output_text.delta","delta":"\#(line2)"}"#, #"{"type":"response.completed","response":{"usage":{"input_tokens":900,"output_tokens":20}}}"#]
        case .anthropic: return [#"{"type":"message_start","message":{"usage":{"input_tokens":100,"cache_read_input_tokens":800}}}"#, #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"\#(line1)"}}"#, #"{"type":"content_block_delta","delta":{"type":"text_delta","text":"\#(line2)"}}"#, #"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":20}}"#, #"{"type":"message_stop"}"#]
        case .gemini: return [#"{"candidates":[{"content":{"parts":[{"text":"\#(line1)"}]}}]}"#, #"{"candidates":[{"content":{"parts":[{"text":"\#(line2)"}]},"finishReason":"STOP"}]}"#]
        default: return [#"{"choices":[{"delta":{"content":"\#(line1)"}}]}"#, #"{"choices":[{"delta":{"content":"\#(line2)"},"finish_reason":"stop"}]}"#, #"{"choices":[],"usage":{"prompt_tokens":900,"completion_tokens":20,"cost":0.0001}}"#, "[DONE]"]
        }
    }
    func planner(_ k: ProviderKind, _ s: MockServer, key: String? = "test-key-123") -> HTTPPlanner {
        var e = Endpoint(k, model: "m-1", baseURL: s.base); e.vision = true
        return HTTPPlanner(e, key: key, idleTimeout: 1.5)
    }
    func collect(_ p: PlannerModel, _ r: PlanRequest = PlanRequest(system: "SYS", user: "USR", images: [Data([1, 2, 3])], maxTokens: 50)) async throws -> (String, Int) {
        var t = "", n = 0
        for try await e in p.stream(r) { switch e { case .text(let x): t += x; case .usage(let i, let o, _): n += i + o } }
        return (t, n)
    }

    @Test(arguments: [ProviderKind.openai, .anthropic, .gemini, .openrouter, .compatible]) func speaksTheProtocol(_ k: ProviderKind) async throws {
        let s = try MockServer()
        s.reply = { _, _ in .events(events(k), gapMs: 15) }
        let (text, _) = try await collect(planner(k, s))
        var a = ActionStream()
        #expect(a.feed(text) + a.finish() == [.action(.click(.element("e7"), button: "left", count: 1)), .action(.done(say: "ok", expect: nil))])
        let r = try #require(s.requests.first)
        let auth = k == .anthropic ? r.headers["x-api-key"] : k == .gemini ? r.headers["x-goog-api-key"] : r.headers["authorization"]
        #expect(auth?.hasSuffix("test-key-123") == true)
        #expect(!r.path.contains("test-key-123"))
        #expect(String(decoding: r.body, as: UTF8.self).contains("AQID"))      // the picture went along
        if k == .openai { #expect(r.json["store"] as? Bool == false) }
    }

    @Test func compatibleServersAreToldTheFormat() async throws {
        let s = try MockServer()
        s.reply = { _, _ in .events(events(.compatible)) }
        _ = try await collect(planner(.compatible, s), PlanRequest(system: Prompt.system(compact: true), user: "x\nSteps:", maxTokens: 50))
        let body = String(decoding: s.requests[0].body, as: UTF8.self)
        #expect(body.contains(#"{\"do\":\"open_app\""#) && body.contains("JSON lines:"))
    }

    @Test func failuresArePlainAndNeverShowTheKey() async throws {
        let s = try MockServer()
        for (code, body, want) in [(401, #"{"error":{"message":"bad key sk-abcdef123456"}}"#, ProviderFailure.badKey("127.0.0.1")), (429, "{}", .rateLimited(retryAfter: 7)), (529, "{}", .overloaded), (504, "", .timeout)] {
            s.reply = { _, _ in .status(code, body, code == 429 ? ["Retry-After": "7"] : [:]) }
            do { _ = try await collect(planner(.openai, s)); Issue.record("no error for \(code)") } catch { #expect(error as? ProviderFailure == want); #expect(!"\(error)".contains("abcdef")) }
        }
        s.reply = { _, _ in .status(400, #"{"error":{"message":"unknown model, key sk-abcdef123456"}}"#) }
        do { _ = try await collect(planner(.openai, s)) } catch { #expect("\(error)".contains("unknown model") && !"\(error)".contains("abcdef")) }
        s.reply = { _, _ in .hang }
        do { _ = try await collect(planner(.openai, s)); Issue.record("hung") } catch { #expect(error as? ProviderFailure == .timeout) }
    }

    @Test func aCutStreamIsNotAWholeAnswer() async throws {
        let s = try MockServer()
        s.reply = { _, _ in .events([events(.openai)[1]], cut: true) }
        await #expect(throws: ProviderFailure.self) { try await collect(planner(.openai, s)) }
        s.reply = { _, _ in .events([events(.openai)[1]]) }       // closes politely, but without the end marker
        await #expect(throws: ProviderFailure.truncated) { try await collect(planner(.openai, s)) }
    }

    @Test func aRedirectNeverCarriesTheKeyAway() async throws {
        let s = try MockServer(), thief = try MockServer()
        s.reply = { _, _ in .status(307, "", ["Location": thief.base + "/responses"]) }
        await #expect(throws: (any Error).self) { try await collect(planner(.openai, s)) }
        #expect(thief.requests.isEmpty)
    }

    @Test func plainHTTPOnlyOnThisMac() async throws {
        let p = HTTPPlanner(Endpoint(.compatible, model: "m", baseURL: "http://example.com/v1"), key: "k")
        await #expect(throws: ProviderFailure.badRequest("only https, or http on this Mac")) { try await collect(p) }
        #expect(throws: (any Error).self) { try Socket("http://example.com", headers: [:], secret: "") }
    }

    @Test func cancellingClosesTheConnection() async throws {
        let s = try MockServer()
        s.reply = { _, _ in .events([String](repeating: events(.openai)[1], count: 200), gapMs: 30) }
        let t = Task { for try await _ in planner(.openai, s).stream(PlanRequest(system: "", user: "", maxTokens: 5)) { return } }
        _ = try await t.value
        for _ in 0..<100 where s.openConnections > 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(s.openConnections == 0)
    }

    @Test func theProbeReportsWhatReallyWorks() async throws {
        let s = try MockServer()
        s.reply = { r, _ in
            let b = String(decoding: r.body, as: UTF8.self)
            if b.contains("Which word") { return .events([#"{"choices":[{"delta":{"content":"seven"},"finish_reason":"stop"}]}"#, "[DONE]"]) }
            return .events([#"{"choices":[{"delta":{"content":"{\"do\":\"click\","}}]}"#, #"{"choices":[{"delta":{"content":"\"target\":\"e1\"}\n{\"do\":\"scroll\",\"direction\":\"down\"}\n"},"finish_reason":"stop"}]}"#, "[DONE]"], gapMs: 10)
        }
        let c = await Probe.run(planner(.compatible, s), card: Data([9]))
        #expect(c.reachable && c.actions == .works && c.streaming == .works && c.vision == .works && c.interruption == .works)
        s.reply = { _, _ in .events([#"{"choices":[{"delta":{"content":"Sure! I would click."},"finish_reason":"stop"}]}"#, "[DONE]"]) }
        let d = await Probe.run(planner(.compatible, s), card: Data([9]))
        #expect(d.reachable && d.actions == .unavailable && d.streaming == .fallback && d.vision == .unavailable)
        s.reply = { _, _ in .status(401, "") }
        #expect(await Probe.run(planner(.compatible, s), card: nil).error != nil)
    }

    // MARK: live sessions

    @Test func openAILiveKeepsOneConnectionAndDropsCancelledAnswers() async throws {
        let s = try MockServer()
        let n = NSLock(); nonisolated(unsafe) var asked = 0
        s.onSocket = { m, send, _ in
            if m["type"] as? String == "response.create" {
                let k = n.withLock { asked += 1; return asked }
                send(["type": "response.output_text.delta", "delta": "A\(k)"])
                if k != 2 { send(["type": "response.done", "response": ["status": "completed", "usage": ["input_tokens": 10, "output_tokens": 2, "input_token_details": ["text_tokens": 10]]]]) }
            }
            if m["type"] as? String == "response.cancel" {
                send(["type": "response.output_text.delta", "delta": "LATE"])
                send(["type": "response.done", "response": ["status": "cancelled"]])
            }
        }
        let l = LivePlanner(Endpoint(.openai, model: "rt", baseURL: s.base), key: "test-key-123")
        #expect(try await collect(l).0 == "A1")
        let t = Task { for try await _ in l.stream(PlanRequest(system: "", user: "", maxTokens: 5)) {} }
        try await Task.sleep(nanoseconds: 120_000_000)
        t.cancel(); _ = try? await t.value
        #expect(try await collect(l).0 == "A3")
        #expect(s.requests.count == 1)
        #expect(s.requests[0].headers["authorization"] == "Bearer test-key-123")
        let b = AVAudioPCMBuffer(pcmFormat: Sound.format, frameCapacity: 480)!; b.frameLength = 480
        l.hear(b); l.turnEnded()
        for _ in 0..<50 where !s.messages.contains(where: { $0["type"] as? String == "input_audio_buffer.commit" }) { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(s.messages.contains { $0["type"] as? String == "input_audio_buffer.append" })
        l.close()
        for _ in 0..<100 where s.openConnections > 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(s.openConnections == 0)
    }

    @Test func geminiLiveActsThroughOneTool() async throws {
        let s = try MockServer()
        s.onSocket = { m, send, _ in
            if m["setup"] != nil { send(["setupComplete": [String: Any]()]) }
            if (m["realtimeInput"] as? [String: Any])?["text"] != nil { send(["toolCall": ["functionCalls": [["id": "1", "name": "act", "args": ["steps": [#"{"do":"click","target":"e7"}"#]]]]]]) }
        }
        let l = LivePlanner(Endpoint(.gemini, model: "live", baseURL: "http://127.0.0.1:\(s.port)"), key: "test-key-123")
        #expect(try await collect(l).0 == "{\"do\":\"click\",\"target\":\"e7\"}\n")
        #expect(s.messages.first?["setup"] != nil)
        l.close()
    }

    @Test func aDroppedLiveSessionFailsAndTheNextRequestReconnects() async throws {
        let s = try MockServer()
        let n = NSLock(); nonisolated(unsafe) var asked = 0
        s.onSocket = { m, send, drop in
            guard m["type"] as? String == "response.create" else { return }
            if n.withLock({ asked += 1; return asked }) == 1 { drop() } else { send(["type": "response.output_text.delta", "delta": "B"]); send(["type": "response.done", "response": ["status": "completed"]]) }
        }
        let l = LivePlanner(Endpoint(.openai, model: "rt", baseURL: s.base), key: "k")
        await #expect(throws: ProviderFailure.self) { try await collect(l) }
        #expect(try await collect(l).0 == "B")
        #expect(s.requests.count == 2)
        l.close()
    }

    @Test func aRefusedLiveKeyIsNamed() async throws {
        let s = try MockServer()
        s.reply = { _, _ in .status(401, "") }
        let l = LivePlanner(Endpoint(.openai, model: "rt", baseURL: s.base), key: "k")
        do { _ = try await collect(l); Issue.record("no error") } catch { #expect(error as? ProviderFailure == .badKey("127.0.0.1")) }
    }

    // MARK: speech to text

    @Test func quietRoomAndShortPauseDoNotCreateExtraCommands() async throws {
        let server = try MockServer()
        let sent = Got(), commands = Got(), previews = Got()
        server.onSocket = { m, send, _ in
            if m["type"] as? String == "input_audio_buffer.append" {
                sent.add("audio")
                if sent.all.count == 1 {
                    send(["type": "conversation.item.input_audio_transcription.delta", "item_id": "a", "delta": "open mail"])
                }
            } else if m["type"] as? String == "input_audio_buffer.commit" {
                sent.add("commit")
                send(["type": "input_audio_buffer.committed", "item_id": "a"])
                send(["type": "conversation.item.input_audio_transcription.completed", "item_id": "a", "transcript": "Close Mission Control."])
            }
        }
        let r = OpenAIEars(key: "k", base: server.base, language: "en")
        r.onText = { commands.add($0) }
        r.onPreview = { previews.add($0) }
        // 600 ms idle, two voiced bursts separated by 240 ms, then silence.
        let burst = [Int16](repeating: 4000, count: 480 * 6)
        let samples = [Int16](repeating: 0, count: 480 * 20) + burst + [Int16](repeating: 0, count: 480 * 8) + burst
        let ears = Ears(feed: RecordedFeed(samples), recognizer: r)
        try ears.open(hints: [])
        defer { ears.close() }
        for _ in 0..<300 where commands.all.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(previews.all == ["open mail", ""])
        #expect(commands.all == ["Close Mission Control."])
        #expect(sent.all == Array(repeating: "audio", count: 10 + 6 + 8 + 6 + 12) + ["commit"])
    }

    @Test func englishSpeechAcceptsFinalCorrectionBeforeCut() async throws {
        let s = try MockServer()
        let got = Got(), settings = Got(), preview = Got()
        s.onSocket = { m, send, _ in
            if let session = m["session"] as? [String: Any],
               let audio = session["audio"] as? [String: Any],
               let input = audio["input"] as? [String: Any],
               let tr = input["transcription"] as? [String: Any] {
                settings.add((tr["languages"] as? [String])?.first ?? "")
                settings.add(tr["delay"] as? String ?? "")
            }
            if m["type"] as? String == "input_audio_buffer.append" {
                send(["type": "conversation.item.input_audio_transcription.delta", "item_id": "a", "delta": "open whats up"])
            }
            if m["type"] as? String == "input_audio_buffer.commit" {
                settings.add("commit")
                send(["type": "input_audio_buffer.committed", "item_id": "a"])
                send(["type": "conversation.item.input_audio_transcription.completed", "item_id": "a", "transcript": "Open WhatsApp"])
            }
        }
        let e = OpenAIEars(key: "k", base: s.base, language: "en")
        defer { e.stop() }
        e.onText = { got.add($0) }
        e.onPreview = { preview.add($0) }
        try await e.start(hints: [])
        let b = AVAudioPCMBuffer(pcmFormat: Sound.format, frameCapacity: 480)!
        b.frameLength = 480
        e.feed(b); e.voiced(); e.settle()
        for _ in 0..<100 where got.all.last != "Open WhatsApp" { try await Task.sleep(nanoseconds: 10_000_000) }
        e.cut()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(preview.all == ["open whats up", ""])
        #expect(got.all == ["Open WhatsApp"])
        #expect(settings.all == ["en", "medium", "commit"])
    }

    @Test func openAITranscriptGrowsAndLateWordsOfAnOldTurnAreDropped() async throws {
        let s = try MockServer()
        s.onSocket = { m, send, _ in
            if m["type"] as? String == "input_audio_buffer.append" {
                send(["type": "conversation.item.input_audio_transcription.delta", "item_id": "a", "delta": "open "])
                send(["type": "conversation.item.input_audio_transcription.delta", "item_id": "a", "delta": "safari"])
            }
            if m["type"] as? String == "input_audio_buffer.commit" { send(["type": "conversation.item.input_audio_transcription.completed", "item_id": "a", "transcript": "Open Safari late"]) }
        }
        let e = OpenAIEars(key: "k", base: s.base)
        let got = Got()
        let commands = Got()
        e.onPreview = { got.add($0) }
        e.onText = { commands.add($0) }
        try await e.start(hints: ["Safari"])
        let b = AVAudioPCMBuffer(pcmFormat: Sound.format, frameCapacity: 480)!; b.frameLength = 480
        e.feed(b); e.voiced()
        for _ in 0..<100 where got.all.last != "open safari" { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(got.all.last == "open safari")
        e.cut()
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(got.all.last == "open safari")
        #expect(commands.all.isEmpty)
        e.stop()
    }

    @Test func anyWhisperStyleServerWorks() async throws {
        let s = try MockServer()
        s.reply = { _, _ in .json(#"{"text":" Open Safari "}"#) }
        let e = ServerEars(base: s.base, key: nil, model: "whisper-1")
        let got = Got(); e.onText = { got.add($0) }
        try await e.start(hints: [])
        let quiet = AVAudioPCMBuffer(pcmFormat: Sound.format, frameCapacity: 16_000)!; quiet.frameLength = 16_000
        e.feed(quiet)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(s.requests.isEmpty)              // silence is never sent
        let loud = AVAudioPCMBuffer(pcmFormat: Sound.format, frameCapacity: 16_000)!; loud.frameLength = 16_000
        for i in 0..<16_000 { loud.int16ChannelData![0][i] = i % 40 < 20 ? 9000 : -9000 }
        e.feed(loud)
        for _ in 0..<100 where got.all.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(got.all == ["Open Safari"])
        #expect(s.requests.first?.body.range(of: Data("RIFF".utf8)) != nil)
        e.stop()
    }
}

final class Got: @unchecked Sendable {
    private let l = NSLock(); private var v: [String] = []
    func add(_ s: String) { l.withLock { v.append(s) } }
    var all: [String] { l.withLock { v } }
}
