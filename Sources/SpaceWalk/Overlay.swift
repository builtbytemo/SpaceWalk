import AppKit
import Combine
import SwiftUI
import SpaceWalkCore
import SpaceWalkMac

/// Floats above every app and Space without taking focus from the one in front.
final class FloatingPanel: NSPanel {
    var takesKeys = true
    /// Dragging works from anywhere on the widget, buttons included: a press that moves is a drag, a press that stays is a click.
    var onDrag: ((Bool) -> Void)?
    var pointer: () -> NSPoint = { NSEvent.mouseLocation }
    private(set) var dragging = false
    private var grabbed: NSPoint?
    static let slack: CGFloat = 4

    override func sendEvent(_ e: NSEvent) {
        switch e.type {
        case .leftMouseDown:
            grabbed = holdsText(at: e.locationInWindow) || e.modifierFlags.contains(.control) ? nil : pointer()
        case .leftMouseDragged:
            guard let from = grabbed else { break }
            let at = pointer()
            if !dragging {
                guard hypot(at.x - from.x, at.y - from.y) >= Self.slack else { return }
                dragging = true
                // Whatever was pressed is let go far away from it, so it does not count as a click.
                if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: -10_000, y: -10_000), modifierFlags: [], timestamp: e.timestamp, windowNumber: windowNumber, context: nil, eventNumber: e.eventNumber, clickCount: 1, pressure: 0) { super.sendEvent(up) }
                onDrag?(true)
            }
            setFrameOrigin(NSPoint(x: frame.minX + at.x - from.x, y: frame.minY + at.y - from.y))
            grabbed = at
            return
        case .leftMouseUp:
            grabbed = nil
            if dragging { dragging = false; onDrag?(false); return }
        default: break
        }
        super.sendEvent(e)
    }
    /// In text and lists a drag selects or scrolls.
    private func holdsText(at p: NSPoint) -> Bool {
        var v = contentView?.hitTest(p)
        while let here = v {
            if here is NSText || here is NSTextField || here is NSScrollView || here is NSScroller { return true }
            v = here.superview
        }
        return false
    }
    init(_ r: NSRect) {
        super.init(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        // Not in screenshots, recordings or what any model sees.
        sharingType = .none
        #if HOOKS
        if ProcessInfo.processInfo.environment["SPACEWALK_FILM"] == "1" { sharingType = .readOnly }
        #endif
    }
    override var canBecomeKey: Bool { takesKeys }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class OverlayState: ObservableObject {
    @Published var minimized = false
    @Published var open = false          // details
    @Published var typing = false
    @Published var draft = ""
    @Published var notice: String?
}

@MainActor
final class Overlay {
    let model: Model
    let state = OverlayState()
    let panel = FloatingPanel(NSRect(origin: .zero, size: VoiceBar.size))
    var onEnd: (() -> Void)?
    private var bag: Set<AnyCancellable> = []
    private static let key = "widgetPlace"
    /// Where the user put it, if ever; kept for the next session.
    private var kept: WidgetPlace? {
        get { WidgetPlace(saved: UserDefaults.standard.array(forKey: Self.key) as? [Double]) }
        set { if let n = newValue { UserDefaults.standard.set(n.saved, forKey: Self.key) } else { UserDefaults.standard.removeObject(forKey: Self.key) } }
    }
    private var home: NSPoint?           // top centre in this session
    private var dodged = false
    var minimized: Bool { state.minimized }
    var isShown: Bool { panel.isVisible }

    init(model: Model) {
        self.model = model
        let host = NSHostingView(rootView: OverlayView(session: model.session, engine: model.session.engine, state: state, end: { [weak self] in self?.close() }, fit: { [weak self] s in self?.fit(s) }, reset: { [weak self] in self?.backToTop() }).environmentObject(model))
        host.sizingOptions = []
        panel.hasShadow = true
        panel.contentView = host
        panel.onDrag = { [weak self] on in self?.dragged(on) }
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).sink { [weak self] _ in self?.home = nil; self?.place() }.store(in: &bag)
        state.$typing.combineLatest(state.$minimized).sink { [weak self] typing, minimized in
            DispatchQueue.main.async {
                guard let self else { return }
                if typing && !minimized && self.panel.isVisible { self.panel.makeKey() }
                else if self.panel.isKeyWindow { self.panel.resignKey() }
                self.publish()
            }
        }.store(in: &bag)
        panel.setAccessibilityLabel("SpaceWalk")
    }

    /// The display the user is looking at: the one with the pointer.
    private var screen: NSScreen { NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens[0] }

    func show() {
        state.notice = nil
        state.open = false
        state.draft = ""
        state.minimized = false
        state.typing = !Permission.microphone.granted
        home = nil
        dodged = false
        place()
        panel.orderFrontRegardless()
        publish()
    }
    func hide() { if state.notice == nil { panel.orderOut(nil) }; publish() }
    func close() { state.notice = nil; onEnd?(); panel.orderOut(nil); publish() }
    func explain(_ s: String) { state.notice = s; panel.orderFrontRegardless() }
    func minimize(_ m: Bool) { state.minimized = m; if !m { panel.orderFrontRegardless() } }

    private func top(_ s: NSScreen) -> NSPoint { NSPoint(x: s.visibleFrame.midX, y: s.visibleFrame.maxY - 8) }
    private func place() {
        let z = panel.frame.size
        let s = home.flatMap { h in NSScreen.screens.first { $0.frame.contains(h) } } ?? screen
        let p = home ?? kept?.topCentre(on: s.visibleFrame) ?? top(s)
        panel.setFrame(WidgetPlace.inside(NSRect(x: p.x - z.width / 2, y: p.y - z.height, width: z.width, height: z.height), s.visibleFrame), display: true)
        publish()
    }
    /// The panel is always exactly as large as what it shows, so it never blocks clicks around it.
    private func fit(_ s: CGSize) {
        guard s.width > 10, s.height > 10, abs(s.width - panel.frame.width) > 0.5 || abs(s.height - panel.frame.height) > 0.5 else { return }
        let f = panel.frame
        let bounds = (panel.screen ?? screen).visibleFrame
        let x = max(bounds.minX, min(f.midX - s.width / 2, bounds.maxX - s.width))
        let y = max(bounds.minY, min(f.maxY - s.height, bounds.maxY - s.height))
        panel.setFrame(WidgetPlace.inside(NSRect(origin: NSPoint(x: x, y: y), size: s), bounds), display: true)
        publish()
    }
    private func dragged(_ on: Bool) {
        defer { publish() }
        guard !on else { return }
        dodged = false
        let s = NSScreen.screens.first { $0.frame.contains(panel.pointer()) } ?? panel.screen ?? screen
        panel.setFrame(WidgetPlace.inside(panel.frame, s.visibleFrame), display: true)
        home = NSPoint(x: panel.frame.midX, y: panel.frame.maxY)
        kept = WidgetPlace(of: panel.frame, on: s.visibleFrame)
    }
    func backToTop() { kept = nil; home = nil; dodged = false; place() }
    /// Get out of the way of whatever is being worked on, and come back after.
    func avoid(_ p: CGPoint?) {
        let main = NSScreen.screens[0].frame.height
        if panel.dragging { return }
        guard let p, panel.isVisible else { if dodged { dodged = false; place() }; return }
        let at = NSPoint(x: p.x, y: main - p.y)
        guard panel.frame.insetBy(dx: -24, dy: -24).contains(at), let s = panel.screen else { return }
        dodged = true
        let w = panel.frame.width, left = at.x > s.frame.midX
        panel.setFrameOrigin(NSPoint(x: left ? s.visibleFrame.minX + 12 : s.visibleFrame.maxX - w - 12, y: panel.frame.minY))
        if panel.frame.insetBy(dx: -24, dy: -24).contains(at) { panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: s.visibleFrame.minY + 12)) }
        publish()
    }
    /// Tell the input watcher which part of the screen is ours.
    private func publish() {
        let main = NSScreen.screens.first?.frame.height ?? 0
        let f = panel.frame
        var own = panel.isVisible ? [CGRect(x: f.minX, y: main - f.maxY, width: f.width, height: f.height)] : []
        // The menu bar icon.
        if let w = NSApp.windows.first(where: { $0.className.contains("StatusBar") }) { own.append(CGRect(x: w.frame.minX, y: main - w.frame.maxY, width: w.frame.width, height: w.frame.height)) }
        // A fast hand runs ahead of the window. Moving the widget is never taking over.
        if panel.dragging { own = [.infinite] }
        model.session.watch.set(ownWindows: own, typing: panel.isKeyWindow)
    }
}

