import AVFoundation
import SpaceWalkCore

/// One connection that stays open for the whole session and hears the user directly.
/// The app still decides when to ask, so actions can start mid-sentence, and every
/// answer goes through the same parser, rules and gate as any other planner.
public final class LivePlanner: PlannerModel, @unchecked Sendable {
    public enum Vendor: Sendable { case openai, gemini }
    public let endpoint: Endpoint
    public let vendor: Vendor
    let key: String
    public var name: String { "\(endpoint.kind.title) live \(endpoint.model)" }
    public var sees: Bool { endpoint.vision }
    public let compact = false
    private let lock = NSLock()
    private var ws: Socket?
    private var connecting: Task<Socket, Error>?
    private var out: AsyncThrowingStream<PlanEvent, Error>.Continuation?
    private var turn = 0
    private var cancelled = 0             // answers still arriving that nobody wants
    private var closed = false
    private var spoke = false
    private var ready: CheckedContinuation<Void, Error>?

    public init(_ e: Endpoint, key: String) { endpoint = e; self.key = key; vendor = e.kind == .gemini ? .gemini : .openai }

    /// Open early, so the first request finds a warm connection.
    public func connect() { Task { _ = try? await socket() } }

    private func socket() async throws -> Socket {
        let t: Task<Socket, Error> = lock.withLock {
            if let s = ws, s.isOpen { return Task { s } }
            if let c = connecting { return c }
            let c = Task { try await self.dial() }
            connecting = c
            return c
        }
        defer { lock.withLock { connecting = nil } }
        return try await t.value
    }
    private func dial() async throws -> Socket {
        let s: Socket
        switch vendor {
        case .openai:
            s = try Socket(endpoint.baseURL + "/realtime?model=\(endpoint.model)", headers: ["Authorization": "Bearer \(key)"], secret: key)
        case .gemini:
            var c = URLComponents(string: endpoint.baseURL)!
            c.path = "/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
            s = try Socket(c.string!, headers: ["x-goog-api-key": key], secret: key)
        }
        s.onMessage = { [weak self] m in self?.take(m) }
        s.onClose = { [weak self] f in self?.drop(f) }
        try await s.open()
        switch vendor {
        case .openai:
            s.send(["type": "session.update", "session": ["type": "realtime", "instructions": Prompt.system(compact: false), "output_modalities": ["text"],
                                                          "audio": ["input": ["format": ["type": "audio/pcm", "rate": 24_000], "turn_detection": NSNull()]]]])
        case .gemini:
            let act: [String: Any] = ["name": "act", "description": "Run these steps in order. Each item is one JSON object as described in the instructions.",
                                      "parameters": ["type": "OBJECT", "properties": ["steps": ["type": "ARRAY", "items": ["type": "STRING"]]], "required": ["steps"]]]
            s.send(["setup": ["model": "models/\(endpoint.model)", "generationConfig": ["responseModalities": ["AUDIO"]],
                              "systemInstruction": ["parts": [["text": Prompt.system(compact: false) + "\nAnswer every request by calling act once with the JSON lines as steps. Say nothing."]]],
                              "tools": [["functionDeclarations": [act]]], "realtimeInputConfig": ["automaticActivityDetection": ["disabled": true]],
                              "contextWindowCompression": ["slidingWindow": [String: Any]()]]])
            try await withCheckedThrowingContinuation { k in
                lock.withLock { ready = k }
                DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [weak self] in
                    guard let self else { return }
                    let r = self.lock.withLock { () -> CheckedContinuation<Void, Error>? in defer { self.ready = nil }; return self.ready }
                    r?.resume(throwing: ProviderFailure.timeout)
                }
            }
        }
        lock.withLock { ws = s }
        return s
    }

    /// The user's voice, as it arrives.
    public func hear(_ b: AVAudioPCMBuffer) {
        guard let s = lock.withLock({ ws }) else { return }
        let d = Sound.bytes(b)
        switch vendor {
        case .openai: s.send(["type": "input_audio_buffer.append", "audio": Sound.to24k(d).base64EncodedString()])
        case .gemini:
            if !lock.withLock({ () -> Bool in defer { spoke = true }; return spoke }) { s.send(["realtimeInput": ["activityStart": [String: Any]()]]) }
            s.send(["realtimeInput": ["audio": ["mimeType": "audio/pcm;rate=16000", "data": d.base64EncodedString()]]])
        }
    }
    /// The sentence is over; its sound becomes one item of the conversation.
    public func turnEnded() {
        guard let s = lock.withLock({ ws }) else { return }
        if vendor == .openai { s.send(["type": "input_audio_buffer.commit"]) }
    }

    public func stream(_ r: PlanRequest) -> AsyncThrowingStream<PlanEvent, Error> {
        AsyncThrowingStream { c in
            let mine: Int = lock.withLock { turn += 1; return turn }
            let t = Task {
                do {
                    let s = try await socket()
                    try Task.checkCancellation()
                    lock.withLock { out = c }
                    switch vendor {
                    case .openai:
                        var parts: [[String: Any]] = endpoint.vision ? r.images.map { ["type": "input_image", "image_url": "data:image/jpeg;base64,\($0.base64EncodedString())"] } : []
                        parts.append(["type": "input_text", "text": r.user])
                        s.send(["type": "conversation.item.create", "item": ["type": "message", "role": "user", "content": parts]])
                        s.send(["type": "response.create", "response": ["output_modalities": ["text"], "max_output_tokens": r.maxTokens]])
                    case .gemini:
                        if endpoint.vision, let i = r.images.first { s.send(["realtimeInput": ["video": ["mimeType": "image/jpeg", "data": i.base64EncodedString()]]]) }
                        s.send(["realtimeInput": ["text": r.user]])
                        if lock.withLock({ () -> Bool in defer { spoke = false }; return spoke }) { s.send(["realtimeInput": ["activityEnd": [String: Any]()]]) }
                    }
                } catch { c.finish(throwing: error) }
            }
            c.onTermination = { [weak self] why in
                t.cancel()
                guard case .cancelled = why, let self else { return }
                self.lock.withLock { if self.turn == mine, self.out != nil { self.out = nil; self.cancelled += 1 } }
                if self.vendor == .openai { self.lock.withLock { self.ws }?.send(["type": "response.cancel"]) }
            }
        }
    }

    private func end(_ e: Error? = nil) {
        lock.lock()
        if cancelled > 0, e == nil { cancelled -= 1; lock.unlock(); return }
        let c = out
        out = nil
        lock.unlock()
        if let e { c?.finish(throwing: e) } else { c?.finish() }
    }
    /// Lines meant for an answer that was cancelled go nowhere.
    private func say(_ e: PlanEvent) { lock.lock(); let c = cancelled > 0 ? nil : out; lock.unlock(); c?.yield(e) }

    private func take(_ m: [String: Any]) {
        if vendor == .openai {
            switch m["type"] as? String {
            case "response.output_text.delta": say(.text(m["delta"] as? String ?? ""))
            case "response.done":
                let r = m["response"] as? [String: Any] ?? [:]
                if let u = r["usage"] as? [String: Any] { say(.usage(input: u["input_tokens"] as? Int ?? 0, output: u["output_tokens"] as? Int ?? 0, costUSD: Self.cost(u))) }
                switch r["status"] as? String {
                case "failed":
                    let e = (r["status_details"] as? [String: Any])?["error"] as? [String: Any]
                    end(ProviderFailure.unavailable((e?["message"] as? String ?? "the answer failed").replacingOccurrences(of: key, with: "[key]")))
                case "incomplete": end(ProviderFailure.truncated)
                default: end()
                }
            case "error":
                let e = m["error"] as? [String: Any] ?? [:]
                let code = e["code"] as? String ?? ""
                if ["response_cancel_not_active", "input_audio_buffer_commit_empty"].contains(code) { return }
                end(code.contains("rate_limit") ? ProviderFailure.rateLimited(retryAfter: nil) : ProviderFailure.badRequest((e["message"] as? String ?? code).replacingOccurrences(of: key, with: "[key]")))
            default: break
            }
            return
        }
        if m["setupComplete"] != nil { let k = lock.withLock { () -> CheckedContinuation<Void, Error>? in defer { ready = nil }; return ready }; k?.resume() }
        if let u = m["usageMetadata"] as? [String: Any] { say(.usage(input: u["promptTokenCount"] as? Int ?? 0, output: u["responseTokenCount"] as? Int ?? 0, costUSD: nil)) }
        if let calls = (m["toolCall"] as? [String: Any])?["functionCalls"] as? [[String: Any]] {
            for c in calls {
                for l in (c["args"] as? [String: Any])?["steps"] as? [String] ?? [] { say(.text(l + "\n")) }
                lock.withLock { ws }?.send(["toolResponse": ["functionResponses": [["id": c["id"] ?? "", "name": c["name"] ?? "act", "response": ["result": "The app runs these and shows you the new screen next time."]]]]])
            }
            end()
        } else if (m["serverContent"] as? [String: Any])?["turnComplete"] as? Bool == true, lock.withLock({ out != nil && cancelled == 0 }) { end() }
    }
    /// gpt-realtime-2.1, USD per million: text 4 in and 24 out, audio 32 in, images 5 in (2026-12-22).
    static func cost(_ u: [String: Any]) -> Double? {
        guard let i = u["input_token_details"] as? [String: Any] else { return nil }
        func n(_ k: String) -> Double { Double(i[k] as? Int ?? 0) }
        return (n("text_tokens") * 4 + n("audio_tokens") * 32 + n("image_tokens") * 5 + Double(u["output_tokens"] as? Int ?? 0) * 24) / 1e6
    }
    private func drop(_ f: ProviderFailure) {
        lock.lock(); ws = nil; cancelled = 0; spoke = false; let r = ready; ready = nil; let quiet = closed; lock.unlock()
        r?.resume(throwing: f)
        if !quiet { end(f) }
    }
    public func close() {
        lock.lock(); closed = true; let s = ws; ws = nil; lock.unlock()
        s?.close()
        end(CancellationError())
    }
}
