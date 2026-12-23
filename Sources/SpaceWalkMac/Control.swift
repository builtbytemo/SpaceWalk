import AppKit
import XPC
import ApplicationServices
import AVFoundation
import Carbon.HIToolbox
import FreefallClient
import FreefallCore
import Security
import Speech
import SpaceWalkCore

// MARK: - The user's own hands always win

/// Watches real mouse and keyboard input on its own thread, so stopping works
/// while the main thread is busy or the network hangs. It never blocks or changes events.
public final class InputWatch: @unchecked Sendable {
    let gate: DispatchGate
    /// Both run on the watch thread, after the gate is already closed.
    public var onTakeover: (@Sendable () -> Void)?
    public var onStop: (@Sendable (Double) -> Void)?
    private let lock = NSLock()
    private var arbiter = InputArbiter(tolerance: .standard)
    private var busy = false, pointerBusy = false
    private var own: [CGRect] = []
    private var typing = false
    private var graceUntil = 0.0
    private var tap: CFMachPort?
    private var loop: CFRunLoop?

    public init(gate: DispatchGate) { self.gate = gate }

    /// `acting`: steps are being carried out, so moving the mouse counts as taking over. Clicks and keys count whenever a task runs.
    public func set(busy b: Bool, acting: Bool) { lock.withLock { busy = b; pointerBusy = acting } }
    /// SpaceWalk's own windows: using them is not taking over.
    public func set(ownWindows: [CGRect], typing t: Bool) { lock.withLock { own = ownWindows; typing = t } }
    /// The hand is still on the mouse right after the click that started all this.
    public func grace(_ ms: Double) { lock.withLock { graceUntil = Clock.ms() + ms } }

    @discardableResult public func start() -> Bool {
        guard lock.withLock({ tap == nil }) else { return true }
        let ref = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: UserInputTap.mask, callback: { _, type, ev, ref in
            let me = Unmanaged<InputWatch>.fromOpaque(ref!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { if let t = me.lock.withLock({ me.tap }) { CGEvent.tapEnable(tap: t, enable: true) } }
            else if let o = UserInputTap.observe(type, ev, time: Clock.ms() / 1000) { me.handle(o) }
            return Unmanaged.passUnretained(ev)
        }, userInfo: ref) else { return false }
        lock.withLock { tap = t }
        let th = Thread { [weak self] in
            guard let self else { return }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
            let current = CFRunLoopGetCurrent()
            guard self.lock.withLock({ () -> Bool in
                guard self.tap === t else { return false }
                self.loop = current
                return true
            }) else { return }
            while self.lock.withLock({ self.tap === t }) {
                CFRunLoopRunInMode(.defaultMode, 1, false)
            }
        }
        th.name = "spacewalk.input"
        th.qualityOfService = .userInteractive
        th.start()
        return true
    }
    public func stop() {
        let (old, run) = lock.withLock {
            defer { tap = nil; loop = nil; busy = false; pointerBusy = false }
            return (tap, loop)
        }
        if let old { CGEvent.tapEnable(tap: old, enable: false); CFMachPortInvalidate(old) }
        if let run { CFRunLoopStop(run) }
    }

    public func handle(_ o: ObservedInput) {
        if o.isOurs { return }
        lock.lock()
        let isEsc = o.kind == .keyDown && o.keyCode == Keys.escapeKeyCode
        let mine = o.x.map { x in own.contains { $0.contains(CGPoint(x: x, y: o.y ?? 0)) } } ?? typing
        let moves = o.kind == .mouseMove
        let counts = busy && !mine && !(moves && (!pointerBusy || Clock.ms() < graceUntil))
        // Esc is always counted, so twice within a second stops whatever is going on.
        if !isEsc, !counts { if o.kind == .flagsChanged { _ = arbiter.observe(o, agentBusy: false) }; lock.unlock(); return }
        let d = arbiter.observe(o, agentBusy: counts)
        lock.unlock()
        switch d {
        case .killAll:
            let at = gate.stop()
            lock.withLock { arbiter.killSwitch.reset() }
            onStop?(at)
        case .interrupt:
            gate.freeze()
            onTakeover?()
        case .ignore: break
        }
    }
}

// MARK: - Global shortcut

/// One key combination that works in every app and needs no permission.
public final class HotKey {
    public var onPress: (() -> Void)?
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    public private(set) var current: Shortcut?
    public init() {}

    public static let standard = Shortcut(keyCode: 49, modifiers: [.control, .option])
    public static let fallback = Shortcut(keyCode: 49, modifiers: [.control, .option, .shift])

