import Foundation
import SpaceWalkCore
#if canImport(FoundationModels)
import FoundationModels
#endif

private final class Pulse: @unchecked Sendable {
    private let lock = NSLock()
    private var size = -1, at = 0.0, passed = 0
    /// Steps already handed on; they are never produced twice.
    var sent: Int { lock.withLock { passed } }
    func pass() { lock.withLock { passed += 1 } }
    func beat(_ n: Int) { lock.withLock { if n != size { size = n; at = Clock.ms() } } }
    func stalled(_ ms: Double) -> Bool { lock.withLock { size >= 0 && Clock.ms() - at > ms } }
}

/// Apple's on-device language model. Free, private and offline; much weaker than the cloud models.
public final class AppleModel: PlannerModel, @unchecked Sendable {
    public let name = "Apple on-device"
    public let sees = false
    public let compact = true
    private var warm: Any?
    private let lock = NSLock()
    public init() {}

    /// nil when it can be used.
    public static var problem: String? {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *) else { return "Needs macOS 26 or newer." }
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in System Settings first."
        case .unavailable(.deviceNotEligible): return "This Mac does not support Apple Intelligence."
        case .unavailable(.modelNotReady): return "The model is still downloading."
        case .unavailable: return "Not available on this Mac."
        }
        #else
        return "This build has no on-device model."
        #endif
    }
    /// Load it before the first sentence ends.
    public func prewarm() {
        #if canImport(FoundationModels)
        guard #available(macOS 26.0, *), Self.problem == nil else { return }
        let s = LanguageModelSession(instructions: Prompt.system(compact: true))
        s.prewarm()
        lock.withLock { warm = s }
        #endif
    }

    #if canImport(FoundationModels)
    /// Only steps that exist, only on things that are on screen: the model cannot name anything else.
    @available(macOS 26.0, *)
    static func schema(_ s: ScreenState, _ words: String, look: Bool = true, handled: Set<String> = []) throws -> GenerationSchema {
        typealias D = DynamicGenerationSchema
        let shown = Array(s.elements.prefix(60)).filter(\.enabled)
        // A small model picks the wrong verb when it has too many. Offer the ones these words could mean.
        func said(_ rx: String) -> Bool { words.isEmpty || words.range(of: "\\b(\(rx))", options: [.regularExpression, .caseInsensitive]) != nil }
        let drags = said("move|drag|slide|pull|push|nudge|shift") && !said("click|press|open|select")
        // The name travels with the id, so choosing one is choosing what it says.
        func tag(_ e: Element) -> String { e.id + " " + e.label.split(whereSeparator: \.isWhitespace).prefix(5).joined(separator: " ").filter { $0.isASCII && ($0.isLetter || $0.isNumber || " :.-".contains($0)) } }
        let again = words.range(of: "\\b(again|twice|times|each|every|all)\\b", options: [.regularExpression, .caseInsensitive]) != nil
        let open = again ? shown : shown.filter { !handled.contains($0.id) }
        let fields = open.filter { $0.isField && !$0.secure }.map(tag)
        // Rows are pressed when someone asks to open one, and only pointed at when they ask to see one.
        let picks = said("open|click|press|select|choose|pick|book|delete|remove|rename|move|double|right|tap|go")
        let sorts = said("sort|order")
        let press = drags ? [] : open.filter { (sorts || $0.role != "columnheader") && (picks || !["row", "cell", "ocrtext"].contains($0.role)) && !$0.isField && $0.role != "text" && $0.role != "heading" }.map(tag)
        let all = open.filter { !$0.secure }.map(tag)
        let str = D(type: String.self)
        func step(_ verb: String, _ p: [(String, D)]) -> D {
            D(name: verb, properties: [.init(name: "do", schema: D(name: verb + "_verb", anyOf: [verb]))] + p.map { .init(name: $0.0, schema: $0.1) })
        }
        func pick(_ n: String, _ ids: [String]) -> D { D(name: n, anyOf: ids) }
        var steps: [D] = []
        if said("open|launch|start|switch|use|go|bring") { steps.append(step("open_app", [("name", str)])) }
        if handled.isEmpty { steps.append(step("ask", [("text", str)])) }
        if !drags && (said("scroll|page down|page up|further|bottom|more") || s.elements.count > 60) { steps.append(step("scroll", [("direction", pick("way", ["down", "up"]))])) }
        if said("press|hit|key|copy|paste|cut|undo|redo|save|close|new|tab|enter|return|escape|command|shortcut|zoom|print") { steps.append(step("press", [("keys", str)])) }
        if said("menu|export|duplicate|file|edit|view|format|insert|zoom|print|save") { steps.append(step("menu", [("path", D(arrayOf: str, minimumElements: 1, maximumElements: 3))])) }
        steps += [step("listen", []), step("done", [("say", str)]),
                  step("answer", [("text", str)]), step("blocked", [("reason", str)]),
                  step("already", [("say", str), ("expect", str)])]
        if look { steps.append(step("look", [])) }
        if fields.count < 2 || said("web|google|internet|online") { steps.append(step("web_search", [("query", str)])) }
        if !fields.isEmpty { steps.insert(step("type", [("target", pick("field", fields)), ("text", str)]), at: 0) }
        if !press.isEmpty { steps.insert(step("click", [("target", pick("thing", press))]), at: 1) }
        if !all.isEmpty {
            if said("where|show|point|which|circle|highlight|find|see|how do|how can") { steps.append(step("circle", [("target", pick("any", all))])) }
            if said("move|drag|slide|pull|push|put|nudge|shift|more") { steps.append(step("drag", [("target", pick("dragged", all)), ("direction", pick("where", ["down", "up", "left", "right"])), ("points", D(type: Int.self, guides: [.range(40...500)]))])) }
            if said("select|highlight|choose|pick") { steps.append(step("select", [("target", pick("selected", all))])) }
        }
        return try GenerationSchema(root: D(arrayOf: D(name: "step", anyOf: steps), minimumElements: 1, maximumElements: 8), dependencies: [])
    }
    @available(macOS 26.0, *)
    static func steps(_ g: GeneratedContent) -> [String] {
        guard case .array(let a) = g.kind else { return [] }
        return a.map { item in
            guard case .structure(let p, let order) = item.kind else { return item.jsonString }
            var o: [String: Any] = [:]
            for k in order {
                guard let v = p[k] else { continue }
                switch v.kind {
                case .string(let s): o[k] = k == "target" ? String(s.prefix { $0 != " " }) : s
                case .number(let n): o[k] = n
                case .array(let l): o[k] = l.compactMap { if case .string(let s) = $0.kind { return s } else { return nil } }
                default: break
                }
            }
            if o["do"] as? String == "drag", let d = o["direction"] as? String, let n = (o["points"] as? NSNumber)?.doubleValue {
                o["dx"] = d == "left" ? -n : d == "right" ? n : 0
                o["dy"] = d == "up" ? -n : d == "down" ? n : 0
                o["direction"] = nil; o["points"] = nil
            }
            return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? item.jsonString
        }
    }
    #endif

    public func stream(_ r: PlanRequest) -> AsyncThrowingStream<PlanEvent, Error> {
        AsyncThrowingStream { c in
            #if canImport(FoundationModels)
            guard #available(macOS 26.0, *), Self.problem == nil else { c.finish(throwing: ProviderFailure.unavailable(Self.problem ?? "Needs macOS 26.")); return }
            let t = Task {
                // Each request starts clean: the engine carries the history that matters.
                let ready = lock.withLock { () -> LanguageModelSession? in defer { warm = nil }; return warm as? LanguageModelSession }
                let s = r.system == Prompt.system(compact: true) ? (ready ?? LanguageModelSession(instructions: r.system)) : LanguageModelSession(instructions: r.system)
                do {
                    let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: r.maxTokens)
                    if let screen = r.screen, let schema = try? Self.schema(screen, r.words, look: r.mayLook, handled: r.handled) {
                        // Constrained output can get stuck producing blanks. Notice it and ask once more instead of waiting it out.
                        var sent = 0
                        for attempt in 0..<2 where sent == 0 {
                            let session = attempt == 0 ? s : LanguageModelSession(instructions: r.system)
                            let how = attempt == 0 ? options : GenerationOptions(sampling: .random(top: 4), maximumResponseTokens: r.maxTokens)
                            let pulse = Pulse()
                            let read = Task { () throws -> Int in
                                var n = 0
                                for try await snap in session.streamResponse(to: r.user, schema: schema, includeSchemaInPrompt: false, options: how) {
                                    pulse.beat(snap.rawContent.jsonString.count)
                                    // A step is passed on once the next one has begun or the answer is whole.
                                    let steps = Self.steps(snap.rawContent)
                                    while n < steps.count - 1 { c.yield(.text(steps[n] + "\n")); n += 1; pulse.pass() }
                                    if n < steps.count, snap.rawContent.isComplete { c.yield(.text(steps[n] + "\n")); n += 1; pulse.pass() }
                                }
                                return n
                            }
                            let guardian = Task { while !Task.isCancelled { try await Task.sleep(nanoseconds: 100_000_000); if pulse.stalled(800) { read.cancel() } } }
                            defer { guardian.cancel() }
                            do { sent = try await withTaskCancellationHandler { try await read.value } onCancel: { read.cancel() } } catch {
                                try Task.checkCancellation()
                                if !pulse.stalled(700) { throw error }
                                sent = pulse.sent
                                if sent > 0 { break }
                                if attempt == 1 { throw ProviderFailure.truncated }
                            }
                        }
                        c.yield(.usage(input: 0, output: 0, costUSD: 0))
                        c.finish()
                        prewarm()
                        return
                    }
                    var sent = ""
                    for try await snap in s.streamResponse(to: r.user, options: options) {
                        let all = snap.content
                        // Text can only be passed on while it grows; a rewritten beginning is a new line for the parser.
                        if all.hasPrefix(sent) { let d = String(all.dropFirst(sent.count)); if !d.isEmpty { c.yield(.text(d)) } }
                        sent = all
                    }
                    c.yield(.usage(input: 0, output: 0, costUSD: 0))
                    c.finish()
                } catch is CancellationError { c.finish(throwing: CancellationError()) }
                catch let e as LanguageModelSession.GenerationError {
                    switch e {
                    case .guardrailViolation, .refusal: c.finish(throwing: ProviderFailure.refused("the on-device model will not do this"))
                    case .exceededContextWindowSize: c.finish(throwing: ProviderFailure.badRequest("this screen is too large for the on-device model"))
                    case .rateLimited, .concurrentRequests: c.finish(throwing: ProviderFailure.overloaded)
                    default: c.finish(throwing: ProviderFailure.unavailable(e.localizedDescription))
                    }
                } catch { c.finish(throwing: ProviderFailure.unavailable(error.localizedDescription)) }
                prewarm()
            }
            c.onTermination = { _ in t.cancel() }
            #else
            c.finish(throwing: ProviderFailure.unavailable(Self.problem!))
            #endif
        }
    }
}