#if HOOKS
extension Overlay {
    /// Drags and clicks the real widget with made-up events. The real pointer is not touched.
    func tryDragging() {
        show(); state.minimized = false; state.typing = false; state.open = false
        func event(_ t: NSEvent.EventType, _ p: NSPoint) { panel.sendEvent(NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!) }
        func pull(_ x: CGFloat, by d: NSPoint) -> NSPoint {
            let a = panel.frame.origin, start = NSPoint(x: a.x + x, y: a.y + panel.frame.height / 2)
            panel.pointer = { start }; event(.leftMouseDown, NSPoint(x: x, y: panel.frame.height / 2))
            for i in 1...10 { let k = CGFloat(i) / 10; panel.pointer = { NSPoint(x: start.x + d.x * k, y: start.y + d.y * k) }; event(.leftMouseDragged, NSPoint(x: x, y: panel.frame.height / 2)) }
            event(.leftMouseUp, NSPoint(x: x, y: panel.frame.height / 2))
            return NSPoint(x: panel.frame.minX - a.x, y: panel.frame.minY - a.y)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            backToTop()
            print("DRAG caption", pull(60, by: NSPoint(x: -200, y: -150)), "typing", state.typing)
            print("DRAG stop button", pull(panel.frame.width - 18, by: NSPoint(x: 90, y: -40)), "still shown", panel.isVisible)
            print("DRAG jitter", pull(60, by: NSPoint(x: 2, y: 1)))
            print("DRAG off screen", pull(60, by: NSPoint(x: -9000, y: 0)), "inside", panel.screen.map { $0.visibleFrame.contains(panel.frame) } ?? false)
            _ = pull(60, by: NSPoint(x: 300, y: 0))
            let was = panel.frame
            panel.pointer = { NSEvent.mouseLocation }
            panel.orderOut(nil); show()
            print("DRAG next session moved by", hypot(panel.frame.minX - was.minX, panel.frame.minY - was.minY))
            state.minimized = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
                print("DRAG small", pull(20, by: NSPoint(x: 50, y: -50)), "still small", state.minimized)
                _ = pull(20, by: .zero)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in
                    print("DRAG click on small opens it", !state.minimized)
                    backToTop(); close(); print("DRAG done")
                }
            }
        }
    }
}
#endif

