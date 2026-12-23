import AppKit
import Combine
import FreefallCore
import ServiceManagement
import SwiftUI
import SpaceWalkCore
import SpaceWalkMac

/// Everything the windows share.
@MainActor
final class Model: ObservableObject {
    @Published var settings = SpaceWalkMac.Settings.load() { didSet { if settings != oldValue { settings.save(); session.apply(settings); changed?() } } }
    @Published var shortcutProblem: String?
    var keyRevision = 0
    func credentialsChanged() {
        keyRevision += 1
        probes.removeAll()
        if session.on { session.end() }
    }
    @Published var probes: [String: Capabilities] = [:]      // by endpoint
    @Published var totalUSD = UserDefaults.standard.double(forKey: "totalUSD")
    @Published var totalTokens = UserDefaults.standard.integer(forKey: "totalTokens")
    let session = Session()
    let hotKey = HotKey()
    var changed: (() -> Void)?
    var openSettings: ((String) -> Void)?

    var hasKey: Bool { settings.profile.map { !$0.planner.kind.needsKey || Vault.has($0.planner.account(in: $0.id)) } ?? false }
    var ready: Bool { hasKey && Permission.accessibility.granted }

    func setShortcut(_ s: Shortcut) {
        shortcutProblem = hotKey.register(s)
        if shortcutProblem == nil { settings.shortcut = s }
    }
    var launchesAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set { do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch { NSSound.beep() }; objectWillChange.send() }
    }
    func bill() {
        let e = session.engine
        totalUSD += e.costUSD; totalTokens += e.tokens.input + e.tokens.output
        UserDefaults.standard.set(totalUSD, forKey: "totalUSD"); UserDefaults.standard.set(totalTokens, forKey: "totalTokens")
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = Model()
    private var item: NSStatusItem!
    private var overlay: Overlay!
    private var ink: Ink!
    private var windows: [String: NSWindow] = [:]
    private var bag: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ n: Notification) {
        menus()
        ink = Ink(model: model)
        model.session.world.marks = ink
        overlay = Overlay(model: model)
        overlay.onEnd = { [weak self] in self?.model.session.end() }
        model.session.onMinimize = { [weak self] in self?.overlay.minimize(true) }
        model.session.onEnded = { [weak self] in self?.model.bill(); self?.overlay.hide(); self?.ink.point(at: nil) }
        model.openSettings = { [weak self] tab in self?.showSettings(tab) }

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseUp])
        item.button?.setAccessibilityLabel("SpaceWalk")
        model.changed = { [weak self] in self?.icon() }
        icon()

        let e = model.session.engine
        e.$phase.receive(on: RunLoop.main).sink { [weak self] _ in self?.icon() }.store(in: &bag)
        e.$pointer.receive(on: RunLoop.main).sink { [weak self] p in self?.ink.point(at: p); self?.overlay.avoid(p) }.store(in: &bag)
        model.session.$typedOnly.receive(on: RunLoop.main).sink { [weak self] _ in self?.icon() }.store(in: &bag)
        model.session.$muted.receive(on: RunLoop.main).sink { [weak self] _ in self?.icon() }.store(in: &bag)

        model.hotKey.onPress = { [weak self] in self?.toggle() }
        if let why = model.hotKey.register(model.settings.shortcut) {
            // Never leave the user without a shortcut, and say that it moved.
            if model.hotKey.register(HotKey.fallback) == nil { model.settings.shortcut = HotKey.fallback; model.shortcutProblem = "\(why) Using \(HotKey.fallback.display) instead." } else { model.shortcutProblem = why }
        }
        // Something the last version had is missing: say so now, not at the first request.
        #if !HOOKS
        if !misplaced(), !model.settings.onboarded || !model.ready { showOnboarding() }
        #endif
        #if HOOKS
        Bench.listen(self)
        #endif
    }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows v: Bool) -> Bool {
        // Clicking the app itself also starts a session, as people expect.
        if model.settings.onboarded, !v { begin() }
        return true
    }
    /// Opened from the disk image or by way of a hidden copy, macOS would grant permissions to a place that disappears.
    private func misplaced() -> Bool {
        let p = Bundle.main.bundlePath
        guard p.hasPrefix("/Volumes/") || p.contains("/AppTranslocation/") else { return false }
        let a = NSAlert()
        a.messageText = "Move SpaceWalk to Applications first"
        a.informativeText = "Drag SpaceWalk into your Applications folder and open it from there. Otherwise macOS forgets the permissions you give it."
        a.addButton(withTitle: "Quit")
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
        NSApp.terminate(nil)
        return true
    }
    /// Screen Recording only counts after a restart.
    static func reopen() {
        let c = NSWorkspace.OpenConfiguration()
        c.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: c) { _, e in
            if e == nil { DispatchQueue.main.async { NSApp.terminate(nil) } }
        }
    }
    func applicationWillTerminate(_ n: Notification) { model.session.end() }

    // MARK: menu bar

    private func icon() {
        let s = model.session, on = s.on
        let name: String, words: String
        switch (on, s.muted, s.engine.phase) {
        case (false, _, _): (name, words) = ("comet", "SpaceWalk, off")
        case (_, _, .approval): (name, words) = ("exclamationmark.circle.fill", "SpaceWalk needs your OK")
        case (_, _, .paused): (name, words) = ("pause.circle.fill", "SpaceWalk, paused")
        case (_, _, .disconnected): (name, words) = ("bolt.horizontal.circle", "SpaceWalk, disconnected")
        case (_, true, _): (name, words) = ("mic.slash.circle.fill", "SpaceWalk, muted")
        case (_, _, .acting), (_, _, .thinking): (name, words) = ("circle.dotted.circle.fill", "SpaceWalk, working")
        case (_, _, .listening) where s.typedOnly: (name, words) = ("keyboard", "SpaceWalk, type a request")
        default: (name, words) = ("waveform.circle.fill", "SpaceWalk, listening")
        }
        let i = on ? NSImage(systemSymbolName: name, accessibilityDescription: words) : Comet.image(words)
        i?.isTemplate = true
        item.button?.image = i
        item.button?.toolTip = words + " • " + model.settings.shortcut.display + (on ? "  Collapse or expand" : "  Start")
    }
    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true { menu(); return }
        toggle()
    }
    private func menu() {
        let m = NSMenu(), s = model.session
        func add(_ t: String, _ a: Selector, _ k: String = "") { let i = NSMenuItem(title: t, action: a, keyEquivalent: k); i.target = self; m.addItem(i) }
        if s.on {
            add(s.muted ? "Unmute Microphone" : "Mute Microphone", #selector(mute))
            add("Stop Current Task", #selector(stopTask))
            add("End Session", #selector(endSession))
        } else { add("Start Session", #selector(begin)) }
        m.addItem(.separator())
        for p in model.settings.profiles {
            let i = NSMenuItem(title: p.name, action: #selector(pickProfile(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = p.id; i.state = p.id == model.settings.active ? .on : .off; i.isEnabled = !s.on
            m.addItem(i)
        }
        m.addItem(.separator())
        add("Settings…", #selector(settingsItem), ",")
        add("Setup…", #selector(setupItem))
        add("Quit SpaceWalk", #selector(quit), "q")
        item.menu = m
        item.button?.performClick(nil)
        item.menu = nil
    }
    @objc private func mute() { model.session.mute(!model.session.muted) }
    @objc private func stopTask() { model.session.engine.control(.stop) }
    @objc private func endSession() { model.session.end() }
    @objc private func settingsItem() { showSettings("models") }
    @objc private func setupItem() { showOnboarding() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func pickProfile(_ i: NSMenuItem) { model.settings.active = i.representedObject as? String ?? "" }

    /// Off: start. On and visible: tuck away. On and tucked away: bring back.
    func toggle() {
        if !model.session.on { begin() } else { overlay.minimize(!overlay.minimized) }
    }
    @objc func begin() {
        guard !model.session.on else { overlay.minimize(false); return }
        guard model.ready else { showOnboarding(); return }
        // The window first, so the click is answered at once; everything else starts behind it.
        overlay.show()
        model.session.start(model.settings, feed: feed)
        if !model.session.on { overlay.explain(model.session.trouble ?? "Could not start.") }
        icon()
    }

    // MARK: windows

    private func menus() {
        // Without these, copy and paste do not work in our own text fields.
        let bar = NSMenu(), a = NSMenuItem(), e = NSMenuItem(), am = NSMenu(), em = NSMenu(title: "Edit")
        am.addItem(withTitle: "Quit SpaceWalk", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        am.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        for (t, s, k) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] { em.addItem(withTitle: t, action: Selector((s)), keyEquivalent: k) }
        a.submenu = am; e.submenu = em
        bar.addItem(a); bar.addItem(e)
        NSApp.mainMenu = bar
    }
    private func show<V: View>(_ id: String, _ title: String, _ size: NSSize, _ v: V) {
        let w = windows[id] ?? {
            let w = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = id == "setup"
            w.titleVisibility = id == "setup" ? .hidden : .visible
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            windows[id] = w
            return w
        }()
        w.title = title
        w.contentView = NSHostingView(rootView: v.environmentObject(model))
        w.setContentSize(size)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
    func showSettings(_ tab: String) { show("settings", "SpaceWalk Settings", .init(width: 760, height: 560), SettingsView(tab: tab)) }
    func showOnboarding() { show("setup", "Set up SpaceWalk", .init(width: 600, height: 554), Onboarding { [weak self] in self?.windows["setup"]?.close(); self?.begin() }) }
    func windowWillClose(_ n: Notification) {
        DispatchQueue.main.async { if !self.windows.values.contains(where: \.isVisible) { NSApp.setActivationPolicy(.accessory) } }
    }
    var overlayVisible: Bool { overlay.isShown }
    /// Sound from a file instead of the microphone. Only the test build sets it.
    var feed: AudioFeed?
    #if HOOKS
    func tryDragging() { overlay.tryDragging() }
    #endif
    func ui(_ details: Bool, _ small: Bool, _ typing: Bool) { overlay.state.open = details; overlay.state.minimized = small; overlay.state.typing = typing }
}

#if HOOKS
/// For the benchmark runner and the demo film. Compiled only with SPACEWALK_HOOKS=1, never into the app people get.
@MainActor
enum Bench {
    static func listen(_ d: AppDelegate) {
        DistributedNotificationCenter.default().addObserver(forName: .init("app.spacewalk.bench"), object: nil, queue: .main) { n in
            let i = n.userInfo as? [String: String] ?? [:]
            MainActor.assumeIsolated { run(i, d) }
        }
        print("BENCH ready")
    }
    static func run(_ i: [String: String], _ d: AppDelegate) {
        let e = d.model.session.engine
        switch i["cmd"] {
        case "start":
            let t = Clock.ms()
            d.feed = i["wav"].flatMap { try? RecordedFeed(file: URL(fileURLWithPath: $0)) }
            d.model.session.world.hands.mayOpenWeb = false
            d.begin()
            CATransaction.flush()
            print("BENCH shown \(Clock.ms() - t) visible \(d.overlayVisible) at \(t)")
            var ticks = 0
            Timer.scheduledTimer(withTimeInterval: 0.002, repeats: true) { timer in
                MainActor.assumeIsolated {
                    ticks += 1
                    if e.phase == .listening { print("BENCH listening \(Clock.ms() - t) typedOnly \(d.model.session.typedOnly)"); timer.invalidate() } else if ticks > 2000 { print("BENCH never \(d.model.session.trouble ?? "")"); timer.invalidate() }
                }
            }
        case "use":
            d.model.settings.active = i["id"] ?? "local"; d.model.settings.onboarded = true; d.model.settings.speed = .fast
            if let f = i["apps"] { d.model.session.world.apps.folders = [f] }
        case "drag": d.tryDragging()
        case "end": d.model.session.end(); print("BENCH ended")
        case "type": e.type(i["text"] ?? "")
        case "open": i["what"] == "setup" ? d.showOnboarding() : d.showSettings(i["what"] ?? "models")
        case "ui": d.ui(i["details"] == "1", i["small"] == "1", i["typing"] == "1")
        case "quit": NSApp.terminate(nil)
        default: break
        }
    }
}
#endif
