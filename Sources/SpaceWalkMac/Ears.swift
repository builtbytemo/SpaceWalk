import AVFoundation
import Speech
import SpaceWalkCore

/// 16 kHz mono 16-bit sound, from the microphone or (in tests) a file played in real time.
public protocol AudioFeed: AnyObject {
    func start(_ sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws
    func stop()
}
public enum Sound {
    public static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    public static func bytes(_ b: AVAudioPCMBuffer) -> Data {
        guard let p = b.int16ChannelData else { return Data() }
        return Data(bytes: p[0], count: Int(b.frameLength) * 2)
    }
    public static func level(_ b: AVAudioPCMBuffer) -> Float {
        guard let p = b.int16ChannelData, b.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in stride(from: 0, to: Int(b.frameLength), by: 4) { let v = Float(p[0][i]) / 32768; sum += v * v }
        return min(1, sqrt(sum / Float(max(1, Int(b.frameLength) / 4))) * 9)
    }
    /// 16 kHz to 24 kHz, for OpenAI. Linear is enough for speech.
    public static func to24k(_ d: Data) -> Data {
        let n = d.count / 2
        guard n > 1 else { return d }
        var out = Data(count: n * 3 / 2 * 2)
        d.withUnsafeBytes { (i: UnsafeRawBufferPointer) in
            let src = i.bindMemory(to: Int16.self)
            out.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
                let dst = o.bindMemory(to: Int16.self)
                for j in 0..<dst.count {
                    let x = Double(j) * 2 / 3, a = min(Int(x), n - 1), b = min(a + 1, n - 1)
                    dst[j] = Int16(Double(src[a]) + (Double(src[b]) - Double(src[a])) * (x - Double(a)))
                }
            }
        }
        return out
    }
    public static func wav(_ pcm: Data) -> Data {
        var h = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { h.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { h.append(contentsOf: $0) } }
        h.append(contentsOf: Array("RIFF".utf8)); u32(36 + pcm.count); h.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(16_000); u32(32_000); u16(2); u16(16)
        h.append(contentsOf: Array("data".utf8)); u32(pcm.count)
        return h + pcm
    }
}

public final class Microphone: AudioFeed {
    private var engine = AVAudioEngine()
    private var running = false
    private var watch: NSObjectProtocol?
    /// Cancels the assistant's own voice. Only needed when it speaks.
    public var cancelsEcho = false
    public init() {}

    public func start(_ sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        guard !running else { return }
        engine = AVAudioEngine()
        if cancelsEcho { try? engine.inputNode.setVoiceProcessingEnabled(true) }
        try attach(sink)
        running = true
        // Headphones plugged in or out: carry on with the new input.
        watch = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self, self.running else { return }
            self.engine.inputNode.removeTap(onBus: 0)
            try? self.attach(sink)
        }
    }
    private func attach(_ sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        let input = engine.inputNode
        let from = input.outputFormat(forBus: 0)
        guard from.sampleRate > 0, from.channelCount > 0 else { throw ProviderFailure.unavailable("No microphone is connected.") }
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: from.sampleRate, channels: 1, interleaved: false), let conv = AVAudioConverter(from: mono, to: Sound.format) else { throw ProviderFailure.unavailable("This microphone’s format is not supported.") }
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(from.sampleRate * 0.03), format: from) { buf, _ in
            // First channel only: extra channels of an array microphone or voice processing are not speech.
            guard let one = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buf.frameLength), let src = buf.floatChannelData, let dst = one.floatChannelData else { return }
            one.frameLength = buf.frameLength
            let step = buf.stride
            for i in 0..<Int(buf.frameLength) { dst[0][i] = src[0][i * step] }
            guard let out = AVAudioPCMBuffer(pcmFormat: Sound.format, frameCapacity: AVAudioFrameCount(Double(buf.frameLength) * 16_000 / from.sampleRate) + 32) else { return }
            var given = false
            conv.convert(to: out, error: nil) { _, s in
                if given { s.pointee = .noDataNow; return nil }
                given = true; s.pointee = .haveData
                return one
            }
            if out.frameLength > 0 { sink(out) }
        }
        engine.prepare()
        try engine.start()
    }
    public func stop() {
        guard running else { return }
        running = false
        if let w = watch { NotificationCenter.default.removeObserver(w) }
        watch = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine = AVAudioEngine()     // lets go of the device, so the system's microphone light goes out
    }
}

