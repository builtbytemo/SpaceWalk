import AppKit
import Combine
import FreefallCore
import SpaceWalkCore

public enum Speed: String, Codable, CaseIterable, Sendable {
    case deliberate, balanced, fast
    public var title: String { rawValue.capitalized }
    /// A pause between steps, so they can be followed. Nothing to do with how fast the model answers.
    public var delayMs: Int { [.deliberate: 700, .balanced: 120, .fast: 0][self]! }
}

/// What the user chose. No keys in here: those stay in the Keychain.
public struct Settings: Codable, Equatable, Sendable {
    public var profiles = Profile.defaults
    public var active = ""
    public var instructions = ""
    public var preferredApps: [String: String] = [:]        // "Email": "Mail"
    public var speed = Speed.balanced
    public var shortcut = HotKey.standard
    public var searchURL = "https://www.google.com/search?q=%s"
    public var privateApps = ScreenReader.privateApps.sorted()
    public var onboarded = false
    public var overlayHue = ""                              // annotation colour, hex; empty = accent
    public var overlayText = "FFFFFF"
    public var position = "center"

    public init() {}
    public var profile: Profile? { profiles.first { $0.id == active } }

    static let key = "settings"
    public static func load(_ d: UserDefaults = .standard) -> Settings {
        guard let data = d.data(forKey: key), let s = try? JSONDecoder().decode(Settings.self, from: data) else { return Settings() }
        return s
    }
    public func save(_ d: UserDefaults = .standard) { if let e = try? JSONEncoder().encode(self) { d.set(e, forKey: Self.key) } }
    public var guidance: String {
        let apps = preferredApps.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }.map { "Use \($0.value) for \($0.key.lowercased())." }
        return (apps + [instructions]).filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

public enum Models {
    public static func key(_ e: Endpoint, profile: String = "") -> String? { e.kind == .apple ? nil : Vault.read(e.account(in: profile)) }
    public static func make(_ e: Endpoint, key: String? = nil, profile: String = "") -> PlannerModel {
        e.kind == .apple ? AppleModel() : HTTPPlanner(e, key: key ?? Self.key(e, profile: profile))
    }
    public static func recognizer(_ p: Profile) -> Recognizer {
        switch p.speechIn {
        case .apple:
            if #available(macOS 26.0, *) { return DictationEars() }
            return ClassicEars()
        case .openaiLive: return OpenAIEars(key: Vault.read("openai") ?? "", model: p.speechInModel.isEmpty ? "gpt-live-transcribe" : p.speechInModel, language: p.speechLanguage)
        case .compatible: return ServerEars(base: p.speechInURL, key: Vault.read(Endpoint(.compatible, baseURL: p.speechInURL).account(in: p.id)), model: p.speechInModel)
        }
    }
}

/// One session from the first click to the end: sound, words, plans, hands, and every way to interrupt them.
@MainActor
public final class Session: ObservableObject {
    public let world: MacWorld
    public let engine: Engine
    public let watch: InputWatch
    public let voice = Voice()
    @Published public private(set) var on = false
    @Published public private(set) var muted = false
    @Published public private(set) var typedOnly = false
    @Published public private(set) var level: Float = 0
    @Published public private(set) var preview = ""
    @Published public private(set) var trouble: String?
    @Published public private(set) var profile: Profile?
    public private(set) var ears: Ears?
    private var live: LivePlanner?
    private var timer: Timer?
    public var onMinimize: (() -> Void)?
    public var onEnded: (() -> Void)?
    /// Clock.ms() of the click and of the first sound received after it.
    public private(set) var activatedAt = 0.0
    public private(set) var listeningAt = 0.0

