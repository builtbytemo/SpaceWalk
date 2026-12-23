import AppKit
import FreefallClient
import SpaceWalkCore

/// Where notes, circles and arrows are drawn. The app's overlay implements it; tests record it.
public protocol MarkSurface: AnyObject {
    /// `follow` answers where the thing is now, or nil once it is gone.
    func mark(_ kind: MarkKind, at frame: CGRect, text: String?, follow: @escaping @Sendable () -> CGRect?) async
    func clearMarks() async
}

/// The real Mac behind the engine.
public final class MacWorld: World, @unchecked Sendable {
    public let reader = ScreenReader()
    public let eyes = Eyes()
    public let apps = AppIndex()
    public let hands: Hands
    public weak var marks: MarkSurface?
    private var last = ScreenState()

    public init(poster: EventPoster = CGEventPoster()) {
        hands = Hands(reader: reader, apps: apps, poster: poster)
        reader.ocr = { [eyes] f, p in await eyes.words(f, pid: p) }
    }
    public var appNames: [String: String] { apps.names }
    public func isBrowser(_ b: String) -> Bool { AppIndex.isBrowser(b) }

    public func observe() async -> ScreenState {
        let s = await reader.read()
        last = s
        return s
    }
    public func images(around focus: CGRect?) async -> [Data] { await eyes.pictures(last, around: focus) }

    public func perform(_ a: Action, on e: Element?, to other: Element?, screen: ScreenState, token: DispatchGate.Token, gate: DispatchGate) async -> Outcome {
        switch a {
        case .mark(let kind, _, let text):
            guard let e, let marks else { return Outcome(ok: false, effect: "nothing to point at") }
            let node = reader.node(e.id), first = e.frame
            await marks.mark(kind, at: node?.frame ?? first, text: text) { node == nil ? first : node?.frame }
            return Outcome(ok: true, effect: "shown")
        case .clearMarks:
            await marks?.clearMarks()
            return Outcome(ok: true, effect: "cleared")
        case .wait(let ms, let text):
            let end = Clock.ms() + Double(ms)
            repeat {
                if !gate.valid(token) { return Outcome(ok: false, effect: "stopped", closed: true) }
                if let text, await observe().shows(text) { return Outcome(ok: true, effect: "“\(text)” is there") }
                try? await Task.sleep(nanoseconds: 60_000_000)
            } while Clock.ms() < end
            return text == nil ? Outcome(ok: true, effect: "") : Outcome(ok: false, effect: "“\(text!)” did not appear")
        default:
            return await hands.perform(a, on: e, to: other, screen: screen, token: token, gate: gate)
        }
    }
}