/// Plays samples at the speed they were spoken. Used by tests and benchmarks; the rest of the pipeline cannot tell.
public final class RecordedFeed: AudioFeed, @unchecked Sendable {
    let samples: [Int16]
    private var timer: DispatchSourceTimer?
    public private(set) var startedAt = 0.0
    public init(_ s: [Int16]) { samples = s }
    public init(file: URL) throws {
        let f = try AVAudioFile(forReading: file, commonFormat: .pcmFormatInt16, interleaved: true)
        guard f.processingFormat.sampleRate == 16_000, f.processingFormat.channelCount == 1, let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)) else { throw ProviderFailure.badRequest("needs a 16 kHz mono file") }
        try f.read(into: b)
        samples = Array(UnsafeBufferPointer(start: b.int16ChannelData![0], count: Int(b.frameLength)))
    }
    public func start(_ sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        startedAt = Clock.ms()
        var at = 0
        let chunk = 480   // 30 ms
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "spacewalk.recorded", qos: .userInteractive))
        t.schedule(deadline: .now() + 0.03, repeating: 0.03, leeway: .milliseconds(1))
        t.setEventHandler { [samples] in
            let b = AVAudioPCMBuffer(pcmFormat: Sound.format, frameCapacity: AVAudioFrameCount(chunk))!
            b.frameLength = AVAudioFrameCount(chunk)
            for i in 0..<chunk { b.int16ChannelData![0][i] = at + i < samples.count ? samples[at + i] : Int16.random(in: -6...6) }
            at += chunk
            sink(b)
        }
        timer = t
        t.resume()
    }
    public func stop() { timer?.cancel(); timer = nil }
}

/// Turns sound into words that may still change.
public protocol Recognizer: AnyObject {
    /// Everything heard since the last `cut`, possibly revised.
    var onText: (@Sendable (String) -> Void)? { get set }
    var onFailure: (@Sendable (String) -> Void)? { get set }
    var provider: String { get }
    func start(hints: [String]) async throws
    func feed(_ b: AVAudioPCMBuffer)
    /// The turn is over: what comes next is a new sentence.
    func cut()
    /// The sound fed last had a voice in it.
    func voiced()
    /// The speaker paused: decide on what was heard so far.
    func settle()
    func stop()
}
extension Recognizer {
    public func voiced() {}
    public func settle() {}
}

/// Holds sound from the first moment, starts a recogniser behind it, and hands over what was said meanwhile.
public final class Ears: @unchecked Sendable {
    public let feed: AudioFeed
    public let recognizer: Recognizer
    public var onLevel: (@Sendable (Float) -> Void)?
    /// Someone is speaking right now.
    public var onVoice: (@Sendable () -> Void)?
    private var floor: Float = 0.02
    /// Called once, when sound is really arriving.
    public var onHearing: (@Sendable () -> Void)?
    /// Also gets the sound: a live provider session.
    public var alsoFeed: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private let q = DispatchQueue(label: "spacewalk.ears", qos: .userInteractive)
    private var waiting: [(AVAudioPCMBuffer, Bool)] = []
    private var hush = 0.0
    // Keep the onset of quiet words without streaming the entire idle room.
    private var lead: [AVAudioPCMBuffer] = []
    private var leadFrames = 0
    private var streamingSpeech = false
    private var ready = false, closed = false, heard = false
    private var startup: Task<Void, Never>?
    private var isMuted = false
    public var muted: Bool { q.sync { isMuted } }

    public init(feed: AudioFeed, recognizer: Recognizer) { self.feed = feed; self.recognizer = recognizer }