    public init(world: MacWorld = MacWorld()) {
        self.world = world
        engine = Engine(world: world)
        engine.cumulative = false
        watch = InputWatch(gate: engine.gate)
        let hands = world.hands
        engine.gate.onClose = { hands.letGo() }
        watch.onTakeover = { [weak self] in Task { @MainActor in self?.engine.freeze(.takeover) } }
        watch.onStop = { [weak self] _ in Task { @MainActor in self?.engine.stop() } }
        engine.onSay = { [weak self] t in self?.voice.say(t) }
        engine.onSilence = { [weak self] in self?.voice.hush() }
        engine.onTurnEnd = { [weak self] in
            // A late transcription must not start a new order using the previous turn's voice.
            self?.preview = ""
            self?.engine.voiceAt = nil
            self?.live?.turnEnded()
            self?.ears?.cut()
        }
        engine.onControl = { [weak self] c in
            switch c {
            case .mute: self?.mute(true)
            case .minimize: self?.onMinimize?()
            case .endSession: self?.end()
            default: break
            }
        }
    }

    /// Starts everything. `feed` nil = the microphone, if it is allowed; otherwise typing only.
    public func start(_ s: Settings, feed: AudioFeed? = nil, planner: PlannerModel? = nil) {
        guard !on else { return }
        activatedAt = Clock.ms()
        listeningAt = 0
        trouble = nil
        guard let p = s.profile ?? (planner != nil ? Profile.defaults.first { $0.id == "local" } : nil) else { trouble = "Pick a model first: Settings › Models."; return }
        // Local-only means local-only: refuse to start rather than send anything out.
        if let l = p.leak() { trouble = "“\(p.name)” is set to local only, but \(l) is not on this Mac. Nothing was sent."; return }
        guard watch.start() else {
            trouble = "Can’t monitor takeover. Check Accessibility and restart SpaceWalk."
            return
        }
        profile = p
        apply(s)
        if let planner { engine.planner = planner; engine.strong = nil; engine.fallback = nil; engine.verifier = nil; engine.locator = nil } else { equip(p) }
        on = true
        muted = false
        watch.grace(1200)

        let hears = feed != nil || Permission.microphone.granted
        typedOnly = !hears
        engine.begin(connecting: hears)
        if hears {
            let mic = feed ?? { let m = Microphone(); m.cancelsEcho = p.speechOut != .off; return m }()
            let r = Models.recognizer(p)
            let e = Ears(feed: mic, recognizer: r)
            let streaming = r as? OpenAIEars
            streaming?.onPreview = { [weak self, weak e] t in Task { @MainActor in
                guard let self, self.on, !self.muted, self.ears === e else { return }
                self.preview = t
                // Emergency controls stay responsive while ordinary words are provisional.
                if !self.voice.isEcho(t), t.range(of: #"^(stop|pause|freeze|wait)[.!? ]*$"#, options: [.caseInsensitive, .regularExpression]) != nil {
                    self.engine.control(.freeze)
                }
            } }
            streaming?.onCommitted = { [weak self, weak e, weak streaming] text, epoch in Task { @MainActor in
                guard let self, let e, self.on, !self.muted, self.ears === e, streaming?.epoch == epoch,
                      !self.voice.isEcho(text), self.engine.voiceAt != nil else { return }
                if self.engine.approval != nil && !self.spoken(text) { return }
                self.engine.hear(text, final: true)
            } }
            r.onText = { [weak self, weak e] t in Task { @MainActor in
                guard let self, let e, !(e.recognizer is OpenAIEars), self.on, !self.muted, self.ears === e, !self.voice.isEcho(t), self.spoken(t) else { return }
                self.engine.hear(t, final: false)
            } }
            r.onFailure = { [weak self, weak e] f in Task { @MainActor in guard let self, let e, self.on, self.ears === e else { return }; self.trouble = f } }
            e.onLevel = { [weak self, weak e] l in Task { @MainActor in guard let self, let e, self.on, !self.muted, self.ears === e else { return }; self.level = l } }
            e.onVoice = { [weak self, weak e] in Task { @MainActor in guard let self, let e, self.on, !self.muted, self.ears === e, !self.voice.isSpeaking else { return }; self.engine.voiceAt = Clock.ms() } }
            e.onHearing = { [weak self, weak e] in Task { @MainActor in
                guard let self, let e, self.on, !self.muted, self.ears === e else { return }
                self.listeningAt = Clock.ms()
                self.engine.ready()
            } }
            if let l = live { e.alsoFeed = { b in l.hear(b) } }
            ears = e
            do { try e.open(hints: Self.hints(world.appNames)) } catch {
                trouble = (error as? ProviderFailure)?.description ?? "The microphone did not start: \(error.localizedDescription)"
                typedOnly = true
                engine.ready()
            }
        }
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        Task { _ = await world.observe() }      // the first read of an app is the slow one
    }

