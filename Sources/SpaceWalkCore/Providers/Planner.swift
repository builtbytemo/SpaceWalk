import Foundation

public struct PlanRequest: Sendable {
    public var system: String
    public var user: String
    public var images: [Data]        // JPEG, newest screen first, focused crop second
    public var maxTokens: Int
    public var mayLook = true        // false: looking again would show the same screen
    public var handled: Set<String> = []     // ids this task already typed in or pressed
    public var words = ""            // what the user said, alone
    public var screen: ScreenState?  // for planners that can be held to the ids that exist
    public init(system: String, user: String, images: [Data] = [], maxTokens: Int = 900, screen: ScreenState? = nil, words: String = "") {
        self.screen = screen; self.words = words
        self.system = system; self.user = user; self.images = images; self.maxTokens = maxTokens
    }
}

public enum PlanEvent: Equatable, Sendable {
    case text(String)
    case usage(input: Int, output: Int, costUSD: Double?)
}

public enum ProviderFailure: Error, Equatable, CustomStringConvertible, Sendable {
    case badKey(String), rateLimited(retryAfter: Double?), timeout, offline(String), overloaded
    case refused(String), truncated, badRequest(String), notLocal(String), unavailable(String)

    /// Asking again can help, and cannot repeat an action: actions live in the engine, not in the request.
    public var retryable: Bool {
        switch self {
        case .rateLimited, .timeout, .offline, .overloaded, .truncated: return true
        default: return false
        }
    }
    public var description: String {
        switch self {
        case .badKey(let h): return "\(h) refused the key. Check it in Settings › Models."
        case .rateLimited(let r): return "Rate limited" + (r.map { ", retrying in \(Int($0.rounded(.up))) s" } ?? "")
        case .timeout: return "The model took too long to answer."
        case .offline(let h): return "Can’t reach \(h)."
        case .overloaded: return "The provider is overloaded."
        case .refused(let w): return "The model declined: \(w)"
        case .truncated: return "The connection dropped mid-answer."
        case .badRequest(let w): return "The provider rejected the request: \(w)"
        case .notLocal(let h): return "\(h) is not on this Mac. The local-only profile never leaves it."
        case .unavailable(let w): return w
        }
    }
}

/// A model that turns a request into a stream of action lines.
public protocol PlannerModel: Sendable {
    var name: String { get }
    var sees: Bool { get }               // takes images
    var compact: Bool { get }            // small context: short prompt, short screen list
    func stream(_ r: PlanRequest) -> AsyncThrowingStream<PlanEvent, Error>
}

// MARK: - Choices

public enum ProviderKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case openai, gemini, anthropic, openrouter, compatible, apple
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .openai: return "OpenAI"
        case .gemini: return "Google Gemini"
        case .anthropic: return "Anthropic"
        case .openrouter: return "OpenRouter"
        case .compatible: return "OpenAI-compatible server"
        case .apple: return "Apple on-device"
        }
    }
    public var baseURL: String {
        switch self {
        case .openai: return "https://api.openai.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .compatible: return "http://127.0.0.1:11434/v1"
        case .apple: return ""
        }
    }
    public var fastModel: String {
        switch self {
        case .openai: return "gpt-6-luna"
        case .gemini: return "gemini-3.5-flash-lite"
        case .anthropic: return "claude-haiku-5-5"
        case .openrouter: return "anthropic/claude-haiku-5.5"
        case .compatible: return "qwen3-vl:4b-instruct"
        case .apple: return "system"
        }
    }
    public var needsKey: Bool { self != .apple && self != .compatible }
}

public struct Endpoint: Codable, Equatable, Hashable, Sendable {
    public var kind: ProviderKind
    public var model: String {
        didSet {
            guard oldValue != model else { return }
            priceIn = Prices.known[model]?.0
            priceOut = Prices.known[model]?.1
        }
    }
    public var baseURL: String
    public var effort: String = ""            // low, medium, high...; empty = fastest the model allows
    public var vision: Bool = true
    public var priceIn: Double?               // USD per million tokens, when known or entered
    public var priceOut: Double?

    public init(_ kind: ProviderKind, model: String? = nil, baseURL: String? = nil, effort: String = "", vision: Bool? = nil) {
        self.kind = kind
        self.model = model ?? kind.fastModel
        self.baseURL = baseURL ?? kind.baseURL
        self.effort = effort
        self.vision = vision ?? (kind != .apple)
        if let p = Prices.known[self.model] { priceIn = p.0; priceOut = p.1 }
    }
    public var host: String { kind == .apple ? "this Mac" : (URL(string: baseURL)?.host ?? baseURL) }
    public var isLocal: Bool {
        if kind == .apple { return true }
        guard let h = URL(string: baseURL)?.host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]"].contains(h) || h.hasSuffix(".localhost")
    }
    /// Keys are filed by where they are sent, so one server never receives another's key.
    public var keyAccount: String {
        guard kind != .apple else { return kind.rawValue }
        func origin(_ base: String) -> String? {
            guard let u = URLComponents(string: base), let scheme = u.scheme?.lowercased(),
                  let host = u.host?.lowercased(), !host.isEmpty, ["https", "http"].contains(scheme) else { return nil }
            return "\(scheme)://\(host):\(u.port ?? (scheme == "https" ? 443 : 80))"
        }
        guard let destination = origin(baseURL) else { return kind.rawValue + ":invalid:" + baseURL }
        if kind != .compatible && destination == origin(kind.baseURL) { return kind.rawValue }
        return kind.rawValue + ":" + destination
    }
    public func account(in profile: String) -> String {
        let account = keyAccount
        // Official vendor accounts remain shared with their built-in speech services.
        return account == kind.rawValue ? account : "\(profile.utf8.count):\(profile):\(account)"
    }
    /// Cleartext only to this Mac.
    public var transportOK: Bool { kind == .apple || isLocal || baseURL.lowercased().hasPrefix("https://") }
}