struct OverlayView: View {
    @EnvironmentObject var model: Model
    @ObservedObject var session: Session
    @ObservedObject var engine: Engine
    @ObservedObject var state: OverlayState
    let end: () -> Void
    let fit: (CGSize) -> Void
    let reset: () -> Void
    var look: StateLook { StateLook(session) }
    var busy: Bool { engine.phase == .thinking || engine.phase == .acting || engine.phase == .approval }
    private var canStop: Bool { busy || engine.hasSuspendedTask || engine.isBusy }
    private var paused: Bool { if case .paused = engine.phase { return true }; return false }
    @Local private var dismissedLine: Int?

    var body: some View {
        Group {
            if state.minimized && engine.approval == nil && state.notice == nil { small }
            else { full }
        }
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
            DispatchQueue.main.async { fit(size) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: session.typedOnly) { _, value in if value && session.on { state.typing = true } }
        .onChange(of: session.on) { _, _ in dismissedLine = nil }
    }

    private var small: some View {
        HStack(spacing: 0) {
            Button { state.minimized = false } label: {
                HStack(spacing: 6) {
                    if session.muted || session.typedOnly {
                        Image(systemName: session.typedOnly ? "keyboard" : "mic.slash.fill")
                    } else {
                        VoiceLevel(level: session.level)
                    }
                    if look.word != "Listening" { Text(look.word).font(.caption.weight(.medium)) }
                }.padding(.horizontal, 14).frame(height: 28).contentShape(Rectangle())
            }.help("Expand SpaceWalk").accessibilityLabel("Expand SpaceWalk, " + look.word)
            if canStop {
                Button { engine.control(.stop) } label: {
                    StopDisc().frame(width: 30, height: 32).contentShape(Rectangle())
                }.padding(.trailing, 1).help("Stop task").accessibilityLabel("Stop task")
            }
        }.buttonStyle(.plain).foregroundStyle(.white)
            .background(VoiceSurface(shape: Capsule()))
            .contextMenu { options }
    }

    private var message: String? {
        if let n = state.notice { return n }
        if let q = engine.question { return q }
        if case .disconnected(let w) = engine.phase { return w }
        if case .paused(let w) = engine.phase { return w.words }
        if busy || engine.approval != nil { return nil }
        if let t = session.trouble { return t }
        if let l = engine.lines.last, l.id != dismissedLine, l.who != .user, l.who != .step { return l.text }
        return nil
    }

    private var caption: String {
        if engine.approval != nil { return "Review action" }
        if paused { return "Paused" }
        if case .disconnected = engine.phase { return "Disconnected" }
        if state.notice != nil { return "SpaceWalk" }
        if !session.preview.isEmpty { return session.preview }
        if !engine.hearing.isEmpty { return engine.hearing }
        if busy { return engine.status.isEmpty ? "Working…" : engine.status }
        if case .connecting = engine.phase { return "Connecting…" }
        if !state.draft.isEmpty { return state.draft }
        return session.typedOnly || session.muted ? "Type a request" : "Talk or type"
    }

