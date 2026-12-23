import AppKit
import SwiftUI
import SpaceWalkCore
import SpaceWalkMac

/// SwiftUI's @State. In the macOS 27 SDK that name is also a macro whose plugin only ships with Xcode;
/// naming the property wrapper itself keeps the app buildable with Command Line Tools.
typealias Local = SwiftUI.State

extension Color {
    /// Light and dark versions of the few colours the app has.
    init(_ light: UInt32, _ dark: UInt32) {
        self.init(nsColor: NSColor(name: nil) { a in
            let v = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
    init(hex: String) { let v = UInt32(hex, radix: 16) ?? 0; self.init(.sRGB, red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255) }
    static let listen = Color(0x0B7A75, 0x4FD1C5), work = Color(0xB45309, 0xF6AD55), hold = Color(0x4A5568, 0xA0AEC0), ask = Color(0xB83280, 0xF687B3), broken = Color(0xC53030, 0xFC8181)
}

/// What the session is doing, in one place: words, colour and shape always change together, so colour is never the only sign.
struct StateLook {
    let word: String, color: Color, symbol: String
    @MainActor init(_ s: Session) {
        switch s.engine.phase {
        case .off: (word, color, symbol) = ("Off", .hold, "circle")
        case .connecting: (word, color, symbol) = ("Starting", .hold, "circle.dotted")
        case .approval: (word, color, symbol) = ("Needs your OK", .ask, "hand.raised.fill")
        case .paused: (word, color, symbol) = ("Paused", .hold, "pause.fill")
        case .disconnected: (word, color, symbol) = ("Disconnected", .broken, "bolt.slash.fill")
        case .thinking, .acting: (word, color, symbol) = ("Working", .work, "arrow.triangle.2.circlepath")
        case .listening:
            if s.muted { (word, color, symbol) = ("Muted", .hold, "mic.slash.fill") }
            else if s.typedOnly { (word, color, symbol) = ("Ready", .listen, "keyboard") }
            else { (word, color, symbol) = ("Listening", .listen, "waveform") }
        }
    }
}

/// A four-point star with two trailing strokes, drawn at menu-bar scale.
enum Comet {
    static func image(_ label: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 19, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let star = NSBezierPath()
            star.move(to: NSPoint(x: 12, y: 17))
            for (x,y) in [(19,10),(12,3),(5,10),(12,17)] {
                let center = NSPoint(x: 12, y: 10)
                star.curve(to: NSPoint(x: x, y: y), controlPoint1: center, controlPoint2: center)
            }
            star.fill()
            let trail = NSBezierPath()
            trail.lineCapStyle = .round
            trail.lineWidth = 1.7
            trail.move(to: NSPoint(x: 1.6, y: 2))
            trail.line(to: NSPoint(x: 7, y: 7.4))
            trail.move(to: NSPoint(x: 6.4, y: 1.5))
            trail.line(to: NSPoint(x: 9.2, y: 4.3))
            trail.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }
}