    /// What stands in the way of a combination, asked of the rules, macOS's own list and the system itself.
    public static func conflict(_ s: Shortcut) -> String? {
        if let c = ShortcutRules.conflict(s), c.blocking { return c.message }
        let sym = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
        let src = UserDefaults(suiteName: "com.apple.HIToolbox")?.array(forKey: "AppleEnabledInputSources") as? [[String: Any]]
        if SystemShortcuts.holds(s, symbolicHotKeys: sym, keyboardSources: SystemShortcuts.keyboardSources(src)) { return "\(s.display) switches the keyboard input source on this Mac." }
        for (_, v) in sym ?? [:] {
            guard let e = v as? [String: Any], (e["enabled"] as? NSNumber)?.boolValue == true, let p = (e["value"] as? [String: Any])?["parameters"] as? [NSNumber], p.count >= 3 else { continue }
            if p[1].intValue == Int(s.keyCode), Shortcut.modifiers(fromFlags: p[2].uint64Value) == s.modifiers { return "\(s.display) is a macOS shortcut on this Mac." }
        }
        return nil
    }

    /// nil on success, otherwise why not.
    @discardableResult public func register(_ s: Shortcut) -> String? {
        if let c = Self.conflict(s) { return c }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
                Unmanaged<HotKey>.fromOpaque(me!).takeUnretainedValue().onPress?()
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        var fresh: EventHotKeyRef?
        let st = RegisterEventHotKey(UInt32(s.keyCode), s.carbonModifiers, EventHotKeyID(signature: 0x544E_444D, id: 1), GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &fresh)
        guard st == noErr, let fresh else { return "\(s.display) is already used by another app." }
        if let r = ref { UnregisterEventHotKey(r) }
        ref = fresh
        current = s
        return nil
    }
    deinit { if let r = ref { UnregisterEventHotKey(r) } }
}

// MARK: - Keys

/// API keys, in the login Keychain and nowhere else.
public enum Vault {
    static let override = ProcessInfo.processInfo.environment["SPACEWALK_KEYCHAIN_SERVICE"]
    public static var service = override ?? "app.spacewalk.keys"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: Bool] = [:]

    // In the app, keys belong to the key holder: a part that never changes, so an update can read them without the Mac password.
    // Tests and tools run without it and use the Keychain directly.
    private static let holder: KeyHolder? = override == nil ? KeyHolder() : nil

    @discardableResult public static func save(_ v: String, for a: String) -> Bool {
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return delete(a) }
        defer { forget(a) }
        if let holder { return holder.ask("save", a, key: Data(t.utf8)).result == "ok" }
        return Direct.save(t, service, a)
    }
    public static func read(_ a: String) -> String? {
        if let holder { return holder.ask("read", a).key.flatMap { String(data: $0, encoding: .utf8) } }
        return Direct.read(service, a)
    }
    /// A key is there and this copy of SpaceWalk may use it.
    public static func has(_ a: String) -> Bool {
        if let k = lock.withLock({ known[a] }), holder != nil { return k }
        let yes = holder.map { $0.ask("has", a).result == "ok" } ?? Direct.has(service, a)
        lock.withLock { known[a] = yes }
        return yes
    }
    @discardableResult public static func delete(_ a: String) -> Bool {
        defer { forget(a) }
        if let holder { return holder.ask("delete", a).result == "ok" }
        return Direct.delete(service, a)
    }
    private static func forget(_ a: String) { lock.withLock { known[a] = nil } }

    /// Version 0.1.4 and older kept keys in entries that macOS locks to that exact build.
    public static func hasOld(_ a: String) -> Bool { holder != nil && !has(a) && Direct.has(service, a) }
    /// Moves such a key over. macOS asks for the Mac password, this once, because the entry belongs to another build.
    public static func bringOver(_ a: String) -> Bool {
        guard let k = Direct.read(service, a), save(k, for: a) else { return false }
        Direct.delete(service, a)
        return true
    }

    private enum Direct {
        static func q(_ s: String, _ a: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: s, kSecAttrAccount as String: a] }
        static func save(_ t: String, _ s: String, _ a: String) -> Bool {
            let set: [String: Any] = [kSecValueData as String: Data(t.utf8), kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
            return KeychainWrite.save(update: { SecItemUpdate(q(s, a) as CFDictionary, set as CFDictionary) }, insert: { SecItemAdd(q(s, a).merging(set) { $1 } as CFDictionary, nil) })
        }
        static func read(_ s: String, _ a: String) -> String? {
            var out: CFTypeRef?
            guard SecItemCopyMatching(q(s, a).merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }
        static func has(_ s: String, _ a: String) -> Bool { SecItemCopyMatching(q(s, a) as CFDictionary, nil) == errSecSuccess }
        @discardableResult static func delete(_ s: String, _ a: String) -> Bool { let r = SecItemDelete(q(s, a) as CFDictionary); return r == errSecSuccess || r == errSecItemNotFound }
    }
}

