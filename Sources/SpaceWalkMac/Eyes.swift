import AppKit
import CoreImage
import FreefallClient
import ScreenCaptureKit
import SpaceWalkCore
import Vision

/// Takes a fresh picture of one window when a model needs it. Nothing is stored:
/// a picture lives in memory until the request that carries it is over.
public final class Eyes: @unchecked Sendable {
    public var maxEdge = 1280.0
    public init() {}
    public static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    /// Only the window's own pixels: overlays, other apps and notifications are not in it.
    /// The system's capture service sometimes never answers. Then there is no picture, and work goes on without one.
    public func window(_ frame: CGRect, pid: pid_t) async -> CGImage? {
        guard lock.withLock({ if inFlight >= 2 { return false }; inFlight += 1; return true }) else { return nil }
        return await Self.within(900) { [self] in
            defer { lock.withLock { inFlight -= 1 } }
            return await capture(frame, pid: pid)
        }
    }
    static func within<T: Sendable>(_ ms: Double, _ work: @escaping @Sendable () async -> T?) async -> T? {
        let once = Once<T>()
        return await withCheckedContinuation { k in
            once.k = k
            let task = Task { once.give(await work()) }
            DispatchQueue.global().asyncAfter(deadline: .now() + ms / 1000) { task.cancel(); once.give(nil) }
        }
    }
    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        var k: CheckedContinuation<T?, Never>?
        func give(_ v: T?) { let c = lock.withLock { let c = k; k = nil; return c }; c?.resume(returning: v) }
    }
    private func capture(_ frame: CGRect, pid: pid_t) async -> CGImage? {
        guard Self.allowed, let c = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return nil }
        let mine = c.windows.filter { $0.owningApplication?.processID == pid && $0.windowLayer == 0 && $0.frame.width > 40 }
        func off(_ w: SCWindow) -> CGFloat { abs(w.frame.minX - frame.minX) + abs(w.frame.minY - frame.minY) + abs(w.frame.width - frame.width) + abs(w.frame.height - frame.height) }
        guard !Task.isCancelled, let w = mine.min(by: { off($0) < off($1) }), off(w) <= 8, mine.filter({ off($0) <= 8 }).count == 1 else { return nil }
        let f = SCContentFilter(desktopIndependentWindow: w)
        let cfg = SCStreamConfiguration()
        cfg.width = Int(w.frame.width * CGFloat(f.pointPixelScale))
        cfg.height = Int(w.frame.height * CGFloat(f.pointPixelScale))
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        return try? await SCScreenshotManager.captureImage(contentFilter: f, configuration: cfg)
    }

    /// Protected fields are painted over before the picture goes anywhere.
    static func masked(_ i: CGImage, window: CGRect, secure: [CGRect]) -> CGImage? {
        if secure.isEmpty { return i }
        guard !secure.contains(where: { $0.isEmpty }), let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
        c.setFillColor(CGColor(gray: 0, alpha: 1))
        let k = CGFloat(i.width) / max(1, window.width)
        for r in secure {
            let b = r.insetBy(dx: -4, dy: -4)
            c.fill(CGRect(x: (b.minX - window.minX) * k, y: CGFloat(i.height) - (b.maxY - window.minY) * k, width: b.width * k, height: b.height * k))
        }
        return c.makeImage()
    }
    static func jpeg(_ i: CGImage, maxEdge: Double, quality: Double = 0.62) -> Data? {
        let k = min(1, maxEdge / Double(max(i.width, i.height)))
        let w = Int(Double(i.width) * k), h = Int(Double(i.height) * k)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .medium
        c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = c.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: out).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    private func matches(_ s: ScreenState) -> Bool {
        guard let front = ScreenReader.front(), front.processIdentifier == s.pid,
              let window = ScreenReader.window(of: .application(pid: s.pid)),
              let frame = window.frame, frame == s.windowFrame, window.title == s.window else { return false }
        if let document = window.string(kAXDocumentAttribute), !document.isEmpty {
            return document == s.url
        }
        return true
    }

    /// The whole window, then a sharp crop around what matters.
    public func pictures(_ s: ScreenState, around focus: CGRect?) async -> [Data] {
        guard !s.incomplete, s.hidden == nil, s.windowFrame.width > 40, matches(s) else { return [] }
        let cached = lock.withLock { preview?.0 == s.at ? preview?.1 : nil }
        let raw: CGImage?
        if let cached { raw = cached } else { raw = await window(s.windowFrame, pid: s.pid) }
        guard let raw, !Task.isCancelled, matches(s) else { return [] }
        let secure = s.elements.filter(\.secure).map(\.frame)
        guard let i = Self.masked(raw, window: s.windowFrame, secure: secure) else { return [] }
        var out = [Self.jpeg(i, maxEdge: maxEdge)].compactMap { $0 }
        let k = CGFloat(i.width) / max(1, s.windowFrame.width)
        if let f = focus, CGFloat(i.width) > maxEdge * 1.2 {
            let want = CGRect(x: f.midX - 320, y: f.midY - 200, width: 640, height: 400).intersection(s.windowFrame)
            let px = CGRect(x: (want.minX - s.windowFrame.minX) * k, y: (want.minY - s.windowFrame.minY) * k, width: want.width * k, height: want.height * k)
            if let c = i.cropping(to: px), let j = Self.jpeg(c, maxEdge: 900) { out.append(j) }
        }
        return out
    }

    private let lock = NSLock()
    private var inFlight = 0
    private var preview: (Double, CGImage)?
    func readWords(_ s: ScreenState) async -> [(String, CGRect)] {
        guard !s.incomplete, s.hidden == nil, !s.elements.contains(where: \.secure),
              matches(s), let i = await window(s.windowFrame, pid: s.pid), matches(s) else { return [] }
        let words = Self.recognise(i, in: s.windowFrame)
        lock.withLock { preview = (s.at, i) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.lock.withLock { if self.preview?.0 == s.at { self.preview = nil } }
        }
        return words
    }

    /// On-device text recognition, in global points.
    public func words(_ frame: CGRect, pid: pid_t) async -> [(String, CGRect)] {
        guard let i = await window(frame, pid: pid) else { return [] }
        return Self.recognise(i, in: frame)
    }
    public static func recognise(_ i: CGImage, in frame: CGRect) -> [(String, CGRect)] {
        let r = VNRecognizeTextRequest()
        r.recognitionLevel = .accurate
        r.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: i).perform([r])
        return (r.results ?? []).prefix(120).compactMap { o in
            guard let t = o.topCandidates(1).first, t.confidence > 0.3 else { return nil }
            let b = o.boundingBox
            return (t.string, CGRect(x: frame.minX + b.minX * frame.width, y: frame.minY + (1 - b.maxY) * frame.height, width: b.width * frame.width, height: b.height * frame.height))
        }
    }
}