public enum Prices {
    /// USD per million tokens (input, output), from the vendors' price pages on 2026-12-22.
    public static let known: [String: (Double, Double)] = [
        "gpt-6-luna": (0.10, 0.50),
        "gemini-3.5-flash-lite": (0.30, 2.50), "gemini-3.8-flash": (0.75, 3.75), "gemini-3.1-flash-lite": (0.25, 1.50),
        "claude-haiku-5-5": (0.10, 0.50), "claude-sonnet-5-6": (2, 10), "claude-opus-5-6": (4, 20),
        "system": (0, 0),
    ]
}

public enum SpeechIn: String, Codable, CaseIterable, Sendable {
    case apple              // on this Mac, word by word
    case openaiLive         // OpenAI streaming transcription
    case compatible         // /audio/transcriptions, re-read as it grows
    public var title: String {
        switch self {
        case .apple: return "Apple, on this Mac"
        case .openaiLive: return "OpenAI live transcription"
        case .compatible: return "OpenAI-compatible transcription server"
        }
    }
}
public enum SpeechOut: String, Codable, CaseIterable, Sendable {
    case off, apple, openai
    public var title: String { ["off": "Text only", "apple": "Apple voice, on this Mac", "openai": "OpenAI voice"][rawValue]! }
}

public struct Profile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var planner: Endpoint
    public var strong: Endpoint?            // used after a step fails twice
    public var vision: Endpoint?            // finds a target in a screenshot for a text-only planner
    public var verifier: Endpoint?          // second opinion before saying "done"
    public var fallback: Endpoint?          // used only because the user chose it
    public var live: Endpoint?              // one streaming session for audio, screen and tools
    public var speechIn: SpeechIn = .apple
    public var speechInURL: String = ""
    public var speechInModel: String = ""
    public var speechLanguage: String?
    public var speechOut: SpeechOut = .off
    public var localOnly = false

    public init(id: String, name: String, planner: Endpoint, strong: Endpoint? = nil, live: Endpoint? = nil, localOnly: Bool = false) {
        self.id = id; self.name = name; self.planner = planner; self.strong = strong; self.live = live; self.localOnly = localOnly
    }

    public static let defaults: [Profile] = [
        Profile(id: "openai", name: "OpenAI", planner: Endpoint(.openai), strong: Endpoint(.openai, effort: "high")),
        Profile(id: "gemini", name: "Gemini", planner: Endpoint(.gemini), strong: Endpoint(.gemini, model: "gemini-3.8-flash")),
        Profile(id: "anthropic", name: "Anthropic", planner: Endpoint(.anthropic), strong: Endpoint(.anthropic, model: "claude-opus-5-6", effort: "low")),
        Profile(id: "openrouter", name: "OpenRouter", planner: Endpoint(.openrouter)),
        Profile(id: "local", name: "On this Mac", planner: Endpoint(.apple), localOnly: true),
        Profile(id: "local-server", name: "Local server", planner: Endpoint(.compatible), localOnly: true),
    ]

    /// Everything this profile would talk to.
    public var endpoints: [(role: String, endpoint: Endpoint)] {
        var o: [(String, Endpoint)] = [("Planning", planner)]
        if let e = strong { o.append(("Harder steps", e)) }
        if let e = vision { o.append(("Finding targets", e)) }
        if let e = verifier { o.append(("Checking results", e)) }
        if let e = fallback { o.append(("Fallback", e)) }
        if let e = live { o.append(("Live session", e)) }
        return o.map { (role: $0.0, endpoint: $0.1) }
    }

    /// The first thing that would leave the Mac in a local-only profile. Checked before any session starts.
    public func leak() -> String? {
        guard localOnly else { return nil }
        if let e = endpoints.first(where: { !$0.endpoint.isLocal }) { return "\(e.role) (\(e.endpoint.host))" }
        if speechIn == .openaiLive { return "Speech recognition (api.openai.com)" }
        if speechIn == .compatible, !Endpoint(.compatible, baseURL: speechInURL).isLocal { return "Speech recognition (\(speechInURL))" }
        if speechOut == .openai { return "Voice (api.openai.com)" }
        return nil
    }

    public struct Flow: Equatable, Sendable { public let what: String; public let to: String }
    /// Who receives what, in plain words, for the privacy page.
    public var flows: [Flow] {
        let speech: String
        switch speechIn {
        case .apple: speech = "this Mac"
        case .openaiLive: speech = "api.openai.com"
        case .compatible: speech = URL(string: speechInURL)?.host ?? "not set"
        }
        let shots = Set(endpoints.filter { $0.endpoint.vision && $0.endpoint.kind != .apple }.map(\.endpoint.host)).sorted()
        let words = Set(endpoints.map(\.endpoint.host)).sorted()
        return [Flow(what: "Audio", to: ([speech] + (live.map { [$0.host] } ?? [])).joined(separator: ", ")),
                Flow(what: "Screenshots", to: shots.isEmpty ? "no one" : shots.joined(separator: ", ")),
                Flow(what: "Screen text and your words", to: words.joined(separator: ", ")),
                Flow(what: "Spoken replies", to: speechOut == .openai ? "api.openai.com" : speechOut == .apple ? "this Mac" : "off")]
    }
}
