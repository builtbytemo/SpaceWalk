import AppKit
import Combine
import SwiftUI
import SpaceWalkCore
import SpaceWalkMac

/// Floats above every app and Space without taking focus from the one in front.
final class FloatingPanel: NSPanel {
    var takesKeys = true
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
    let panel = FloatingPanel(NSRect(x: 0, y: 0, width: 460, height: 80))
    var onEnd: (() -> Void)?
    private var bag: Set<AnyCancellable> = []
    private var home: NSPoint?           // top centre, where the user left it
    private var dodged = false
    private var moving = false
    var minimized: Bool { state.minimized }
    var isShown: Bool { panel.isVisible }

    init(model: Model) {
        self.model = model
        let host = NSHostingView(rootView: OverlayView(session: model.session, engine: model.session.engine, state: state, end: { [weak self] in self?.close() }, fit: { [weak self] s in self?.fit(s) }).environmentObject(model))
        host.sizingOptions = []
        panel.contentView = host
        panel.isMovableByWindowBackground = true
        NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: panel).sink { [weak self] _ in self?.moved() }.store(in: &bag)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).sink { [weak self] _ in self?.home = nil; self?.place() }.store(in: &bag)
        state.$typing.sink { [weak self] _ in DispatchQueue.main.async { self?.publish() } }.store(in: &bag)
        panel.setAccessibilityLabel("SpaceWalk")
    }

    /// The display the user is looking at: the one with the pointer.
    private var screen: NSScreen { NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens[0] }

    func show() {
        state.notice = nil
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
        let p = home ?? top(screen), z = panel.frame.size
        moving = true
        panel.setFrameOrigin(NSPoint(x: p.x - z.width / 2, y: p.y - z.height))
        moving = false
        publish()
    }
    /// The panel is always exactly as large as what it shows, so it never blocks clicks around it.
    private func fit(_ s: CGSize) {
        guard s.width > 10, s.height > 10, abs(s.width - panel.frame.width) > 0.5 || abs(s.height - panel.frame.height) > 0.5 else { return }
        let f = panel.frame
        moving = true
        panel.setFrame(NSRect(x: f.midX - s.width / 2, y: f.maxY - s.height, width: s.width, height: s.height), display: true)
        moving = false
        publish()
    }
    private func moved() {
        publish()
        guard !moving else { return }
        dodged = false
        home = NSPoint(x: panel.frame.midX, y: panel.frame.maxY)
    }
    /// Get out of the way of whatever is being worked on, and come back after.
    func avoid(_ p: CGPoint?) {
        let main = NSScreen.screens[0].frame.height
        guard let p, panel.isVisible else { if dodged { dodged = false; place() }; return }
        let at = NSPoint(x: p.x, y: main - p.y)
        guard panel.frame.insetBy(dx: -24, dy: -24).contains(at), let s = panel.screen else { return }
        dodged = true
        let w = panel.frame.width, left = at.x > s.frame.midX
        moving = true
        panel.setFrameOrigin(NSPoint(x: left ? s.visibleFrame.minX + 12 : s.visibleFrame.maxX - w - 12, y: panel.frame.minY))
        if panel.frame.insetBy(dx: -24, dy: -24).contains(at) { panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: s.visibleFrame.minY + 12)) }
        moving = false
        publish()
    }
    /// Tell the input watcher which part of the screen is ours.
    private func publish() {
        let main = NSScreen.screens.first?.frame.height ?? 0
        let f = panel.frame
        var own = panel.isVisible ? [CGRect(x: f.minX, y: main - f.maxY, width: f.width, height: f.height)] : []
        // The menu bar icon.
        if let w = NSApp.windows.first(where: { $0.className.contains("StatusBar") }) { own.append(CGRect(x: w.frame.minX, y: main - w.frame.maxY, width: w.frame.width, height: w.frame.height)) }
        model.session.watch.set(ownWindows: own, typing: panel.isKeyWindow)
    }
}

