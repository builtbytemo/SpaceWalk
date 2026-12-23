import AVFoundation
import Foundation
import SpaceWalkCore
@testable import SpaceWalkMac
import Testing

@Suite(.serialized) struct ReleaseTests {
    func sample() -> AVAudioPCMBuffer {
        let b = AVAudioPCMBuffer(pcmFormat: Sound.format, frameCapacity: 16000)!
        b.frameLength = 16000
        for i in 0..<16000 { b.int16ChannelData![0][i] = 9000 }
        return b
    }

    @Test func unknownFinalAfterCutCannotBecomeTheNextCommand() async throws {
        let server = try MockServer()
        let commands = Got(), commits = Got()
        server.onSocket = { m, send, _ in
            guard m["type"] as? String == "input_audio_buffer.commit" else { return }
            commits.add("sent")
            if commits.all.count == 2 {
                for id in ["old", "new"] {
                    send(["type":"input_audio_buffer.committed", "item_id":id])
                    send(["type":"conversation.item.input_audio_transcription.completed", "item_id":id, "transcript":id])
                }
            }
        }
        let e = OpenAIEars(key: "k", base: server.base)
        defer { e.stop() }
        e.onText = { commands.add($0) }
        try await e.start(hints: [])
        e.voiced(); e.settle(); e.cut()
        e.voiced(); e.settle()
        for _ in 0..<100 where commands.all.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(commands.all == ["new"])
    }

    @Test func longAudioHasBoundedUploads() async throws {
        let s = try MockServer()
        s.reply = { _, _ in .json(#"{"text":"word"}"#) }
        let e = ServerEars(base: s.base, key: nil, model: "test")
        defer { e.stop() }
        try await e.start(hints: [])
        let b = sample(), got = Got()
        e.onText = { got.add($0) }
        for n in 1...22 {
            for _ in 0..<3 { e.feed(b) }
            for _ in 0..<200 where (got.all.last?.split(separator: " ").count ?? 0) < n {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        #expect(got.all.last?.split(separator: " ").count == 22)
        #expect(s.requests.allSatisfy { $0.body.count < 100_000 })
        #expect(s.requests.reduce(0) { $0 + $1.body.count } < 2 * 66 * 32_000)
    }

    @Test func audioBeforeConnectionIsFlushedInOrder() async throws {
        let s = try MockServer()
        s.onSocket = { _,_,_ in }
        let m = LivePlanner(Endpoint(.openai, baseURL: s.base), key: "k")
        defer { m.close() }
        m.hear(sample()); m.turnEnded(); m.connect()
        for _ in 0..<100 where s.messages.count < 3 { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(s.messages.compactMap { $0["type"] as? String } == ["session.update", "input_audio_buffer.append", "input_audio_buffer.commit"])
    }

    @Test func combinedEventDeliversBothParts() async throws {
        let s = try MockServer()
        s.reply = { _,_ in .events([#"{"choices":[{"delta":{"content":"ok"},"finish_reason":"stop"}],"usage":{"completion_tokens":3}}"#, "[DONE]"]) }
        let p = ProviderTests()
        let (text, tokens) = try await p.collect(p.planner(.compatible, s))
        #expect(text == "ok" && tokens == 3)
    }

    @Test func appIndexRefreshAndAmbiguity() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dirs = ["a", "b"].map { root.appendingPathComponent($0) }
        let index = AppIndex()
        index.folders = dirs.map(\.path)
        let name = UUID().uuidString
        try FileManager.default.createDirectory(at: dirs[0].appendingPathComponent(name + ".app"), withIntermediateDirectories: true)
        #expect(index.url(name) != nil)
        try FileManager.default.createDirectory(at: dirs[1].appendingPathComponent(name + ".app"), withIntermediateDirectories: true)
        index.refresh()
        #expect(index.url(name) == nil)
    }
}

private final class RestartFailure: AudioFeed, @unchecked Sendable {
    var starts = 0
    func start(_ sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        starts += 1
        if starts > 1 { throw ProviderFailure.unavailable("device removed") }
    }
    func stop() {}
}

extension ReleaseTests {
    @Test func restartFailureKeepsMicrophoneMuted() throws {
        let ears = Ears(feed: RestartFailure(), recognizer: ServerEars(base: "http://localhost", key: nil, model: "test"))
        defer { ears.close() }
        try ears.open(hints: [])
        try ears.mute(true)
        #expect(throws: ProviderFailure.self) { try ears.mute(false) }
        #expect(ears.muted)
    }

    @Test @MainActor func missingVoiceKeyClearsSpeakingState() {
        let v = Voice()
        v.mode = .openai
        v.say("Hello")
        #expect(!v.isSpeaking && v.saying.isEmpty)
    }

    @Test func closedSpeechNeverPublishesSocket() async throws {
        let server = try MockServer()
        let e = OpenAIEars(key: "k", base: server.base)
        e.stop()
        await #expect(throws: CancellationError.self) { try await e.start(hints: []) }
        #expect(server.messages.isEmpty)
    }

    @Test func clickAloneDoesNotPassConnectionProbe() async throws {
        let s = try MockServer()
        s.reply = { _,_ in .events([#"{"choices":[{"delta":{"content":"{\"do\":\"click\",\"target\":\"e1\"}"},"finish_reason":"stop"}]}"#, "[DONE]"]) }
        let capabilities = await Probe.run(ProviderTests().planner(.compatible, s), card: nil)
        #expect(capabilities.reachable && capabilities.actions == .unavailable)
    }

    @Test func delayedFinalStillBelongsToItsVoicedTurn() async throws {
        let server = try MockServer(), got = Got()
        server.onSocket = { m, send, _ in
            guard m["type"] as? String == "input_audio_buffer.commit" else { return }
            send(["type":"input_audio_buffer.committed", "item_id":"delayed"])
            DispatchQueue.global().asyncAfter(deadline: .now() + 2.65) {
                send(["type":"conversation.item.input_audio_transcription.completed", "item_id":"delayed", "transcript":"kept"])
            }
        }
        let e = OpenAIEars(key: "k", base: server.base)
        defer { e.stop() }
        e.onCommitted = { text, _ in got.add(text) }
        try await e.start(hints: [])
        e.voiced(); e.settle()
        for _ in 0..<400 where got.all.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(got.all == ["kept"])
    }
}
