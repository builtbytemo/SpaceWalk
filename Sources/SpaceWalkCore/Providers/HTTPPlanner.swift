import CoreGraphics
import Foundation

/// Text, image and streaming over plain HTTPS for every cloud and local server.
/// Request shapes follow each vendor's published API; Swift has no official SDK for them.
public final class HTTPPlanner: PlannerModel, @unchecked Sendable {
    public let endpoint: Endpoint
    let key: String?
    let session: URLSession
    public var idleTimeout: Double
    public var name: String { "\(endpoint.kind.title) \(endpoint.model)" }
    public var sees: Bool { endpoint.vision }
    public var compact: Bool { endpoint.kind == .compatible }

    public init(_ e: Endpoint, key: String?, session: URLSession? = nil, idleTimeout: Double = 20) {
        endpoint = e
        self.key = key
        self.idleTimeout = idleTimeout
        self.session = session ?? Self.privateSession()
    }

    /// No cookies, no cache, nothing on disk; a redirect to another host never gets the key.
    public static func privateSession() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.waitsForConnectivity = false
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }
    final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? { nil }
    }

    /// Open the connection before the first sentence ends. Asks only for the model list.
    public func prewarm() {
        guard endpoint.transportOK, let u = URL(string: (endpoint.baseURL.hasSuffix("/") ? String(endpoint.baseURL.dropLast()) : endpoint.baseURL) + "/models") else { return }
        var r = URLRequest(url: u)
        switch endpoint.kind {
        case .anthropic: r.setValue(key, forHTTPHeaderField: "x-api-key"); r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .gemini: r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        default: if let key, !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        }
        session.dataTask(with: r) { _, _, _ in }.resume()
    }

    // MARK: requests

    public func request(_ r: PlanRequest) throws -> URLRequest {
        guard endpoint.transportOK else { throw ProviderFailure.badRequest("only https, or http on this Mac") }
        if endpoint.kind.needsKey, (key ?? "").isEmpty { throw ProviderFailure.badKey(endpoint.kind.title) }
        let base = endpoint.baseURL.hasSuffix("/") ? String(endpoint.baseURL.dropLast()) : endpoint.baseURL
        let system = compact ? r.system + Prompt.format : r.system
        let user = compact && r.user.hasSuffix("Steps:") ? r.user.dropLast(6) + "JSON lines:" : r.user
        let images = endpoint.vision ? r.images.map { $0.base64EncodedString() } : []
        var headers = ["Content-Type": "application/json"]
        var path: String
        var body: [String: Any]
        let effort = endpoint.effort

        switch endpoint.kind {
        case .openai:
            path = "/responses"
            headers["Authorization"] = "Bearer \(key!)"
            let parts: [[String: Any]] = images.map { ["type": "input_image", "image_url": "data:image/jpeg;base64,\($0)"] } + [["type": "input_text", "text": user]]
            body = ["model": endpoint.model, "stream": true, "store": false, "instructions": system,
                    "input": [["role": "user", "content": parts]],
                    "max_output_tokens": effort.isEmpty ? r.maxTokens : r.maxTokens + 6000,
                    "reasoning": ["effort": effort.isEmpty ? "none" : effort]]
        case .anthropic:
            path = "/messages"
            headers["x-api-key"] = key!
            headers["anthropic-version"] = "2023-06-01"
            let parts: [[String: Any]] = images.map { ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0]] }
                + [["type": "text", "text": user]]
            body = ["model": endpoint.model, "stream": true, "max_tokens": r.maxTokens + 4000,
                    "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]],
                    "messages": [["role": "user", "content": parts]],
                    "output_config": ["effort": effort.isEmpty ? "low" : effort]]
            // Haiku can answer without thinking first, which matters mid-sentence. Opus and Sonnet 5.6 reject this.
            if endpoint.model.contains("haiku-5"), effort.isEmpty { body["thinking"] = ["type": "disabled"] }
        case .gemini:
            path = "/models/\(endpoint.model):streamGenerateContent?alt=sse"
            headers["x-goog-api-key"] = key!
            let parts: [[String: Any]] = images.map { ["inline_data": ["mime_type": "image/jpeg", "data": $0]] } + [["text": user]]
            var gen: [String: Any] = ["maxOutputTokens": r.maxTokens + 2048]
            gen["thinkingConfig"] = ["thinkingLevel": effort.isEmpty ? Self.leastThinking(endpoint.model) : effort]
            body = ["systemInstruction": ["parts": [["text": system]]], "contents": [["role": "user", "parts": parts]], "generationConfig": gen]
        case .openrouter, .compatible:
            path = "/chat/completions"
            if let key, !key.isEmpty { headers["Authorization"] = "Bearer \(key)" }
            let content: Any = images.isEmpty ? user
                : images.map { ["type": "image_url", "image_url": ["url": "data:image/jpeg;base64,\($0)"]] as [String: Any] } + [["type": "text", "text": user]]
            body = ["model": endpoint.model, "stream": true, "max_tokens": r.maxTokens,
                    "messages": [["role": "system", "content": system], ["role": "user", "content": content]],
                    "stream_options": ["include_usage": true]]
            if endpoint.kind == .openrouter { body["usage"] = ["include": true] }
            if !effort.isEmpty { body["reasoning_effort"] = effort } else if endpoint.isLocal { body["reasoning_effort"] = "none" }
        case .apple: throw ProviderFailure.unavailable("the on-device model has no address")
        }
        guard let url = URL(string: base + path) else { throw ProviderFailure.badRequest("bad base URL") }
        var q = URLRequest(url: url, timeoutInterval: idleTimeout)
        q.httpMethod = "POST"
        for (k, v) in headers { q.setValue(v, forHTTPHeaderField: k) }
        q.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        return q
    }

    static func leastThinking(_ model: String) -> String {
        // Gemini 3.8 and 4 have no "minimal" level.
        model.contains("-3.8") || model.contains("gemini-4") ? "low" : "minimal"
    }

    // MARK: responses

    enum Parsed: Equatable { case event(PlanEvent), end, ignore }

    /// One server-sent event. Throws on an error event; `.end` only on the vendor's own end marker.
    static func parse(_ kind: ProviderKind, _ e: [String: Any]) throws -> Parsed {
        if let err = e["error"] as? [String: Any] { throw failure(err["code"] ?? err["type"] ?? err["status"], err["message"]) }
        switch kind {
        case .openai:
            switch e["type"] as? String {
            case "response.output_text.delta": return .event(.text(e["delta"] as? String ?? ""))
            case "response.completed":
                let u = (e["response"] as? [String: Any])?["usage"] as? [String: Any]
                return .event(.usage(input: u?["input_tokens"] as? Int ?? 0, output: u?["output_tokens"] as? Int ?? 0, costUSD: nil))
            case "response.refusal.done": throw ProviderFailure.refused(e["refusal"] as? String ?? "no reason given")
            case "response.failed", "response.incomplete":
                let r = e["response"] as? [String: Any]
                let err = r?["error"] as? [String: Any]
                if err == nil, (r?["incomplete_details"] as? [String: Any]) != nil { throw ProviderFailure.truncated }
                throw failure(err?["code"], err?["message"])
            default: return .ignore
            }
        case .anthropic:
            switch e["type"] as? String {
            case "content_block_delta":
                let d = e["delta"] as? [String: Any]
                return d?["type"] as? String == "text_delta" ? .event(.text(d?["text"] as? String ?? "")) : .ignore
            case "message_start":
                let u = (e["message"] as? [String: Any])?["usage"] as? [String: Any]
                let n = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].compactMap { u?[$0] as? Int }.reduce(0, +)
                return .event(.usage(input: n, output: 0, costUSD: nil))
            case "message_delta":
                let stop = (e["delta"] as? [String: Any])?["stop_reason"] as? String
                if stop == "refusal" { throw ProviderFailure.refused("safety") }
                if stop == "max_tokens" { throw ProviderFailure.truncated }
                return .event(.usage(input: 0, output: (e["usage"] as? [String: Any])?["output_tokens"] as? Int ?? 0, costUSD: nil))
            case "message_stop": return .end
            default: return .ignore
            }
        case .gemini:
            if let b = (e["promptFeedback"] as? [String: Any])?["blockReason"] as? String { throw ProviderFailure.refused(b) }
            var text = ""
            var stop: String?
            for c in e["candidates"] as? [[String: Any]] ?? [] {
                for p in (c["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? [] where p["thought"] as? Bool != true { text += p["text"] as? String ?? "" }
                stop = c["finishReason"] as? String ?? stop
            }
            if let stop, stop != "STOP" { throw stop == "MAX_TOKENS" ? ProviderFailure.truncated : ProviderFailure.refused(stop) }
            if !text.isEmpty { return .event(.text(text)) }
            return usage(kind, e).map(Parsed.event) ?? .ignore
        case .openrouter, .compatible:
            let c = (e["choices"] as? [[String: Any]])?.first
            if let reason = c?["finish_reason"] as? String, reason != "stop" {
                throw reason == "length" ? ProviderFailure.truncated : ProviderFailure.refused(reason)
            }
            if let t = (c?["delta"] as? [String: Any])?["content"] as? String, !t.isEmpty { return .event(.text(t)) }
            return usage(kind, e).map(Parsed.event) ?? .ignore
        case .apple: return .ignore
        }
    }

    private static func usage(_ kind: ProviderKind, _ e: [String: Any]) -> PlanEvent? {
        if kind == .gemini, let u = e["usageMetadata"] as? [String: Any] {
            return .usage(input: u["promptTokenCount"] as? Int ?? 0, output: u["candidatesTokenCount"] as? Int ?? 0, costUSD: nil)
        }
        if [.openrouter, .compatible].contains(kind), let u = e["usage"] as? [String: Any] {
            return .usage(input: u["prompt_tokens"] as? Int ?? 0, output: u["completion_tokens"] as? Int ?? 0, costUSD: u["cost"] as? Double)
        }
        return nil
    }

    /// Whether this event says the answer is whole. Without one, the last line may be cut off.
    static func finishes(_ kind: ProviderKind, _ e: [String: Any]) -> Bool {
        switch kind {
        case .openai: return e["type"] as? String == "response.completed"
        case .anthropic: return e["type"] as? String == "message_stop"
        case .gemini: return (e["candidates"] as? [[String: Any]])?.contains { $0["finishReason"] as? String == "STOP" } ?? false
        case .openrouter, .compatible: return ((e["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String) == "stop"
        case .apple: return true
        }
    }

    static func failure(_ code: Any?, _ message: Any?) -> ProviderFailure {
        let c = "\(code ?? "")".lowercased(), m = redact("\(message ?? "")")
        if c.contains("rate") || c == "429" || c.contains("exhausted") { return .rateLimited(retryAfter: nil) }
        if c.contains("overload") || ["500", "502", "503", "529"].contains(c) || c.contains("unavailable") { return .overloaded }
        if c.contains("auth") || c == "401" || c == "403" { return .badKey("The provider") }
        return .badRequest(m.isEmpty ? c : m)
    }

    public static func status(_ code: Int, host: String, body: Data, retryAfter: String?) -> ProviderFailure {
        switch code {
        case 401, 403: return .badKey(host)
        case 408, 504: return .timeout
        case 429: return .rateLimited(retryAfter: retryAfter.flatMap(Double.init))
        case 500...599: return .overloaded
        default:
            let j = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
            let msg = (j?["error"] as? [String: Any])?["message"] as? String ?? (j?["error"] as? String) ?? "HTTP \(code)"
            if code == 400, msg.lowercased().contains("api key") { return .badKey(host) }
            return .badRequest(redact(msg))
        }
    }
    /// Error text can echo a key.
    static func redact(_ s: String) -> String {
        String(s.replacingOccurrences(of: #"(sk-|AIza|key-|Bearer )[A-Za-z0-9_\-\.\*]{6,}"#, with: "[key]", options: .regularExpression).prefix(200))
    }

    public func stream(_ r: PlanRequest) -> AsyncThrowingStream<PlanEvent, Error> {
        AsyncThrowingStream { c in
            let task = Task {
                let host = endpoint.host
                do {
                    let (bytes, resp) = try await session.bytes(for: try request(r))
                    let http = resp as? HTTPURLResponse
                    guard let code = http?.statusCode, code == 200 else {
                        var body = Data()
                        for try await b in bytes { body.append(b); if body.count > 8192 { break } }
                        throw Self.status(http?.statusCode ?? 0, host: host, body: body, retryAfter: http?.value(forHTTPHeaderField: "retry-after"))
                    }
                    var whole = false
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let d = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if d == "[DONE]" { whole = true; break }
                        guard let e = (try? JSONSerialization.jsonObject(with: Data(d.utf8))) as? [String: Any] else { continue }
                        if case .event(let ev) = try Self.parse(endpoint.kind, e) {
                            c.yield(ev)
                            if case .text = ev, let u = Self.usage(endpoint.kind, e) { c.yield(u) }
                        }
                        if Self.finishes(endpoint.kind, e) { whole = true }
                    }
                    if !whole { throw ProviderFailure.truncated }
                    c.finish()
                } catch let f as ProviderFailure { c.finish(throwing: f)
                } catch is CancellationError { c.finish(throwing: CancellationError())
                } catch let u as URLError {
                    c.finish(throwing: u.code == .cancelled ? CancellationError() : u.code == .timedOut ? ProviderFailure.timeout : ProviderFailure.offline(host))
                } catch { c.finish(throwing: ProviderFailure.offline(host)) }
            }
            c.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - Probe

/// What an endpoint really does, measured with small requests rather than assumed from its name.
public struct Capabilities: Equatable, Sendable, Codable {
    public enum Support: String, Codable, Sendable { case works, fallback, unavailable, untested }
    public var reachable = false
    public var error: String?
    public var firstTokenMs: Double?
    public var streaming = Support.untested
    public var actions = Support.untested
    public var vision = Support.untested
    public var interruption = Support.untested
    public init() {}
}

public enum Probe {
    /// `card`: a JPEG that says the word SEVEN and nothing else.
    public static func run(_ m: PlannerModel, card: Data?) async -> Capabilities {
        var out = Capabilities()
        let t0 = Clock.ms()
        var pieces = 0, text = ""
        var screen = ScreenState()
        screen.app = "Test"; screen.window = "Test"
        screen.elements = [Element(id: "e1", role: "button", label: "Search", frame: CGRect(x: 0, y: 0, width: 80, height: 24))]
        do {
            let r = PlanRequest(system: Prompt.system(compact: m.compact), user: "SCREEN\napp=Test window=\"Test\"\ne1 button \"Search\"\n\nUSER (finished): click Search, then scroll down\n" + (m.compact ? "Steps:" : "JSON lines:"), maxTokens: 200, screen: screen, words: "click Search, then scroll down")
            for try await e in m.stream(r) {
                if case .text(let t) = e { if pieces == 0 { out.firstTokenMs = Clock.ms() - t0 }; pieces += 1; text += t }
            }
            out.reachable = true
            out.streaming = pieces > 1 ? .works : .fallback
            var s = ActionStream()
            let items = s.feed(text) + s.finish()
            out.actions = items.starts(with: [.action(.click(.element("e1"), button: "left", count: 1))]) && items.dropFirst().contains(where: {
                if case .action(.scroll(_, _, let dy)) = $0 { return dy > 0 }
                return false
            }) ? .works : .unavailable
        } catch {
            out.error = "\(error)"
            return out
        }
        // Interruption: cancel after the first piece and see the stream end at once.
        let stop = Task { () -> Bool in
            var start: Double?
            do {
                for try await e in m.stream(PlanRequest(system: "Count from 1 to 200, one number per line.", user: "Go", maxTokens: 400)) {
                    if start != nil { return false }
                    if case .text = e {
                        start = Clock.ms()
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }
            } catch { if start == nil { return false } }
            return start.map { Clock.ms() - $0 < 250 } ?? false
        }
        out.interruption = (await stop.value) ? .works : .fallback
        if m.sees, let card {
            var seen = ""
            do {
                for try await e in m.stream(PlanRequest(system: "Answer with one word.", user: "Which word is written in the picture?", images: [card], maxTokens: 20)) { if case .text(let t) = e { seen += t } }
                out.vision = seen.lowercased().contains("seven") || seen.contains("7") ? .works : .unavailable
            } catch { out.vision = .unavailable }
        } else { out.vision = .fallback }   // reads the screen through Accessibility and on-device OCR instead
        return out
    }
}