struct RoundButton: View {
    let symbol: String, label: String
    var tint: Color = .primary
    var filled = false
    let act: () -> Void
    @Local private var over = false
    var body: some View {
        Button(action: act) {
            Image(systemName: symbol).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(filled ? Color.white : tint)
                .frame(width: 28, height: 28)
                .background(Circle().fill(filled ? AnyShapeStyle(tint) : AnyShapeStyle(Color.primary.opacity(over ? 0.14 : 0.06))))
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

struct OverlayView: View {
    @EnvironmentObject var model: Model
    @ObservedObject var session: Session
    @ObservedObject var engine: Engine
    @ObservedObject var state: OverlayState
    let end: () -> Void
    let fit: (CGSize) -> Void
    @FocusState private var typing: Bool

    var look: StateLook { StateLook(session) }
    var busy: Bool { engine.phase == .thinking || engine.phase == .acting || engine.phase == .approval }

    var body: some View {
        Group { if state.minimized && engine.approval == nil { small } else { full } }
            .fixedSize()
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { s in DispatchQueue.main.async { fit(s) } }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Tucked away, but never hiding that the microphone is on.
    private var small: some View {
        HStack(spacing: 8) {
            Image(systemName: look.symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(look.color)
            Text(look.word).font(.system(size: 11, weight: .medium))
            if session.on, !session.muted, !session.typedOnly { Circle().fill(Color.orange).frame(width: 6, height: 6).accessibilityLabel("Microphone is on") }
            if busy { Button { engine.control(.stop) } label: { Image(systemName: "stop.fill").font(.system(size: 10)) }.buttonStyle(.plain).foregroundStyle(Color.broken).help("Stop").accessibilityLabel("Stop the task") }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(shell(14))
        .contentShape(Rectangle())
        .onTapGesture { state.minimized = false }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("SpaceWalk, \(look.word)")
        .accessibilityAction(named: "Expand") { state.minimized = false }
    }

    private func shell(_ r: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: r, style: .continuous).fill(.regularMaterial)
            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(look.color.opacity(busy || engine.phase == .approval ? 0.55 : 0.18), lineWidth: 1))
    }

    private var headline: String {
        if let n = state.notice { return n }
        if let q = engine.question { return q }
        if case .disconnected(let w) = engine.phase { return w }
        if case .paused(let w) = engine.phase { return w.words }
        if !engine.status.isEmpty { return engine.status }
        if engine.phase == .thinking { return "Working out the next step…" }
        if let l = engine.lines.last, l.who != .user, l.who != .step { return l.text }
        if let t = session.trouble { return t }
        return session.typedOnly ? "Type what you need." : session.muted ? "Microphone is off." : "Say what you need."
    }

    private var full: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Pulse(level: session.level, look: look)
                VStack(alignment: .leading, spacing: 1) {
                    Text(look.word).font(.system(size: 11, weight: .semibold)).foregroundStyle(look.color)
                    Text(headline).font(.system(size: 13)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 6)
                if session.on {
                    if case .paused = engine.phase { RoundButton(symbol: "play.fill", label: "Continue", tint: .listen, filled: true) { engine.control(.resume) } }
                    if busy || engine.hasSuspendedTask { RoundButton(symbol: "stop.fill", label: "Stop the task (or press Esc twice)", tint: .broken, filled: true) { engine.control(.stop) } }
                    if session.typedOnly == false { RoundButton(symbol: session.muted ? "mic.slash.fill" : "mic.fill", label: session.muted ? "Turn the microphone on (⌘D)" : "Turn the microphone off (⌘D)", tint: session.muted ? .hold : .listen) { session.mute(!session.muted) }.keyboardShortcut("d") }
                    RoundButton(symbol: "keyboard", label: "Type instead") { state.typing.toggle(); typing = state.typing }
                    RoundButton(symbol: state.open ? "chevron.up" : "chevron.down", label: state.open ? "Hide details" : "Show details") { state.open.toggle() }
                    RoundButton(symbol: "minus", label: "Minimize; the session goes on") { state.minimized = true }
                }
                RoundButton(symbol: "xmark", label: session.on ? "End the session" : "Close") { end() }
            }
            if !engine.hearing.isEmpty {
                Text(engine.hearing).font(.system(size: 13, design: .rounded)).foregroundStyle(.secondary).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("You: \(engine.hearing)")
            }
            if let a = engine.approval { ApprovalCard(a: a, yes: { engine.approveByHand(a.id) }, no: { engine.reject() }) }
            if state.typing, session.on {
                TextField("Type a request, a correction or a question", text: $state.draft, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...5)
                    .padding(9).background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.06)))
                    .focused($typing)
                    .onSubmit { let t = state.draft.trimmingCharacters(in: .whitespacesAndNewlines); state.draft = ""; if !t.isEmpty { engine.type(t) } }
                    .onExitCommand { state.draft = "" }
                    .onAppear { typing = true }
            }
            if state.open, session.on { details }
            if state.notice != nil { Button("Open Settings") { model.openSettings?("models"); end() } }
        }
        .padding(12)
        .frame(width: 460)
        .background(shell(18))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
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