/// Talks to Contents/XPCServices/SpaceWalkKeys.xpc (KeyHolder/main.c). nil when this program has none.
private final class KeyHolder: @unchecked Sendable {
    private let c: xpc_connection_t
    init?() {
        guard FileManager.default.fileExists(atPath: Bundle.main.bundlePath + "/Contents/XPCServices/SpaceWalkKeys.xpc") else { return nil }
        c = xpc_connection_create("app.spacewalk.mac.keys", nil)
        xpc_connection_set_event_handler(c) { _ in }
        xpc_connection_resume(c)
    }
    func ask(_ op: String, _ account: String, key: Data? = nil) -> (result: String, key: Data?) {
        let m = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(m, "op", op)
        xpc_dictionary_set_string(m, "service", "app.spacewalk.keyholder")
        xpc_dictionary_set_string(m, "account", account)
        key?.withUnsafeBytes { xpc_dictionary_set_data(m, "key", $0.baseAddress!, $0.count) }
        for _ in 0..<2 {        // the holder is started on demand; the first message after it was put away can be lost
            let r = xpc_connection_send_message_with_reply_sync(c, m)
            guard xpc_get_type(r) == XPC_TYPE_DICTIONARY, let s = xpc_dictionary_get_string(r, "result") else { continue }
            var n = 0
            let p = xpc_dictionary_get_data(r, "key", &n)
            return (String(cString: s), p.map { Data(bytes: $0, count: n) })
        }
        return ("failed", nil)
    }
}

// MARK: - Permissions

public enum Permission: String, CaseIterable, Identifiable, Sendable {
    case accessibility, screen, microphone, speech
    public var id: String { rawValue }
    public var title: String { ["accessibility": "Accessibility", "screen": "Screen Recording", "microphone": "Microphone", "speech": "Speech Recognition"][rawValue]! }
    public var why: String {
        switch self {
        case .accessibility: return "To read what is on screen, click and type for you, and notice when you take over."
        case .screen: return "To see pictures, charts and anything apps don’t describe. Only the window in front is captured."
        case .microphone: return "To hear you. Without it you can type instead."
        case .speech: return "This version of macOS asks for it before turning your speech into text on this Mac."
        }
    }
    /// macOS 26 has a recogniser that needs no extra permission.
    public static var needed: [Permission] { if #available(macOS 26.0, *) { return [.accessibility, .screen, .microphone] } else { return allCases } }

    public var granted: Bool {
        switch self {
        case .accessibility: return AXIsProcessTrusted()
        case .screen: return CGPreflightScreenCaptureAccess()
        case .microphone: return AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        case .speech: return SFSpeechRecognizer.authorizationStatus() == .authorized
        }
    }
    /// Refused before: macOS will not ask again, only System Settings can change it.
    public var refused: Bool {
        switch self {
        case .microphone: return [.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio))
        case .speech: return [.denied, .restricted].contains(SFSpeechRecognizer.authorizationStatus())
        default: return false
        }
    }
    /// macOS ties a permission to the signature of the app that got it. After a change of signature the old entry still shows
    /// as switched on in System Settings, but no longer counts. Remove SpaceWalk's own dead entry, once per signature, so that
    /// allowing it again really works.
    private func clearDeadEntry() async {
        guard !granted, !refused, let me = Self.signature, let app = Bundle.main.bundleIdentifier, app.hasPrefix("app.spacewalk.") else { return }
        let mark = "cleared." + rawValue
        guard UserDefaults.standard.string(forKey: mark) != me else { return }
        let service = ["accessibility": "Accessibility", "screen": "ScreenCapture", "microphone": "Microphone", "speech": "SpeechRecognition"][rawValue]!
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", service, app]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        await withCheckedContinuation { k in
            p.terminationHandler = { if $0.terminationStatus == 0 { UserDefaults.standard.set(me, forKey: mark) }; k.resume() }
            do { try p.run() } catch { p.terminationHandler = nil; k.resume() }
        }
    }
    /// What macOS recognises this copy of the app by.
    static let signature: String? = {
        var me: SecCode?, still: SecStaticCode?, r: SecRequirement?, s: CFString?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &still) == errSecSuccess, let still,
              SecCodeCopyDesignatedRequirement(still, [], &r) == errSecSuccess, let r, SecRequirementCopyString(r, [], &s) == errSecSuccess else { return nil }
        return s as String?
    }()

    public func ask() async {
        await clearDeadEntry()
        switch self {
        case .accessibility: _ = AXPermission.check(prompt: true)
        case .screen: CGRequestScreenCaptureAccess()
        case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .speech: await withCheckedContinuation { k in SFSpeechRecognizer.requestAuthorization { _ in k.resume() } }
        }
    }
    public var settingsURL: URL {
        let pane = ["accessibility": "Privacy_Accessibility", "screen": "Privacy_ScreenCapture", "microphone": "Privacy_Microphone", "speech": "Privacy_SpeechRecognition"][rawValue]!
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
    }
}
