import AppKit
import SwiftUI
import SpaceWalkCore
import SpaceWalkMac

/// Circles, arrows and notes drawn over any app, plus the agent's own pointer.
/// Clicks pass straight through; only the little X takes them.
@MainActor
final class Ink: MarkSurface {
    private final class Mark {
        let kind: MarkKind, text: String?, follow: @Sendable () -> CGRect?
        let panel: FloatingPanel
        var close: FloatingPanel?
        var at: CGRect
        init(_ k: MarkKind, _ t: String?, _ r: CGRect, _ f: @escaping @Sendable () -> CGRect?, _ p: FloatingPanel) { kind = k; text = t; at = r; follow = f; panel = p }
    }
    let model: Model
    private var marks: [Mark] = []
    private var timer: Timer?
    private lazy var pointer: FloatingPanel = {
        let p = FloatingPanel(NSRect(x: 0, y: 0, width: 34, height: 34))
        p.ignoresMouseEvents = true; p.takesKeys = false
        p.contentView = NSHostingView(rootView: Image(systemName: "cursorarrow").font(.system(size: 20, weight: .bold)).foregroundStyle(.white, Color.work).shadow(radius: 2).background(Circle().fill(Color.work.opacity(0.35)).frame(width: 30, height: 30)).frame(width: 34, height: 34))
        return p
    }()

    init(model: Model) { self.model = model }
    private var color: Color { model.settings.overlayHue.isEmpty ? .ask : Color(hex: model.settings.overlayHue) }
    private var words: Color { Color(hex: model.settings.overlayText) }
    private func flip(_ r: CGRect) -> NSRect { NSRect(x: r.minX, y: (NSScreen.screens.first?.frame.height ?? 0) - r.maxY, width: r.width, height: r.height) }

    /// Where the agent is working. It glides rather than jumps, so the eye can follow.
    func point(at p: CGPoint?) {
        guard let p else { pointer.orderOut(nil); return }
        let r = flip(CGRect(x: p.x - 12, y: p.y - 12, width: 34, height: 34))
        if !pointer.isVisible || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { pointer.setFrame(r, display: true); pointer.orderFrontRegardless(); return }
        NSAnimationContext.runAnimationGroup { c in c.duration = 0.12; pointer.animator().setFrame(r, display: true) }
    }

    static func box(_ k: MarkKind, _ r: CGRect, _ text: String?) -> CGRect {
        let note: CGFloat = (text ?? "").isEmpty ? 0 : 60
        switch k {
        case .circle: return CGRect(x: r.minX - 14, y: r.minY - 12, width: max(r.width + 28, note > 0 ? 220 : 0), height: r.height + 24 + note)
        case .arrow, .point: return CGRect(x: r.midX - 12, y: r.midY - 4, width: 240, height: 74 + note)
        case .note: return CGRect(x: r.minX, y: r.maxY + 6, width: 240, height: 80)
        }
    }

    nonisolated func mark(_ kind: MarkKind, at frame: CGRect, text: String?, follow: @escaping @Sendable () -> CGRect?) async { await add(kind, frame, text, follow) }
    nonisolated func clearMarks() async { await wipe() }

    private func add(_ kind: MarkKind, _ frame: CGRect, _ text: String?, _ follow: @escaping @Sendable () -> CGRect?) {
        let box = Self.box(kind, frame, text)
        let p = FloatingPanel(flip(box))
        p.ignoresMouseEvents = true; p.takesKeys = false
        p.contentView = NSHostingView(rootView: MarkView(kind: kind, text: text, target: frame.size, color: color, ink: words))
        p.setAccessibilityLabel("SpaceWalk \(kind.rawValue)\(text.map { ": " + $0 } ?? "")")
        p.orderFrontRegardless()
        marks.append(Mark(kind, text, frame, follow, p))
        if marks.count > 12 { remove(marks[0]) }
        if timer == nil { timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.track() } } }
    }
    /// A drawing belongs to a thing, not to a place: it moves with it and goes when it goes.
    private var tracking = false
    private func track() {
        guard !tracking else { return }
        tracking = true
        Task {
            defer { tracking = false }
            for m in marks {
            let follow = m.follow
            let frame = await Task.detached(priority: .utility) { follow() }.value
            guard marks.contains(where: { $0 === m }) else { continue }
            guard let now = frame, now.width > 0 else { remove(m); continue }
            if now != m.at {
                if abs(now.width - m.at.width) > 2 || abs(now.height - m.at.height) > 2 { m.panel.contentView = NSHostingView(rootView: MarkView(kind: m.kind, text: m.text, target: now.size, color: color, ink: words)) }
                m.at = now
                m.panel.setFrame(flip(Self.box(m.kind, now, m.text)), display: true)
            }
            let near = m.panel.frame.insetBy(dx: -10, dy: -10).contains(NSEvent.mouseLocation)
            if near, m.close == nil {
                let x = FloatingPanel(NSRect(x: m.panel.frame.minX - 8, y: m.panel.frame.maxY - 14, width: 22, height: 22))
                x.takesKeys = false
                x.contentView = NSHostingView(rootView: Button { [weak self, weak m] in if let m { self?.remove(m) } } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 17)).foregroundStyle(.white, color) }.buttonStyle(.plain).accessibilityLabel("Remove this drawing"))
                x.orderFrontRegardless()
                m.close = x
            } else if !near, let x = m.close { x.orderOut(nil); m.close = nil }
        }
        }
        if marks.isEmpty { timer?.invalidate(); timer = nil }
    }
    private func remove(_ m: Mark) { m.panel.orderOut(nil); m.close?.orderOut(nil); marks.removeAll { $0 === m } }
    private func wipe() { for m in marks { remove(m) } }
}

struct MarkView: View {
    let kind: MarkKind, text: String?, target: CGSize, color: Color, ink: Color
    @Local private var drawn = false
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch kind {
            case .circle:
                RoundedRectangle(cornerRadius: min(22, (target.height + 24) / 2), style: .continuous)
                    .trim(from: 0, to: drawn ? 1 : 0.02)
                    .stroke(color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .padding(3)
                    .frame(width: target.width + 28, height: target.height + 24)
            case .arrow, .point:
                Path { p in
                    p.move(to: CGPoint(x: 64, y: 60)); p.addQuadCurve(to: CGPoint(x: 14, y: 10), control: CGPoint(x: 22, y: 52))
                    p.move(to: CGPoint(x: 10, y: 26)); p.addLine(to: CGPoint(x: 13, y: 8)); p.addLine(to: CGPoint(x: 30, y: 15))
                }
                .trim(from: 0, to: drawn ? 1 : 0).stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)).frame(width: 80, height: 66)
            case .note: EmptyView()
            }
            if let t = text, !t.isEmpty {
                Text(t).font(.system(size: 12.5, weight: .medium)).foregroundStyle(ink).lineLimit(3)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 8).fill(color))
                    .padding(.leading, kind == .arrow || kind == .point ? 50 : 0)
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { if still { drawn = true } else { withAnimation(.easeOut(duration: 0.28)) { drawn = true } } }
    }
}