    /// Sound first, recogniser second: words spoken while it loads are kept.
    public func open(hints: [String]) throws {
        try feed.start { [weak self] b in self?.take(b) }
        startup = Task {
            do {
                try Task.checkCancellation()
                try await recognizer.start(hints: hints)
                q.async {
                    guard !self.closed else { self.recognizer.stop(); return }
                    for (b, v) in self.waiting { self.pass(b, v) }
                    self.waiting = []
                    self.ready = true
                }
            } catch { recognizer.onFailure?((error as? ProviderFailure)?.description ?? error.localizedDescription) }
        }
    }
    private func take(_ b: AVAudioPCMBuffer) {
        q.async {
            guard !self.closed, !self.isMuted else { return }
            if !self.heard { self.heard = true; self.onHearing?() }
            let l = Sound.level(b)
            self.onLevel?(l)
            // Quick to follow the room down, slow to follow it up.
            self.floor = l < self.floor ? self.floor * 0.7 + l * 0.3 : min(0.25, self.floor * 0.998 + l * 0.002)
            let v = l > max(0.04, self.floor * 3)
            if v { self.onVoice?() }
            self.alsoFeed?(b)
            if self.ready { self.pass(b, v) } else {
                self.waiting.append((b, v))
                if self.waiting.count > 1000 { self.waiting.removeFirst(200) }    // 30 s at most, in memory only
            }
        }
    }
    private func pass(_ b: AVAudioPCMBuffer, _ voice: Bool) {
        if recognizer is OpenAIEars && !streamingSpeech {
            if !voice {
                lead.append(b)
                leadFrames += Int(b.frameLength)
                while leadFrames > 4800 && lead.count > 1 {
                    leadFrames -= Int(lead.removeFirst().frameLength)
                }
                return
            }
            recognizer.voiced()
            for frame in lead { recognizer.feed(frame) }
            lead.removeAll()
            leadFrames = 0
            streamingSpeech = true
        }
        recognizer.feed(b)
        let before = hush
        let silenceMs = recognizer is OpenAIEars ? 350.0 : 300.0
        hush = voice ? 0 : hush + Double(b.frameLength) / b.format.sampleRate * 1000
        if voice { recognizer.voiced() } else if before < silenceMs, hush >= silenceMs {
            streamingSpeech = false
            recognizer.settle()
        }
    }
    /// Muting lets go of the microphone itself, not just its sound.
    public func mute(_ on: Bool) throws {
        guard q.sync(execute: { on != isMuted && !closed }) else { return }
        if on {
            q.sync {
                isMuted = true
                waiting.removeAll()
                lead.removeAll()
                leadFrames = 0
                streamingSpeech = false
                hush = 0
                recognizer.cut()
            }
            feed.stop()
        } else {
            do { try feed.start { [weak self] b in self?.take(b) } }
            catch { feed.stop(); throw error }
            q.sync { isMuted = false }
        }
    }
    public func cut() { q.async { self.recognizer.cut() } }
    public func close() {
        feed.stop()
        startup?.cancel(); startup = nil
        q.sync { closed = true; waiting = []; lead = [] }
        recognizer.stop()
    }
}

// MARK: - On this Mac, macOS 26 and later

@available(macOS 26.0, *)
public final class DictationEars: Recognizer, @unchecked Sendable {
    public var onText: (@Sendable (String) -> Void)?
    public var onFailure: (@Sendable (String) -> Void)?
    public let provider = "this Mac"
    private let lock = NSLock()
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var reader: Task<Void, Never>?
    private var fed: Int64 = 0                  // samples given to the analyzer
    private var voiceEnd: Int64 = 0             // where the last sound of a voice ended
    private var expected: Set<String> = []
    private var shown = 0, serial = 0
    private var cutAt: Int64 = 0                // everything before belongs to earlier turns
    private var finals: [(start: Int64, text: String)] = []
    private var live = (start: Int64(0), text: "")

    public init() {}