    private func send() {
        let text = state.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        state.draft = ""
        state.typing = false
        engine.type(text)
    }

    @ViewBuilder private var options: some View {
        if session.on {
            Button(state.open ? "Hide Activity" : "Show Activity") {
                state.minimized = false
                state.open.toggle()
            }
            Button(state.typing ? "Hide Text Field" : "Type a Request") {
                state.minimized = false
                state.typing.toggle()
            }
            if !session.typedOnly {
                Button(session.muted ? "Unmute Microphone" : "Mute Microphone") { session.mute(!session.muted) }
            }
            if engine.approval == nil {
                Button(state.minimized ? "Expand Widget" : "Minimize Widget") { state.minimized.toggle() }
            }
            Divider()
        }
        Button("Move Back to Top") { reset() }
        Button("Settings…") { model.openSettings?("models") }
        Button(session.on ? "End Session" : "Close") { end() }
    }

    private var full: some View {
        VStack(spacing: 6) {
            VoiceBar(caption: caption, liveTranscript: !session.preview.isEmpty || !engine.hearing.isEmpty,
                     mic: !session.on || session.typedOnly ? .unavailable : session.muted ? .muted : .live,
                     level: session.level, canType: session.on, stoppingTask: canStop, paused: paused,
                     typing: $state.typing, draft: $state.draft,
                     mute: { session.mute(!session.muted) }, submit: send, resume: { engine.control(.resume) },
                     stop: { if canStop { engine.control(.stop) } else { end() } })
                .contextMenu { options }
            if let a = engine.approval {
                ApprovalCard(a: a, yes: { engine.approveByHand(a.id) }, no: { engine.reject() })
                    .padding(6).frame(width: 380)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            } else if let text = message, !text.isEmpty {
                response(text)
            }
            if state.open && session.on {
                details.padding(14).frame(width: 380)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
        }
    }

    @ViewBuilder private func response(_ text: String) -> some View {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        if state.notice == nil && !text.contains("\n") && width < 306 {
            Text(text).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                .fixedSize().padding(.horizontal, 13).frame(height: 28)
                .background(VoiceSurface(shape: Capsule()))
                .onTapGesture {
                    if engine.question == nil && session.trouble == nil { dismissedLine = engine.lines.last?.id }
                }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ScrollView {
                    Text(text).font(.system(size: 14)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 160).fixedSize(horizontal: false, vertical: true)
                if state.notice != nil {
                    Button("Open Settings") { model.openSettings?("models"); end() }
                } else if engine.question == nil, session.trouble == nil, !paused,
                          let last = engine.lines.last, last.text == text {
                    Button("Dismiss") { dismissedLine = last.id }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }.padding(14).frame(width: 340)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollViewReader { p in
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        if engine.lines.isEmpty { Text("Steps appear here as they happen.").foregroundStyle(.secondary) }
                        ForEach(engine.lines) { l in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: l.who == .user ? "person.fill" : l.who == .step ? "checkmark" : l.who == .problem ? "exclamationmark.triangle.fill" : "text.bubble.fill")
                                    .font(.system(size: 9)).foregroundStyle(l.who == .problem ? Color.broken : .secondary).frame(width: 12)
                                    .accessibilityLabel(l.who == .user ? "You" : l.who == .step ? "Done" : l.who == .problem ? "Problem" : "SpaceWalk")
                                Text(l.text).textSelection(.enabled).foregroundStyle(l.who == .step ? .secondary : .primary)
                            }.id(l.id)
                        }
                    }.font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 150)
                .onChange(of: engine.lines.last?.id) { _, i in if let i { p.scrollTo(i, anchor: .bottom) } }
            }
            HStack {
                Text(session.profile?.name ?? "")
                Spacer()
                Text(engine.costKnown ? String(format: "$%.4f this session", engine.costUSD) : "\(engine.tokens.input + engine.tokens.output) tokens, price unknown")
            }.font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

struct ApprovalCard: View {
    let a: Approval
    let yes: () -> Void, no: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(a.target).font(.system(size: 13, weight: .semibold))
            Text(a.consequence.words).font(.system(size: 12))
            if !a.detail.isEmpty {
                ScrollView { Text(a.detail).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 110).fixedSize(horizontal: false, vertical: true)
                    .padding(8).background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
            }
            HStack {
                Text("Say “approve” or “no”. Nothing happens until you answer.").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("Don’t", action: no)
                Button("Approve", action: yes).buttonStyle(.borderedProminent).tint(.ask)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.ask.opacity(0.10)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Approval needed: \(a.target). \(a.consequence.words)")
    }
}