    /// Place names whose spelling English ears get wrong. Recognisers take about a hundred hints, so apps share the list with them.
    static let places = ["Lyon", "Nice", "Reims", "Nîmes", "Cannes", "Tours", "Rouen", "Lille", "Bordeaux", "Marseille", "Versailles", "Ghent", "Bruges", "Antwerp", "Cologne", "Leipzig", "Nuremberg", "Düsseldorf", "Zürich", "Basel", "Geneva", "Kraków", "Seville", "Cádiz", "Porto", "Lisbon", "Leicester", "Worcester", "Edinburgh", "Marrakesh", "Fez", "Tunis", "Cairo", "Giza", "Luxor", "Doha", "Tucson", "Boise", "Des Moines", "San José"]
    public static func hints(_ apps: [String: String]) -> [String] {
        let open = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        let rest = Set(apps.values).subtracting(open).sorted()
        return Array((open + rest).prefix(60)) + places
    }

    /// Recognisers can invent a word out of silence, and an invented "yes" must never count.
    /// Text is believed only if a voice was heard shortly before it; late corrections of what is already there are fine.
    func spoken(_ t: String) -> Bool {
        if let v = engine.voiceAt, Clock.ms() - v < 2500 { return true }
        // Holding still is always safe, however quietly it was asked for.
        if t.range(of: #"\b(stop|wait|freeze|pause|hold on|hang on|never ?mind|abort)\W*$"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        engine.onTrace?("unvoiced", t)
        return false
    }

    private func equip(_ p: Profile) {
        engine.planner = Models.make(p.planner, profile: p.id)
        engine.strong = p.strong.map { Models.make($0, profile: p.id) }
        engine.fallback = p.fallback.map { Models.make($0, profile: p.id) }
        engine.verifier = p.verifier.map { Models.make($0, profile: p.id) }
        engine.locator = p.vision.map { Models.make($0, profile: p.id) }
        if let e = p.live, let k = Models.key(e, profile: p.id) {
            let l = LivePlanner(e, key: k)
            live = l
            engine.planner = l
            l.connect()
        }
        for case let m as HTTPPlanner in [engine.planner] { m.prewarm() }
        (engine.planner as? AppleModel)?.prewarm()
        engine.prices = [:]
        for (_, e) in p.endpoints { if let i = e.priceIn, let o = e.priceOut { engine.prices[Models.make(e, key: "").name] = (i, o) } }
        voice.mode = p.speechOut
        voice.openaiKey = p.speechOut == .openai ? Vault.read("openai") : nil
        voice.onFailure = { [weak self] f in self?.trouble = f }
    }
    /// Settings that may change while a session runs.
    public func apply(_ s: Settings) {
        if on, profile != s.profile { end() }
        engine.instructions = s.guidance
        engine.stepDelayMs = s.speed.delayMs
        world.hands.searchURL = s.searchURL
        world.reader.excluded = Set(s.privateApps)
    }

    private func tick() {
        engine.tick()
        let p = engine.phase
        watch.set(busy: engine.isBusy || p == .thinking || p == .acting, acting: p == .acting || world.hands.usingPointer)
    }

    public func mute(_ m: Bool) {
        guard let e = ears else { return }
        preview = ""
        do {
            try e.mute(m)
            muted = m
            level = 0
        } catch { trouble = "Microphone restart failed. " + error.localizedDescription }
    }

    /// Closes the microphone, the screen reader's hold on other apps, and every provider connection.
    public func end() {
        guard on else { return }
        preview = ""
        on = false
        timer?.invalidate(); timer = nil
        engine.end()
        ears?.close(); ears = nil
        live?.close(); live = nil
        watch.stop()
        voice.hush()
        world.reader.restore()
        engine.planner = nil; engine.strong = nil; engine.fallback = nil; engine.verifier = nil; engine.locator = nil
        level = 0
        muted = false
        Task { await world.marks?.clearMarks() }
        onEnded?()
    }
}