    public static func locale() async -> Locale? {
        if let l = await DictationTranscriber.supportedLocale(equivalentTo: Locale.current) { return l }
        return await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_US"))
    }
    static func module(_ l: Locale) -> DictationTranscriber {
        DictationTranscriber(locale: l, contentHints: [.shortForm], transcriptionOptions: [.punctuation], reportingOptions: [.volatileResults, .frequentFinalization, .alternativeTranscriptions], attributeOptions: [])
    }
    /// Whether the language is on this Mac already.
    public static func installed() async -> Bool {
        guard let l = await locale() else { return false }
        return await has(l)
    }
    /// `status(forModules:)` only knows what this app reserved; the list of installed languages is the real answer.
    static func has(_ l: Locale) async -> Bool {
        await DictationTranscriber.installedLocales.contains { $0.identifier(.bcp47) == l.identifier(.bcp47) }
    }
    public static func install() async throws {
        guard let l = await locale(), let r = try await AssetInventory.assetInstallationRequest(supporting: [module(l)]) else { return }
        try await r.downloadAndInstall()
    }

    public func start(hints: [String]) async throws {
        guard let l = await Self.locale() else { throw ProviderFailure.unavailable("Speech recognition does not support your language.") }
        let t = Self.module(l)
        guard await Self.has(l) else { throw ProviderFailure.unavailable("The speech model for your language is not installed yet. Settings › Models › Speech has a button for it.") }
        let a = SpeechAnalyzer(modules: [t], options: .init(priority: .userInitiated, modelRetention: .processLifetime))
        let c = AnalysisContext()
        c.contextualStrings[.general] = Array(hints.prefix(100))
        try? await a.setContext(c)
        lock.withLock { expected = Set(hints.map { $0.lowercased() }) }
        let (s, k) = AsyncStream<AnalyzerInput>.makeStream()
        lock.withLock { analyzer = a; input = k }
        reader = Task { [weak self] in
            do { for try await r in t.results { self?.take(String(r.text.characters), r.alternatives.map { String($0.characters) }, Self.samples(r.range.start), Self.samples(r.range.end), r.isFinal) } } catch {
                if !Task.isCancelled { self?.onFailure?(error.localizedDescription) }
            }
        }
        try await a.start(inputSequence: s)
    }
    static func samples(_ t: CMTime) -> Int64 { t.isNumeric ? Int64(t.seconds * 16_000) : 0 }

    /// The recogniser's own second guess wins when it has a word it was told to expect and the first has none: "Lyon" over "Leon".
    static func pick(_ best: String, _ others: [String], expected: Set<String>) -> String {
        func knows(_ s: String) -> Bool { s.lowercased().split { !$0.isLetter }.contains { expected.contains(String($0)) } }
        return knows(best) ? best : others.first(where: knows) ?? best
    }
    private func take(_ first: String, _ others: [String], _ start: Int64, _ end: Int64, _ final: Bool) {
        lock.lock()
        // Belongs to a sentence that is over. A result that straddles the cut waits for its final version.
        if start < cutAt - 1600 { lock.unlock(); return }
        // Words placed after the last sound of a voice are invented: nobody said them.
        if start > voiceEnd + 1600 { lock.unlock(); return }
        let text = Self.pick(first, others, expected: expected)
        if final { finals.removeAll { $0.start >= start }; finals.append((start, text)); live = (end, "") } else { live = (start, text) }
        let all = (finals.map(\.text) + [live.text]).joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let n = all.split(separator: " ").count, shrank = n < shown
        serial += 1
        let mine = serial
        if !shrank { shown = n }
        lock.unlock()
        if all.isEmpty { return }
        if !shrank { onText?(all); return }
        // A sentence is finalised piece by piece. Give the other pieces a moment before calling it a shorter sentence.
        DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + 0.06) { [weak self] in
            guard let self, self.lock.withLock({ if self.serial == mine { self.shown = n; return true }; return false }) else { return }
            self.onText?(all)
        }
    }
    public func feed(_ b: AVAudioPCMBuffer) {
        lock.lock()
        fed += Int64(b.frameLength)
        let k = input
        lock.unlock()
        k?.yield(AnalyzerInput(buffer: b))
    }
    public func voiced() { lock.withLock { voiceEnd = fed } }
    public func settle() {
        lock.lock(); let a = analyzer, at = fed; lock.unlock()
        Task { try? await a?.finalize(through: CMTime(value: at, timescale: 16_000)) }
    }
    public func cut() {
        lock.lock()
        cutAt = fed
        shown = 0; serial += 1
        finals = []; live = (fed, "")
        let a = analyzer, at = fed
        lock.unlock()
        Task { try? await a?.finalize(through: CMTime(value: at, timescale: 16_000)) }
    }
    public func stop() {
        lock.lock()
        let a = analyzer
        analyzer = nil
        input?.finish(); input = nil
        lock.unlock()
        reader?.cancel()
        Task { await a?.cancelAndFinishNow() }
    }
}

