import AppKit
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
        guard tap == nil else { return true }
        let ref = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: UserInputTap.mask, callback: { _, type, ev, ref in
            let me = Unmanaged<InputWatch>.fromOpaque(ref!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { if let t = me.tap { CGEvent.tapEnable(tap: t, enable: true) } }
            else if let o = UserInputTap.observe(type, ev, time: Clock.ms() / 1000) { me.handle(o) }
            return Unmanaged.passUnretained(ev)
        }, userInfo: ref) else { return false }
        tap = t
        let th = Thread { [weak self] in
            guard let self else { return }
            self.loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
            CFRunLoopRun()
        }
        th.name = "spacewalk.input"
        th.qualityOfService = .userInteractive
        th.start()
        return true
    }
    public func stop() {
        if let t = tap { CGEvent.tapEnable(tap: t, enable: false); CFMachPortInvalidate(t) }
        tap = nil
        if let l = loop { CFRunLoopStop(l) }
        loop = nil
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
    public static var service = ProcessInfo.processInfo.environment["SPACEWALK_KEYCHAIN_SERVICE"] ?? "app.spacewalk.keys"
    private static func q(_ a: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: a] }
    @discardableResult public static func save(_ v: String, for a: String) -> Bool {
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return delete(a) }
        let set: [String: Any] = [kSecValueData as String: Data(t.utf8), kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        return KeychainWrite.save(update: { SecItemUpdate(q(a) as CFDictionary, set as CFDictionary) }, insert: { SecItemAdd(q(a).merging(set) { $1 } as CFDictionary, nil) })
    }
    public static func read(_ a: String) -> String? {
        var out: CFTypeRef?
        guard SecItemCopyMatching(q(a).merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    public static func has(_ a: String) -> Bool { SecItemCopyMatching(q(a) as CFDictionary, nil) == errSecSuccess }
    @discardableResult public static func delete(_ a: String) -> Bool { let s = SecItemDelete(q(a) as CFDictionary); return s == errSecSuccess || s == errSecItemNotFound }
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
    public func ask() async {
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
