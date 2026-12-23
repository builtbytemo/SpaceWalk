import AppKit
import SpaceWalkCore
import SpaceWalkMac

setvbuf(stdout, nil, _IONBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
Task { @MainActor in
    do { try await Bench.main(args) } catch { print("error: \(error)"); exit(1) }
    exit(0)
}
app.run()