// MARK: - On this Mac, macOS 14 and later

public final class ClassicEars: Recognizer, @unchecked Sendable {
    public var onText: (@Sendable (String) -> Void)?
    public var onFailure: (@Sendable (String) -> Void)?
    public let provider = "this Mac"
    private let lock = NSLock()
    private var rec: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var turn = 0
    private var hints: [String] = []

    public init() {}
    public func start(hints: [String]) async throws {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw ProviderFailure.unavailable("Speech Recognition permission is missing.") }
        guard let r = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en_US")), r.isAvailable else { throw ProviderFailure.unavailable("Speech recognition is not available.") }
        // Never quietly send sound to Apple's servers.
        guard r.supportsOnDeviceRecognition else { throw ProviderFailure.unavailable("Your language has no on-device speech model. Pick another speech provider in Settings › Models.") }
        rec = r
        self.hints = Array(hints.prefix(100))
        open()
    }
    private func open() {
        lock.lock(); defer { lock.unlock() }
        turn += 1
        let mine = turn
        let r = SFSpeechAudioBufferRecognitionRequest()
        r.shouldReportPartialResults = true
        r.requiresOnDeviceRecognition = true
        r.addsPunctuation = true
        r.contextualStrings = hints
        request = r
        task = rec?.recognitionTask(with: r) { [weak self] res, err in
            guard let self else { return }
            guard self.lock.withLock({ self.turn == mine }) else { return }
            if let t = res?.bestTranscription.formattedString, !t.isEmpty { self.onText?(t) }
            if err != nil || res?.isFinal == true { self.open() }     // silence times a request out; start another
        }
    }
    public func feed(_ b: AVAudioPCMBuffer) { lock.lock(); let r = request; lock.unlock(); r?.append(b) }
    public func cut() {
        lock.lock(); let r = request, t = task; turn += 1; lock.unlock()
        r?.endAudio(); t?.cancel()
        open()
    }
    public func stop() {
        lock.lock(); turn += 1; let t = task, r = request; task = nil; request = nil; rec = nil; lock.unlock()
        r?.endAudio(); t?.cancel()
    }
}

// MARK: - OpenAI streaming transcription

public final class OpenAIEars: Recognizer, @unchecked Sendable {
    public var onText: (@Sendable (String) -> Void)?
    public var onFailure: (@Sendable (String) -> Void)?
    public let provider: String
    let base: String, key: String, model: String
    private let lock = NSLock()
    private var ws: Socket?
    // Only finalized segments may reach the command listener.
    public var onPreview: (@Sendable (String) -> Void)?
    private var parts: [(id: String, text: String, complete: Bool)] = []
    private var generation = 0
    private var pending = [Int]()
    private var stopped = false
    private var opening: Socket?
    private var acknowledged = Set<String>()
    private var closedItems = [String]()
    private func retire(_ id: String) {
        closedItems.append(id)
        if closedItems.count > 256 { closedItems.removeFirst() }
    }
    public var epoch: Int { lock.withLock { generation } }
    var onCommitted: (@Sendable (String, Int) -> Void)?
    private var hasVoice = false
    private let language: String?

