import CoreGraphics

/// Where the user left the widget: its top centre, as a share of the usable screen. The same spot then works on every display.
/// AppKit coordinates: y grows upwards.
public struct WidgetPlace: Equatable, Sendable {
    public var x: Double, y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public init?(saved: [Double]?) {
        guard let s = saved, s.count == 2, s.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return nil }
        self.init(x: s[0], y: s[1])
    }
    public init(of f: CGRect, on screen: CGRect) {
        func share(_ v: Double, _ from: Double, _ size: Double) -> Double { size > 0 ? min(1, max(0, (v - from) / size)) : 0.5 }
        self.init(x: share(f.midX, screen.minX, screen.width), y: share(f.maxY, screen.minY, screen.height))
    }
    public var saved: [Double] { [x, y] }
    public func topCentre(on s: CGRect) -> CGPoint { CGPoint(x: s.minX + x * s.width, y: s.minY + y * s.height) }

    /// Never partly off the screen, where it could not be caught again.
    public static func inside(_ f: CGRect, _ s: CGRect) -> CGRect {
        let f = CGRect(origin: f.origin, size: CGSize(width: min(f.width, s.width), height: min(f.height, s.height)))
        return CGRect(x: max(s.minX, min(f.minX, s.maxX - f.width)), y: min(max(f.minY, s.minY), s.maxY - f.height), width: f.width, height: f.height)
    }
}
