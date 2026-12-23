import AppKit
import SpaceWalkCore

/// Installed and running apps by the names people say.
public final class AppIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var byName: [String: (name: String, url: URL)] = [:]
    static let spoken = ["system preferences": "system settings", "settings": "system settings", "chrome": "google chrome", "vs code": "visual studio code",
                         "text edit": "textedit", "face time": "facetime", "quick time": "quicktime player", "word": "microsoft word", "excel": "microsoft excel", "powerpoint": "microsoft powerpoint"]

    /// Without invisible characters: WhatsApp's name starts with a text-direction mark.
    static func plain(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.properties.generalCategory != .format })) }

    /// Extra folders to look in (the practice apps, in tests).
    public var folders: [String] = [] { didSet { refresh() } }
    public init() { refresh() }

    public func refresh() {
        var m: [String: (String, URL)] = [:]
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dirs = ["/System/Applications", "/System/Applications/Utilities", "/System/Cryptexes/App/System/Applications", "/Applications", "/Applications/Utilities", home + "/Applications"]
        for d in dirs + folders {
            for n in (try? FileManager.default.contentsOfDirectory(atPath: d)) ?? [] where n.hasSuffix(".app") {
                let name = String(n.dropLast(4))
                m[name.lowercased()] = (name, URL(fileURLWithPath: d + "/" + n))
            }
        }
        m["finder"] = ("Finder", URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular {
            if let n = a.localizedName.map(Self.plain), let u = a.bundleURL ?? a.executableURL { m[n.lowercased()] = (n, u) }
        }
        for (s, t) in Self.spoken where m[s] == nil { if let v = m[t] { m[s] = v } }
        lock.lock(); byName = m; lock.unlock()
    }
    public var names: [String: String] { lock.lock(); defer { lock.unlock() }; return byName.mapValues(\.name) }

    public func url(_ name: String) -> URL? {
        let k = Self.plain(name).lowercased().replacingOccurrences(of: ".app", with: "")
        lock.lock(); defer { lock.unlock() }
        return byName[k]?.url
    }
    public func running(_ name: String) -> NSRunningApplication? {
        let k = Self.plain(name).lowercased()
        let target = url(name)
        return NSWorkspace.shared.runningApplications.first { $0.activationPolicy == .regular && ($0.localizedName.map(Self.plain)?.lowercased() == k || (target != nil && $0.bundleURL?.resolvingSymlinksInPath() == target?.resolvingSymlinksInPath())) }
    }

    static let browsers: Set<String> = ["com.apple.safari", "com.google.chrome", "org.mozilla.firefox", "com.microsoft.edgemac", "company.thebrowser.browser", "com.brave.browser",
                                        "com.vivaldi.vivaldi", "com.operasoftware.opera", "company.thebrowser.dia", "com.apple.safaritechnologypreview", "org.chromium.chromium", "app.zen-browser.zen"]
    public static func isBrowser(_ bundle: String) -> Bool { browsers.contains(bundle.lowercased()) }
}