    public init(key: String, base: String = "https://api.openai.com/v1", model: String = "gpt-live-transcribe", language: String? = nil) {
        self.language = language
        self.key = key; self.base = base; self.model = model
        provider = URL(string: base)?.host ?? base
    }
    public func start(hints: [String]) async throws {
        let s = try Socket(base + "/realtime?intent=transcription", headers: ["Authorization": "Bearer \(key)"], secret: key)
        s.onMessage = { [weak self] m in self?.take(m) }
        s.onClose = { [weak self] f in self?.onFailure?(f.description) }
        guard lock.withLock({ if stopped { return false }; opening = s; return true }) else { s.close(); throw CancellationError() }
        do { try await s.open() } catch { s.close(); throw error }
        var tr: [String: Any] = ["model": model]
        if model == "gpt-live-transcribe" {
            tr["delay"] = "medium"
            if let language { tr["languages"] = [language] }
        }
        tr["prompt"] = "Short macOS voice commands and dictation."
        s.send(["type": "session.update", "session": ["type": "transcription", "audio": ["input": ["format": ["type": "audio/pcm", "rate": 24_000], "transcription": tr, "turn_detection": NSNull()]]]])
        guard lock.withLock({ opening = nil; if stopped { return false }; ws = s; return true }) else {
            s.close(); throw CancellationError()
        }
    }
    private func take(_ m: [String: Any]) {
        let type = m["type"] as? String ?? "", id = m["item_id"] as? String ?? ""
        var preview: String?, command: String?, failure: String?
        lock.lock()
        defer {
            let turn = generation
            lock.unlock()
            if let preview { onPreview?(preview) }
            if let command { onCommitted?(command, turn); onText?(command) }
            if let failure { onFailure?(failure) }
        }
        guard !stopped else { return }
        if type == "input_audio_buffer.committed", !id.isEmpty {
            guard !pending.isEmpty, !acknowledged.contains(id), !closedItems.contains(id) else { return }
            guard pending.removeFirst() == generation else { retire(id); return }
            acknowledged.insert(id)
        }
        guard !closedItems.contains(id) else { return }
        if type == "error" || type == "conversation.item.input_audio_transcription.failed" {
            let e = m["error"] as? [String: Any]
            if !id.isEmpty {
                retire(id); acknowledged.remove(id)
                parts.removeAll { $0.id == id }
            }
            preview = ""
            failure = "OpenAI transcription: \(e?["message"] as? String ?? "error")".replacingOccurrences(of: key, with: "[key]")
            return
        }
        guard !id.isEmpty else { return }
        let done = type == "conversation.item.input_audio_transcription.completed"
        guard done || type == "conversation.item.input_audio_transcription.delta" || type == "input_audio_buffer.committed" else { return }
        guard acknowledged.contains(id) || (!done && (hasVoice || pending.first == generation)) else { return }
        // Commit acknowledgments establish order even if finals arrive out of order.
        if type == "input_audio_buffer.committed" {
            let previous = parts.first { $0.id == id }
            parts.removeAll { $0.id == id }
            parts.append(previous ?? (id, "", false))
            return
        }
        if !parts.contains(where: { $0.id == id }) {
            guard parts.count < 128 else { failure = "Too many unfinished transcripts. Restart listening."; return }
            parts.append((id, "", false))
        }
        guard let i = parts.firstIndex(where: { $0.id == id }), !parts[i].complete else { return }
        if done {
            acknowledged.remove(id)
            parts[i].text = m["transcript"] as? String ?? ""
            parts[i].complete = true
        } else {
            parts[i].text += m["delta"] as? String ?? ""
        }
        let text = parts.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let ready = !pending.contains(generation) && parts.allSatisfy(\.complete)
        preview = ready ? "" : text
        if ready && !text.isEmpty { command = text }
    }
    public func feed(_ b: AVAudioPCMBuffer) {
        lock.lock(); let s = ws; lock.unlock()
        s?.send(["type": "input_audio_buffer.append", "audio": Sound.to24k(Sound.bytes(b)).base64EncodedString()])
    }
    public func voiced() { lock.withLock { hasVoice = true } }

    // Commit at the first speech pause, while this turn can still accept
    // corrections. Waiting until cut() discards the final transcript.
    public func settle() {
        let s = lock.withLock { () -> Socket? in
            guard hasVoice, !stopped else { return nil }
            guard pending.count < 64 else { stopped = true; ws?.close(); onFailure?("Transcription stopped responding. Restart the session."); return nil }
            pending.append(generation)
            hasVoice = false
            return ws
        }
        s?.send(["type": "input_audio_buffer.commit"])
    }
    public func cut() {
        lock.lock()
        let s = hasVoice ? ws : nil
        hasVoice = false
        generation += 1
        for part in parts { retire(part.id) }
        acknowledged.removeAll()
        parts = []
        lock.unlock()
        s?.send(["type": "input_audio_buffer.clear"])
    }
    public func stop() {
        lock.lock(); stopped = true; generation += 1
        let s = ws, connecting = opening
        ws = nil; opening = nil
        lock.unlock()
        connecting?.close(); s?.close()
    }
}

