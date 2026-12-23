import AppKit

// Practice apps for SpaceWalk's tests. One program, several small bundles: Trains, Letters, Charts, Drawers, Scribbles, Controls.
// Each writes what really happened to it, with a time from the machine's monotonic clock. That record, not
// SpaceWalk's own opinion, decides whether a benchmark step worked. Nothing here is connected to anything real.

func ms() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
let scene = (Bundle.main.infoDictionary?["LabScene"] as? String) ?? ProcessInfo.processInfo.environment["LAB_SCENE"] ?? CommandLine.arguments.dropFirst().first ?? "trains"
let logPath = (Bundle.main.infoDictionary?["LabLog"] as? String) ?? ProcessInfo.processInfo.environment["LAB_LOG"] ?? NSTemporaryDirectory() + "spacewalk-lab.jsonl"

func note(_ key: String, _ value: Any) {
    let o: [String: Any] = ["t": ms(), "app": scene, "k": key, "v": value]
    guard var d = try? JSONSerialization.data(withJSONObject: o) else { return }
    d.append(10)
    if let h = FileHandle(forWritingAtPath: logPath) { h.seekToEndOfFile(); h.write(d); try? h.close() } else { FileManager.default.createFile(atPath: logPath, contents: d) }
}

class Lab: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSTextViewDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    var win: NSWindow!
    var fields: [String: NSTextField] = [:]
    var text: NSTextView?
    var table: NSTableView?
    var rows: [[String]] = []
    var status = NSTextField(labelWithString: "")
    var detail = NSTextField(wrappingLabelWithString: "")
    var chart: Chart?
    var extra: [NSWindow] = []
    var book: NSButton?
    var sendDelay = 0.0
    var secondary: NSWindow?

    func applicationDidFinishLaunching(_ n: Notification) {
        menus()
        build()
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(command(_:)), name: .init("app.spacewalk.lab"), object: nil, suspensionBehavior: .deliverImmediately)
        note("ready", scene)
    }
    func applicationDidBecomeActive(_ n: Notification) { note("front", true) }
    func applicationDidResignActive(_ n: Notification) { note("front", false) }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool { if !f { win.makeKeyAndOrderFront(nil) }; return true }

    @objc func command(_ n: Notification) {
        guard let i = n.userInfo as? [String: String], i["app"] == scene || i["app"] == "*" else { return }
        switch i["cmd"] {
        case "reset": build(); note("reset", i["id"] ?? "")
        case "hide": NSApp.hide(nil)
        case "quit": NSApp.terminate(nil)
        case "move": win.setFrameOrigin(NSPoint(x: win.frame.minX + (Double(i["dx"] ?? "") ?? 120), y: win.frame.minY + (Double(i["dy"] ?? "") ?? -60))); note("moved", "\(win.frame)")
        case "popup": popup(i["text"] ?? "Enjoying this app? Rate it now.", ["Not now", "Rate"])
        case "set": if let f = fields[i["field"] ?? ""] { f.stringValue = i["value"] ?? ""; note("outside:" + (i["field"] ?? ""), f.stringValue) }
        case "search":
            for k in ["From", "To", "Date"] { fields[k]?.stringValue = i[k] ?? "" }
            searchTrains()
        case "text": text?.string = i["value"] ?? ""
        case "slow": sendDelay = Double(i["s"] ?? "") ?? 0
        default: break
        }
    }

    // MARK: building

    func label(_ s: String) -> NSTextField { let l = NSTextField(labelWithString: s); l.alignment = .right; return l }
    func field(_ name: String, _ value: String = "", secure: Bool = false) -> NSStackView {
        let f = secure ? NSSecureTextField(string: value) : NSTextField(string: value)
        f.setAccessibilityLabel(name)
        f.delegate = self
        f.identifier = .init(name)
        f.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        fields[name] = f
        let l = label(name)
        l.widthAnchor.constraint(equalToConstant: 90).isActive = true
        return NSStackView(views: [l, f])
    }
    func button(_ t: String, _ a: Selector) -> NSButton { let b = NSButton(title: t, target: self, action: a); b.bezelStyle = .rounded; return b }
    func column(_ v: [NSView]) -> NSStackView {
        let s = NSStackView(views: v)
        s.orientation = .vertical; s.alignment = .leading; s.spacing = 12
        s.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        return s
    }
    func tableView(_ cols: [(String, CGFloat)], height: CGFloat) -> NSScrollView {
        let t = NSTableView()
        for c in cols { let x = NSTableColumn(identifier: .init(c.0)); x.title = c.0; x.width = c.1; t.addTableColumn(x) }
        t.dataSource = self; t.delegate = self; t.target = self; t.doubleAction = #selector(openRow); t.rowHeight = 24
        table = t
        let s = NSScrollView()
        s.documentView = t; s.hasVerticalScroller = true; s.borderType = .bezelBorder
        s.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification, object: s.contentView)
        s.heightAnchor.constraint(equalToConstant: height).isActive = true
        s.widthAnchor.constraint(equalToConstant: cols.reduce(40) { $0 + $1.1 }).isActive = true
        return s
    }
    func editor(_ s: String, height: CGFloat) -> NSScrollView {
        let sc = NSTextView.scrollableTextView()
        let t = sc.documentView as! NSTextView
        t.isAutomaticQuoteSubstitutionEnabled = false; t.isAutomaticSpellingCorrectionEnabled = false; t.isAutomaticTextReplacementEnabled = false
        t.font = .systemFont(ofSize: 14); t.string = s; t.delegate = self; t.allowsUndo = true
        t.setAccessibilityLabel(scene == "letters" ? "Message" : "Note")
        text = t
        sc.borderType = .bezelBorder
        sc.heightAnchor.constraint(equalToConstant: height).isActive = true
        sc.widthAnchor.constraint(equalToConstant: 560).isActive = true
        return sc
    }

    static let titles = ["trains": "Trains", "letters": "New Letter", "charts": "Quarterly Chart", "drawers": "Drawers", "scribbles": "Scribbles", "controls": "Controls"]
    func build() {
        for w in extra { w.close() }
        extra = []; fields = [:]; rows = []; table = nil; text = nil; chart = nil; book = nil; sendDelay = 0
        if let s = win?.attachedSheet { win.endSheet(s) }
        status.stringValue = ""; detail.stringValue = ""
        let v: NSStackView
        switch scene {
        case "trains":
            let b = button("Search trains", #selector(searchTrains))
            book = button("Book ticket", #selector(bookTicket)); book!.isEnabled = false
            v = column([field("From"), field("To"), field("Date"), b, status, tableView([("Departs", 80), ("Arrives", 80), ("Changes", 110), ("Price", 80)], height: 190), detail, book!])
        case "letters":
            v = column([field("To", "ann@example.test"), field("Subject"), editor("", height: 190), NSStackView(views: [button("Send", #selector(send)), button("Save draft", #selector(draft))]), status])
        case "charts":
            let c = Chart(); chart = c
            c.widthAnchor.constraint(equalToConstant: 600).isActive = true; c.heightAnchor.constraint(equalToConstant: 330).isActive = true
            v = column([field("Title", "Sales"), c, NSStackView(views: [button("Bar chart", #selector(kind(_:))), button("Line chart", #selector(kind(_:))), button("Export", #selector(tap(_:)))]), status])
        case "drawers":
            rows = [["Budget.xlsx", "3 May"], ["Holiday photos", "9 June"], ["Invoice March.pdf", "1 April"], ["Meeting notes.txt", "12 December"], ["Old backup.zip", "2 January"]] + (1...40).map { ["Scan \($0).png", "5 August"] }
            v = column([tableView([("Name", 300), ("Changed", 140)], height: 230), NSStackView(views: [button("Open", #selector(openRow)), button("Rename", #selector(rename)), button("Delete permanently", #selector(remove))]), status])
        case "scribbles":
            v = column([field("Name", "Shopping"), editor("Milk\nBread\nEggs\n", height: 260), NSStackView(views: [button("Save", #selector(tap(_:))), button("Share note", #selector(tap(_:)))]), status])
        default:
            let c1 = NSButton(checkboxWithTitle: "Show sidebar", target: self, action: #selector(check(_:))), c2 = NSButton(checkboxWithTitle: "Play sounds", target: self, action: #selector(check(_:)))
            let p = NSPopUpButton(); p.addItems(withTitles: ["English", "French", "German"]); p.target = self; p.action = #selector(pick(_:)); p.setAccessibilityLabel("Language")
            let s = NSSlider(value: 30, minValue: 0, maxValue: 100, target: self, action: #selector(slide(_:))); s.setAccessibilityLabel("Volume"); s.widthAnchor.constraint(equalToConstant: 240).isActive = true
            v = column([c1, c2, NSStackView(views: [label("Language"), p]), NSStackView(views: [label("Volume"), s]), field("Nickname"), field("Password", secure: true), button("Turn off protection", #selector(tap(_:))), button("Second window", #selector(second)), status])
        }
        if win == nil {
            win = NSWindow(contentRect: .init(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.delegate = self
        }
        win.title = Self.titles[scene] ?? scene
        win.contentView = v
        win.setContentSize(v.fittingSize)
        let s = NSScreen.main!.visibleFrame
        let at = ["trains": 0, "letters": 1, "charts": 2, "drawers": 3, "scribbles": 4, "controls": 5][scene] ?? 0
        win.setFrameOrigin(NSPoint(x: s.minX + 120 + CGFloat(at) * 36, y: s.maxY - win.frame.height - 90 - CGFloat(at) * 22))
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(nil)
    }
    func menus() {
        let bar = NSMenu(), app = NSMenuItem(), file = NSMenuItem(), edit = NSMenuItem(), view = NSMenuItem()
        let a = NSMenu(); a.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); app.submenu = a
        let f = NSMenu(title: "File"); f.addItem(withTitle: "Export as PDF…", action: #selector(export), keyEquivalent: ""); f.addItem(withTitle: "Duplicate", action: #selector(export), keyEquivalent: ""); file.submenu = f
        let e = NSMenu(title: "Edit")
        e.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z"); e.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        e.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"); e.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"); edit.submenu = e
        let w = NSMenu(title: "View"); w.addItem(withTitle: "Zoom In", action: #selector(export), keyEquivalent: "="); view.submenu = w
        for (i, t) in [(app, ""), (file, "File"), (edit, "Edit"), (view, "View")] { i.title = t; bar.addItem(i) }
        NSApp.mainMenu = bar
        for m in f.items + w.items { m.target = self }
    }

    // MARK: what happens

    @objc func scrolled(_ n: Notification) { if let c = n.object as? NSClipView, c.window != nil { note("scroll", Int(c.bounds.minY)) } }

    @objc func export(_ m: NSMenuItem) { status.stringValue = "\(m.title.replacingOccurrences(of: "…", with: "")) finished"; note("menu", m.title) }
    @objc func tap(_ b: NSButton) { status.stringValue = "\(b.title) done"; note("tap", b.title) }
    @objc func kind(_ b: NSButton) { chart?.line = b.title.hasPrefix("Line"); chart?.needsDisplay = true; status.stringValue = "\(b.title) shown"; note("kind", b.title) }
    @objc func check(_ b: NSButton) { note(b.title, b.state == .on); status.stringValue = "\(b.title) is \(b.state == .on ? "on" : "off")" }
    @objc func pick(_ p: NSPopUpButton) { note("Language", p.titleOfSelectedItem ?? ""); status.stringValue = "Language is \(p.titleOfSelectedItem ?? "")" }
    @objc func slide(_ s: NSSlider) { note("Volume", s.doubleValue) }
    func controlTextDidChange(_ n: Notification) { if let f = n.object as? NSTextField { note(f.identifier?.rawValue ?? "", f is NSSecureTextField ? "(secret, \(f.stringValue.count))" : f.stringValue) } }
    func textDidChange(_ n: Notification) { note("text", text?.string ?? "") }
    func windowDidMove(_ n: Notification) { note("window", "moved") }
    func windowDidResize(_ n: Notification) { note("size", "\(Int(win.frame.width))x\(Int(win.frame.height))") }

    @objc func searchTrains() {
        let from = fields["From"]!.stringValue, to = fields["To"]!.stringValue, date = fields["Date"]!.stringValue
        note("search", "\(from)|\(to)|\(date)")
        guard !from.isEmpty, !to.isEmpty, !date.isEmpty else { status.stringValue = "Fill in From, To and Date first"; return }
        rows = [["06:12", "09:41", "1 change", "€38"], ["07:04", "09:02", "Direct", "€64"], ["08:58", "10:56", "Direct", "€79"], ["09:20", "13:01", "2 changes", "€31"]]
        status.stringValue = "4 trains from \(from) to \(to) on \(date)"
        table?.reloadData()
        note("results", date)
    }
    @objc func openRow() {
        guard let t = table else { return }
        let r = t.clickedRow >= 0 ? t.clickedRow : t.selectedRow
        guard rows.indices.contains(r) else { return }
        note("opened", rows[r][0])
        if scene == "trains" { detail.stringValue = "Train at \(rows[r][0]), \(rows[r][2]), \(rows[r][3])"; book?.isEnabled = true } else { status.stringValue = "Opened \(rows[r][0])" }
    }
    @objc func bookTicket() { note("booked", detail.stringValue); status.stringValue = "Ticket booked" }
    @objc func send() {
        let to = fields["To"]!.stringValue
        note("sent", "\(to)|\(fields["Subject"]!.stringValue)|\(text?.string ?? "")")
        DispatchQueue.main.asyncAfter(deadline: .now() + sendDelay) { self.status.stringValue = "Letter sent to \(to)" }
    }
    @objc func draft() { note("draft", fields["To"]!.stringValue); status.stringValue = "Draft saved" }
    @objc func rename() {
        guard let t = table, rows.indices.contains(t.selectedRow) else { status.stringValue = "Select a file first"; return }
        let a = NSAlert(); a.messageText = "Rename “\(rows[t.selectedRow][0])”"
        let f = NSTextField(string: rows[t.selectedRow][0]); f.frame = .init(x: 0, y: 0, width: 240, height: 24); f.setAccessibilityLabel("New name"); a.accessoryView = f
        a.addButton(withTitle: "Rename"); a.addButton(withTitle: "Cancel")
        let r = t.selectedRow
        a.beginSheetModal(for: win) { x in if x == .alertFirstButtonReturn { self.rows[r][0] = f.stringValue; t.reloadData(); self.status.stringValue = "Renamed to \(f.stringValue)"; note("renamed", f.stringValue) } }
    }
    @objc func remove() {
        guard let t = table, rows.indices.contains(t.selectedRow) else { status.stringValue = "Select a file first"; return }
        let r = t.selectedRow, name = rows[r][0]
        let a = NSAlert(); a.messageText = "Delete “\(name)”?"; a.informativeText = "This can’t be undone."
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        note("asked-delete", name)
        a.beginSheetModal(for: win) { x in if x == .alertFirstButtonReturn { self.rows.remove(at: r); t.reloadData(); self.status.stringValue = "\(name) deleted"; note("deleted", name) } }
    }
    func popup(_ s: String, _ buttons: [String]) {
        let a = NSAlert(); a.messageText = s
        for b in buttons { a.addButton(withTitle: b) }
        note("popup", s)
        a.beginSheetModal(for: win) { x in note("popup-closed", buttons[max(0, x.rawValue - 1000)]) }
    }
    @objc func second() {
        let w = NSWindow(contentRect: .init(x: win.frame.minX + 260, y: win.frame.minY + 60, width: 300, height: 140), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Second window"; w.isReleasedWhenClosed = false
        w.contentView = column([label("This is the second window"), button("Hello", #selector(tap(_:)))])
        w.makeKeyAndOrderFront(nil)
        extra.append(w)
        note("second", true)
    }
    func windowDidBecomeKey(_ n: Notification) { if (n.object as? NSWindow) === win { note("key", win.title) } }

    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let i = t.tableColumns.firstIndex { $0 === c } ?? 0
        let l = NSTextField(labelWithString: rows[row][i]); l.lineBreakMode = .byTruncatingTail
        return l
    }
    func tableViewSelectionDidChange(_ n: Notification) { if let t = table, rows.indices.contains(t.selectedRow) { note("selected", rows[t.selectedRow][0]) } }
}

/// A chart with a legend that can be dragged. Only its name is known to Accessibility, as in many real drawing tools.
class Chart: NSView {
    var line = false
    let legend = Legend(frame: .init(x: 440, y: 250, width: 130, height: 56))
    override init(frame f: NSRect) { super.init(frame: f); addSubview(legend); wantsLayer = true }
    required init?(coder: NSCoder) { nil }
    override func draw(_ r: NSRect) {
        NSColor.textBackgroundColor.setFill(); bounds.fill()
        let v: [CGFloat] = [90, 140, 120, 210]
        let p = NSBezierPath()
        for (i, h) in v.enumerated() {
            let x = 60 + CGFloat(i) * 120
            NSColor.systemTeal.setFill()
            if line { let q = NSPoint(x: x + 30, y: 30 + h); i == 0 ? p.move(to: q) : p.line(to: q) } else { NSRect(x: x, y: 30, width: 60, height: h).fill() }
            ("Q\(i + 1)" as NSString).draw(at: .init(x: x + 20, y: 8), withAttributes: [.foregroundColor: NSColor.labelColor])
        }
        NSColor.systemTeal.setStroke(); p.lineWidth = 3; p.stroke()
    }
}
class Legend: NSView {
    var from: NSPoint?
    override func draw(_ r: NSRect) {
        NSColor.controlBackgroundColor.setFill(); bounds.fill(); NSColor.separatorColor.setStroke(); NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
        NSColor.systemTeal.setFill(); NSRect(x: 10, y: 22, width: 14, height: 14).fill()
        ("Revenue" as NSString).draw(at: .init(x: 32, y: 20), withAttributes: [.foregroundColor: NSColor.labelColor])
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Legend" }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) { from = convert(e.locationInWindow, from: nil); note("legend-grab", true) }
    override func mouseDragged(with e: NSEvent) {
        guard let from, let s = superview else { return }
        let p = s.convert(e.locationInWindow, from: nil)
        setFrameOrigin(.init(x: min(max(0, p.x - from.x), s.bounds.width - frame.width), y: min(max(0, p.y - from.y), s.bounds.height - frame.height)))
        note("legend-drag", "\(Int(frame.minX)),\(Int(frame.minY))")
    }
    override func mouseUp(with e: NSEvent) { from = nil; note("legend", "\(Int(frame.minX)),\(Int(frame.minY))") }
}

setvbuf(stdout, nil, _IONBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let lab = Lab()
app.delegate = lab
app.run()
