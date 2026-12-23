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

/// Two strokes that lean together: one is you, one is the app. They move with your voice.
struct Pulse: View {
    var level: Float
    var look: StateLook
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        ZStack {
            Circle().fill(look.color.opacity(0.16))
            if look.word == "Listening" {
                HStack(spacing: 3) {
                    ForEach(0..<4, id: \.self) { i in
                        Capsule().fill(look.color).frame(width: 3, height: 6 + CGFloat(still ? 0.3 : level) * [10, 18, 14, 8][i])
                    }
                }
                .animation(.easeOut(duration: 0.09), value: level)
            } else {
                Image(systemName: look.symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(look.color)
            }
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
    }
}