// MARK: - Any server with /audio/transcriptions

/// Re-reads the sentence as it grows. Slower than a stream, but works with every compatible server, local ones included.
public final class ServerEars: Recognizer, @unchecked Sendable {
    public var onText: (@Sendable (String) -> Void)?
    public var onFailure: (@Sendable (String) -> Void)?
    public let provider: String
    let base: String, key: String?, model: String
    private let session = HTTPPlanner.privateSession()
    private let lock = NSLock()
    private var prefix = "", flushing = false
    private var pcm = Data(), turn = 0, busy = false, closed = false, loud = false

    public init(base: String, key: String?, model: String) {
        self.base = base.hasSuffix("/") ? String(base.dropLast()) : base; self.key = key; self.model = model
        provider = URL(string: base)?.host ?? base
    }
    public func start(hints: [String]) async throws {
        guard Endpoint(.compatible, baseURL: base).transportOK else { throw ProviderFailure.badRequest("only https, or http on this Mac") }
    }
    public func feed(_ b: AVAudioPCMBuffer) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        if Sound.level(b) > 0.05 { loud = true }
        pcm.append(Sound.bytes(b))
        if !loud, pcm.count > 16_000 { pcm.removeFirst(pcm.count - 16_000) }
        if pcm.count > 32_000 * 16 {
            pcm.removeAll(); turn += 1; prefix = ""; loud = false
            lock.unlock()
            onFailure?("Transcription server fell behind. Please repeat the request.")
            return
        }
        pump()
        lock.unlock()
    }
    public func settle() { lock.withLock { flushing = loud; pump() } }

    // Keep a short provisional window. Commit its text before retiring those samples.
    private var sent = 0
    private func pump() {
        guard loud, !busy, !closed, flushing || pcm.count - sent >= 16_000 else { return }
        let count = min(pcm.count, 32_000 * 3)
        guard count > 0 else { return }
        let commit = flushing || count == 32_000 * 3
        let d = Data(pcm.prefix(count)), mine = turn
        if commit {
            pcm.removeFirst(count); sent = 0
            if pcm.isEmpty { loud = false; flushing = false }
        } else { sent = count }
        busy = true
        Task { await ask(d, mine, commit) }
    }
    private func ask(_ d: Data, _ mine: Int, _ commit: Bool) async {
        defer { lock.withLock { busy = false; pump() } }
        guard let url = URL(string: base + "/audio/transcriptions") else { return }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.timeoutInterval = 15
        if let key, !key.isEmpty { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let edge = "spacewalk-\(UUID().uuidString)"
        r.setValue("multipart/form-data; boundary=\(edge)", forHTTPHeaderField: "Content-Type")
        var b = Data("--\(edge)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\(model)\r\n--\(edge)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8)
        b.append(Sound.wav(d))
        b.append(Data("\r\n--\(edge)--\r\n".utf8))
        do {
            let (data, res) = try await session.upload(for: r, from: b)
            let code = (res as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else { onFailure?("\(provider) answered \(code) to transcription."); return }
            let t = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["text"] as? String ?? ""
            let words = lock.withLock { () -> String? in
                guard turn == mine, !closed, !t.isEmpty else { return nil }
                let result = (prefix + " " + t).trimmingCharacters(in: .whitespacesAndNewlines)
                if commit { prefix = result }
                return result
            }
            if let words { onText?(words) }
        } catch { onFailure?("Can’t reach \(provider).") }
    }
    public func cut() { lock.withLock { pcm = Data(); sent = 0; turn += 1; loud = false; flushing = false; prefix = "" } }
    public func stop() { lock.withLock { closed = true; pcm = Data(); turn += 1 } }
}

extension NSLock {
    @discardableResult func withLock<T>(_ body: () throws -> T) rethrows -> T { lock(); defer { unlock() }; return try body() }
}
