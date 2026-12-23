// swift-tools-version: 6.0
// SpaceWalk. Builds with Command Line Tools only (no Xcode): scripts/build_app.sh, scripts/test.sh
import Foundation
import PackageDescription

let v5: [SwiftSetting] = [.swiftLanguageMode(.v5)]
// Command Line Tools keep swift-testing outside the default search path (as in Freefall's manifest).
let frameworks = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
let clt = FileManager.default.fileExists(atPath: frameworks + "/Testing.framework") && !FileManager.default.fileExists(atPath: "/Applications/Xcode.app")
let testSwift: [SwiftSetting] = v5 + (clt ? [.unsafeFlags(["-F", frameworks, "-Xfrontend", "-disable-cross-import-overlays", "-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])] : [])
let testLink: [LinkerSetting] = clt ? [.unsafeFlags(["-F", frameworks, "-Xlinker", "-rpath", "-Xlinker", frameworks])] : []

// Hooks for timing and filming. They let another process start a session, so they never go into a shipped build.
let hooks: [SwiftSetting] = ProcessInfo.processInfo.environment["SPACEWALK_HOOKS"] == "1" ? [.define("HOOKS")] : []

let package = Package(
    name: "SpaceWalk",
    platforms: [.macOS(.v14)],
    targets: [
        // Vendored, unmodified, from Freefall @ 67d3757 (MIT, see Vendor/freefall/LICENSE).
        .target(name: "FreefallCore", path: "Vendor/freefall/app/Sources/FreefallCore", swiftSettings: v5),
        .target(name: "FreefallClient", dependencies: ["FreefallCore"], path: "Vendor/freefall/app/Sources/FreefallClient", swiftSettings: v5),
        // Engine, grammar, safety, providers. Foundation only: every rule is testable without a screen.
        .target(name: "SpaceWalkCore", dependencies: ["FreefallCore"], swiftSettings: v5),
        // macOS: Accessibility, capture, OCR, audio, speech, event posting.
        .target(name: "SpaceWalkMac", dependencies: ["SpaceWalkCore", "FreefallCore", "FreefallClient"], swiftSettings: v5,
                linkerSettings: [.unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels"])]),
        .executableTarget(name: "SpaceWalk", dependencies: ["SpaceWalkCore", "SpaceWalkMac", "FreefallCore", "FreefallClient"], swiftSettings: v5 + hooks),
        .executableTarget(name: "SpaceWalkLab", swiftSettings: v5),
        .executableTarget(name: "spacewalk-bench", dependencies: ["SpaceWalkCore", "SpaceWalkMac", "FreefallCore", "FreefallClient"], swiftSettings: v5),
        .testTarget(name: "SpaceWalkCoreTests", dependencies: ["SpaceWalkCore"], path: "Tests/SpaceWalkCoreTests", swiftSettings: testSwift, linkerSettings: testLink),
        .testTarget(name: "SpaceWalkMacTests", dependencies: ["SpaceWalkMac", "SpaceWalkCore"], path: "Tests/SpaceWalkMacTests", swiftSettings: testSwift, linkerSettings: testLink),
        .testTarget(name: "FreefallCoreTests", dependencies: ["FreefallCore"], path: "Vendor/freefall/app/Tests/FreefallCoreTests", swiftSettings: testSwift, linkerSettings: testLink),
        .testTarget(name: "FreefallClientTests", dependencies: ["FreefallCore", "FreefallClient"], path: "Vendor/freefall/app/Tests/FreefallClientTests", swiftSettings: testSwift, linkerSettings: testLink),
    ]
)
