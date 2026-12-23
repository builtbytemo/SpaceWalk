import AppKit
import AVFoundation
import ScreenCaptureKit
import SpaceWalkCore
import SpaceWalkMac

/// Films the main display with only the practice apps (and SpaceWalk) in it. Nothing else on the screen is in the picture.
@MainActor
final class Film {
    private static let backdrop = CGColor(gray: 0.15, alpha: 1)     // the framework does not retain it
    private var stream: SCStream?
    private var output: Any?
    private let raw = FileManager.default.temporaryDirectory.appendingPathComponent("film-\(UUID().uuidString).mp4")
    private var beganAt = 0.0

    func start(extra: [String] = []) async throws {
        guard #available(macOS 15.0, *) else { return }
        let c = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard let d = c.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { return }
        let apps = c.applications.filter { $0.bundleIdentifier.hasPrefix("app.spacewalk.") }
        let cfg = SCStreamConfiguration()
        cfg.width = 1280; cfg.height = 1280 * d.height / d.width
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.showsCursor = true
        cfg.backgroundColor = Self.backdrop
        let s = SCStream(filter: SCContentFilter(display: d, including: apps, exceptingWindows: []), configuration: cfg, delegate: nil)
        let rc = SCRecordingOutputConfiguration(); rc.outputURL = raw; rc.outputFileType = .mp4; rc.videoCodecType = .h264
        let o = SCRecordingOutput(configuration: rc, delegate: Delegate.shared)
        try s.addRecordingOutput(o)
        try await s.startCapture()
        beganAt = Clock.ms()
        for _ in 0..<100 where Delegate.shared.startedAt < beganAt - 2000 { try? await Task.sleep(nanoseconds: 10_000_000) }
        beganAt = Delegate.shared.startedAt; stream = s; output = o
    }
    /// Adds the exact sound the recogniser was fed, in step with the picture.
    func stop(to base: URL, sound: [Int16], soundAt: Double?) async {
        guard let s = stream else { return }
        try? await s.stopCapture()
        try? await Task.sleep(nanoseconds: 500_000_000)
        try? FileManager.default.createDirectory(at: base.deletingLastPathComponent(), withIntermediateDirectories: true)
        let wav = raw.deletingPathExtension().appendingPathExtension("wav")
        try? Sound.wav(sound.withUnsafeBytes { Data($0) }).write(to: wav)
        let lead = max(0, (soundAt ?? beganAt) - beganAt) / 1000
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin", "ffmpeg", "-loglevel", "error", "-y", "-i", raw.path, "-itsoffset", String(format: "%.3f", lead), "-i", wav.path, "-map", "0:v", "-map", "1:a", "-c:v", "libx264", "-crf", "30", "-preset", "veryfast", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "48k", "-af", "apad", "-shortest", base.path + ".mp4"]
        try? p.run(); p.waitUntilExit()
        try? FileManager.default.removeItem(at: raw); try? FileManager.default.removeItem(at: wav)
    }
    @available(macOS 15.0, *)
    final class Delegate: NSObject, SCRecordingOutputDelegate, @unchecked Sendable {
        static let shared = Delegate()
        var startedAt = 0.0
        func recordingOutputDidStartRecording(_ o: SCRecordingOutput) { startedAt = Clock.ms() }
    }
}
